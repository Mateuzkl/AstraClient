/*
 * Copyright (c) 2010-2017 OTClient <https://github.com/edubart/otclient>
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
 * THE SOFTWARE.
 */

#include "texturemanager.h"
#include "animatedtexture.h"
#include "graphics.h"
#include "image.h"

#include <framework/core/resourcemanager.h>
#include <framework/core/clock.h>
#include <framework/core/eventdispatcher.h>
#include <framework/graphics/apngloader.h>
#include <framework/util/stats.h>
#include <unordered_set>

#ifdef __EMSCRIPTEN__
#include <emscripten.h>
#include <framework/core/application.h>
#endif

TextureManager g_textures;

void TextureManager::init()
{
}

void TextureManager::terminate()
{
    m_textures.clear();
}

void TextureManager::clearCache()
{
    m_textures.clear();
}

size_t TextureManager::trimCache(int maxIdleSeconds)
{
    if (m_textures.empty())
        return 0;

    std::unordered_map<const Texture*, long> internalRefCounts;
    internalRefCounts.reserve(m_textures.size());
    for (const auto& entry : m_textures) {
        if (entry.second)
            ++internalRefCounts[entry.second.get()];
    }

    const ticks_t now = stdext::time();
    size_t removed = 0;
    for (auto it = m_textures.begin(); it != m_textures.end();) {
        const TexturePtr& tex = it->second;
        if (!tex) {
            it = m_textures.erase(it);
            continue;
        }
        const auto refIt = internalRefCounts.find(tex.get());
        const long mapRefs = refIt != internalRefCounts.end() ? refIt->second : 1;
        const bool unreferencedExternally = tex.use_count() <= mapRefs;
        const bool idleEnough = maxIdleSeconds <= 0 || (now - tex->getTime() >= static_cast<ticks_t>(maxIdleSeconds));
        if (unreferencedExternally && idleEnough) {
            const Texture* raw = tex.get();
            // Decrement map ref count so sibling alias (filePath vs fileName) is also dropped safely.
            if (refIt != internalRefCounts.end() && refIt->second > 0)
                --refIt->second;
            it = m_textures.erase(it);
            ++removed;
            (void)raw;
        } else {
            ++it;
        }
    }
    return removed;
}

bool TextureManager::unload(const std::string& fileName)
{
    const std::string filePath = g_resources.resolvePath(fileName);
    auto it = m_textures.find(fileName);
    if(it == m_textures.end())
        it = m_textures.find(filePath);
    if(it == m_textures.end())
        return false;

    const TexturePtr texture = it->second;
    for(auto textureIt = m_textures.begin(); textureIt != m_textures.end();) {
        if(textureIt->second == texture)
            textureIt = m_textures.erase(textureIt);
        else
            ++textureIt;
    }
    return true;
}

void TextureManager::reload()
{
    std::unordered_set<const Texture*> reloaded;
    for(auto& it : m_textures) {
        const TexturePtr& tex = it.second;
        if(!tex || !reloaded.insert(tex.get()).second)
            continue;

        const std::string& path = g_resources.guessFilePath(g_resources.resolvePath(it.first), "png");
        if (tex->isAnimatedTexture()) {
            try {
                std::stringstream fin;
                g_resources.readFileStream(path, fin);
                apng_data apng;
                if (load_apng(fin, &apng) == 0) {
                    Size imageSize(apng.width, apng.height);
                    if (apng.num_frames > 1) {
                        std::vector<ImagePtr> frames;
                        frames.reserve(apng.num_frames);
                        for (uint i = 0; i < apng.num_frames; ++i) {
                            uchar* frameData = apng.pdata + ((apng.first_frame + i) * apng.height * apng.width * apng.bpp);
                            frames.push_back(std::make_shared<Image>(imageSize, apng.bpp, frameData));
                        }
                        static_cast<AnimatedTexture*>(tex.get())->replaceFrames(frames);
                        tex->setTime(stdext::time());
                    }
                    free_apng(&apng);
                }
            } catch(...) {}
            continue;
        }

        ImagePtr image = Image::load(path);
        if(!image)
            continue;
        tex->replace(image);
        tex->setTime(stdext::time());
    }
}

TexturePtr TextureManager::getTexture(const std::string& fileName)
{
    auto it = m_textures.find(fileName);
    if (it != m_textures.end()) {
        if (it->second)
            it->second->setTime(stdext::time());
        return it->second;
    }

    TexturePtr texture;

    // before must resolve filename to full path
    std::string filePath = g_resources.resolvePath(fileName);

    // check if the texture is already loaded
    it = m_textures.find(filePath);
    if(it != m_textures.end()) {
        texture = it->second;
        if (texture)
            texture->setTime(stdext::time());
    }

    // texture not found, load it
    if(!texture) {
        try {
            std::string filePathEx = g_resources.guessFilePath(filePath, "png");

            // load texture file data
            std::stringstream fin;
            g_resources.readFileStream(filePathEx, fin);
            texture = loadTexture(fin, filePath);
        } catch(stdext::exception& e) {
            g_logger.error(stdext::format("Unable to load texture '%s': %s", fileName, e.what()));
            texture = nullptr;
        }

        if(texture) {
            texture->setTime(stdext::time());
            texture->setSmooth(true);
            m_textures[filePath] = texture;
            m_textures[fileName] = texture;
#ifdef __EMSCRIPTEN__
            requestDeferredImage(g_resources.guessFilePath(filePath, "png"), texture->isAnimatedTexture());
#endif
        }
    }

    return texture;
}

#ifdef __EMSCRIPTEN__
void TextureManager::requestDeferredImage(const std::string& path, bool animated)
{
    if (!m_deferredListed) {
        m_deferredListed = true;
        if (g_resources.fileExists("/browser-deferred.txt")) {
            std::istringstream list(g_resources.readFileContents("/browser-deferred.txt"));
            for (std::string line; std::getline(list, line);) {
                if (!line.empty() && line.back() == '\r')
                    line.pop_back();
                if (!line.empty())
                    m_deferred.emplace(line, DeferredImage{});
            }
        }
    }

    const auto it = m_deferred.find(path);
    if (it == m_deferred.end() || it->second.ready || it->second.pending)
        return;
    it->second.pending = true;
    it->second.animated = animated;
    ++it->second.attempts;
    MAIN_THREAD_ASYNC_EM_ASM({
        const path = UTF8ToString($0);
        _free($0);
        if (Module.astraDeferredRequest)
            Module.astraDeferredRequest(path);
    }, strdup(path.c_str()));
}

void TextureManager::onDeferredImage(const std::string& path, std::string data, bool ok)
{
    const auto it = m_deferred.find(path);
    if (it == m_deferred.end())
        return;
    it->second.pending = false;

    std::vector<ImagePtr> frames;
    std::vector<int> delays;
    if (ok) {
        std::stringstream file(std::move(data));
        apng_data apng;
        if (load_apng(file, &apng) == 0) {
            const Size size(apng.width, apng.height);
            const uint count = std::max<uint>(1, apng.num_frames);
            for (uint i = 0; i < count; ++i) {
                const uint index = apng.num_frames > 1 ? apng.first_frame + i : 0;
                frames.push_back(std::make_shared<Image>(size, apng.bpp, apng.pdata + index * size.area() * apng.bpp));
                delays.push_back(apng.num_frames > 1 ? apng.frames_delay[i] : 0);
            }
            free_apng(&apng);
        }
    }

    if (frames.empty()) {
        // A phone often loses a request when it changes networks: try again, a few times.
        if (it->second.attempts < 4) {
            const bool animated = it->second.animated;
            g_dispatcher.scheduleEvent([this, path, animated] { requestDeferredImage(path, animated); },
                                       2000 * it->second.attempts);
        }
        return;
    }
    it->second.ready = true;

    // Widgets keep the stand-in texture, so fill that same object.
    std::unordered_set<const Texture*> filled;
    for (const auto& [name, texture] : m_textures) {
        if (!texture || g_resources.guessFilePath(g_resources.resolvePath(name), "png") != path ||
            !filled.insert(texture.get()).second)
            continue;
        texture->setTime(stdext::time());
        g_graphicsDispatcher.addEvent([texture, frames, delays] {
            if (texture->isAnimatedTexture())
                static_cast<AnimatedTexture*>(texture.get())->setFrames(frames, delays);
            else
                texture->replace(frames.front());
            g_app.repaint();
        });
    }
}

extern "C" {
EMSCRIPTEN_KEEPALIVE void astra_deferred_image_loaded(const char* path, const char* data, int size, int ok)
{
    if (!path)
        return;
    std::string bytes;
    if (ok && data && size > 0)
        bytes.assign(data, size);
    g_dispatcher.addEvent([path = std::string(path), bytes = std::move(bytes), ok = ok != 0]() mutable {
        g_textures.onDeferredImage(path, std::move(bytes), ok);
    });
}
}
#endif

TexturePtr TextureManager::loadTexture(std::stringstream& file, const std::string& source)
{
    TexturePtr texture;

    apng_data apng;
    if(load_apng(file, &apng) == 0) {
        Size imageSize(apng.width, apng.height);
#ifndef NDEBUG
        if ((apng.width > 512 || apng.height > 512) && source.find("background") == std::string::npos) {
            // this warnining is disabled for background image
            g_logger.warning(stdext::format("Texture %s has size %ix%i. Too keep highest performance you shouldn't use textures bigger than 512x512 (they can't be cached)", source, apng.width, apng.height));
        }
#endif
        if(apng.num_frames > 1) { // animated texture
            std::vector<ImagePtr> frames;
            std::vector<int> framesDelay;
            for(uint i=0;i<apng.num_frames;++i) {
                uchar *frameData = apng.pdata + ((apng.first_frame+i) * imageSize.area() * apng.bpp);
                int frameDelay = apng.frames_delay[i];

                framesDelay.push_back(frameDelay);
                frames.emplace_back(std::make_shared<Image>(imageSize, apng.bpp, frameData));
            }
            auto animatedTexture = std::make_shared<AnimatedTexture>(imageSize, frames, framesDelay);
            texture = animatedTexture;
        } else {
            auto image = std::make_shared<Image>(imageSize, apng.bpp, apng.pdata);
            if (!image) {
                g_logger.error(stdext::format("Can't load texture: %s", source));
            } else {
                texture = std::make_shared<Texture>(image);
            }
        }
        free_apng(&apng);
    }

    return texture;
}

void TextureManager::loadTextureTransparentPixels(const std::string& fileName)
{
    TexturePtr texture;

    std::string filePath = g_resources.resolvePath(fileName);

    auto it = m_textures.find(fileName);
    if (it != m_textures.end()) {
        texture = it->second;
    }

    if (!texture) {
        return;
    }

    std::string filePathEx = g_resources.guessFilePath(filePath, "png");

    // load texture file data
    std::stringstream file;
    g_resources.readFileStream(filePathEx, file);

    apng_data apng;
    if (load_apng(file, &apng) == 0) {
        Size imageSize(apng.width, apng.height);
        auto image = std::make_shared<Image>(imageSize, apng.bpp, apng.pdata);
        if (!image) {
            g_logger.error(stdext::format("Can't load texture: %s", filePath));
        }
        else {
            texture->loadTransparentPixels(image);
            image = nullptr;
        }
        free_apng(&apng);
    }
}
