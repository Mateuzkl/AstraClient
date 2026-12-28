#include "src/client/containeropens.h"
#include <cassert>

class Item {};

int main()
{
    ContainerOpens requests;
    const auto ground = std::make_shared<Item>();
    const auto inventory = std::make_shared<Item>();
    std::map<int, bool> windows{{0, true}, {1, false}};

    // A manual open and Auto Loot race before either reply arrives.
    const int manual = requests.findFreeId(windows, 16, 0);
    assert(requests.tryReserve(manual, ground, 0));
    const int loot = requests.findFreeId(windows, 16, 1);
    assert(requests.tryReserve(loot, inventory, 1));
    assert(manual == 1 && loot == 2);
    assert(requests.takeSource(loot, 2) == inventory);
    assert(requests.takeSource(manual, 3) == ground);
    assert(!requests.takeSource(loot, 4));

    // A rejected second navigation cannot consume or replace the first.
    assert(requests.tryReserve(1, inventory, 10));
    assert(requests.pending(1, 11));
    assert(!requests.tryReserve(1, ground, 11));
    assert(!requests.tryReserve(1, nullptr, 12));
    assert(requests.takeSource(1, 13) == inventory);
    assert(!requests.pending(1, 14));
    assert(requests.tryReserve(1, ground, 15));
    assert(requests.takeSource(1, 16) == ground);
    assert(requests.tryReserve(1, ground, 20));
    assert(requests.findFreeId(windows, 2, 21) == -1);
    assert(requests.findFreeId(windows, 16, 5020) == 2);
    assert(requests.findFreeId(windows, 2, 5020) == 1);
    assert(!requests.pending(1, 5020));
    assert(requests.tryReserve(1, inventory, 5020));
    assert(!requests.takeSource(1, 5021));
    assert(!requests.takeSource(1, 5022));

    assert(requests.tryReserve(1, inventory, 6000));
    assert(!requests.takeSource(1, 11000));
    assert(requests.tryReserve(1, inventory, 12000));
    requests.close(1);
    assert(!requests.takeSource(1, 12001));
    assert(requests.tryReserve(1, inventory, 13000));
    requests.clear();
    assert(!requests.takeSource(1, 13001));

    for (int id = 0; id < 16; ++id)
        windows[id] = true;
    const int full = requests.findFreeId(windows, 16, 14000);
    assert(full == -1);
    assert(ContainerOpens::useIndex(full, 860) == 16);
    assert(!requests.pending(16, 14000));
    assert(ContainerOpens::useIndex(full, 860, false) == 16);
    for (int id = 16; id < 256; ++id)
        windows[id] = true;
    assert(requests.findFreeId(windows, 256, 14000) == -1);
    assert(ContainerOpens::useIndex(full, 1200, false) == 0);
    assert(ContainerOpens::useIndex(full, 1200) == -1);
    assert(ContainerOpens::useIndex(0, 860) == 0);
}
