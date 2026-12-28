-- Helper Auto Loot against a small fake server.
-- Run from the repository root with Lua or LuaJIT: lua tests/auto_loot/auto_loot_test.lua
local clock, events, eventId = 0, {}, 0
local env = setmetatable({}, { __index = _G })
local signals, containers, sent = {}, {}, {}
local names, wantHeavy = {}, {}
local config, automatic, online, player, corpse, corpseContainer

local function signal(name, ...)
  for _, slot in ipairs(signals[name] or {}) do slot(...) end
end
local function advance(ms)
  local limit = clock + ms
  while true do
    local nextId, nextEvent = nil, nil
    for id, event in pairs(events) do
      if event.at <= limit and (not nextEvent or event.at < nextEvent.at or (event.at == nextEvent.at and id < nextId)) then
        nextId, nextEvent = id, event
      end
    end
    if not nextEvent then break end
    events[nextId] = nil
    clock = math.max(clock, nextEvent.at)
    nextEvent.run()
  end
  clock = limit
end
local function eventCount() local n = 0 for _ in pairs(events) do n = n + 1 end return n end

-- ===== FAKE CLIENT =====
local CONTAINER_IDS = { [2854] = true, [2853] = true, [2869] = true, [5964] = true }
local function Item(id, count)
  local item = { id = id, count = count or 1 }
  function item:getId() return self.id end
  function item:getCount() return self.count end
  function item:isContainer() return CONTAINER_IDS[self.id] == true end
  function item:isStackable() return self.id == 3031 end
  function item:isPickupable() return self.id ~= 5964 end
  function item:hasLootHighlight() return self.highlight == true end
  function item:getClothSlot() return self.id == 5964 and 0 or 3 end
  return item
end
local function Container(cid, item, items, capacity)
  local c = { cid = cid, item = item, items = items, capacity = capacity or 20 }
  function c:getId() return self.cid end
  function c:getContainerItem() return self.item end
  function c:getItems() return self.items end
  function c:getItemsCount() return #self.items end
  function c:getCapacity() return self.capacity end
  function c:hasPages() return false end
  function c:hasParent() return self.parent ~= nil end
  function c:getSlotPosition(slot) return { x = 65535, y = 64 + self.cid, z = slot } end
  return c
end

env.g_clock = { millis = function() return clock end }
env.scheduleEvent = function(run, delay) eventId = eventId + 1 events[eventId] = { at = clock + delay, run = run } return eventId end
env.removeEvent = function(id) events[id] = nil end
local function key(object, name) return (object == env.g_game and 'game.' or '') .. name end
env.connect = function(object, slots) for event, slot in pairs(slots) do local name = key(object, event) signals[name] = signals[name] or {} table.insert(signals[name], slot) end end
env.disconnect = function(object, slots)
  for event, slot in pairs(slots) do
    local name = key(object, event)
    for index, other in ipairs(signals[name] or {}) do if other == slot then table.remove(signals[name], index) break end end
  end
end
env.InventorySlotBack = 3
env.North, env.East, env.South, env.West, env.NorthEast, env.SouthEast, env.SouthWest, env.NorthWest = 0, 1, 2, 3, 4, 5, 6, 7
env.DontChase, env.ChaseOpponent, env.ThingCategoryItem = 0, 1, 0
env.Creature, env.Container, env.LocalPlayer = {}, {}, {}
env.ItemsDatabase = { serverDetails = {} }
env.getItemServerName = function(id) return names[id] or '' end
env.g_things = {
  isValidDatId = function(id) return id < 50000 end,
  getThingType = function(id) return { isContainer = function() return CONTAINER_IDS[id] == true end } end,
}
local chaseMode, attacking = 1, nil
env.g_game = {
  isOnline = function() return online end,
  getLocalPlayer = function() return player end,
  getContainers = function() return containers end,
  getContainer = function(cid) return containers[cid] end,
  getAttackingCreature = function() return attacking end,
  getChaseMode = function() return chaseMode end,
  setChaseMode = function(mode) chaseMode = mode end,
  isQuickLootEnabled = function() return false end,
  stop = function() end,
  getPing = function() return 50 end,
  open = function(item, previous)
    table.insert(sent, 'open ' .. item.id)
    local cid = previous and previous.cid
    if not cid then cid = 0 while containers[cid] do cid = cid + 1 end end
    env.answer = function()
      containers[cid] = item.id == 5964 and Container(cid, item, corpseContainer) or Container(cid, item, item.inside or {}, item.capacity)
      if item ~= player.back and item.id ~= 5964 then containers[cid].parent = true end
      signal('onOpen', containers[cid])
    end
    return cid
  end,
  close = function(container)
    table.insert(sent, 'close')
    containers[container.cid] = nil
    signal('onClose', container)
  end,
  move = function(item, position, count)
    table.insert(sent, 'move ' .. item.id .. 'x' .. count)
    env.answer = function()
      if wantHeavy[item.id] then signal('game.onTextMessage', 0, 'This object is too heavy for you to carry.') return end
      for index, other in ipairs(corpseContainer) do if other == item then table.remove(corpseContainer, index) end end
      local target = containers[position.y - 64]
      table.insert(target.items, 1, item)
      signal('onAddItem', target)
      for _, container in pairs(containers) do if container.items == corpseContainer then signal('onRemoveItem', container) end end
    end
  end,
}
env.g_map = {
  getTile = function(pos)
    if env.sight and math.abs(pos.x - player:getPosition().x) > env.sight then return nil end
    local here = corpse and pos.x == corpse.x and pos.y == corpse.y
    return {
      getItems = function() return here and { corpse.item } or {} end,
      isWalkable = function() return not env.blocked end,
      hasFloorChange = function() return false end,
    }
  end,
  findPath = function(from, goal)
    local path = {}
    for _ = 1, math.max(math.abs(goal.x - from.x), math.abs(goal.y - from.y)) do path[#path + 1] = env.East end
    return path, 0
  end,
}
env.modules = { game_helper = {}, game_textmessage = { displayGameMessage = function() end } }
env._Helper = {
  getHelperConfig = function() return config end,
  isHelperAutomaticFunctionsEnabled = function() return automatic end,
  safeDoThing = function() end,
  saveSettings = function() end,
}

local file = assert(io.open('mods/game_helper/classes/auto_loot.lua', 'rb'))
local source = file:read('*a')
file:close()
if setfenv then
  setfenv(assert(loadstring(source, '@auto_loot.lua')), env)()
else
  assert(load(source, '@auto_loot.lua', 't', env))()
end
local AutoLoot = env._Helper.AutoLoot

local function reply()
  local answer = env.answer
  env.answer = nil
  if answer then answer() end
end
-- Lets the server answer 30 ms after every request.
local function play(ms)
  for _ = 1, math.floor(ms / 30) do advance(30) reply() end
end
local function start(profile)
  AutoLoot.onLogout()
  clock, events, sent, containers = clock + 100000, {}, {}, {}
  config = { autoLootEnabled = true, lootProfiles = { Default = profile } }
  automatic, online, attacking, chaseMode, env.blocked, env.answer = true, true, nil, 1, false, nil
  wantHeavy = {}
  local position = { x = 100, y = 100, z = 7 }
  player = {
    back = Item(2854), walked = 0,
    getName = function() return 'Tester' end,
    getPosition = function() return position end, getHealth = function() return 100 end,
    getInventoryItem = function(self) return self.back end, getFreeCapacity = function() return player.capacity or 1000 end,
    isAutoWalking = function() return false end, stopAutoWalk = function() end,
    autoWalk = function(self, goal) self.walked = self.walked + 1 position = goal signal('onPositionChange', self, goal) end,
  }
  containers[0] = Container(0, player.back, {})
  AutoLoot.ensureConfig(config)
  AutoLoot.refresh()
end
local function kill(x, items)
  corpse = { x = x, y = 100, item = Item(5964) }
  corpseContainer = items
  signal('onDeath', {
    isMonster = function() return true end, getMasterId = function() return 0 end,
    getPosition = function() return { x = x, y = 100, z = 7 } end,
  })
end
local function log() return table.concat(sent, ' | ') end
local function equal(actual, expected, name)
  if actual ~= expected then error(string.format('%s: expected "%s", got "%s"', name, tostring(expected), tostring(actual)), 2) end
end

-- Only the listed items, one request at a time, and the corpse is closed.
start({ items = { { id = 3031 } } })
kill(101, { Item(3264), Item(3031, 50) })
play(3000)
equal(log(), 'open 5964 | move 3031x50 | close', 'selective')
equal(#containers[0].items, 1, 'selective backpack')
equal(eventCount(), 0, 'nothing scheduled after the work')
equal(AutoLoot.isHolding(), false, 'not holding after the work')

-- Without an answer nothing else is sent before the timeout.
start({ lootAll = true })
kill(101, { Item(3264), Item(3031, 50) })
advance(250) reply() advance(400)
equal(log(), 'open 5964 | move 3264x1', 'one request at a time')
equal(AutoLoot.isHolding(), true, 'holding during the work')

-- The ignore list wins over Loot All; names work once they are known.
start({ lootAll = true, ignored = { { name = 'Sword ' } } })
names[3264] = 'Sword'
kill(101, { Item(3264), Item(3031, 50) })
play(3000)
equal(log(), 'open 5964 | move 3031x50 | close', 'ignored by name')

-- A corpse of somebody else is dropped at the first refusal.
start({ lootAll = true })
kill(101, { Item(3264) })
advance(250)
env.answer = nil
signal('game.onTextMessage', 0, 'You are not the owner.')
play(6000)
equal(log(), 'open 5964', 'not the owner')
equal(AutoLoot.getQueueSize(), 0, 'not the owner queue')

-- Too heavy: the other items still come.
start({ lootAll = true })
wantHeavy[3264] = true
kill(101, { Item(3264), Item(3031, 5) })
play(3000)
equal(log(), 'open 5964 | move 3264x1 | move 3031x5 | close', 'too heavy')

-- Walks to a far corpse and suspends the chase only meanwhile.
start({ lootAll = true })
kill(105, { Item(3264) })
advance(250)
equal(chaseMode, 0, 'chase suspended')
play(3000)
equal(player.walked, 1, 'walked once')
equal(log(), 'open 5964 | move 3264x1 | close', 'far corpse')
equal(chaseMode, 1, 'chase restored')

-- Left the screen while others were looted: walks back until it shows up.
start({ lootAll = true })
env.sight = 8
kill(106, { Item(3264) })
player:autoWalk({ x = 94, y = 100, z = 7 })
play(6000)
equal(log(), 'open 5964 | move 3264x1 | close', 'off the screen')
equal(AutoLoot.getQueueSize(), 0, 'off the screen queue')
env.sight = nil

-- No way to the corpse: it is dropped and the route can go on.
start({ lootAll = true })
env.blocked = true
kill(105, { Item(3264) })
play(8000)
equal(log(), '', 'unreachable')
equal(AutoLoot.getQueueSize(), 0, 'unreachable queue')
equal(AutoLoot.isHolding(), false, 'unreachable holding')

-- In a fight only the corpses beside the character, unless the option is on.
start({ lootAll = true })
attacking = { getPosition = function() return { x = 101, y = 101, z = 7 } end }
kill(105, { Item(3264) })
play(3000)
equal(log(), '', 'fighting')
equal(player.walked, 0, 'fighting walk')
attacking = nil
play(3000)
equal(log(), 'open 5964 | move 3264x1 | close', 'after the fight')

-- Full backpack: opens the one inside and goes on.
start({ lootAll = true })
local inner = Item(2854)
containers[0].capacity = 1
containers[0].items[1] = inner
kill(101, { Item(3264) })
play(4000)
equal(log(), 'open 2854 | open 5964 | move 3264x1 | close', 'nested backpack')

-- Everything full: no request, no hold, and room wakes it up.
start({ lootAll = true })
containers[0].capacity = 1
containers[0].items[1] = Item(3264)
kill(101, { Item(3264) })
play(3000)
equal(log(), '', 'full')
equal(AutoLoot.isHolding(), false, 'full holding')
equal(eventCount(), 0, 'full does not poll')
table.remove(containers[0].items)
signal('onRemoveItem', containers[0])
play(3000)
equal(log(), 'open 5964 | move 3264x1 | close', 'room again')

-- Capacity below the minimum.
start({ lootAll = true, minCapacity = 500 })
player.capacity = 400
kill(101, { Item(3264) })
play(2000)
equal(log(), '', 'low capacity')
player.capacity = 600
signal('onFreeCapacityChange')
play(3000)
equal(log(), 'open 5964 | move 3264x1 | close', 'capacity again')

-- Disable, death and logout leave nothing behind.
for name, stop in pairs({
  disable = function() automatic = false AutoLoot.refresh() end,
  death = function() signal('game.onDeath') end,
  logout = function() online = false AutoLoot.onLogout() end,
}) do
  start({ lootAll = true })
  kill(101, { Item(3264), Item(3031, 5) })
  advance(250)
  stop()
  local before = log()
  env.answer = nil
  play(5000)
  equal(log(), before, name .. ' sends nothing')
  equal(eventCount(), 0, name .. ' events')
  automatic, online = true, true
  AutoLoot.refresh()
  equal(chaseMode, 1, name .. ' chase')
end
AutoLoot.onLogout()
for name, slots in pairs(signals) do equal(#slots, 0, 'still connected after logout: ' .. name) end

-- Damaged or old settings become valid ones.
config = { lootProfiles = { Hunt = { delay = 1, maxDistance = 'x', items = { { id = 0 }, 5, { name = ' Gold  Coin ' } } } }, selectedLootProfile = 'gone' }
AutoLoot.ensureConfig(config)
local hunt = config.lootProfiles.Hunt
equal(config.selectedLootProfile, 'Hunt', 'selected preset')
equal(hunt.delay, 100, 'delay limit')
equal(hunt.maxDistance, 7, 'distance default')
equal(#hunt.items, 1, 'bad entries')
equal(hunt.items[1].name, 'gold coin', 'name')

print('Auto Loot: all checks passed')
