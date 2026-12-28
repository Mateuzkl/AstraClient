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
    requests.reserve(manual, ground, 0);
    const int loot = requests.findFreeId(windows, 16, 1);
    requests.reserve(loot, inventory, 1);
    assert(manual == 1 && loot == 2);
    assert(requests.takeSource(loot, 2) == inventory);
    assert(requests.takeSource(manual, 3) == ground);
    assert(!requests.takeSource(loot, 4));

    // A fixed-id use or an expired request sharing a slot is ambiguous.
    requests.reserve(1, inventory, 10);
    requests.reserve(1, nullptr, 11);
    assert(!requests.takeSource(1, 12));
    requests.reserve(1, ground, 20);
    assert(requests.findFreeId(windows, 2, 21) == -1);
    assert(requests.findFreeId(windows, 16, 5020) == 2);
    assert(requests.findFreeId(windows, 2, 5020) == 1);
    requests.reserve(1, inventory, 5020);
    assert(!requests.takeSource(1, 5021));
    assert(!requests.takeSource(1, 5022));

    requests.reserve(1, inventory, 6000);
    assert(!requests.takeSource(1, 11000));
    requests.reserve(1, inventory, 12000);
    requests.close(1);
    assert(!requests.takeSource(1, 12001));
    requests.reserve(1, inventory, 13000);
    requests.clear();
    assert(!requests.takeSource(1, 13001));

    for (int id = 0; id < 16; ++id)
        windows[id] = true;
    const int full = requests.findFreeId(windows, 16, 14000);
    assert(full == -1);
    assert(ContainerOpens::useIndex(full, 860) == 16);
    assert(ContainerOpens::useIndex(full, 1200) == -1);
    assert(ContainerOpens::useIndex(0, 860) == 0);
}
