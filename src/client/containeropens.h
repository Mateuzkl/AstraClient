#pragma once

#include <cstdint>
#include <map>
#include <memory>

class Item;

// The server echoes a window number and a new item descriptor. Only a
// unique request for that window can identify the original inventory item.
class ContainerOpens
{
public:
    // TFS 8.60 can still toggle an existing container when all slots are
    // occupied. Index 16 is ignored by addContainer and cannot replace slot 0.
    static int useIndex(int freeId, int protocolVersion)
    {
        return freeId < 0 && protocolVersion == 860 ? 16 : freeId;
    }

    int findFreeId(const auto& containers, int limit, std::uint64_t now) const
    {
        int expired = -1;
        for (int id = 0; id < limit; ++id) {
            const auto open = containers.find(id);
            if (open != containers.end() && open->second)
                continue;
            const auto pending = m_pending.find(id);
            if (pending == m_pending.end())
                return id;
            if (expired < 0 && now >= pending->second.expires)
                expired = id;
        }
        return expired;
    }

    void reserve(int id, const std::shared_ptr<Item>& source, std::uint64_t now)
    {
        // If a reply is late, never attribute it to a newer request.
        auto [it, inserted] = m_pending.try_emplace(id);
        it->second.source = inserted ? source : nullptr;
        it->second.expires = now + 5000;
    }

    std::shared_ptr<Item> takeSource(int id, std::uint64_t now)
    {
        auto pending = m_pending.extract(id);
        if (!pending || now >= pending.mapped().expires)
            return nullptr;
        return pending.mapped().source.lock();
    }

    void close(int id) { m_pending.erase(id); }
    void clear() { m_pending.clear(); }

private:
    struct Request {
        std::weak_ptr<Item> source;
        std::uint64_t expires;
    };
    std::map<int, Request> m_pending;
};
