-- ===== HELPER AUTO LOOT =====
-- Opens the corpses of the monsters that die near the character and moves the chosen
-- items to the chosen backpacks. It only uses the ordinary client actions (walk, open,
-- move, close), so it depends on neither the server Quick Loot nor any talkaction.
--
-- A death puts one corpse in the queue. While there is something in the queue a single
-- event drives it; with an empty queue nothing runs. Only one request is on its way at a
-- time: the next one waits for the server's answer (container events) plus the delay.

if not _Helper then _Helper = {} end

local AutoLoot = {}
_Helper.AutoLoot = AutoLoot
modules.game_helper = modules.game_helper or {}
modules.game_helper.autoLoot = AutoLoot

local LIMITS = {
  minCapacity = { min = 0, max = 100000, default = 0 },
  maxDistance = { min = 1, max = 10, default = 7 },
  delay = { min = 100, max = 2000, default = 250 },
}
AutoLoot.LIMITS = LIMITS

local MAX_QUEUE = 40
local CORPSE_TTL = 180000     -- ms a corpse stays in the queue
local CORPSE_WAIT = 200       -- ms for the corpse to reach the tile after the death
local APPROACH = 5           -- squares walked at a time towards a corpse off the screen
local OPEN_GAP = 350         -- ms between two openings; servers refuse them any closer
local ANSWER_TIMEOUT = 1500   -- ms waiting for the server to answer one request
local OPEN_RESERVATION = 5000 -- native ContainerOpens source lifetime
local NAME_TIMEOUT = 1200     -- ms waiting for the server to tell an item name
local NAME_RETRY = 30000     -- retry a missing name on a later lookup, never poll in place
local CORPSE_TIME_LIMIT = 30000
local MAX_TRIES = 3
local MAX_DEPTH = 3           -- bags inside bags of a corpse
local STACK_LIMIT = 100
local BACKPACK_RETRY = 30000  -- ms before trying the same closed backpack again

local queue = {}
local current = nil           -- corpse being looted
local stepEvent = nil
local connected = false
local holding = false
local lastActionAt = 0
local lastOpenAt = 0
local chaseSuspendedBy = nil  -- keep the owner across death and logout
local highlightSeen = false   -- this server marks the corpses that have loot
local pendingBackpack = nil
local lateBackpacks = {}     -- timed-out requests, bounded by native window ids
local ownedBackpacks = {}     -- confirm origins, never infer them from a type id
local backpackRetryAt = nil
local backpackTries = {}
local noRoom = {}             -- [container id] = items count when the server refused
local requestedNames = {}
local blockedReason = nil
local status = 'Idle'
local statusCallback = nil
local cachedProfile, cachedIndex = nil, nil

local step, askName

local function now() return g_clock.millis() end

local function setStatus(text)
  if status == text then return end
  status = text
  if statusCallback then statusCallback(text) end
end

function AutoLoot.getStatus() return status end
function AutoLoot.setStatusCallback(callback) statusCallback = callback end

-- ===== CONFIG =====

function AutoLoot.getDefaultProfile()
  return {
    lootAll = false,
    walkInCombat = false,
    items = {},
    ignored = {},
    containers = {},
    minCapacity = LIMITS.minCapacity.default,
    maxDistance = LIMITS.maxDistance.default,
    delay = LIMITS.delay.default,
  }
end

local function normalizeName(name)
  return tostring(name or ''):lower():gsub('%s+', ' '):match('^%s*(.-)%s*$')
end
AutoLoot.normalizeName = normalizeName

local function normalizeList(list)
  local result = {}
  if type(list) ~= 'table' then return result end
  for _, entry in ipairs(list) do
    if type(entry) == 'table' then
      local id = tonumber(entry.id)
      if id and id < 1 then id = nil end
      local name = normalizeName(entry.name)
      if id or name ~= '' then
        result[#result + 1] = { id = id, name = name }
      end
    end
  end
  return result
end

local function clampOption(key, value)
  local limit = LIMITS[key]
  value = math.floor(tonumber(value) or limit.default)
  return math.max(limit.min, math.min(limit.max, value))
end

local function normalizeProfile(profile)
  profile.lootAll = profile.lootAll == true
  profile.walkInCombat = profile.walkInCombat == true
  profile.items = normalizeList(profile.items)
  profile.ignored = normalizeList(profile.ignored)
  profile.containers = normalizeList(profile.containers)
  for key in pairs(LIMITS) do profile[key] = clampOption(key, profile[key]) end
  return profile
end

-- Fills what an older or damaged helper.json does not have.
function AutoLoot.ensureConfig(config)
  if not config then return end
  if type(config.lootProfiles) ~= 'table' or next(config.lootProfiles) == nil then
    config.lootProfiles = { Default = AutoLoot.getDefaultProfile() }
  end
  for name, profile in pairs(config.lootProfiles) do
    config.lootProfiles[name] = normalizeProfile(type(profile) == 'table' and profile or {})
  end
  if not config.lootProfiles[config.selectedLootProfile] then
    local names = {}
    for name in pairs(config.lootProfiles) do names[#names + 1] = name end
    table.sort(names)
    config.selectedLootProfile = config.lootProfiles.Default and 'Default' or names[1]
  end
  config.autoLootEnabled = config.autoLootEnabled == true
  cachedProfile = nil
end

function AutoLoot.getProfile()
  local config = _Helper.getHelperConfig()
  if not config then return nil end
  local profile = type(config.lootProfiles) == 'table' and config.lootProfiles[config.selectedLootProfile]
  if not profile then
    AutoLoot.ensureConfig(config)
    profile = config.lootProfiles[config.selectedLootProfile]
  end
  return profile
end

local function buildIndex(list)
  local index = { ids = {}, names = {}, hasNames = false, empty = #list == 0 }
  for _, entry in ipairs(list) do
    if entry.id then
      index.ids[entry.id] = true
    elseif entry.name ~= '' then
      index.names[entry.name] = true
      index.hasNames = true
    end
  end
  return index
end

local function getIndex()
  local profile = AutoLoot.getProfile()
  if not profile then return nil end
  if cachedProfile ~= profile then
    cachedProfile = profile
    cachedIndex = {
      items = buildIndex(profile.items),
      ignored = buildIndex(profile.ignored),
      containers = buildIndex(profile.containers),
    }
  end
  return cachedIndex, profile
end

-- ===== ITEM NAMES =====

local function knownName(itemId)
  local name = getItemServerName and getItemServerName(itemId) or ''
  return normalizeName(name)
end

function AutoLoot.getItemLabel(entry)
  if entry.id then
    local name = knownName(entry.id)
    if name == '' then name = entry.name or '' end
    if name ~= '' then return name end
    return 'Item #' .. entry.id
  end
  return entry.name
end

-- Client id of an item whose name the server already told us.
function AutoLoot.findIdByName(name)
  name = normalizeName(name)
  if name == '' then return nil end
  for _, moneyId in ipairs({ 3031, 3035, 3043 }) do
    if knownName(moneyId) == name then return moneyId end
  end
  local found = nil
  for itemId, details in pairs(ItemsDatabase and ItemsDatabase.serverDetails or {}) do
    if type(details) == 'table' and normalizeName(details.name) == name then
      -- Two items can share a name: then only the name identifies both of them.
      if found and found ~= tonumber(itemId) then return nil end
      found = tonumber(itemId)
    end
  end
  return found
end

-- Asks the name of one more item of the lists. The answer comes as onItemDetails.
function AutoLoot.askNextName()
  local profile = AutoLoot.getProfile()
  if not profile or not g_game.isOnline() then return end
  for _, listName in ipairs({ 'items', 'ignored', 'containers' }) do
    for _, entry in ipairs(profile[listName]) do
      local asked = requestedNames[entry.id]
      if entry.id and (not asked or now() - asked >= NAME_RETRY) and knownName(entry.id) == '' then
        askName(entry.id)
        return
      end
    end
  end
end

-- true while the answer may still arrive
askName = function(itemId)
  local asked = requestedNames[itemId]
  if asked and now() - asked < NAME_RETRY then return now() - asked < NAME_TIMEOUT end
  -- Item details use the same independent request as the Cyclopedia.
  local protocol = g_game.getProtocolGame and g_game.getProtocolGame()
  if not protocol or not OutputMessage then return false end
  requestedNames[itemId] = now()
  local message = OutputMessage.create()
  message:addU8(0xC7) -- item details, answered by g_game.onItemDetails
  message:addItemId(itemId)
  protocol:send(message)
  return true
end

local function listHas(index, itemId)
  if index.ids[itemId] then return true end
  if not index.hasNames then return false end
  local name = knownName(itemId)
  if name == '' then return nil end
  return index.names[name] == true
end

-- nil means the decision needs a name. Never bypass an unresolved exclusion.
function AutoLoot.isWanted(item, final)
  local index, profile = getIndex()
  if not index then return false end
  local itemId = item:getId()
  local ignored = listHas(index.ignored, itemId)
  if ignored then return false end
  local listed = listHas(index.items, itemId)
  if not listed and profile.lootAll then
    listed = item:isPickupable()
  end
  if listed == false then return false end
  if listed == nil or ignored == nil then
    if final then return false end
    return nil
  end
  return true
end

-- ===== LIST EDITING =====

local LISTS = { items = true, ignored = true, containers = true }

local function saveChanges()
  cachedProfile = nil
  backpackTries = {}
  noRoom = {}
  if _Helper.saveSettings then _Helper.saveSettings() end
  AutoLoot.wake()
end

-- text: client id or name. index: entry being edited, nil adds a new one.
function AutoLoot.setEntry(listName, text, index)
  local profile = AutoLoot.getProfile()
  if not profile or not LISTS[listName] then return false, 'Config not available.' end
  local name = normalizeName(text)
  local id = tonumber(name:match('^%d+$'))
  if id then
    if not g_things.isValidDatId(id, ThingCategoryItem) then return false, 'There is no item with this id.' end
    name = knownName(id)
  elseif name == '' then
    return false, 'Type a client id or a name, or pick an item.'
  else
    id = AutoLoot.findIdByName(name)
  end
  if listName == 'containers' and id and not g_things.getThingType(id, ThingCategoryItem):isContainer() then
    return false, 'This item is not a container.'
  end
  local list = profile[listName]
  for position, entry in ipairs(list) do
    if position ~= index and ((id and entry.id == id) or (not id and not entry.id and entry.name == name)) then
      return false, 'This item is already in the list.'
    end
  end
  list[index and list[index] and index or #list + 1] = { id = id, name = name }
  saveChanges()
  return true
end

function AutoLoot.removeEntry(listName, index)
  local profile = AutoLoot.getProfile()
  if not profile or not LISTS[listName] or not profile[listName][index] then return false end
  table.remove(profile[listName], index)
  saveChanges()
  return true
end

function AutoLoot.setOption(key, value)
  local profile = AutoLoot.getProfile()
  if not profile then return end
  if LIMITS[key] then
    value = clampOption(key, value)
  elseif key == 'lootAll' or key == 'walkInCombat' then
    value = value == true
  else
    return
  end
  if profile[key] == value then return end
  profile[key] = value
  saveChanges()
end

function AutoLoot.loadProfileByName(name)
  local config = _Helper.getHelperConfig()
  if not config or not config.lootProfiles or not config.lootProfiles[name] then return end
  config.selectedLootProfile = name
  AutoLoot.reset()
  saveChanges()
  if AutoLoot.onProfileLoaded then AutoLoot.onProfileLoaded() end
end

-- ===== STATE =====

function AutoLoot.isEnabled()
  local config = _Helper.getHelperConfig()
  return config ~= nil and config.autoLootEnabled == true
end

local function isActive()
  if not AutoLoot.isEnabled() or not _Helper.isHelperAutomaticFunctionsEnabled() or not g_game.isOnline() then
    return false
  end
  local player = g_game.getLocalPlayer()
  return player ~= nil and player:getHealth() > 0
end

-- True while the corpses need the character to stay here. The Cavebot and Follow Friend
-- wait for it. It can only be true with the step scheduled, so it always ends.
function AutoLoot.isHolding()
  return holding and stepEvent ~= nil
end

-- True while one corpse is being looted: chasing would drag the character away.
function AutoLoot.isBusy()
  return current ~= nil
end

function AutoLoot.getQueueSize()
  return #queue + (current and 1 or 0)
end

local function cancelStep()
  if stepEvent then
    removeEvent(stepEvent)
    stepEvent = nil
  end
end

local function schedule(delay)
  cancelStep()
  stepEvent = scheduleEvent(step, math.max(10, delay))
end

-- Next action, never sooner than the configured delay after the last one.
local function scheduleAction(minDelay)
  local _, profile = getIndex()
  local delay = profile and profile.delay or LIMITS.delay.default
  schedule(math.max(minDelay or 0, lastActionAt + delay - now()))
end

function AutoLoot.wake()
  blockedReason = nil
  for _, entry in ipairs(queue) do entry.needsSpace = nil end
  if not current and not pendingBackpack and #queue > 0 and isActive() then scheduleAction() end
end

local function act(callback)
  lastActionAt = now()
  _Helper.safeDoThing(false)
  local result = callback()
  _Helper.safeDoThing(true)
  return result
end

-- Waits when the last opening was too recent: the step that asked runs again.
local function mustWaitToOpen()
  local wait = lastOpenAt + OPEN_GAP - now()
  if wait <= 0 then return false end
  schedule(wait)
  return true
end

local function openContainer(item, previous)
  -- With no slot, a manual open can still toggle a window closed on 8.60.
  if not previous and g_game.findEmptyContainerId() < 0 then return -1 end
  lastOpenAt = now()
  return act(function() return g_game.open(item, previous) end)
end

local function suspendChase()
  if not chaseSuspendedBy and g_game.getChaseMode() == ChaseOpponent then
    chaseSuspendedBy = g_game.getLocalPlayer():getName()
    g_game.setChaseMode(DontChase)
  end
end

local function restoreChase()
  if not chaseSuspendedBy or not g_game.isOnline() then return end
  local player = g_game.getLocalPlayer()
  if not player or player:getHealth() <= 0 or g_game.isDead() then return end
  if player:getName() == chaseSuspendedBy and g_game.getChaseMode() == DontChase then
    g_game.setChaseMode(ChaseOpponent)
    -- A connected client can still refuse actions during the login transition.
    if g_game.getChaseMode() == DontChase then return end
  end
  chaseSuspendedBy = nil
end

local function stopWalking()
  g_game.cancelWalkQueue()
  local player = g_game.getLocalPlayer()
  local walking = player and player:isAutoWalking()
  if walking then player:stopAutoWalk() end
  if walking or (g_game.isFollowing and g_game.isFollowing()) then g_game.stop() end
end

local function closeOwnedWindow(window)
  if not window or not g_game.isOnline() or g_game.isDead() then return end
  if g_game.getContainer(window:getId()) == window and not g_game.isContainerPending(window:getId()) then
    act(function() g_game.close(window) end)
  end
end

-- A disabled worker has no scheduled work or normal container handlers.
-- Listen only for exact outstanding opens, never for a matching type alone.
local cancelledOpens
local function closeCancelledOpen(window, previous, source)
  local cid = window:getId()
  local request = cancelledOpens and cancelledOpens[cid]
  if not request then return end
  cancelledOpens[cid] = nil
  if previous == request.previous and source == request.item and now() < request.expires then
    closeOwnedWindow(window)
  end
end

local function cancelOpen(cid, item, openedAt, previous)
  local expires = openedAt + OPEN_RESERVATION
  if now() >= expires or not g_game.isOnline() or g_game.isDead() then return end
  if not cancelledOpens then
    cancelledOpens = {}
    connect(Container, { onOpen = closeCancelledOpen })
  end
  cancelledOpens[cid] = { item = item, previous = previous, expires = expires }
end

local function cancelBackpackOpens()
  if pendingBackpack then
    cancelOpen(pendingBackpack.cid, pendingBackpack.item, pendingBackpack.openedAt)
    pendingBackpack = nil
  end
  for cid, request in pairs(lateBackpacks) do
    cancelOpen(cid, request.item, request.openedAt)
  end
  lateBackpacks = {}
end

-- Forgets everything in progress. Used on logout, death, disable and preset change.
function AutoLoot.reset()
  cancelStep()
  cancelBackpackOpens()
  if current and current.cid and (current.phase == 'open' or
      (current.phase == 'bag' and g_game.isContainerPending(current.cid))) then
    cancelOpen(current.cid, current.expectedSource or current.corpse, current.openedAt, current.window)
  end
  local walking = current and current.phase == 'walk'
  local window = current and current.window
  queue = {}
  current = nil
  holding = false
  ownedBackpacks = {}
  backpackRetryAt = nil
  backpackTries = {}
  noRoom = {}
  requestedNames = {}
  blockedReason = nil
  closeOwnedWindow(window)
  if walking and g_game.isOnline() then stopWalking() end
  restoreChase()
  setStatus('Idle')
end

-- ===== MAP =====

local function distance(a, b)
  if not a or not b or a.z ~= b.z then return math.huge end
  return math.max(math.abs(a.x - b.x), math.abs(a.y - b.y))
end

local function playerPosition()
  local player = g_game.getLocalPlayer()
  return player and player:getPosition() or nil
end

function AutoLoot.isWalkingToCorpse()
  return current ~= nil and current.phase == 'walk' and current.goal ~= nil
      and distance(playerPosition(), current.entry.pos) > 1
end

local function isFighting()
  local target = g_game.getAttackingCreature()
  return target ~= nil and distance(playerPosition(), target:getPosition()) <= 8
end

-- Backpacks on the floor are containers too; only they can be worn on the back.
local function isCorpseLike(item)
  if not item:isContainer() then return false end
  local slot = item:getClothSlot()
  return not slot or slot ~= InventorySlotBack
end

-- The newest corpse is the first one of the tile. 'above' counts the later deaths there.
-- Second result: the server says that this corpse has nothing.
local function findCorpse(entry)
  local tile = g_map.getTile(entry.pos)
  if not tile then return nil end
  local corpses = {}
  for _, item in ipairs(tile:getItems()) do
    if isCorpseLike(item) then
      if item:hasLootHighlight() then
        -- It goes out when the corpse is opened or emptied, so this one was not looted.
        highlightSeen = true
        return item, false
      end
      corpses[#corpses + 1] = item
    end
  end
  local corpse = corpses[entry.above + 1] or corpses[#corpses]
  -- Opening a marked corpse can clear its marker even if items did not fit.
  if corpse and corpse:getId() == entry.remainingCorpseId then return corpse, false end
  return corpse, highlightSeen
end

local AROUND = {
  { 0, 0 }, { 0, -1 }, { 1, 0 }, { 0, 1 }, { -1, 0 }, { 1, -1 }, { 1, 1 }, { -1, 1 }, { -1, -1 },
}

local STEPS = {
  [North] = { 0, -1 }, [East] = { 1, 0 }, [South] = { 0, 1 }, [West] = { -1, 0 },
  [NorthEast] = { 1, -1 }, [SouthEast] = { 1, 1 }, [SouthWest] = { -1, 1 }, [NorthWest] = { -1, -1 },
}

local function crossesFloorChange(from, path)
  local x, y = from.x, from.y
  for _, direction in ipairs(path) do
    local offset = STEPS[direction]
    if not offset then return true end
    x, y = x + offset[1], y + offset[2]
    local tile = g_map.getTile({ x = x, y = y, z = from.z })
    if tile and tile:hasFloorChange() then return true end
  end
  return false
end

-- Tile beside the corpse that the character can reach, and the number of steps.
local function findStand(from, corpse, maxDistance)
  local candidates = {}
  for _, offset in ipairs(AROUND) do
    local pos = { x = corpse.x + offset[1], y = corpse.y + offset[2], z = corpse.z }
    local tile = g_map.getTile(pos)
    if tile and tile:isWalkable() and not tile:hasFloorChange() then
      candidates[#candidates + 1] = { pos = pos, distance = distance(from, pos), order = #candidates }
    end
  end
  table.sort(candidates, function(a, b)
    if a.distance ~= b.distance then return a.distance < b.distance end
    return a.order < b.order
  end)
  for _, candidate in ipairs(candidates) do
    local path = g_map.findPath(from, candidate.pos, 1000, 0)
    if path and #path > 0 and #path <= maxDistance * 3 and not crossesFloorChange(from, path) then
      return candidate.pos, #path
    end
  end
  return nil
end

-- ===== BACKPACKS =====

local function containerItemId(container)
  local item = container:getContainerItem()
  return item and item:getId() or 0
end

local function mainBackpackItem()
  local player = g_game.getLocalPlayer()
  return player and player:getInventoryItem(InventorySlotBack) or nil
end

-- An open window has no location in the 8.60 reply. Only trust an exact
-- inventory item or a window we opened from a still-verifiable inventory path.
-- Checking each link also invalidates bags moved out of a parent or a reused cid.
local function isOwned(container, main)
  if not main then return false end
  while container and g_game.getContainer(container:getId()) == container do
    if container:getContainerItem() == main then return true end
    local origin = ownedBackpacks[container:getId()]
    if not origin or origin.window ~= container then return false end
    if not origin.parent then return origin.item == main end
    local present = false
    for _, item in ipairs(origin.parent:getItems()) do
      if item == origin.item then present = true break end
    end
    if not present then return false end
    container = origin.parent
  end
  return false
end

-- A request changes what the server addresses by id before the local
-- window is replaced. Wait for that reply even if the old item still fits.
local function navigatingBackpack()
  local main = mainBackpackItem()
  for _, container in pairs(g_game.getContainers()) do
    if g_game.isContainerPending(container:getId()) and isOwned(container, main) then return true end
  end
  return false
end

local function ownedContainers()
  local result = {}
  local main = mainBackpackItem()
  for _, container in pairs(g_game.getContainers()) do
    if isOwned(container, main) then result[#result + 1] = container end
  end
  table.sort(result, function(a, b) return a:getId() < b:getId() end)
  return result
end

local function isDestination(itemId, container)
  local index = getIndex()
  if not index then return false end
  if index.containers.empty then
    local main = mainBackpackItem()
    return main ~= nil and main:getId() == itemId
  end
  local match = listHas(index.containers, itemId)
  if match ~= nil then return match end
  -- The open-container packet already includes the title, even without Quick Loot.
  if container and container.getName and index.containers.names[normalizeName(container:getName())] then
    return true
  end
  return nil
end

local function getDestinations()
  local result = {}
  for _, container in ipairs(ownedContainers()) do
    if isDestination(containerItemId(container), container) then result[#result + 1] = container end
  end
  return result
end

local function hasFreeSlot(container)
  if noRoom[container:getId()] == container:getItemsCount() then return false end
  return container:hasPages() or container:getItemsCount() < container:getCapacity()
end

-- Where the item fits now: container, position and count.
local function findPlace(item)
  local destinations = getDestinations()
  local count = item:getCount()
  if item:isStackable() then
    for _, container in ipairs(destinations) do
      for slot, other in ipairs(container:getItems()) do
        if other:getId() == item:getId() and other:getCount() < STACK_LIMIT then
          if not hasFreeSlot(container) then count = math.min(count, STACK_LIMIT - other:getCount()) end
          return container, container:getSlotPosition(slot - 1), count
        end
      end
    end
  end
  for _, container in ipairs(destinations) do
    if hasFreeSlot(container) then
      return container, container:getSlotPosition(container:getItemsCount()), count
    end
  end
  return nil
end

local function openBackpack(item, key, parent)
  local tried = backpackTries[key]
  if tried and now() < tried + BACKPACK_RETRY then
    backpackRetryAt = math.min(backpackRetryAt or math.huge, tried + BACKPACK_RETRY)
    return false
  end
  if mustWaitToOpen() then return true end
  backpackTries[key] = now()
  -- Keep the parent open so a later move can still verify the source item.
  local cid = openContainer(item)
  if not cid or cid < 0 then
    backpackRetryAt = math.min(backpackRetryAt or math.huge, now() + BACKPACK_RETRY)
    return false
  end
  lateBackpacks[cid] = nil
  if cancelledOpens then cancelledOpens[cid] = nil end
  pendingBackpack = {
    cid = cid, item = item, key = key, parent = parent, openedAt = lastOpenAt, deadline = now() + ANSWER_TIMEOUT,
  }
  setStatus('Opening backpack')
  schedule(ANSWER_TIMEOUT)
  return true
end

local function waitForName(itemId)
  if not askName(itemId) then return false end
  setStatus('Checking backpack')
  schedule(requestedNames[itemId] + NAME_TIMEOUT - now())
  return true
end

local function openNextBackpack()
  local main = mainBackpackItem()
  if not main or not main:isContainer() then return false end
  local containers = ownedContainers()
  if #containers == 0 then return openBackpack(main, 'main') end

  local openItems = {}
  for _, container in ipairs(containers) do
    local origin = ownedBackpacks[container:getId()]
    if origin then openItems[#openItems + 1] = origin.item end
    local id = containerItemId(container)
    if isDestination(id, container) == nil and waitForName(id) then return true end
  end

  -- An item id describes a type, not a specific bag. Compare the open sources
  -- themselves, including siblings of the same type in a full backpack.
  for _, container in ipairs(containers) do
    for slot, item in ipairs(container:getItems()) do
      if item:isContainer() then
        local alreadyOpen = false
        for _, source in ipairs(openItems) do
          if source == item then alreadyOpen = true break end
        end
        if not alreadyOpen then
          local match = isDestination(item:getId())
          if match == nil and waitForName(item:getId()) then return true end
          if match then
            local key = string.format('%d:%d:%d', container:getId(), slot, item:getId())
            if openBackpack(item, key, container) then return true end
          end
        end
      end
    end
  end
  return false
end

-- Partial stacks can only accept matching items. Contents are unknown before
-- opening a corpse, so inspect adjacent ones but never walk on this basis alone.
local function availableRoom()
  local partial = false
  for _, container in ipairs(getDestinations()) do
    if hasFreeSlot(container) then return true, false end
    for _, item in ipairs(container:getItems()) do
      if item:isStackable() and item:getCount() < STACK_LIMIT and AutoLoot.isWanted(item) ~= false then
        partial = true
      end
    end
  end
  return false, partial
end

local function hasCapacity(profile)
  return g_game.getLocalPlayer():getFreeCapacity() > profile.minCapacity
end

-- ===== LOOTING =====

local function finishCorpse()
  current = nil
  scheduleAction()
end

-- The corpse goes back to the queue, unless it already had its chances.
local function retryCorpse(wait)
  local entry = current.entry
  entry.tries = entry.tries + 1
  if entry.tries < MAX_TRIES then
    entry.notBefore = now() + wait
    queue[#queue + 1] = entry
  end
  finishCorpse()
end

local function openCorpse()
  local corpse, empty = findCorpse(current.entry)
  if not corpse or empty then
    finishCorpse()
    return
  end
  stopWalking()
  if mustWaitToOpen() then return end
  current.phase = 'open'
  current.corpse = corpse
  current.corpseId = corpse:getId()
  current.openedAt = now()
  current.cid = openContainer(corpse)
  if not current.cid or current.cid < 0 then
    current.cid = nil
    retryCorpse(1000)
    return
  end
  lateBackpacks[current.cid] = nil
  if cancelledOpens then cancelledOpens[current.cid] = nil end
  setStatus('Opening corpse')
  schedule(ANSWER_TIMEOUT)
end

-- A corpse off the screen is not in the map: walk towards it until it shows up.
local function visibleGoal(from, corpse)
  if g_map.getTile(corpse) then return corpse end
  local function near(origin, target) return origin + math.max(-APPROACH, math.min(APPROACH, target - origin)) end
  return { x = near(from.x, corpse.x), y = near(from.y, corpse.y), z = corpse.z }
end

local function walkToCorpse(profile)
  local from = playerPosition()
  if distance(from, current.entry.pos) <= 1 then
    openCorpse()
    return
  end
  current.goal = visibleGoal(from, current.entry.pos)
  local stand, steps = findStand(from, current.goal, profile.maxDistance)
  if not stand then
    setStatus('Corpse out of reach')
    retryCorpse(1500)
    return
  end
  current.phase = 'walk'
  current.lastPos = from
  current.deadline = now() + 1500 + steps * 1000
  setStatus('Walking to corpse')
  lastActionAt = now()
  g_game.getLocalPlayer():autoWalk(stand, false, 0)
  schedule(1000)
end

local function deferWalkForCombat()
  if not current or current.phase ~= 'walk' or distance(playerPosition(), current.entry.pos) <= 1 then return false end
  local profile = AutoLoot.getProfile()
  if not profile or profile.walkInCombat or not isFighting() then return false end
  queue[#queue + 1] = current.entry
  current = nil
  stopWalking()
  restoreChase()
  schedule(CORPSE_WAIT)
  return true
end

local function continueWalk(profile)
  if deferWalkForCombat() then return end
  local position = playerPosition()
  if distance(position, current.entry.pos) <= 1 then
    openCorpse()
  elseif current.goal ~= current.entry.pos and distance(position, current.goal) <= 1 then
    walkToCorpse(profile)
  elseif now() >= current.deadline or distance(position, current.lastPos) == 0 then
    stopWalking()
    retryCorpse(300)
  else
    current.lastPos = position
    schedule(1000)
  end
end

local function closeCorpse()
  closeOwnedWindow(current.window)
  if current.full then
    current.entry.needsSpace = true
    current.entry.remainingCorpseId = current.corpseId
    queue[#queue + 1] = current.entry
  end
  finishCorpse()
end

local function moveItem(item, bagIndex)
  local container, position, count = findPlace(item)
  if not container then
    if openNextBackpack() then return true end
    current.full = true
    return false
  end
  current.pending = { item = item, id = item:getId(), bagIndex = bagIndex, dest = container:getId(), destCount = container:getItemsCount() }
  setStatus('Looting')
  act(function() g_game.move(item, position, count) end)
  -- The server drops a move now and then; how long to wait for it depends on the ping.
  schedule(math.min(ANSWER_TIMEOUT, 700 + 2 * math.max(0, g_game.getPing())))
  return true
end

local function lootContainer(profile)
  local container = g_game.getContainer(current.cid)
  if not container then
    retryCorpse(300)
    return
  end
  if container ~= current.window then
    -- The player took over this window. Reopening can toggle it closed.
    finishCorpse()
    return
  end
  if g_game.isContainerPending(current.cid) or navigatingBackpack() then
    schedule(150)
    return
  end
  if now() - current.startedAt > CORPSE_TIME_LIMIT then
    closeCorpse()
    return
  end
  if current.pending then
    -- Only use an unaddressed refusal if the item itself never answered.
    local pending = current.pending
    current.pending = nil
    local id = pending.id
    if pending.noRoom and not noRoom[pending.dest] then
      noRoom[pending.dest] = pending.destCount
    elseif pending.noRoom or pending.refused then
      current.skip[id] = true
    else
      current.failures[id] = (current.failures[id] or 0) + 1
      if current.failures[id] >= 2 then current.skip[id] = true end
    end
  end

  local waitName = false
  local depth = #current.bags
  local inspected = current.bags[depth]
  local bags = 0
  for _, item in ipairs(container:getItems()) do
    local id = item:getId()
    -- Moving a whole bag first would also take any ignored items in it.
    local bagIndex
    if item:isContainer() then
      bags = bags + 1
      bagIndex = bags
    end
    if not current.skip[id] and (not bagIndex or inspected[bagIndex] == id) then
      local wanted = AutoLoot.isWanted(item)
      if wanted == nil and not askName(id) then wanted = AutoLoot.isWanted(item, true) end
      if wanted == nil then
        waitName = true
      elseif wanted then
        if not hasCapacity(profile) then
          current.full = true
          closeCorpse()
          return
        end
        if moveItem(item, bagIndex) then return end
        current.skip[id] = true
      end
    end
  end
  if waitName then
    schedule(NAME_TIMEOUT)
    return
  end

  bags = 0
  for _, item in ipairs(container:getItems()) do
    if item:isContainer() then
      bags = bags + 1
      if bags > #inspected and depth < MAX_DEPTH then
        if mustWaitToOpen() then return end
        -- Each entry counts a visited bag. Only an empty one becomes
        -- eligible for pickup when we return to this level.
        inspected[bags] = false
        current.bags[depth + 1] = { parentId = containerItemId(container), parentIndex = bags }
        current.phase = 'bag'
        current.expectedBagId = item:getId()
        current.expectedSource = item
        current.openedAt = now()
        openContainer(item, container)
        schedule(ANSWER_TIMEOUT)
        return
      end
    end
  end
  if depth > 1 and container:hasParent() then
    if container:getItemsCount() == 0 and not container:hasPages() then
      local parent = current.bags[depth - 1]
      -- Another open window may have invalidated part of the parent.
      -- Only update the original slot if its inspection is still valid.
      if parent[inspected.parentIndex] == false then
        parent[inspected.parentIndex] = containerItemId(container)
      end
    end
    current.bags[depth] = nil
    current.phase = 'bag'
    current.expectedBagId = inspected.parentId
    current.expectedSource = container:getContainerItem()
    current.openedAt = now()
    act(function() g_game.openParent(container) end)
    schedule(ANSWER_TIMEOUT)
    return
  end
  closeCorpse()
end

local function pruneQueue()
  local time = now()
  for index = #queue, 1, -1 do
    if time - queue[index].addedAt > CORPSE_TTL then table.remove(queue, index) end
  end
end

-- Closest corpse that can be looted now. Second result: some corpse only has to wait.
local function takeNext(profile, stackOnly)
  local position = playerPosition()
  local fighting = isFighting() and not profile.walkInCombat
  local best, bestDistance, waiting = nil, math.huge, false
  for index, entry in ipairs(queue) do
    local away = distance(position, entry.pos)
    -- Looting the others takes the character away from it: one more length to come back.
    if away <= profile.maxDistance * 2 and not (stackOnly and (away > 1 or entry.needsSpace)) then
      if now() < entry.notBefore or (fighting and away > 1) then
        waiting = true
      elseif away < bestDistance then
        best, bestDistance = index, away
      end
    end
  end
  if best then return table.remove(queue, best), true end
  return nil, waiting
end

step = function()
  stepEvent = nil
  if not isActive() then
    AutoLoot.reset()
    return
  end
  local _, profile = getIndex()

  if pendingBackpack then
    if now() < pendingBackpack.deadline then
      schedule(pendingBackpack.deadline - now())
      return
    end
    -- An already-open backpack can toggle its old window closed instead
    -- of answering the new request. Only retry after ruling out a reply.
    if pendingBackpack.possibleToggle then backpackTries[pendingBackpack.key] = nil end
    -- Release the walker now. A late response still needs the exact source
    -- from the native reservation, which expires independently of this wait.
    lateBackpacks[pendingBackpack.cid] = pendingBackpack
    pendingBackpack = nil
  end

  if current then
    if current.phase == 'walk' then
      continueWalk(profile)
    elseif current.phase == 'loot' then
      lootContainer(profile)
    elseif current.phase == 'open' then
      cancelOpen(current.cid, current.corpse, current.openedAt)
      if current.ownershipDenied then finishCorpse() else retryCorpse(300) end
    elseif current.phase == 'bag' and g_game.isContainerPending(current.cid) then
      schedule(150)
    else
      -- A dropped nested open leaves the previous level on screen. Only
      -- close it if the server has not replaced it with a different window.
      if current.phase == 'bag' then closeOwnedWindow(current.window) end
      retryCorpse(300)
    end
    return
  end

  pruneQueue()
  local entry, waiting = nil, false
  blockedReason, backpackRetryAt = nil, nil
  if #queue > 0 then
    if navigatingBackpack() then
      schedule(150)
      return
    elseif not hasCapacity(profile) then
      blockedReason = 'Low capacity'
    else
      local free, partial = availableRoom()
      if not free and openNextBackpack() then return end
      if free or partial then entry, waiting = takeNext(profile, not free) end
      if not free and not entry and not waiting then blockedReason = 'Backpacks full' end
    end
  end

  if entry then
    local corpse, empty = findCorpse(entry)
    if g_map.getTile(entry.pos) and (not corpse or empty) then
      -- The corpse may still be on its way; one more look before giving up.
      if entry.looked then
        schedule(10)
      else
        entry.looked = true
        entry.notBefore = now() + CORPSE_WAIT
        queue[#queue + 1] = entry
        schedule(CORPSE_WAIT)
      end
      return
    end
    holding = true
    current = {
      entry = entry, phase = 'walk', startedAt = now(), skip = {}, failures = {}, bags = { {} },
      deadline = now() + ANSWER_TIMEOUT,
    }
    suspendChase()
    walkToCorpse(profile)
    return
  end

  restoreChase()
  holding = waiting
  if waiting then
    setStatus('Waiting')
    schedule(CORPSE_WAIT)
  elseif blockedReason and #queue > 0 then
    -- A refused or lost open has no container event to wake it. Retry only
    -- after the backoff, and never beyond the queued corpses' lifetime.
    setStatus(blockedReason)
    if backpackRetryAt then schedule(backpackRetryAt - now()) end
  else
    setStatus('Idle')
    -- Corpses too far away are kept in case the character comes back.
    if #queue > 0 then schedule(1000) end
  end
end

-- ===== EVENTS =====

local function onCreatureDeath(creature)
  if not creature:isMonster() or creature:getMasterId() ~= 0 or not isActive() then return end
  local _, profile = getIndex()
  local pos = creature:getPosition()
  if not profile or distance(playerPosition(), pos) > profile.maxDistance then return end
  if not profile.lootAll and #profile.items == 0 then return end

  if current and distance(current.entry.pos, pos) == 0 then
    current.entry.above = current.entry.above + 1
  end
  for _, entry in ipairs(queue) do
    if distance(entry.pos, pos) == 0 then entry.above = entry.above + 1 end
  end
  if #queue >= MAX_QUEUE then table.remove(queue, 1) end
  queue[#queue + 1] = {
    pos = { x = pos.x, y = pos.y, z = pos.z },
    above = 0, tries = 0, addedAt = now(), notBefore = now() + CORPSE_WAIT,
  }

  if blockedReason then
    if blockedReason == 'Backpacks full' and distance(playerPosition(), pos) <= 1 then scheduleAction(CORPSE_WAIT) end
    return
  end
  if not holding then
    holding = true
    -- Keeps the Cavebot from leaving before the corpse is even there.
    local cavebot = modules.game_helper.cavebot
    if (cavebot and cavebot.isEnabled()) or (g_game.isFollowing and g_game.isFollowing()) then stopWalking() end
  end
  if not current and not pendingBackpack then scheduleAction(CORPSE_WAIT) end
end

local function onContainerOpen(container, previous, source)
  local cid = container:getId()
  noRoom[cid] = nil
  ownedBackpacks[cid] = nil
  local waiting = pendingBackpack and pendingBackpack.cid == cid
  local request = waiting and pendingBackpack or lateBackpacks[cid]
  lateBackpacks[cid] = nil
  if request and (waiting or source == request.item) then
    -- Only the client knows which item reserved this window. A matching
    -- descriptor can also belong to a manually opened backpack on the floor.
    if not previous and source == request.item
        and containerItemId(container) == request.item:getId()
        and container:hasParent() == (request.parent ~= nil) then
      ownedBackpacks[cid] = { window = container, item = request.item, parent = request.parent }
      backpackTries[request.key] = nil
    end
    if waiting then
      pendingBackpack = nil
      scheduleAction()
    else
      AutoLoot.wake()
    end
    return
  end
  if current and current.cid == cid then
    local corpse = current.phase == 'open' and not previous and source == current.corpse
        and containerItemId(container) == current.corpseId
    local bag = current.phase == 'bag' and previous == current.window and source == current.expectedSource
        and containerItemId(container) == current.expectedBagId
    if corpse or bag then
      current.window = container
      current.expectedBagId = nil
      current.expectedSource = nil
      current.phase = 'loot'
      scheduleAction()
    end
    return
  end
  if blockedReason then AutoLoot.wake() end
end

local function onContainerClose(container)
  local cid = container:getId()
  if g_game.getContainer(cid) then return end -- only replaced by another one
  lateBackpacks[cid] = nil
  noRoom[cid] = nil
  ownedBackpacks[cid] = nil
  -- The old window can have another id. A type match alone is inconclusive.
  if pendingBackpack and containerItemId(container) == pendingBackpack.item:getId() then
    pendingBackpack.possibleToggle = true
  end
  if current and current.window == container then
    current.phase = 'loot'
    schedule(10)
  end
end

local function onContainerChange(container, slot, item, oldItem)
  local cid = container:getId()
  if noRoom[cid] and noRoom[cid] ~= container:getItemsCount() then noRoom[cid] = nil end
  -- Removal carries the original item, a partial stack update carries it
  -- as oldItem. Another change in this window cannot acknowledge our move.
  local pending = current and current.pending
  if current and container ~= current.window and not ownedBackpacks[cid] then
    -- A child can still be open in another window. Its descriptor can't
    -- distinguish identical siblings, so recheck every empty bag of that type.
    local changedId = containerItemId(container)
    for depth, level in ipairs(current.bags) do
      local child = current.bags[depth + 1]
      if child and child.parentId == changedId then
        -- An edit through a second view of an ancestor (including a
        -- root corpse) can shift the slot of the child we are visiting.
        current.bags[depth] = { parentId = level.parentId, parentIndex = level.parentIndex }
        child.parentIndex = nil
      end
      for index, id in ipairs(level) do
        if id == changedId then
          for i = index, #level do level[i] = nil end
          if pending and level == current.bags[#current.bags] then pending.bagIndex = nil end
          break
        end
      end
    end
  end
  if current and container == current.window and ((item and item:isContainer()) or (oldItem and oldItem:isContainer()))
      and not (pending and pending.bagIndex and item == pending.item and not oldItem) then
    -- A manual bag change can put another, identical bag at an inspected
    -- position. Revisit this level before taking any more bags.
    local depth = #current.bags
    current.bags[depth] = { parentId = current.bags[depth].parentId, parentIndex = current.bags[depth].parentIndex }
    if pending then pending.bagIndex = nil end
  end
  if pending and container == current.window and (oldItem or item) == pending.item then
    if pending.bagIndex then table.remove(current.bags[#current.bags], pending.bagIndex) end
    current.pending = nil
    scheduleAction()
  elseif blockedReason then
    AutoLoot.wake()
  end
end

local function onPlayerMove(player, newPos)
  if player ~= g_game.getLocalPlayer() then return end
  if current and current.phase == 'walk' then
    if distance(newPos, current.entry.pos) <= 1 then schedule(10) end
  elseif blockedReason == 'Backpacks full' then
    -- A partial stack may be useful once the player approaches on their own.
    for _, entry in ipairs(queue) do
      if not entry.needsSpace and distance(newPos, entry.pos) <= 1 then
        scheduleAction()
        break
      end
    end
  end
end

local function onAutoWalkFail()
  if current and current.phase == 'walk' then retryCorpse(1000) end
end

local function onFreeCapacity()
  if blockedReason then AutoLoot.wake() end
end

-- These messages can also belong to a manual action. Keep the request
-- alive until the normal timeout so a confirmed reply takes precedence.
local function onTextMessage(_, text)
  if not current or type(text) ~= 'string' then return end
  text = text:lower()
  if current.phase == 'open' then
    if text:find('not the owner', 1, true) then current.ownershipDenied = true end
    return
  end
  local pending = current.pending
  if not pending then return end
  if text:find('not enough room', 1, true) or text:find('put more objects', 1, true) then
    pending.noRoom = true
  elseif text:find('too heavy', 1, true) or text:find('not possible', 1, true) or
      text:find('cannot take', 1, true) or text:find('cannot move', 1, true) then
    pending.refused = true
  end
end

local function onItemDetails(itemId)
  if pendingBackpack or not requestedNames[itemId] then return end
  if current and current.phase == 'loot' and not current.pending then
    scheduleAction()
  elseif not current and #queue > 0 then
    AutoLoot.wake()
  end
end

local function onInventoryChange(player, slot)
  if slot == InventorySlotBack and player == g_game.getLocalPlayer() then
    ownedBackpacks, backpackTries, noRoom = {}, {}, {}
    cancelBackpackOpens()
    AutoLoot.wake()
  end
end

local EVENTS = {
  { function() return Creature end, { onDeath = onCreatureDeath } },
  { function() return Container end, {
    onOpen = onContainerOpen, onClose = onContainerClose, onAddItem = onContainerChange,
    onUpdateItem = onContainerChange, onRemoveItem = onContainerChange,
  } },
  { function() return LocalPlayer end, {
    onHealthChange = function(_, health)
      if health > 0 and chaseSuspendedBy and not current then restoreChase() end
    end,
    onInventoryChange = onInventoryChange,
    onPositionChange = onPlayerMove, onAutoWalkFail = onAutoWalkFail, onFreeCapacityChange = onFreeCapacity,
  } },
  { function() return g_game end, {
    onAttackingCreatureChange = function() deferWalkForCombat() end,
    onTextMessage = onTextMessage, onItemDetails = onItemDetails, onDeath = function() AutoLoot.reset() end,
  } },
}

-- Listens only while it is on. Called after every change of the switches and on login.
function AutoLoot.refresh()
  local wanted = AutoLoot.isEnabled() and _Helper.isHelperAutomaticFunctionsEnabled() and g_game.isOnline()
  if wanted ~= connected then
    connected = wanted
    for _, group in ipairs(EVENTS) do
      if wanted then connect(group[1](), group[2]) else disconnect(group[1](), group[2]) end
    end
  end
  if not wanted then
    AutoLoot.reset()
  elseif not current then
    restoreChase()
  end
end

function AutoLoot.setEnabled(enabled)
  local config = _Helper.getHelperConfig()
  if not config or config.autoLootEnabled == (enabled == true) then return end
  config.autoLootEnabled = enabled == true
  AutoLoot.refresh()
  if not _Helper._suppressMessages then
    modules.game_textmessage.displayGameMessage(
      string.format('Auto Loot is %s.', config.autoLootEnabled and 'enabled' or 'disabled'))
  end
  if _Helper.saveSettings then _Helper.saveSettings() end
  if AutoLoot.onEnabledChange then AutoLoot.onEnabledChange(config.autoLootEnabled) end
end

function AutoLoot.onLogout()
  if connected then
    connected = false
    for _, group in ipairs(EVENTS) do disconnect(group[1](), group[2]) end
  end
  AutoLoot.reset()
  if cancelledOpens then
    disconnect(Container, { onOpen = closeCancelledOpen })
    cancelledOpens = nil
  end
  highlightSeen = false
end

-- ===== END HELPER AUTO LOOT =====
