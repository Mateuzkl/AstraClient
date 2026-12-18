#pragma once

#include <cstdint>

namespace stdext {

static int fastrand()
{
    // Unsigned on purpose: the generator relies on wrapping modulo 2^32.
    static uint32_t g_seed = 214013u + 2531011u;
    g_seed = 214013u * g_seed + 2531011u;
    return static_cast<int>((g_seed >> 16) & 0x7FFF);
};

}