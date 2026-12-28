-- Helper Auto Loot against a small fake server.
-- Run from the repository root with Lua or LuaJIT: lua tests/auto_loot/auto_loot_test.lua
local clock, events, eventId = 0, {}, 0
local env = setmetatable({}, { __index = _G })
local signals, containers, sent = {}, {}, {}
local names, wantHeavy = {}, {}
local following, requests, opened, actionTimes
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
  function c:getName() return self.title or '' end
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
local dead, queuedWalk, refuseChase
env.g_game = {
  isOnline = function() return online end,
  isDead = function() return dead end,
  getLocalPlayer = function() return player end,
  getContainers = function() return containers end,
  getContainer = function(cid) return containers[cid] end,
  findEmptyContainerId = function()
    for cid = 0, 15 do
      if not containers[cid] and env.reserved ~= cid then return cid end
    end
    return -1
  end,
  isContainerPending = function(cid) return env.pendingCid == cid end,
  getAttackingCreature = function() return attacking end,
  getChaseMode = function() return chaseMode end,
  setChaseMode = function(mode) if online and not dead and not refuseChase then chaseMode = mode end end,
  cancelWalkQueue = function() queuedWalk = nil end,
  isQuickLootEnabled = function() return false end,
  isFollowing = function() return following end,
  stop = function() following = false end,
  getProtocolGame = function()
    if not env.details then return nil end
    return { send = function(_, msg)
      assert(msg.op == 0xC7)
      requests[#requests + 1] = msg.itemId
    end }
  end,
  getPing = function() return 50 end,
  open = function(item, previous)
    table.insert(sent, 'open ' .. item.id)
    opened[#opened + 1] = item
    actionTimes[#actionTimes + 1] = clock
    local cid = previous and previous.cid or env.g_game.findEmptyContainerId()
    if cid < 0 then return -1 end
    env.answer = function()
      -- Container replies carry a new descriptor, not the source item.
      containers[cid] = Container(cid, Item(item.id), item.id == 5964 and corpseContainer or item.inside or {}, item.capacity)
      if item ~= player.back and item.id ~= 5964 then containers[cid].parent = previous or true end
      signal('onOpen', containers[cid], previous, item)
    end
    return cid
  end,
  openParent = function(child)
    table.insert(sent, 'parent')
    env.answer = function()
      local parent = child.parent
      containers[child.cid] = Container(child.cid, parent.item, parent.items, parent.capacity)
      containers[child.cid].parent = parent.parent
      signal('onOpen', containers[child.cid], child, child.item)
    end
  end,
  close = function(container)
    table.insert(sent, 'close')
    actionTimes[#actionTimes + 1] = clock
    containers[container.cid] = nil
    signal('onClose', container)
  end,
  move = function(item, position, count)
    table.insert(sent, 'move ' .. item.id .. 'x' .. count)
    env.answer = function()
      if wantHeavy[item.id] then signal('game.onTextMessage', 0, 'This object is too heavy for you to carry.') return end
      local target = containers[position.y - 64]
      local existing = target.items[position.z + 1]
      if existing and existing.id == item.id and item:isStackable() then
        existing.count = existing.count + count
      else
        table.insert(target.items, 1, item)
      end
      signal('onAddItem', target)
      for _, container in pairs(containers) do
        if container ~= target then
          for index, other in ipairs(container.items) do
            if other == item then
              if count == item.count then
                table.remove(container.items, index)
                signal('onRemoveItem', container, index - 1, item)
              else
                container.items[index] = Item(item.id, item.count - count)
                signal('onUpdateItem', container, index - 1, container.items[index], item)
              end
              return
            end
          end
        end
      end
      error('source item missing')
    end
  end,
}
env.OutputMessage = { create = function()
  return { addU8 = function(self, op) self.op = op end, addItemId = function(self, id) self.itemId = id end }
end }
env.g_map = {
  getTile = function(pos)
    if env.sight and math.abs(pos.x - player:getPosition().x) > env.sight then return nil end
    local here = corpse and pos.x == corpse.x and pos.y == corpse.y
    return {
      getItems = function() return here and (corpse.stack or { corpse.item }) or {} end,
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
  env.pendingCid = nil
  clock, events, sent, containers = clock + 100000, {}, {}, {}
  config = { autoLootEnabled = true, lootProfiles = { Default = profile } }
  automatic, online, attacking, chaseMode, env.blocked, env.answer = true, true, nil, 1, false, nil
  dead, queuedWalk, refuseChase = false, nil, false
  wantHeavy, names, env.details = {}, { [3031] = 'gold coin' }, false
  following, requests, opened, actionTimes = false, {}, {}, {}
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

-- Withhold the server reply across the 1500 ms open timeout and retry delay.
start({ lootAll = true })
kill(101, { Item(3264) })
advance(200)
advance(1499)
equal(log(), 'open 5964', 'no duplicate while awaiting the reply')
advance(1)
equal(log(), 'open 5964', 'no duplicate at timeout')
advance(500)
equal(log(), 'open 5964 | open 5964', 'a timed out corpse is retried')
advance(8000)
equal(#opened, 3, 'bounded open retries')
equal(eventCount(), 0, 'open timeout releases the queue')

-- The native allocator gives the retry a new slot while the first reply
-- can still arrive. Only the second window may drive the worker.
start({ lootAll = true })
kill(101, { Item(3264) })
advance(250)
local late = assert(env.answer)
env.answer, env.reserved = nil, 1
advance(2100)
env.reserved = nil
equal(#opened, 2, 'second request in a different slot')
late()
equal(containers[1], nil, 'close late first reply')
reply()
play(2500)
equal(log(), 'open 5964 | open 5964 | close | move 3264x1 | close', 'finish the live retry')

-- A successful open starts a move, with no second move before its reply.
start({ lootAll = true })
kill(101, { Item(3264), Item(3031, 50) })
advance(250) reply() advance(400)
equal(log(), 'open 5964 | move 3264x1', 'one request at a time')
equal(AutoLoot.isHolding(), true, 'holding during the work')
signal('onRemoveItem', containers[1], 1, Item(3264))
signal('onUpdateItem', containers[1], 1, Item(3031, 40), Item(3031, 50))
signal('game.onTextMessage', 0, 'This object is too heavy for you to carry.')
advance(350)
equal(log(), 'open 5964 | move 3264x1', 'unrelated changes cannot acknowledge a move')
reply()
play(2000)
equal(log(), 'open 5964 | move 3264x1 | move 3031x50 | close', 'correct reply resumes moves')

-- Take contents before the bag itself. Leave ignored items in the corpse.
start({ lootAll = true, ignored = { { id = 3264 } } })
local firstBag, secondBag = Item(2853), Item(2853)
firstBag.inside, secondBag.inside = { Item(3031, 7) }, { Item(3264), Item(3031, 4) }
kill(101, { firstBag, secondBag })
play(6000)
equal(log(), 'open 5964 | open 2853 | move 3031x7 | parent | move 2853x1 | open 2853 | move 3031x4 | parent | close',
    'inspect sibling bags before pickup')
equal(corpseContainer[1], secondBag, 'bag with exclusions stays behind')
equal(secondBag.inside[1]:getId(), 3264, 'ignored item stays behind')

-- A manually removed bag must not lend its inspection to an identical sibling.
start({ lootAll = true, ignored = { { id = 3264 } } })
local empty, remaining = Item(2853), Item(2853)
remaining.inside = {Item(3264)}
kill(101, { empty, remaining })
for _ = 1, 100 do
  play(30)
  if log():match('parent$') then break end
end
equal(log(), 'open 5964 | open 2853 | parent', 'first empty bag inspected')
table.remove(corpseContainer, 1)
signal('onRemoveItem', containers[1], 0, empty)
play(3000)
equal(log(), 'open 5964 | open 2853 | parent | open 2853 | parent | close', 'inspect shifted sibling')
equal(corpseContainer[1], remaining, 'never move uninspected bag')

-- A child open in another window can be filled during the parent delay.
start({ lootAll = true, ignored = { { id = 3264 } } })
local changed = Item(2853)
changed.inside = {}
kill(101, { changed })
for _ = 1, 100 do
  play(30)
  if log():match('parent$') then break end
end
equal(log(), 'open 5964 | open 2853 | parent', 'child inspected before manual edit')
containers[2] = Container(2, Item(2853), changed.inside)
containers[2].parent = true
changed.inside[1] = Item(3264)
signal('onAddItem', containers[2], 0, changed.inside[1])
play(3000)
equal(log(), 'open 5964 | open 2853 | parent | open 2853 | parent | close', 'recheck edited child')
equal(corpseContainer[1], changed, 'leave the edited bag behind')

-- Invalidation during inspection of a later child cannot change which
-- same-type sibling is safe to pick up.
start({ lootAll = true, ignored = { { id = 2853 }, { id = 3264 } } })
local protected, middle, last = Item(2854), Item(2853), Item(2854)
protected.inside, middle.inside, last.inside = {Item(3264)}, {}, {Item(3031, 2)}
kill(101, {protected, middle, last})
for _ = 1, 200 do
  play(30)
  if opened[4] == last and containers[1].items == last.inside then break end
end
equal(opened[4], last, 'third bag is being inspected')
containers[2] = Container(2, Item(2853), middle.inside)
containers[2].parent = true
middle.inside[1] = Item(3264)
signal('onAddItem', containers[2], 0, middle.inside[1])
play(7000)
equal(corpseContainer[1], protected, 'earlier bag was never empty')
equal(corpseContainer[2], middle, 'changed ignored bag left behind')
equal(#corpseContainer, 2, 'only the verified empty bag was picked up')

-- A root corpse can also be open in a second window while inspecting B.
start({ lootAll = true, ignored = { { id = 3264 } } })
local bagA, bagB, bagC = Item(2853), Item(2853), Item(2853)
bagA.inside, bagB.inside, bagC.inside = { Item(3264) }, {}, { Item(3264) }
kill(101, { bagA, bagB, bagC })
for _ = 1, 150 do
  play(30)
  if opened[3] == bagB and containers[1].items == bagB.inside then break end
end
equal(opened[3], bagB, 'second child open')
containers[2] = Container(2, Item(5964), corpseContainer)
table.remove(corpseContainer, 1)
signal('onRemoveItem', containers[2], 0, bagA)
play(6000)
equal(#corpseContainer, 1, 'only the rechecked empty bag was moved')
equal(corpseContainer[1], bagC, 'shifted third bag keeps its ignored item')

-- A manual 8.60 toggle can still be sent with all slots full. Loot must
-- wait for a real free id instead of toggling a player's window.
start({ lootAll = true })
for cid = 1, 15 do containers[cid] = Container(cid, Item(2853), {}) end
kill(101, { Item(3264) })
advance(600)
equal(log(), '', 'do not toggle a full set of windows')
containers[15] = nil
play(3000)
equal(log(), 'open 5964 | move 3264x1 | close', 'use the released window')

-- The server may have changed the source or destination before its reply
-- reaches the client. Do not move, close or reopen by the old window id.
for _, cid in ipairs({ 0, 1 }) do
  start({ lootAll = true })
  kill(101, { Item(3264) })
  advance(250) reply()
  env.pendingCid = cid
  advance(650)
  equal(log(), 'open 5964', 'wait for navigation on window ' .. cid)
  env.pendingCid = nil
  play(2500)
  equal(log(), 'open 5964 | move 3264x1 | close', 'resume after navigation was refused')
end

start({ lootAll = true })
env.pendingCid = 0
kill(101, { Item(3264) })
advance(800)
equal(log(), '', 'do not reopen a backpack during navigation')
env.pendingCid = nil
play(2500)
equal(log(), 'open 5964 | move 3264x1 | close', 'resume queued corpse')

for _, disable in ipairs({ true, false }) do
  start({ lootAll = true })
  kill(101, { Item(3264) })
  advance(250) reply()
  env.pendingCid = 1
  if disable then automatic = false AutoLoot.refresh() end
  advance(650)
  local previous = containers[1]
  env.pendingCid = nil
  containers[1] = Container(1, Item(2853), { Item(3264) })
  signal('onOpen', containers[1], previous, Item(2853))
  play(2000)
  equal(log(), 'open 5964', 'leave manual navigation alone even on disable')
  equal(eventCount(), 0, 'release the route after manual navigation')
end

-- A nested open may still be in flight after the normal action timeout.
start({ lootAll = true })
kill(101, { Item(2853) })
advance(250) reply() advance(500)
env.pendingCid = 1
advance(1800)
equal(log(), 'open 5964 | open 2853', 'wait for the pending nested open')
env.pendingCid = nil
reply()
play(2500)
equal(log(), 'open 5964 | open 2853 | parent | move 2853x1 | close', 'resume after late nested open')

-- Disabling during our own nested open waits for the exact reply.
start({ lootAll = true })
kill(101, { Item(2853) })
advance(250) reply() advance(500)
env.pendingCid = 1
automatic = false
AutoLoot.refresh()
equal(log(), 'open 5964 | open 2853', 'do not close an unconfirmed child')
env.pendingCid = nil
reply()
equal(log(), 'open 5964 | open 2853 | close', 'close our confirmed child on disable')
equal(eventCount(), 0, 'no scheduled cleanup worker')

-- Manual navigation to an identical sibling is not our requested opening.
start({ lootAll = true })
local wantedBag, manualBag = Item(2853), Item(2853)
kill(101, { wantedBag, manualBag })
advance(250) reply() advance(500)
local oldWindow = containers[1]
env.answer = nil
containers[1] = Container(1, Item(2853), {Item(3264)})
signal('onOpen', containers[1], oldWindow, manualBag)
advance(1400)
equal(log(), 'open 5964 | open 2853', 'leave the manually opened sibling alone')

-- Dropping the nested open must not strand the previous window.
start({ lootAll = true })
kill(101, { Item(2853) })
advance(250) reply() advance(500)
equal(log(), 'open 5964 | open 2853', 'waiting for nested open')
env.answer = nil
advance(1350)
equal(log(), 'open 5964 | open 2853 | close', 'close previous window on bag timeout')
equal(containers[1], nil, 'no orphaned parent window')

start({ lootAll = true })
local outer, innerBag = Item(2853), Item(2854)
outer.inside, innerBag.inside = {innerBag}, {Item(3031, 2)}
kill(101, {outer})
play(6000)
equal(log(), 'open 5964 | open 2853 | open 2854 | move 3031x2 | parent | move 2854x1 | parent | move 2853x1 | close',
    'nested bags return through the correct parents')

-- The ignore list wins over Loot All; names work once they are known.
start({ lootAll = true, ignored = { { name = 'Sword ' } } })
names[3264] = 'Sword'
kill(101, { Item(3264), Item(3031, 50) })
play(3000)
equal(log(), 'open 5964 | move 3031x50 | close', 'ignored by name')

-- Exclusions fail closed when item names are unavailable or unanswered.
for _, available in ipairs({ false, true }) do
  start({ lootAll = true, ignored = { { name = 'sword' } } })
  env.details = available
  kill(101, { Item(3264), Item(3031, 3) })
  play(4000)
  equal(#requests, available and 1 or 0, 'unknown name requested at most once')
  equal(log(), 'open 5964 | move 3031x3 | close', 'unresolved exclusion')
end

start({ lootAll = true, ignored = { { name = 'Sword' } } })
env.details = true
kill(101, { Item(3264) })
play(4000)
equal(#requests, 1, 'no polling when item details are missing')
advance(30000)
kill(101, { Item(3264) })
play(4000)
equal(#requests, 2, 'retry missing item details on a later corpse')

-- Text from a manual action has no request id. A confirmed open wins.
for _, message in ipairs({'You are not the owner.', 'There is no way.', 'Too far away.'}) do
  start({ lootAll = true })
  kill(101, { Item(3264) })
  advance(250)
  signal('game.onTextMessage', 0, message)
  advance(900)
  reply()
  play(3000)
  equal(log(), 'open 5964 | move 3264x1 | close', 'unrelated message: ' .. message)
end

-- Without a matching open, an ownership refusal prevents another attempt.
start({ lootAll = true })
kill(101, { Item(3264) })
advance(250)
env.answer = nil
signal('game.onTextMessage', 0, 'You are not the owner.')
play(6000)
equal(log(), 'open 5964', 'not the owner')
equal(AutoLoot.getQueueSize(), 0, 'not the owner queue')

-- An uncorrelated manual error must not cancel a dropped move's retry.
for _, message in ipairs({'Too heavy.', 'Not possible.', 'Not enough room.'}) do
  start({ lootAll = true })
  kill(101, { Item(3264) })
  advance(250) reply() advance(400)
  env.answer = nil
  signal('game.onTextMessage', 0, message)
  play(3000)
  equal(log(), 'open 5964 | move 3264x1 | move 3264x1 | close', 'retry after unrelated ' .. message)
  equal(#containers[0].items, 1, 'exactly one successful move')
end

-- Two unanswered moves to the same full destination suspend the queue.
start({ lootAll = true })
kill(101, { Item(3264) })
advance(250) reply() advance(400)
for _ = 1, 2 do
  env.answer = nil
  signal('game.onTextMessage', 0, 'Not enough room.')
  advance(800)
end
play(2000)
equal(log(), 'open 5964 | move 3264x1 | move 3264x1 | close', 'bounded full destination retries')
equal(AutoLoot.getStatus(), 'Backpacks full', 'repeated no room reports')
equal(eventCount(), 0, 'full destination releases route')

-- Repeated refusals stop after one retry. The other items still come.
start({ lootAll = true })
wantHeavy[3264] = true
kill(101, { Item(3264), Item(3031, 5) })
play(3000)
equal(log(), 'open 5964 | move 3264x1 | move 3264x1 | move 3031x5 | close', 'too heavy')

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

-- An active server follow is independent of local autowalk.
start({ lootAll = true })
following = true
kill(101, { Item(3264) })
advance(250)
equal(following, false, 'follow suspended even for a nearby corpse')
equal(AutoLoot.isWalkingToCorpse(), false, 'a nearby open does not own movement')
play(1500)
equal(AutoLoot.isHolding(), false, 'follow can resume')

-- Combat starts during the approach. Defer without consuming a retry.
start({ lootAll = true })
local walk = player.autoWalk
player.autoWalk = function(self) self.walking = true end
player.isAutoWalking = function(self) return self.walking end
player.stopAutoWalk = function(self) self.walking = false end
kill(105, { Item(3264) })
advance(250)
attacking = { getPosition = function() return { x = 101, y = 101, z = 7 } end }
signal('game.onAttackingCreatureChange', attacking)
equal(player.walking, false, 'combat stops an active approach')
play(3500)
equal(log(), '', 'did not loot during combat')
equal(AutoLoot.getQueueSize(), 1, 'walking entry preserved')
player.autoWalk, attacking = walk, nil
play(2000)
equal(log(), 'open 5964 | move 3264x1 | close', 'resumed after combat')

start({ lootAll = true, walkInCombat = true })
local goal
walk = player.autoWalk
player.autoWalk = function(_, pos) goal = pos end
kill(105, { Item(3264) })
advance(250)
attacking = { getPosition = function() return { x = 101, y = 101, z = 7 } end }
signal('game.onAttackingCreatureChange', attacking)
equal(AutoLoot.isBusy(), true, 'combat does not interrupt an allowed walk')
equal(AutoLoot.isWalkingToCorpse(), true, 'preserve an active loot walk')
walk(player, goal)
equal(AutoLoot.isWalkingToCorpse(), false, 'release movement on arrival')
play(3000)
equal(log(), 'open 5964 | move 3264x1 | close', 'walk in combat allowed')

-- Another death on the same tile while approaching changes the active index.
start({ lootAll = true, delay = 600 })
kill(105, {})
local first = corpse.item
advance(205)
kill(105, {})
corpse.stack = { corpse.item, first }
play(5000)
equal(opened[1], first, 'first corpse shifted down')
equal(opened[2], corpse.item, 'second corpse opened once')
equal(#opened, 2, 'only two corpses')
assert(actionTimes[3] - actionTimes[2] >= 600, 'configured delay after close')

-- A new kill during the cooldown must not bring the next action forward.
start({ lootAll = true, delay = 1000 })
kill(101, {})
play(1260)
equal(log(), 'open 5964 | close', 'first corpse closed')
kill(101, {})
play(1500)
assert(actionTimes[3] - actionTimes[2] >= 1000, 'death during cooldown respects close delay')

-- Full backpack: opens the one inside and goes on.
start({ lootAll = true })
local inner = Item(2854)
containers[0].capacity = 1
containers[0].items[1] = inner
kill(101, { Item(3264) })
play(4000)
equal(log(), 'open 2854 | open 5964 | move 3264x1 | close', 'nested backpack')

-- A matching type id is not evidence of ownership, even in the first window.
start({ lootAll = true })
local equipped = containers[0]
equipped.cid = 1
containers[1] = equipped
containers[0] = Container(0, Item(2854), {})
kill(101, { Item(3264) })
play(3000)
equal(#containers[0].items, 0, 'no loot to ground backpack')
equal(#equipped.items, 1, 'loot to equipped backpack')

-- With no trusted open window, open the actual inventory item first.
start({ lootAll = true })
containers[0] = Container(0, Item(2854), {})
kill(101, { Item(3264) })
play(3000)
equal(opened[1], player.back, 'opened the equipped item')
equal(#containers[0].items, 0, 'untrusted window untouched')
equal(#containers[1].items, 1, 'confirmed new backpack window')
containers[1] = Container(1, Item(2854), {})
signal('onOpen', containers[1])
kill(101, { Item(3264) })
play(3000)
equal(#containers[1].items, 0, 'reused window loses ownership')

-- A matching descriptor and window number alone cannot identify a destination.
for _, origin in ipairs({'manual', 'unknown', 'replaced'}) do
  start({ lootAll = true })
  containers[0] = nil
  kill(101, { Item(3264) })
  advance(200)
  equal(log(), 'open 2854', 'waiting for inventory backpack')
  env.answer = nil
  local ground = Container(0, Item(2854), {})
  containers[0] = ground
  local source, previous
  if origin == 'manual' then source = Item(2854) end
  if origin == 'replaced' then source, previous = player.back, Container(0, Item(2854), {}) end
  signal('onOpen', ground, previous, source)
  play(2500)
  equal(#ground.items, 0, origin .. ' backpack must not receive loot')
  equal(log(), 'open 2854', origin .. ' backpack does not establish ownership')
end

-- Another identical bag closes while the real reply is still in flight.
start({ lootAll = true })
containers[0] = Container(0, Item(2854), {})
kill(101, { Item(3264) })
advance(200)
local other = containers[0]
containers[0] = nil
signal('onClose', other)
reply()
play(3000)
equal(#containers[1].items, 1, 'unrelated close does not lose the real reply')
equal(log(), 'open 2854 | open 5964 | move 3264x1 | close', 'no duplicate backpack request')

-- Using a manually opened inventory backpack closes its existing window first.
start({ lootAll = true })
containers[0] = Container(0, Item(2854), {})
kill(101, { Item(3264) })
advance(200)
local manual = containers[0]
containers[0], env.answer = nil, nil
signal('onClose', manual)
play(3000)
equal(log(), 'open 2854 | open 2854 | open 5964 | move 3264x1 | close', 'manual window re-open')
equal(#containers[0].items, 1, 'loot after confirming inventory origin')

-- A name-only destination can use the open title or asynchronous item details.
start({ lootAll = true, containers = { { name = 'backpack' } } })
containers[0].title = 'Backpack'
kill(101, { Item(3264) })
play(2500)
equal(#containers[0].items, 1, 'open title without quick loot')
start({ lootAll = true, containers = { { name = 'bag' } } })
env.details = true
names[2854] = 'backpack'
containers[0].items = { Item(2853) }
kill(101, { Item(3264) })
advance(300)
equal(requests[1], 2853, 'asked for nested destination name')
equal(log(), '', 'no premature open')
names[2853] = 'Bag'
signal('game.onItemDetails', 2853)
play(3000)
equal(log(), 'open 2853 | open 5964 | move 3264x1 | close', 'destination wakes on details')
equal(#containers[1].items, 1, 'nested destination received item')
containers[0].items = {}
signal('onRemoveItem', containers[0])
kill(101, { Item(3264) })
play(2000)
equal(#containers[1].items, 1, 'detached bag never used again')

-- The native source can still be confirmed after the walker's shorter wait.
start({ lootAll = true })
containers[0] = nil
kill(101, { Item(3264) })
advance(2200)
equal(AutoLoot.isHolding(), false, 'late open does not hold movement')
reply()
play(2000)
equal(log(), 'open 2854 | open 5964 | move 3264x1 | close', 'late trusted reply wakes queued loot')

-- Only an exact pending backpack reply belongs to the disabled worker.
for _, delay in ipairs({250, 2200}) do
  for _, manual in ipairs({false, true}) do
    start({ lootAll = true })
    containers[0] = nil
    kill(101, { Item(3264) })
    advance(delay)
    automatic = false
    AutoLoot.refresh()
    if manual then
      env.answer = nil
      containers[0] = Container(0, Item(2854), {})
      signal('onOpen', containers[0], nil, Item(2854))
    else
      reply()
    end
    equal(containers[0] ~= nil, manual, 'cancel only our backpack at ' .. delay)
    equal(eventCount(), 0, 'no scheduled work after cancelling backpack')
  end
end

-- Losing the first open wakes the queue after backoff without holding the route.
start({ lootAll = true })
containers[0] = nil
kill(101, { Item(3264) })
advance(200)
env.answer = nil
advance(29999)
equal(log(), 'open 2854', 'backoff before retry')
equal(AutoLoot.isHolding(), false, 'backoff releases route')
advance(1)
equal(log(), 'open 2854 | open 2854', 'automatic retry')
play(3000)
equal(#containers[0].items, 1, 'automatic retry succeeded')
start({ lootAll = true })
containers[0] = nil
kill(101, { Item(3264) })
advance(210000)
equal(eventCount(), 0, 'backoff expires')
equal(AutoLoot.getQueueSize(), 0, 'stale corpses discarded')

-- A partial stack only makes room for the same item. Do not walk on speculation.
start({ lootAll = true })
containers[0] = Container(0, player.back, { Item(3031, 98) }, 1)
kill(105, { Item(3264) })
play(2000)
equal(player.walked, 0, 'partial stack cannot justify a walk')
equal(AutoLoot.getStatus(), 'Backpacks full', 'full despite unrelated stack')
player:autoWalk({ x = 104, y = 100, z = 7 })
play(2000)
equal(log(), 'open 5964 | close', 'inspect once when adjacent')
equal(eventCount(), 0, 'unrelated stack does not cause a loop')
start({ lootAll = true })
containers[0] = Container(0, player.back, { Item(3031, 98) }, 1)
kill(101, { Item(3264), Item(3031, 6) })
corpse.item.highlight = true
play(3000)
corpse.item.highlight = false -- opening a corpse can remove its marker
equal(log(), 'open 5964 | move 3031x2 | close', 'only compatible amount moves')
equal(AutoLoot.getStatus(), 'Backpacks full', 'full after partial merge')
equal(eventCount(), 0, 'no empty retries')
containers[0].items, containers[0].capacity = {}, 2
signal('onRemoveItem', containers[0])
play(3000)
equal(#containers[0].items, 2, 'leftover items resume after room appears')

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

-- Capacity can drop below the threshold after the first move.
start({ lootAll = true, minCapacity = 500 })
kill(101, { Item(3264), Item(3031, 5) })
corpse.item.highlight = true
advance(250) reply() advance(300) reply()
player.capacity = 400
corpse.item.highlight = false
play(2000)
equal(log(), 'open 5964 | move 3264x1 | close', 'stop at the capacity threshold')
equal(AutoLoot.getQueueSize(), 1, 'remember remaining loot')
equal(AutoLoot.isHolding(), false, 'capacity wait releases route')
equal(eventCount(), 0, 'wait for capacity without polling')
player.capacity = 600
signal('onFreeCapacityChange')
play(3000)
equal(log(), 'open 5964 | move 3264x1 | close | open 5964 | move 3031x5 | close', 'resume unfinished loot')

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

-- A keyboard step can be queued while the player is neither following nor auto walking.
start({ lootAll = true })
env.modules.game_helper.cavebot = {isEnabled = function() return true end}
queuedWalk = env.East
kill(101, { Item(3264) })
equal(queuedWalk, nil, 'cancel pending Cavebot step before loot')
env.modules.game_helper.cavebot = nil

-- A reply to a cancelled open can arrive after normal events disconnect.
for _, manual in ipairs({true, false}) do
  start({ lootAll = true })
  kill(101, { Item(3264) })
  advance(250)
  automatic = false
  AutoLoot.refresh()
  if manual then
    env.answer = nil
    containers[1] = Container(1, Item(5964), {})
    signal('onOpen', containers[1], nil, Item(5964))
  else
    reply()
  end
  equal(containers[1] ~= nil, manual, 'only close cancelled opens with the expected source')
  equal(eventCount(), 0, 'no background worker on disable')
end

-- Disabling closes only the active corpse, even if its id has been reused.
for _, replaced in ipairs({false, true}) do
  start({ lootAll = true })
  kill(101, { Item(3264) })
  advance(250)
  reply()
  local window = assert(containers[1])
  if replaced then
    containers[1] = Container(1, Item(5964), {})
    signal('onOpen', containers[1], window, nil)
  end
  automatic = false
  AutoLoot.refresh()
  equal(log(), replaced and 'open 5964' or 'open 5964 | close', 'close only the confirmed corpse')
  equal(containers[1] ~= nil, replaced, 'keep a replacement window open')
  equal(eventCount(), 0, 'no scheduled work after disabling')
end

-- Disable, death and logout leave nothing behind.
for name, stop in pairs({
  disable = function() automatic = false AutoLoot.refresh() end,
  death = function() dead = true signal('game.onDeath') end,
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
  if name == 'death' then
    equal(chaseMode, 0, 'cannot restore while dead')
    online = false
    AutoLoot.onLogout()
  end
  automatic, online, dead = true, true, false
  AutoLoot.refresh()
  equal(chaseMode, 1, name .. ' chase')
end
for _, samePlayer in ipairs({true, false}) do
  start({ lootAll = true })
  kill(101, { Item(3264) })
  advance(250)
  equal(chaseMode, 0, 'suspended before death')
  dead = true
  signal('game.onDeath')
  online = false
  AutoLoot.onLogout()
  if not samePlayer then player.getName = function() return 'Other' end end
  dead, online, refuseChase = false, true, true
  AutoLoot.refresh()
  refuseChase = false
  signal('onHealthChange', player, 100)
  equal(chaseMode, samePlayer and 1 or 0, 'restore chase only for original player after login')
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
