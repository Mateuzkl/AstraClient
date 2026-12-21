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

#include <framework/core/application.h>
#include <framework/core/config.h>
#include <framework/core/resourcemanager.h>
#include <framework/core/eventdispatcher.h>
#ifdef __EMSCRIPTEN__
#include <framework/core/startuptimer.h>
#endif
#include <framework/util/stats.h>
#include <framework/luaengine/luainterface.h>
#include <framework/http/http.h>
#include <framework/platform/crashhandler.h>
#include <framework/platform/platformwindow.h>
#include <framework/platform/nativesplash.h>
#include <client/client.h>

#include <algorithm>
#include <array>
#include <stdexcept>
#ifdef __EMSCRIPTEN__
#include <emscripten/emscripten.h>
#endif

namespace {

void shutdownApplicationRuntime()
{
    g_app.deinit();
    g_http.terminate();
    g_client.terminate();
    g_app.terminate();
    g_stats.clearAll();
}

bool hasRendererArgument(const std::vector<std::string>& args)
{
    static const std::array<std::string, 5> rendererArguments = {
        "-vulkan", "-dx11", "-warp", "-dx9", "-opengl"
    };

    return std::any_of(args.begin(), args.end(), [](const std::string& arg) {
        return std::find(rendererArguments.begin(), rendererArguments.end(), arg) != rendererArguments.end();
    });
}

void applyConfiguredRenderer(std::vector<std::string>& args)
{
#if defined(WIN32) && defined(OPENGL_ES)
    if (hasRendererArgument(args))
        return;

    Config startupConfig;
    if (!startupConfig.load("/config.otml") || !startupConfig.exists("engine")) {
        return;
    }

    const std::string configuredEngine = startupConfig.getValue("engine");
    int engine = 0;
    try {
        size_t parsedCharacters = 0;
        int parsed = std::stoi(configuredEngine, &parsedCharacters);
        if (parsedCharacters != configuredEngine.size())
            throw std::invalid_argument("trailing characters");
        engine = parsed;
    } catch (const std::exception&) {
        g_logger.warning(stdext::format("Invalid graphics engine value '%s'; using automatic graphics backend.", configuredEngine));
        return;
    }

    switch (engine) {
        case 1: args.emplace_back("-vulkan"); break;
        case 2: break; // automatic fallback starts with DirectX 11.
        case 3: args.emplace_back("-warp"); break;
        case 4: args.emplace_back("-dx9"); break;
        case 5:
            // ANGLE over OpenGL measured 11 FPS against 1100 for the OpenGL client on an
            // Intel UHD: the saved choice means "use AstraClient.exe", so this one keeps
            // DirectX 11. The -opengl argument still selects it for tests.
            g_logger.warning("OpenGL is drawn by AstraClient.exe; this DirectX client keeps DirectX 11.");
            break;
        default:
            g_logger.warning(stdext::format("Unknown graphics engine id %i; using automatic graphics backend.", engine));
            break;
    }
#endif
}

}

#ifdef __EMSCRIPTEN__
void shutdownBrowserApplication()
{
    static bool shuttingDown = false;
    if (shuttingDown)
        return;
    shuttingDown = true;
    shutdownApplicationRuntime();
}
#endif

int main(int argc, const char* argv[]) {
#ifdef __EMSCRIPTEN__
    // PROXY_TO_PTHREAD runs main on a different thread from static initialization.
    // The browser loop owns both logic and graphics on this application thread.
    g_mainThreadId = g_dispatcherThreadId = g_graphicsThreadId = std::this_thread::get_id();
#endif
    std::vector<std::string> args(argv, argv + argc);
#ifdef __EMSCRIPTEN__
    g_app.enableStartupDiagnostics(MAIN_THREAD_EM_ASM_INT({ return !!(globalThis.ASTRA_CONFIG && ASTRA_CONFIG.performance); }) != 0);
    const auto startupPhase = [&](const char* name, auto&& operation) {
        StartupTimer timer(name);
        operation();
    };
#endif

#ifdef CRASH_HANDLER
    installCrashHandler();
#endif

    // initialize resources
#ifdef __EMSCRIPTEN__
    startupPhase("resourceManagerInit", [&] { g_resources.init(argv[0]); });
#else
    g_resources.init(argv[0]);
#endif
    std::string compactName = g_resources.getCompactName();
    g_logger.setLogFile(compactName + ".log");

    // setup application name and version
    g_app.setName("AstraClient");
    g_app.setCompactName(compactName);
    g_app.setVersion("3.1");

#if defined(WITH_ENCRYPTION) && !defined(ANDROID)
    if (std::find(args.begin(), args.end(), "--encrypt") != args.end()) {
        g_lua.init();
        g_resources.encrypt(args.size() >= 3 ? args[2] : "");
        std::cout << "Encryption complete" << std::endl;
#ifdef WIN32
        MessageBoxA(NULL, "Encryption complete", "Success", 0);
#endif
        return 0;
    }
#endif

    if (g_resources.launchCorrect(g_app.getName(), g_app.getCompactName())) {
        return 0; // started other executable
    }

    g_resources.setupWriteDir(g_app.getName(), g_app.getCompactName());
    applyConfiguredRenderer(args);

    // initialize application framework and otclient
#ifdef __EMSCRIPTEN__
    startupPhase("applicationInit", [&] { g_app.init(args); });
    g_app.setStartupStage("Loading resources...");
    startupPhase("resourceSetup", [&] { g_resources.setup(); });
    g_app.setStartupStage("Initializing client...");
    startupPhase("clientInit", [&] { g_client.init(args); });
    startupPhase("httpInit", [&] { g_http.init(); });
    g_app.setStartupStage("Loading modules...");
#else
    g_app.init(args);
    g_resources.setup();
    g_client.init(args);
    g_http.init();
#endif

    bool testMode = std::find(args.begin(), args.end(), "--test") != args.end();
    // Negative fixture suites deliberately exercise recoverable error logging.
    // The runner validates an explicit allowlist; ordinary --test remains fail-fast.
    if (testMode && std::find(args.begin(), args.end(), "--test-expected-errors") == args.end()) {
        g_logger.setTestingMode();    
    }

    // run the main script from the resource path discovered before client initialization
#ifdef __EMSCRIPTEN__
    bool initSucceeded = false;
    startupPhase("initLua", [&] { initSucceeded = g_lua.safeRunScript("init.lua"); });
    if (!initSucceeded) {
#else
    if (!g_lua.safeRunScript("init.lua")) {
#endif
        if (g_resources.isLoadedFromArchive() && !g_resources.isLoadedFromMemory() &&
            g_resources.loadDataFromSelf(true)) {
            g_logger.error("Unable to run script init.lua! Trying to run version from memory.");
            if (!g_lua.safeRunScript("init.lua")) {
                g_resources.deleteFile("data.zip"); // remove incorrect data.zip
                g_logger.fatal("Unable to run script init.lua from binary file!\nTry to run client again.");
            }
        } else {
            g_logger.fatal("Unable to run script init.lua!");
        }
    }
#ifdef __EMSCRIPTEN__
    g_app.setStartupStage("Building interface...");
#elif defined(WIN32)
    setNativeSplashProgress(95, "Preparing the first client frame...");
#endif

    if (testMode) {
        if (!g_lua.safeRunScript("test.lua")) {
            g_logger.fatal("Can't run test.lua");
        }
    }

#ifdef WIN32
    // support for progdn proxy system, if you don't have this dll nothing will happen
    // however, it is highly recommended to use otcv8 proxy system
    LoadLibraryA("progdn32.dll");
#endif

    // the run application main loop
    g_app.run();

#ifdef CRASH_HANDLER
    uninstallCrashHandler();
#endif

    // unload modules and terminate everything in dependency order
    shutdownApplicationRuntime();
    return 0;
}

#ifdef ANDROID
#include <framework/platform/androidwindow.h>

android_app* g_androidState = nullptr;
void android_main(struct android_app* state)
{
    g_mainThreadId = g_dispatcherThreadId = g_graphicsThreadId = std::this_thread::get_id();
    g_androidState = state;

    state->userData = nullptr;
    state->onAppCmd = +[](android_app* app, int32_t cmd) -> void {
       return g_androidWindow.handleCmd(cmd);
    };
    state->onInputEvent = +[](android_app* app, AInputEvent* event) -> int32_t {
        return g_androidWindow.handleInput(event);
    };
    state->activity->callbacks->onNativeWindowResized = +[](ANativeActivity* activity, ANativeWindow* window) -> void {
        g_graphicsDispatcher.scheduleEventEx("updateWindowSize", [] {
            g_androidWindow.updateSize();
        }, 500);
    };
    state->activity->callbacks->onContentRectChanged = +[](ANativeActivity* activity, const ARect* rect) -> void {
        g_graphicsDispatcher.scheduleEventEx("updateWindowSize", [] {
            g_androidWindow.updateSize();
        }, 500);
    };

    bool terminated = false;
    g_window.setOnClose([&] {
        terminated = true;
    });
    while(!g_window.isVisible() && !terminated)
        g_window.poll(); // init window
    // run app
    const char* args[] = { "astraclient.apk" };
    main(1, args);
    std::exit(0); // required!
}
#endif
