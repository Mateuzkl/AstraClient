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

#ifndef ITEMID_H
#define ITEMID_H

#include <cstdint>

// An item id up to 65535 is written in two bytes, as it always was. A larger id is written as
// WideItemId followed by four bytes. No item uses 0xFEFF to 0xFFFF: 0xFF00 and above close a tile.
// The server has the same rule in src/itemid.h.
constexpr uint16_t WideItemId = 0xFEFF;

// Item types live in tables indexed by id. Same limit as MAX_ITEM_ID in the server.
constexpr uint32_t MaxItemId = 1000000;

template<class Stream>
uint32_t readItemId(Stream& stream)
{
    const uint16_t id = stream.getU16();
    return id == WideItemId ? stream.getU32() : id;
}

template<class Stream>
void writeItemId(Stream& stream, const uint32_t id)
{
    if(id <= 0xFFFF && id != WideItemId) {
        stream.addU16(static_cast<uint16_t>(id));
    } else {
        stream.addU16(WideItemId);
        stream.addU32(id);
    }
}

#endif
