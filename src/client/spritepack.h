#pragma once

#include <cstddef>
#include <cstdint>
#include <cstring>
#include <vector>
#include <zlib.h>

// SPZ1: a Tibia.spr with each record deflated on its own, so one sprite can
// still be read without the rest of the pack.
//   "SPZ1" | u32 signature | u32 count | u32 address[count] | records
//   record: u16 stored size | u16 pixel run size | bytes (raw when both match)
namespace SpritePack
{
constexpr uint32_t Magic = 0x315a5053; // "SPZ1"
constexpr size_t RecordHeader = 4;

inline bool expand(const uint8_t* data, size_t length, size_t runSize, std::vector<uint8_t>& runs)
{
    runs.resize(runSize);
    if (length == runSize) {
        if (runSize > 0)
            std::memcpy(runs.data(), data, runSize);
        return true;
    }
    uLongf written = static_cast<uLongf>(runSize);
    return uncompress(runs.data(), &written, data, static_cast<uLong>(length)) == Z_OK && written == runSize;
}
}
