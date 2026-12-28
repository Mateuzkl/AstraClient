-- Temporary legs for crossing a floor or closing an open recording. Never append
-- return waypoints to the editable/saved route. A recorded edge is directional:
-- the tile used to leave a floor need not be the tile used to get back.
_Helper = _Helper or {}
local Route = {}
_Helper.CavebotRoute = Route
Route.__index = Route

local NO_PROGRESS_MS = 6000
local WALK_ACK_MS = 1500
local MAX_WALK_STEPS = 4
local MAX_STAIR_REENTRIES = 2
-- Remember the server-confirmed landing separately from the next waypoint.
-- Discard it with the route and never serialize it into the user's recording.
local landings = setmetatable({}, {__mode = 'k'})

-- The 8.60 DAT does not consistently set ThingAttrFloorChange. These are the
-- client IDs for the matching TFS items.xml floorchange entries, Tile:isRopeSpot,
-- shovelHoles and actions/others/teleport.lua. Direction is a signed z delta.
local exits = {}
local function register(action, dz, ids)
  for _, id in ipairs(ids) do exits[id] = { action = action, dz = dz } end
end
register('Rope', -1, {386, 421, 7762, 12202, 12936, 12935, 14238, 14435, 17238, 23363, 21965, 21966, 21967, 21968})
register('Shovel', 1, {593, 606, 608, 867, 21341})
register('Use', -1, {1948, 1968, 5542, 20474, 20475, 31262, 34243, 48493, 48494, 50122, 50123})
register('Use', 1, {435, 1931})
register('Walk', -1, {
  855, 856, 1947, 1950, 1952, 1954, 1956, 1958, 1960, 1962, 1964, 1966, 1969, 1971, 1973,
  1975, 1977, 1978, 2192, 2194, 2196, 2198, 5033, 5035, 5037, 5039, 5257, 5258, 5259,
  6909, 6911, 6913, 6915, 7542, 7544, 7546, 7548, 7881, 7887, 7888, 8657, 8830, 8831,
  10206, 11365, 11707, 11709
})
register('Walk', 1, {
  166, 167, 293, 294, 369, 385, 394, 411, 413, 428, 432, 433, 434, 437, 469, 476, 482, 484,
  485, 566, 594, 595, 600, 604, 607, 609, 610, 615, 859, 868, 874, 877, 1066, 1067, 1080,
  1156, 4823, 5081, 5544, 5691, 5731, 5763, 6127, 6172, 6754, 6917, 7053, 7181, 7476,
  7515, 7520, 7522, 7729, 7737, 7755, 7767, 8144, 8658, 8690, 8709, 8932, 12203, 12236, 12799, 12961
})

local function distance(a, b)
  return math.max(math.abs(a.x - b.x), math.abs(a.y - b.y))
end

local function interaction(wp)
  return wp.action == 'Use' or wp.action == 'Rope' or wp.action == 'Shovel'
end

local function exitAt(p, tile)
  tile = tile or g_map.getTile(p)
  if not tile then return end
  for _, item in ipairs(tile:getItems()) do
    local exit = exits[item:getId()]
    if exit then return exit.action, exit.dz, item end
  end
  if tile:hasFloorChange() then return 'Walk' end
end

local function floorTile(p)
  local tile = g_map.getTile(p)
  if tile and tile:hasFloorChange() then return true end
  local action = exitAt(p, tile)
  if action then return action == 'Walk' end
  local color = g_map.getMinimapColor(p)
  return color >= 210 and color <= 213
end

-- Only accept complete paths on explored tiles. Try the stricter search first
-- so a route around a hole wins over an unsafe shortcut through it.
local function pathTo(from, goal, allowExit)
  if from.z ~= goal.z then return end
  if distance(from, goal) == 0 then return {} end
  local budget = distance(from, goal) <= 10 and 1000 or 40000
  for _, flags in ipairs({0, 4}) do
    local path, result = g_map.findPath(from, goal, budget, flags)
    if path and #path > 0 and result == 0 then
      local p = from
      for i, dir in ipairs(path) do
        p = modules.game_helper.cavebot.applyDirection(p, dir)
        if (i < #path or not allowExit) and floorTile(p) then break end
        if i == #path and distance(p, goal) == 0 then return path end
      end
    end
  end
end

local function approach(from, goal)
  if distance(from, goal) <= 1 then return {} end
  local best
  for dir = 0, 7 do
    local p = modules.game_helper.cavebot.applyDirection(goal, dir)
    local tile = g_map.getTile(p)
    if not tile or tile:isWalkable() then
      local path = pathTo(from, p, false)
      if path and (not best or #path < #best) then best = path end
    end
  end
  return best
end

-- Only investigate the landing and its immediate surroundings. Never use a
-- random nearby object or assume that Use, Rope or Shovel is its own inverse.
local function findExitNear(landing, previous, walkOnly, confirmedLanding)
  local best, score, ambiguous
  local generic, multiple
  for dx = -2, 2 do
    for dy = -2, 2 do
      local p = {x = landing.x + dx, y = landing.y + dy, z = landing.z}
      local action, dz = exitAt(p)
      local offset = distance(p, previous)
      local nearbyWalk = action == 'Walk' and not dz and offset <= 1 and math.abs(previous.z - landing.z) == 1
      if nearbyWalk and confirmedLanding and distance(p, landing) <= 1 then
        -- A generic floor flag has no direction. On return require a unique
        -- candidate beside both the observed landing and its recorded source.
        if generic then multiple = true end
        generic = {pos = p, action = action}
      elseif action and (not walkOnly or action == 'Walk') and offset <= 2 and
          (dz == previous.z - landing.z or (walkOnly and nearbyWalk)) then
        local cost = offset + distance(p, landing) + (dz and 0 or 5)
        if not score or cost < score then
          best, score, ambiguous = {pos = p, action = action}, cost, false
        elseif cost == score then
          ambiguous = true
        end
      end
    end
  end
  if ambiguous then return end
  if best then return best end
  if not multiple then return generic end
end

-- An explicitly configured final stair/action can close a loop by itself.
-- An ordinary final waypoint on a different floor instead starts a return.
function Route.closesFloor(wp, first)
  if wp.z == first.z or wp.action == 'Node' then return false end
  local action, dz = exitAt(wp)
  return dz == first.z - wp.z and (action == wp.action or (action == 'Walk' and wp.action == 'Stand'))
end

-- Criteria for an active crossing must stay stable even when the editor
-- changes the action or coordinates in place, without resizing the list.
function Route:watch(index)
  if self.watched[index] then return end
  local wp = self.points[index]
  self.watched[index] = {x = wp.x, y = wp.y, z = wp.z, action = wp.action}
end

function Route.new(points, index, returning)
  local self = setmetatable({points = points, index = index, count = #points, returning = returning}, Route)
  self.watched = {}
  self:watch(index)
  self:watch(1)
  if not returning then
    if points[index + 1] then self:watch(index + 1) end
    local wp = points[index]
    self.exit = {pos = wp, action = interaction(wp) and wp.action or 'Walk'}
    self.landing = points[index + 1]
    if not self.landing then
      self.closing = true
      self.landing = {x = wp.x, y = wp.y, z = points[1].z}
    end
  end
  return self
end

function Route:pause()
  self.progressAt, self.walkEnd, self.retryAt = nil, nil, nil
end

local function useExit(exit)
  local tile = g_map.getTile(exit.pos)
  local action, _, item = exitAt(exit.pos, tile)
  local thing = action == exit.action and item or (tile and tile:getTopUseThing())
  if not thing then return 'No usable floor transition' end
  if exit.action == 'Use' then
    g_game.use(thing)
  else
    local bot = modules.game_helper.cavebot
    local tool
    if exit.action == 'Rope' then tool = bot.findRope() else tool = bot.findShovel() end
    if not tool then return 'Missing ' .. exit.action end
    g_game.useWith(tool, thing)
  end
end

-- Prefer a direct, verified same-floor path. If the minimap cannot connect the
-- endpoints, shorten the leg using earlier positions on this section only.
function Route:returnPath(pos, config)
  local points, index = self.points, self.index
  local first = points[1]
  if pos.z == first.z then
    local path
    -- Hand off before stepping on the first stair, even in center mode.
    -- The forward leg owns the crossing and validates the landing.
    local firstCrosses = points[2] and points[2].z ~= first.z
    if firstCrosses and (interaction(first) or floorTile(first)) then
      path = approach(pos, first)
    elseif interaction(first) and not config.tryWalkCenter then
      path = approach(pos, first)
    else
      path = pathTo(pos, first, false)
      if not path and first.action == 'Node' and not config.tryWalkCenter and config.nodeDistance >= 1 then
        path = approach(pos, first)
      end
    end
    if path then return path end
  end
  local start = index
  while start > 1 and points[start - 1].z == pos.z do start = start - 1 end
  local anchor = points[start]
  if start > 1 then
    self:watch(start)
    self:watch(start - 1)
    local observed, previous = landings[anchor], points[start - 1]
    local confirmed = observed and observed.pos.z == anchor.z and observed.from.z == previous.z
        and observed.from.action == previous.action and distance(observed.from, previous) == 0
    if confirmed then anchor = observed.pos end
    if distance(pos, anchor) <= 3 then
      self.landing = points[start - 1]
      self.exit = findExitNear(anchor, self.landing, false, confirmed)
      if not self.exit then return nil, 'No confirmed reverse stairs, ladder or hole' end
      self.index = start - 1
      return self:exitPath(pos)
    end
    -- A landing can itself be a stair. Approach from a safe neighboring
    -- square and identify the actual exit before entering that tile.
    local path = pathTo(pos, anchor, false) or approach(pos, anchor)
    if path then return path end
  end
  if self.via and distance(pos, self.via) > 0 then
    local path = pathTo(pos, self.via, false)
    if path then return path end
  end
  self.via = nil
  for i = index - 1, math.max(start + 1, index - 12), -1 do
    local wp = points[i]
    if not interaction(wp) and distance(pos, wp) > 0 then
      local path = pathTo(pos, wp, false)
      if path then
        self:watch(i)
        self.index, self.via = i, wp
        return path
      end
    end
  end
  return nil, 'No safe return path'
end

function Route:exitPath(pos)
  local exit = self.exit
  local action, dz = exitAt(exit.pos)
  if self.returning and not exit.used and exit.action == 'Walk' and action ~= 'Walk' then
    return nil, 'Return tile changed'
  end
  -- Auto Record stores the last confirmed position before a floor change.
  -- Some servers send the landing directly, skipping the actual stair tile.
  if not self.returning and exit.action == 'Walk' and not action and distance(pos, exit.pos) <= 3 then
    local actual = findExitNear(exit.pos, self.landing, true)
    if actual then
      exit, self.exit = actual, actual
      action, dz = exitAt(exit.pos)
    end
  end
  if dz and pos.z + dz ~= self.landing.z then return nil, 'Wrong floor direction' end
  if exit.action == 'Shovel' and action == 'Walk' then exit.action = 'Walk' end
  if exit.action == 'Walk' then
    if distance(pos, exit.pos) == 0 then
      -- A return stair may trigger only when entered. Give the server a
      -- chance to land us first, then take one verified step off and replan.
      if self.returning and g_clock.millis() - self.progressAt >= WALK_ACK_MS then
        -- Stepping off and back counts as movement, so the usual progress
        -- timer cannot limit these attempts. Keep the budget on this exit.
        if (exit.reentries or 0) >= MAX_STAIR_REENTRIES then
          return nil, 'Return stair did not change floor'
        end
        for dir = 0, 7 do
          local neighbor = modules.game_helper.cavebot.applyDirection(pos, dir)
          local tile = g_map.getTile(neighbor)
          if tile and tile:isWalkable() and tile:isPathable() and not exitAt(neighbor, tile) and not floorTile(neighbor) then
            local path = pathTo(pos, neighbor, false)
            if path and #path == 1 then return path, nil, true end
          end
        end
      end
      return nil, 'Waiting for stairs'
    end
    return pathTo(pos, exit.pos, true), 'No safe path to stairs'
  end
  if distance(pos, exit.pos) > 1 then return approach(pos, exit.pos), 'Cannot reach ' .. exit.action end
  if exit.retryRequested and g_clock.millis() - exit.usedAt >= WALK_ACK_MS then
    exit.used, exit.retryRequested = nil, nil
  end
  if not exit.used then
    if self.returning and action ~= exit.action then return nil, 'Return tile changed' end
    local problem = useExit(exit)
    if problem then return nil, problem end
    exit.used = true
    exit.usedAt = g_clock.millis()
  end
  return nil, 'Waiting for ' .. exit.action
end

function Route:isCurrent()
  if #self.points ~= self.count then return false end
  for index, snapshot in pairs(self.watched) do
    local wp = self.points[index]
    if not wp or wp.action ~= snapshot.action or wp.z ~= snapshot.z or distance(wp, snapshot) ~= 0 then
      return false
    end
  end
  return true
end

function Route:confirmedLanding(pos)
  return self.exit and (self.exit.used or self.exit.entering) and pos.z == self.landing.z
      and (distance(pos, self.landing) <= 3 or (not self.returning and distance(pos, self.exit.pos) <= 2))
end

function Route:canResume(pos)
  if not self:isCurrent() then return false end
  if self.exit then return pos.z == self.exit.pos.z or self:confirmedLanding(pos) end
  return pos.z == self.points[self.index].z
end

function Route:retryInteraction(pos)
  local exit = self.exit
  if not exit or exit.pos.z ~= pos.z then return end
  -- A manual restart grants a fresh attempt. If Off/On happened while
  -- waiting for the previous reply, let that landing take precedence.
  exit.reentries = nil
  if exit.usedAt then exit.retryRequested = true end
end

-- Returns true only after physical arrival. An empty or failed search cannot
-- advance the route or cause a restart at the same nearest waypoint.
function Route:tick(pos, config, monsterCount)
  local now = g_clock.millis()
  local old = self.lastPos
  if not old or old.z ~= pos.z or distance(old, pos) > 0 or not self.progressAt then
    self.progressAt, self.lastPos = now, pos
  end
  if self.exit and pos.z ~= self.exit.pos.z then
    if not self:confirmedLanding(pos) then
      return false, 'Unexpected floor landing'
    end
    if self.closing then
      self.returning, self.index, self.closing = true, 1, nil
    elseif not self.returning then
      landings[self.landing] = {from = self.watched[self.index], pos = {x = pos.x, y = pos.y, z = pos.z}}
      return true
    end
    self.exit, self.landing, self.via = nil, nil, nil
    self:pause()
    return false
  end
  if not self.exit and pos.z ~= self.points[self.index].z then return false, 'Unexpected floor' end
  if now - self.progressAt >= NO_PROGRESS_MS then return false, self.reason or 'Route blocked' end
  if self.retryAt and now < self.retryAt then return false end
  if self.walkEnd and distance(pos, self.walkEnd) > 0 then
    if now - self.progressAt < WALK_ACK_MS then return false end
    -- Discard any remaining server-side movement before replacing a lost leg.
    if config.walkMethod ~= 'Keyboard' then g_game.stop() end
  end
  self.walkEnd = nil
  local path, reason, steppingOff
  if self.exit then
    path, reason, steppingOff = self:exitPath(pos)
  else
    path, reason, steppingOff = self:returnPath(pos, config)
  end
  self.reason = not path and reason or nil
  if not path then
    self.retryAt = now + 350
    return false
  end
  if #path == 0 then return true end
  if config.walkMethod == 'Keyboard' then
    -- walk can return false while queuing this direction for the next step.
    -- A rejected step without a queue must remain immediately retryable.
    if g_game.walk(path[1]) == false and not (g_game.isWalkQueued and g_game.isWalkQueued(path[1])) then return false end
    self.walkEnd = modules.game_helper.cavebot.applyDirection(pos, path[1])
    local delay = monsterCount >= config.minMonstersToWait and config.walkDelay or 0
    self.retryAt = now + math.max(100, delay)
  else
    -- Send the validated directions, not a destination that a second, async
    -- search could route across another floor. Recheck after each short leg.
    local dirs, last = {}, pos
    local steps = math.min(#path, MAX_WALK_STEPS)
    -- Leave the last step for a fresh monster check on the approach.
    if not self.returning and self.exit.action == 'Walk' and steps == #path and steps > 1 then
      steps = steps - 1
    end
    for i = 1, steps do
      last = modules.game_helper.cavebot.applyDirection(last, path[i])
      dirs[i] = path[i]
    end
    g_game.autoWalk(dirs, pos)
    self.walkEnd, self.retryAt = last, now + 250
  end
  if steppingOff then self.exit.reentries = (self.exit.reentries or 0) + 1 end
  if self.exit and self.exit.action == 'Walk' and distance(self.walkEnd, self.exit.pos) == 0 then
    self.exit.entering = true
  end
  return false
end
