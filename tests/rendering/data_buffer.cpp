#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <new>

static size_t allocations = 0;
void* operator new[](size_t size)
{
    ++allocations;
    if (void* p = std::malloc(size ? size : 1)) return p;
    throw std::bad_alloc();
}
void operator delete[](void* p) noexcept { std::free(p); }
void operator delete[](void* p, size_t) noexcept { std::free(p); }

using uint = unsigned int;
#include <framework/util/databuffer.h>

#define CHECK(condition) do { if (!(condition)) { std::fprintf(stderr, "line %d: %s\n", __LINE__, #condition); return EXIT_FAILURE; } } while (0)

int main()
{
    // Idle widgets keep these buffers for their whole life: no storage until used.
    DataBuffer<float> idle;
    DataBuffer<float> idleCopy(idle);
    CHECK(allocations == 0 && idle.empty() && idleCopy.empty() && idle.data() == nullptr);
    idle.reset();
    idle.clear();
    CHECK(allocations == 0);

    // The first small write takes a single 64-element block.
    for (int i = 0; i < 64; ++i) idle.add(float(i));
    CHECK(allocations == 1 && idle.size() == 64);
    for (int i = 64; i < 5000; ++i) idle << float(i);
    for (int i = 0; i < 5000; ++i) CHECK(idle[i] == float(i));
    CHECK(allocations == 5); // 64, 256, 1024, 4096, 16384

    DataBuffer<float> copy(idle);
    CHECK(copy.size() == 5000 && copy.data() != idle.data() && copy[4999] == 4999.f);
    copy.clear();
    copy.add(7.f);
    CHECK(copy.size() == 1 && copy.first() == 7.f && copy.last() == 7.f);

    DataBuffer<float> exact;
    exact.grow(300, true);
    CHECK(exact.size() == 300);
    exact.resize(301, 2.f);
    CHECK(exact[300] == 2.f);

    DataBuffer<char> reserved(16);
    CHECK(reserved.data() != nullptr && reserved.empty());
    return EXIT_SUCCESS;
}
