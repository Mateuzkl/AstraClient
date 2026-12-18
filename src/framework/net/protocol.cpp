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

#include "protocol.h"
#include "connection.h"
#include <framework/core/application.h>
#include <cstring>
#include <random>

#include <framework/net/packet_player.h>
#include <framework/net/packet_recorder.h>

extern asio::io_service g_ioService;

Protocol::Protocol()
{
    m_xteaEncryptionEnabled = false;
    m_checksumEnabled = false;
    m_sequencedPackets = false;
    m_bigPackets = false;
    m_compression = false;
    m_inputMessage = std::make_shared<InputMessage>();
    m_packetNumber = 0;

    // compression
    m_zstreamBuffer.resize(InputMessage::BUFFER_MAXSIZE);
    m_zstream.next_in = m_inputMessage->getDataBuffer();
    m_zstream.next_out = m_zstreamBuffer.data();
    m_zstream.avail_in = 0;
    m_zstream.avail_out = 0;
    m_zstream.total_in = 0;
    m_zstream.total_out = 0;
    m_zstream.zalloc = nullptr;
    m_zstream.zfree = nullptr;
    m_zstream.opaque = nullptr;
    m_zstream.data_type = Z_BINARY;
    inflateInit2(&m_zstream, -15);
}

Protocol::~Protocol()
{
    VALIDATE(!g_app.isTerminated());
    disconnect();
    inflateEnd(&m_zstream);
}

void Protocol::connect(const std::string& host, uint16 port)
{
    const std::weak_ptr<Protocol> weakSelf = asProtocol();

#ifndef __EMSCRIPTEN__
    if (host == "proxy" || host == "0.0.0.0" || (host == "127.0.0.1" && g_proxy.isActive())) {
        m_disconnected = false;
        m_proxy = g_proxy.addSession(port,
                                     [weakSelf](const std::shared_ptr<std::vector<uint8_t>>& packet) {
                                         if (const auto self = weakSelf.lock())
                                             self->onProxyPacket(packet);
                                     },
                                     [weakSelf](const std::error_code& error) {
                                         if (const auto self = weakSelf.lock())
                                             self->onLocalDisconnected(error);
                                     });
        return onConnect();
    }
#endif
    m_connection = std::make_shared<Connection>();
    m_connection->setErrorCallback([weakSelf](const std::error_code& error) {
        if (const auto self = weakSelf.lock())
            self->onError(error);
    });
    m_connection->connect(host, port, [weakSelf] {
        if (const auto self = weakSelf.lock())
            self->onConnect();
    });
}

void Protocol::disconnect()
{
    m_disconnected = true;

    // independent blocks on purpose: each resource is released on its own
    // condition rather than relying on player/proxy/connection being mutually
    // exclusive. The original code returned early from the player and proxy
    // branches, leaking whatever the other branches owned. Every block is a
    // no-op when its resource is absent, so disconnect() stays idempotent.
    if (m_player) {
        m_player->stop();
        m_player.reset();
    }

    if (m_proxy) {
#ifndef __EMSCRIPTEN__
        if (g_proxy.isWorking()) {
            g_proxy.removeSession(m_proxy);
        }
#endif
        m_proxy = 0;
    }

    if (m_connection) {
        m_connection->close();
        m_connection.reset();
    }
}


void Protocol::playRecord(PacketPlayerPtr player)
{
    m_disconnected = false;
    m_player = player;
    const std::weak_ptr<Protocol> weakSelf = asProtocol();
    m_player->start([weakSelf](const std::shared_ptr<std::vector<uint8_t>>& packet) {
                        if (const auto self = weakSelf.lock())
                            self->onPlayerPacket(packet);
                    },
                    [weakSelf](const std::error_code& error) {
                        if (const auto self = weakSelf.lock())
                            self->onLocalDisconnected(error);
                    });
    return onConnect();
}

void Protocol::setRecorder(PacketRecorderPtr recorder)
{
    m_recorder = recorder;
}

bool Protocol::isConnected()
{
    if (m_player)
        return !m_disconnected;
    if (m_proxy)
        return !m_disconnected;
    if (m_connection && m_connection->isConnected())
        return true;
    return false;
}

bool Protocol::isConnecting()
{
    if (m_player)
        return false;
    if (m_proxy)
        return false;
    if (m_connection && m_connection->isConnecting())
        return true;
    return false;
}

void Protocol::send(const OutputMessagePtr& outputMessage, bool rawPacket)
{
    if (m_player) {
        m_player->onOutputPacket(outputMessage);
        return;
    }

    if (m_recorder) {
        m_recorder->addOutputPacket(outputMessage);
    }

    if (!rawPacket) {
        // encrypt
        if (m_xteaEncryptionEnabled)
            xteaEncrypt(outputMessage);

        // write checksum
        if (m_sequencedPackets)
            outputMessage->writeSequence(m_packetNumber++);
        else if (m_checksumEnabled)
            outputMessage->writeChecksum();

        // write message size
        outputMessage->writeMessageSize(m_bigPackets);
    }

    if (m_proxy) {
#ifndef __EMSCRIPTEN__
        auto packet = std::make_shared<ProxyPacket>(outputMessage->getHeaderBuffer(), outputMessage->getWriteBuffer());
        g_proxy.send(m_proxy, packet);
#endif
        outputMessage->reset();
        return;
    }

    // send
    if (m_connection)
        m_connection->write(outputMessage->getHeaderBuffer(), outputMessage->getMessageSize());

    // reset message to allow reuse
    outputMessage->reset();
}

void Protocol::recv()
{
    if (m_player)
        return;

    if (m_proxy) {
        return;
    }

    m_inputMessage->reset();

    // first update message header size
    int headerSize = m_bigPackets ? 4 : 2; // 2 or 4 bytes for message size
    if (m_checksumEnabled)
        headerSize += 4; // 4 bytes for checksum
    if (m_xteaEncryptionEnabled)
        headerSize += m_bigPackets ? 4 : 2; // 2 or 4 bytes for XTEA encrypted message size
    m_inputMessage->setHeaderSize(headerSize);

    // read the first 2 bytes which contain the message size
    if (m_connection) {
        const std::weak_ptr<Protocol> weakSelf = asProtocol();
        m_connection->read(m_bigPackets ? 4 : 2, [weakSelf](uint8* buffer, uint32 size) {
            if (const auto self = weakSelf.lock())
                self->internalRecvHeader(buffer, size);
        });
    }
}

void Protocol::internalRecvHeader(uint8* buffer, uint32 size)
{
    // read message size
    m_inputMessage->fillBuffer(buffer, size);
    uint32 remainingSize = m_inputMessage->readSize(m_bigPackets);
    const uint32 maxRemainingSize = static_cast<uint32>(InputMessage::BUFFER_MAXSIZE) - static_cast<uint32>(m_inputMessage->getReadPos());
    if (remainingSize > maxRemainingSize) {
        g_logger.traceError(stdext::format("got a network message that exceeds input buffer, size: %u", remainingSize));
        disconnect();
        return;
    }

    // read remaining message data
    if (m_connection) {
        const std::weak_ptr<Protocol> weakSelf = asProtocol();
        m_connection->read(remainingSize, [weakSelf](uint8* data, uint32 dataSize) {
            if (const auto self = weakSelf.lock())
                self->internalRecvData(data, dataSize);
        });
    }
}

void Protocol::internalRecvData(uint8* buffer, uint32 size)
{
    // process data only if really connected
    if (!isConnected()) {
        g_logger.traceError("received data while disconnected");
        return;
    }

    m_inputMessage->fillBuffer(buffer, size);

    bool decompress = false;
    if (m_sequencedPackets) {
        if (m_inputMessage->getU32() >= 0xC0000000) {
            decompress = true;
        }
    } else if (m_checksumEnabled) {
        if (m_inputMessage->peekU32() == 0) { // compressed data
            m_inputMessage->getU32();
            decompress = true;
        } else if (!m_inputMessage->readChecksum()) {
            g_logger.traceError(stdext::format("got a network message with invalid checksum, size: %i", (int)m_inputMessage->getMessageSize()));
            disconnect();
            return;
        }
    }

    if (m_xteaEncryptionEnabled) {
        if (!xteaDecrypt(m_inputMessage)) {
            g_logger.traceError("failed to decrypt message");
            disconnect();
            return;
        }
    }

    if (decompress || m_compression) {
        m_inputMessage->addZlibFooter();
        m_zstream.next_in = m_inputMessage->getDataBuffer();
        m_zstream.next_out = m_zstreamBuffer.data();
        m_zstream.avail_in = m_inputMessage->getUnreadSize();
        m_zstream.avail_out = m_zstreamBuffer.size();
        if (inflate(&m_zstream, Z_SYNC_FLUSH) != Z_OK) {
            g_logger.traceError("failed to decompress message");
            disconnect();
            return;
        }
        int decryptedSize = m_zstreamBuffer.size() - m_zstream.avail_out;
        if (decryptedSize == 0) {
            g_logger.traceError(stdext::format("invalid size of decompressed message - %i", (int)decryptedSize));
            disconnect();
            return;
        }
        m_inputMessage->fillBuffer(m_zstreamBuffer.data(), decryptedSize);
        m_inputMessage->setMessageSize(m_inputMessage->getHeaderSize() + decryptedSize);
    }

    if (m_recorder) {
        m_recorder->addInputPacket(m_inputMessage);
    }
    onRecv(m_inputMessage);
}

void Protocol::generateXteaKey()
{
    std::mt19937 eng(std::time(NULL));
    std::uniform_int_distribution<uint32> unif(0, 0xFFFFFFFF);
    m_xteaKey[0] = unif(eng);
    m_xteaKey[1] = unif(eng);
    m_xteaKey[2] = unif(eng);
    m_xteaKey[3] = unif(eng);
}

void Protocol::setXteaKey(uint32 a, uint32 b, uint32 c, uint32 d)
{
    m_xteaKey[0] = a;
    m_xteaKey[1] = b;
    m_xteaKey[2] = c;
    m_xteaKey[3] = d;
}

std::vector<uint32> Protocol::getXteaKey()
{
    std::vector<uint32> xteaKey;
    xteaKey.resize(4);
    for (int i = 0; i < 4; ++i)
        xteaKey[i] = m_xteaKey[i];
    return xteaKey;
}

bool Protocol::xteaDecrypt(const InputMessagePtr& inputMessage)
{
    uint32 encryptedSize = inputMessage->getUnreadSize();
    if (encryptedSize % 8 != 0) {
        g_logger.traceError(stdext::format("invalid encrypted network message %i", (int)encryptedSize));
        return false;
    }

    // The payload follows a 2 byte size field, so it is not 4 byte aligned.
    uint8_t* buffer = inputMessage->getReadBuffer();
    uint32_t readPos = 0;

    while (readPos < encryptedSize / 4) {
        uint32 block[2];
        std::memcpy(block, buffer + readPos * sizeof(uint32), sizeof(block));
        uint32 v0 = block[0], v1 = block[1];
        uint32 delta = 0x61C88647;
        uint32 sum = 0xC6EF3720;

        for (int32 i = 0; i < 32; i++) {
            v1 -= ((v0 << 4 ^ v0 >> 5) + v0) ^ (sum + m_xteaKey[sum >> 11 & 3]);
            sum += delta;
            v0 -= ((v1 << 4 ^ v1 >> 5) + v1) ^ (sum + m_xteaKey[sum & 3]);
        }
        block[0] = v0; block[1] = v1;
        std::memcpy(buffer + readPos * sizeof(uint32), block, sizeof(block));
        readPos = readPos + 2;
    }

    uint32 decryptedSize = m_bigPackets ? (inputMessage->getU32() + 4) : (inputMessage->getU16() + 2);
    int sizeDelta = decryptedSize - encryptedSize;
    if (sizeDelta > 0 || -sizeDelta > (int)encryptedSize) {
        g_logger.traceError("invalid decrypted network message");
        return false;
    }

    inputMessage->setMessageSize(inputMessage->getMessageSize() + sizeDelta);
    return true;
}

void Protocol::xteaEncrypt(const OutputMessagePtr& outputMessage)
{
    outputMessage->writeMessageSize(m_bigPackets);
    uint32 encryptedSize = outputMessage->getMessageSize();

    //add bytes until reach 8 multiple
    if ((encryptedSize % 8) != 0) {
        uint32 n = 8 - (encryptedSize % 8);
        outputMessage->addPaddingBytes(n);
        encryptedSize += n;
    }

    uint32_t readPos = 0;
    uint8_t* buffer = outputMessage->getDataBuffer() - (m_bigPackets ? 4 : 2);
    while (readPos < encryptedSize / 4) {
        uint32 block[2];
        std::memcpy(block, buffer + readPos * sizeof(uint32), sizeof(block));
        uint32 v0 = block[0], v1 = block[1];
        uint32 delta = 0x61C88647;
        uint32 sum = 0;

        for (int32 i = 0; i < 32; i++) {
            v0 += ((v1 << 4 ^ v1 >> 5) + v1) ^ (sum + m_xteaKey[sum & 3]);
            sum -= delta;
            v1 += ((v0 << 4 ^ v0 >> 5) + v0) ^ (sum + m_xteaKey[sum >> 11 & 3]);
        }
        block[0] = v0; block[1] = v1;
        std::memcpy(buffer + readPos * sizeof(uint32), block, sizeof(block));
        readPos = readPos + 2;
    }
}

void Protocol::onConnect()
{
    callLuaField("onConnect");
}

void Protocol::onRecv(const InputMessagePtr& inputMessage)
{
    callLuaField("onRecv", inputMessage);
}

void Protocol::onError(const std::error_code& err)
{
    callLuaField("onError", err.message(), err.value());
    disconnect();
}

void Protocol::onPlayerPacket(const std::shared_ptr<std::vector<uint8_t>>& packet)
{
    if (m_disconnected)
        return;
    const std::weak_ptr<Protocol> weakSelf = asProtocol();
    asio::post(g_ioService, [weakSelf, packet] {
        const auto self = weakSelf.lock();
        if (!self || self->m_disconnected)
            return;
        self->m_inputMessage->reset();

        self->m_inputMessage->setHeaderSize(0);
        self->m_inputMessage->fillBuffer(packet->data(), packet->size());
        self->m_inputMessage->setMessageSize(packet->size());
        self->onRecv(self->m_inputMessage);
    });
}

void Protocol::onProxyPacket(const std::shared_ptr<std::vector<uint8_t>>& packet)
{
    if (m_disconnected)
        return;
    const std::weak_ptr<Protocol> weakSelf = asProtocol();
    asio::post(g_ioService, [weakSelf, packet] {
        const auto self = weakSelf.lock();
        if (!self || self->m_disconnected)
            return;
        self->m_inputMessage->reset();

        // first update message header size
        const uint32 protocolSizeBytes = self->m_bigPackets ? 4 : 2;
        if (packet->size() < protocolSizeBytes) {
            g_logger.traceError(stdext::format("got a proxy packet smaller than header, size: %zu", packet->size()));
            self->disconnect();
            return;
        }

        int headerSize = protocolSizeBytes; // 2 or 4 bytes for message size
        if (self->m_checksumEnabled)
            headerSize += 4; // 4 bytes for checksum
        if (self->m_xteaEncryptionEnabled)
            headerSize += protocolSizeBytes; // 2 or 4 bytes for XTEA encrypted message size
        self->m_inputMessage->setHeaderSize(headerSize);
        self->m_inputMessage->fillBuffer(packet->data(), protocolSizeBytes);
        const uint32 remainingSize = self->m_inputMessage->readSize(self->m_bigPackets);
        const auto payloadSize = packet->size() - protocolSizeBytes;
        const uint32 maxRemainingSize = static_cast<uint32>(InputMessage::BUFFER_MAXSIZE) - static_cast<uint32>(self->m_inputMessage->getReadPos());
        if (static_cast<size_t>(remainingSize) != payloadSize || remainingSize > maxRemainingSize) {
            g_logger.traceError(stdext::format("got an invalid proxy packet size, declared: %u, payload: %zu", remainingSize, payloadSize));
            self->disconnect();
            return;
        }
        self->internalRecvData(packet->data() + protocolSizeBytes, static_cast<uint32>(payloadSize));
    });
}

void Protocol::onLocalDisconnected(std::error_code ec)
{
    if (m_disconnected)
        return;
    const std::weak_ptr<Protocol> weakSelf = asProtocol();
    asio::post(g_ioService, [weakSelf, ec] {
        const auto self = weakSelf.lock();
        if (!self || self->m_disconnected)
            return;
        self->m_disconnected = true;
        self->onError(ec);
    });
}
