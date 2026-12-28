-- Run from the repository root with LuaJIT. Drive the real Helper walker against
-- a server that confirms one step per tick and has different exits on each side.
local function pos(x, z, y) return {x = x, y = y or 100, z = z} end
local function key(p) return p.x .. ':' .. p.y .. ':' .. p.z end
local function wp(x, z, action, y)
  local p = pos(x, z, y)
  p.action, p.monsterLimit = action or 'Walk', 0
  return p
end
local function run(mode, scenario)
  local clock, tiles, movement, log, failures = 10000, {}, {}, {}, {}
  local restarts, holds, attack, moves, invalidPaths = 0, false, false, 0, 0
  local queuedStep, queueDue, busy, lootWalking
  local player = {position = pos(100, 7)}
  local watchdog, walkerStarts = nil, 0
  local env = setmetatable({
    modules = {game_helper = {}, game_textmessage = {displayFailureMessage = function(message) failures[#failures + 1] = message end}},
    _Helper = {AutoLoot = {
      isHolding = function() return holds end, isBusy = function() return busy end,
      isWalkingToCorpse = function() return lootWalking end,
    }},
    North = 0, East = 1, South = 2, West = 3, NorthEast = 4, SouthEast = 5, SouthWest = 6, NorthWest = 7,
    g_clock = {millis = function() return clock end},
    os = {clock = function() return clock/1000 end, time = function() return math.floor(clock/1000) end},
    g_settings = {getNode = function() return {} end, setNode = function() end, save = function() end},
    g_minimap = {addCavebotMarker = function() end},
    cycleEvent = function(fn, delay)
      if delay == 500 then watchdog = fn end
      if delay == 100 then walkerStarts = walkerStarts + 1 end
      return 1
    end, removeEvent = function() end,
  }, {__index=_G})
  local function loadHelper(path) setfenv(assert(loadfile('mods/game_helper/'..path..'.lua')), env)() end
  loadHelper('classes/cavebot_route')
  loadHelper('cavebot_panel')
  local bot = env.modules.game_helper.cavebot
  local function tile(p, id, dest, action)
    local t = {p = p, id = id or 103, dest = dest, action = action}
    function t:getId() return self.id end
    function t:getGround() return self end
    function t:getItems() return {self} end
    function t:getTopUseThing() return self end
    function t:getCreatures() return {} end
    function t:isWalkable() return self.action~='Use' end
    function t:isPathable() return not self:hasFloorChange() end
    function t:hasFloorChange() return self.dest ~= nil and self.action == nil end
    tiles[key(p)] = t
    return t
  end
  local function corridor(z, from, to, y) for x = from, to do tile(pos(x, z, y)) end end
  function player:getName() return 'Test' end
  function player:getPosition() return self.position end
  function player:isInProtectionZone() return false end
  function player:isAutoWalking() return #movement > 0 end
  function player:stopAutoWalk() movement = {} end
  local function path(start, goal, _, flags)
    if start.z ~= goal.z then invalidPaths = invalidPaths + 1 return {}, 2 end
    if key(start)==key(goal) then return {}, 1 end
    local queue, visited, cursor = {{p = start, path = {}}}, {[key(start)] = true}, 1
    while queue[cursor] do
      local node = queue[cursor]
      cursor = cursor + 1
      for dir = 0, 7 do
        local p = bot.applyDirection(node.p, dir)
        local t = tiles[key(p)]
        if t and not visited[key(p)] and t:isWalkable() and
          (key(p)==key(goal) or t:isPathable() or bit.band(flags, 4)~=0) then
          local nextPath = {unpack(node.path)}
          nextPath[#nextPath + 1] = dir
          if key(p)==key(goal) then return nextPath, 0 end
          visited[key(p)] = true
          queue[#queue + 1] = {p = p, path = nextPath}
        end
      end
    end
    return {}, 4
  end
  env.g_map = {getTile = function(p) return tiles[key(p)] end, findPath = path,
    getMinimapColor = function(p) return tiles[key(p)] and tiles[key(p)]:hasFloorChange() and 210 or 0 end,
    getSpectators = function() return {} end}
  local function send(dirs, method)
    assert(method == mode,'wrong movement method')
    assert(#movement == 0,'overlapping walk')
    movement = {unpack(dirs)}
    moves = moves + 1
  end
  function player:autoWalk(goal, _, flags) send(path(self.position, goal, 40000, flags),'Map Click') end
  local function action(t, kind)
    assert(t.action == kind,'wrong action '..kind..' on '..key(t.p))
    assert(bot.getDistance(t.p, player.position)<=1 and t.p.z == player.position.z)
    log[#log + 1] = kind
    if kind=='Shovel' then t.id, t.action = 594, nil
    elseif not t.refuse then player.position = t.dest end
  end
  local rope = {getId = function() return 3003 end}
  local shovel = {getId = function() return 3457 end}
  local tools = {rope, shovel}
  env.g_game = {
    getLocalPlayer = function() return player end, getProtocolGame = function() end,
    getContainers = function() return {{getItems = function() return tools end}} end,
    getAttackingCreature = function() return attack or nil end,
    cancelAttack = function() error('unexpected attack cancellation') end,
    walk = function(dir) send({dir},'Keyboard') end,
    -- A native scheduled step survives stop() and stopAutoWalk().
    isWalkQueued = function(dir) return queuedStep == dir end,
    cancelWalkQueue = function() queuedStep = nil end,
    autoWalk = function(dirs, start) assert(key(start)==key(player.position)) send(dirs,'Map Click') end,
    stop = function() movement = {} end, use = function(t) action(t,'Use') end,
    useWith = function(tool, t) action(t, tool == rope and 'Rope' or 'Shovel') end,
  }
  local positionChanged
  env.tr = tostring
  env.g_ui = {getRootWidget = function() return {recursiveGetChildById = function() end} end}
  env.g_game.isOnline = function() return false end
  env.modules.game_textmessage.displayStatusMessage = function() end
  env.connect = function(_, slots) if slots.onPositionChange then positionChanged = slots.onPositionChange end end
  env.scheduleEvent = function(fn)
    if fn ~= bot.autoRecord then restarts = restarts + 1 end
    return 1
  end
  bot.init(nil)
  local points = bot.getWaypoints()
  local function start(route)
    for _, p in ipairs(route) do points[#points + 1] = p end
    bot.onSettingChange('walkMethod', mode)
    assert(bot.doToggle(true))
  end
  local reachedEnd
  local function tick()
    clock = clock + 100
    local oldPos = player.position
    if queuedStep and clock >= queueDue then
      send({queuedStep}, 'Keyboard')
      queuedStep = nil
    end
    if movement[1] then
      local p = bot.applyDirection(player.position, table.remove(movement, 1))
      local t = assert(tiles[key(p)],'walked off map')
      assert(t:isWalkable(),'walked onto unwalkable tile')
      if t:hasFloorChange() then
        assert(#movement == 0,'walk path crosses a floor change')
        log[#log + 1]='Floor'
        if not t.refuse then p = t.dest end
      end
      player.position = p
    end
    if oldPos ~= player.position then positionChanged(player, player.position, oldPos) end
    local last = points[#points]
    if bot.getCurrentIndex()==#points and player.position.z == last.z and
        bot.getDistance(player.position, last)<=1 then reachedEnd = true end
    bot.walkerTick()
  end
  local function waiting(reason)
    for _ = 1, 900 do
      tick()
      assert(bot.isRunning(), scenario..': unexpectedly switched off')
    end
    assert(#failures == 1 and failures[1]:find(reason, 1, true),
      scenario..': '..bot.getStatus())
    assert(restarts == 0 and invalidPaths == 0)
    assert(not bot.isCombatSuppressed())
    failures = {}
    print(mode..' '..scenario..': stayed on')
  end
  local function cycles(n, check)
    local count, departed = 0, false
    for i = 1, 8000 do
      tick()
      if key(player.position)~=key(points[1]) then departed = true
      elseif departed then
        assert(reachedEnd, scenario..': returned without visiting the end of the route')
        departed, reachedEnd = false, false
        count = count + 1
        if check then check(count) end
        if count == n then break end
      end
      if not bot.isRunning() then break end
    end
    assert(count == n, mode..' '..scenario..': completed '..count..'/'..n..' at '..key(player.position)..
      ', index='..bot.getCurrentIndex()..', restarts='..restarts..', cross-floor paths='..invalidPaths..', '..bot.getStatus())
    assert(restarts == 0 and invalidPaths == 0 and #failures == 0)
    print(mode..' '..scenario..': '..count..' cycles')
  end
  corridor(7, 100, 105)
  corridor(8, 105, 111)
  tile(pos(105, 7), 428, pos(105, 8))
  tile(pos(105, 8, 101), 1947, pos(104, 7))
  local route = {wp(100, 7), wp(103, 7,'Node'), wp(105, 7,'Stand'), wp(105, 8,'Node'), wp(111, 8)}
  if scenario=='record' then
    bot.toggleRecording()
    local function record(p)
      local old = player.position
      player.position = p
      positionChanged(player, p, old)
    end
    for i = 101, 104 do record(pos(i, 7)) end
    record(pos(105, 8))
    for i = 106, 111 do record(pos(i, 8)) end
    bot.stopRecording()
    -- The 3-tile interval records x=103 before the pre-crossing Stand.
    local expected = {pos(100, 7), pos(103, 7), pos(104, 7), pos(105, 8), pos(108, 8), pos(111, 8)}
    assert(#points == #expected)
    for i, p in ipairs(expected) do
      assert(key(points[i]) == key(p) and points[i].action == (i == 3 and 'Stand' or 'Node'), 'recorded point ' .. i)
    end
    player.position = pos(100, 7)
    start({})
    cycles(10)
    assert(#points == 6 and #log == 20)
  elseif scenario=='closing action' then
    tile(pos(105, 8, 101), 1948, pos(104, 7),'Use')
    route[6] = wp(105, 8,'Use', 101)
    start(route)
    cycles(10)
    assert(#log == 20)
  elseif scenario=='stairs' then
    start(route)
    cycles(100)
    assert(#log == 200)
  elseif scenario=='distant next waypoint' then
    route[4] = wp(110, 8, 'Node')
    start(route)
    cycles(10)
    assert(#log == 20, 'lost the observed landing on the way back')
  elseif scenario:sub(1, 6)=='first ' then
    player.position = pos(104, 7)
    if scenario=='first Use' then tile(pos(105, 7), 435, pos(105, 8), 'Use') end
    start({wp(105, 7, scenario:sub(7)), wp(105, 8, 'Node'), wp(111, 8)})
    for _, center in ipairs({true, false}) do
      bot.onSettingChange('tryWalkCenter', center)
      local before = #log
      for _ = 1, 800 do tick() end
      assert(bot.isRunning() and #failures == 0 and #log >= before + 20, scenario..': '..bot.getStatus())
    end
  elseif scenario=='queued loot' or scenario=='queued busy loot' or scenario=='queued fight' then
    local enemy = {
      isMonster = function() return true end, isDead = function() return false end,
      getName = function() return 'Rat' end, getHealthPercent = function() return 100 end,
      getPosition = function() return pos(104, 7, 101) end,
    }
    route[3].monsterLimit = 1
    env.g_map.isSightClear = function() return true end
    local walk = env.g_game.walk
    env.g_game.walk = function(dir)
      if player.position.x == 104 and player.position.z == 7 and dir == env.East then
        queuedStep, queueDue = dir, clock + 200
        return false
      end
      return walk(dir)
    end
    start(route)
    for _ = 1, 100 do tick() if queuedStep then break end end
    assert(queuedStep == env.East and #movement == 0)
    if scenario == 'queued fight' then
      env.g_map.getSpectators = function() return {enemy} end
    else
      holds, busy = true, scenario == 'queued busy loot'
    end
    for _ = 1, 15 do tick() end
    assert(not queuedStep and #log == 0 and key(player.position) == key(pos(104, 7)),
        scenario .. ': queued step crossed a paused stair')
    env.g_map.getSpectators = function() return {} end
    holds, busy = false, false
    cycles(3)
  elseif scenario=='queued' or scenario=='rejected' then
    local attempted = 0
    env.g_game.walk = function(dir)
      if player.position.z == 7 and player.position.x == 104 and dir == env.East then
        attempted = attempted + 1
        if scenario=='rejected' and attempted == 1 then return false end
        queuedStep, queueDue = dir, clock + 100
        return false
      end
      send({dir}, 'Keyboard')
      return true
    end
    start(route)
    cycles(10)
    assert(attempted == (scenario=='queued' and 10 or 11))
  elseif scenario=='tools' then
    -- Use a grate going down, rope back up. At the next crossing, dig the
    -- hole and step into it, then use the ladder on the return journey.
    tile(pos(105, 7), 435, pos(105, 8),'Use')
    tile(pos(105, 8), 386, pos(104, 7),'Rope')
    tile(pos(105, 8, 101))
    corridor(9, 111, 117)
    tile(pos(111, 8), 593, pos(111, 9),'Shovel')
    tile(pos(111, 9, 101), 1948, pos(110, 8),'Use')
    route[3].action, route[5].action = 'Use','Shovel'
    route[6], route[7] = wp(111, 9,'Node'), wp(117, 9)
    start(route)
    cycles(10, function(n)
      assert(table.concat(log,',', 5*n - 4, 5*n)=='Use,Shovel,Floor,Use,Rope')
      tile(pos(111, 8), 593, pos(111, 9),'Shovel')
    end)
    assert(#points == 7 and points[3].action=='Use' and points[5].action=='Shovel')
  elseif scenario=='dig return' then
    player.position = pos(111, 8)
    tile(pos(105, 8, 101))
    tile(pos(105, 8), 386, pos(104, 7),'Rope')
    tile(pos(105, 7), 593, pos(105, 8),'Shovel')
    start({wp(111, 8), wp(105, 8,'Rope'), wp(104, 7,'Node'), wp(100, 7)})
    cycles(10, function(n)
      assert(table.concat(log,',', 3*n - 2, 3*n)=='Rope,Shovel,Floor')
      tile(pos(105, 7), 593, pos(105, 8),'Shovel')
    end)
  elseif scenario=='resume other floor' then
    start(route)
    for _ = 1, 200 do
      tick()
      if bot.getCurrentIndex() == 5 then break end
    end
    assert(player.position.z == 8 and bot.getCurrentIndex() == 5)
    bot.doToggle(false)
    player.position = pos(103, 7)
    assert(bot.doToggle(true))
    assert(bot.getCurrentIndex() == 2, 'must not resume on the old floor')
    cycles(3)
  elseif scenario=='resume on return stair' then
    start(route)
    for _ = 1, 200 do
      tick()
      if bot.getStatus()=='Returning to start' and player.position.x==108 then break end
    end
    assert(bot.getStatus()=='Returning to start')
    bot.toggle(false)
    player.position = pos(105, 8, 101)
    bot.toggle(true)
    cycles(3)
    assert(#log == 6)
  elseif scenario=='resume waypoint' or scenario=='reconnect return' then
    start(route)
    for _ = 1, 200 do
      tick()
      if scenario=='resume waypoint' and bot.getCurrentIndex()==5 and player.position.x==106 then break end
      if scenario=='reconnect return' and bot.getStatus()=='Returning to start' and player.position.x==108 then break end
    end
    assert(bot.getCurrentIndex()==5 and bot.findNearestWaypoint()~=5, 'fixture needs a closer waypoint')
    if scenario=='resume waypoint' then
      bot.doToggle(false)
      env.g_game.isOnline = function() return true end
      watchdog()
      for _ = 1, 30 do tick() end
      assert(not bot.isRunning())
      assert(bot.doToggle(true))
    else
      env.onGameEnd()
      env.g_game.isOnline = function() return true end
      local oldName = player.getName
      player.getName = function() return 'Other' end
      watchdog()
      assert(walkerStarts == 1, 'other character resumed this route')
      player.getName = oldName
      watchdog()
      watchdog()
      assert(walkerStarts == 2, 'watchdog must resume only once')
    end
    assert(bot.getCurrentIndex()==5, 'lost progress to nearest waypoint')
    tick()
    if scenario=='reconnect return' then assert(bot.getStatus()=='Returning to start') end
    cycles(3)
  elseif scenario=='loot during leg' or scenario=='loot walking' then
    start(route)
    for _ = 1, 150 do
      tick()
      if bot.getStatus()=='Returning to start' and #movement >= 2 then break end
    end
    assert(#movement >= 2 and bot.getStatus()=='Returning to start')
    holds, busy, lootWalking = true, true, scenario=='loot walking'
    if lootWalking then movement = {env.West} end
    bot.walkerTick()
    assert(#movement == (lootWalking and 1 or 0), 'wrong movement stopped during ' .. scenario)
    tick()
    holds, busy, lootWalking = false, false, false
    cycles(3)
  elseif scenario=='pause' then
    start(route)
    for _ = 1, 150 do
      tick()
      if bot.getStatus()=='Returning to start' then break end
    end
    local before = moves
    holds = true
    loadHelper('classes/auto_target')
    local monster = {
      getId = function() return 15 end, getName = function() return 'Rat' end,
      getPosition = function() return pos(110, 8) end, isDead = function() return false end,
    }
    local config = {autoTargetEnabled = true, currentLockedTargetId = 15, attackAllMonsters = true}
    env._Helper.getHelperConfig = function() return config end
    env._Helper.isHelperAutomaticFunctionsEnabled = function() return true end
    env._Helper.isWithinReach = function() return true end
    env.g_map.getCreatureById = function(id) if id == 15 then return monster end end
    env.g_game.attack = function(target) attack = target end
    env._Helper.AutoTarget.check()
    assert(attack == monster,'loot pause must not suppress Auto Target')
    for _ = 1, 100 do tick() end
    assert(moves == before and #movement == 0 and bot.getStatus()=='Looting' and not bot.isCombatSuppressed())
    holds = false
    cycles(10)
  elseif scenario=='fight before Use' or scenario=='fight before stairs' then
    local approachTile = pos(104, 7)
    local enemy = {
      isMonster = function() return true end, isDead = function() return false end,
      getName = function() return 'Rat' end, getHealthPercent = function() return 100 end,
      getPosition = function() return pos(104, 7, 101) end,
    }
    local alive = true
    env.g_map.getSpectators = function()
      if alive and key(player.position) == key(approachTile) then return {enemy} end
      return {}
    end
    env.g_map.isSightClear = function() return true end
    route[3].monsterLimit = 1
    if scenario=='fight before Use' then
      route[3].action = 'Use'
      tile(pos(105, 7), 435, pos(105, 8), 'Use')
    end
    start(route)
    for _ = 1, 120 do
      tick()
      if bot.getStatus() == 'Killing Box' then break end
    end
    assert(bot.getStatus() == 'Killing Box' and key(player.position) == key(approachTile),
      mode .. ' ' .. scenario .. ' failed to stop at the approach tile')
    local before = moves
    for _ = 1, 120 do tick() end
    assert(bot.getStatus() == 'Killing Box' and #log == 0 and moves == before and key(player.position) == key(approachTile),
      mode .. ' ' .. scenario .. ' moved during the fight')
    alive = false
    cycles(10)
    assert(#log == 20)
  elseif scenario=='landing stairs' then
    -- The outbound landing is itself the return stair when re-entered.
    tile(pos(105, 8, 101))
    tile(pos(105, 8), 1947, pos(104, 7))
    start(route)
    cycles(10)
    assert(#log == 20)
  elseif scenario=='edited action' then
    route[3].action = 'Use'
    tile(pos(105, 7), 435, pos(105, 8), 'Use')
    start(route)
    for _ = 1, 100 do
      tick()
      if bot.getStatus() == 'Changing floor' then break end
    end
    assert(#log == 0)
    points[3].action = 'Walk'
    waiting('Route edited')
    assert(#log == 0, 'stale Use was sent after editing')
    tile(pos(105, 7), 428, pos(105, 8))
    cycles(2)
  elseif scenario=='closed' then
    route[6], route[7], route[8] = wp(105, 8,'Stand', 101), wp(104, 7,'Node'), wp(100, 7)
    start(route)
    cycles(10)
    assert(#log == 20)
  elseif scenario=='flat' then
    start({wp(100, 7), wp(104, 7)})
    cycles(10)
  elseif scenario=='recorded return' then
    tile(pos(105, 8, 101), 50000, pos(104, 7))
    route[6], route[7], route[8] = wp(105, 8,'Stand', 101), wp(104, 7,'Node'), wp(100, 7)
    start(route)
    cycles(5)
  elseif scenario=='unknown hole' or scenario=='ambiguous return' then
    tile(pos(105, 8, 101), 50000, pos(105, 9))
    if scenario=='ambiguous return' then tile(pos(105, 8, 99), 50001, pos(104, 7)) end
    start(route)
    waiting('No confirmed reverse')
    assert(#log == 1 and player.position.z == 8, 'unverified floor change must not be guessed')
  elseif scenario=='one way' then
    tile(pos(105, 8, 101))
    start(route)
    waiting('No confirmed reverse')
    tile(pos(105, 8, 101), 1947, pos(104, 7))
    cycles(3)
  elseif scenario=='no rope' then
    tile(pos(105, 8, 101))
    tile(pos(105, 8), 386, pos(104, 7),'Rope')
    tools = {}
    start(route)
    waiting('Missing Rope')
    tools = {rope}
    cycles(3)
  elseif scenario=='wrong floor' then
    tile(pos(105, 8, 101), 1947, pos(105, 9))
    start(route)
    waiting('Unexpected floor landing')
  elseif scenario=='failed return stair' then
    local stair = tile(pos(105, 8, 101), 1947, pos(104, 7))
    stair.refuse = true
    start(route)
    waiting('Return stair did not change floor')
    assert(#log == 4, 'expected one outbound crossing, one return and two re-entries')
    local before = moves
    for _ = 1, 300 do tick() end
    assert(moves == before and bot.isRunning(), 'failed stair kept moving')
    stair.refuse = false
    bot.toggle(false)
    bot.toggle(true)
    cycles(2)
  elseif scenario=='early manual retry' or scenario=='late landing' or scenario=='reconnect use' or scenario=='reconnect landed' then
    local ladder = tile(pos(105, 8, 101), 1948, pos(104, 7),'Use')
    ladder.refuse = true
    start(route)
    for _ = 1, 200 do tick() if #log == 2 then break end end
    assert(log[2] == 'Use')
    local index = bot.getCurrentIndex()
    if scenario=='reconnect use' or scenario=='reconnect landed' then
      env.onGameEnd()
      if scenario=='reconnect landed' then player.position = ladder.dest end
      env.g_game.isOnline = function() return true end
      watchdog()
      assert(walkerStarts == 2)
    else
      bot.toggle(false)
      bot.toggle(true)
    end
    assert(bot.getCurrentIndex() == index)
    if scenario ~= 'reconnect landed' then
      for _ = 1, 5 do tick() end
    end
    assert(#log == 2, 'replayed an interaction still awaiting confirmation')
    ladder.refuse = false
    if scenario == 'late landing' then player.position = ladder.dest end
    cycles(2)
    local landed = scenario=='late landing' or scenario=='reconnect landed'
    assert(#log == (landed and 4 or 5), 'incorrect interaction count')
  elseif scenario=='denied use' or scenario=='manual retry' then
    tile(pos(105, 8, 101), 1948, pos(104, 7),'Use').refuse = true
    start(route)
    waiting('Waiting for Use')
    assert(#log == 2,'retried an unconfirmed action')
    tile(pos(105, 8, 101), 1948, pos(104, 7),'Use')
    if scenario=='manual retry' then
      bot.toggle(false)
      bot.toggle(true)
    else
      player.position = pos(104, 7)
    end
    cycles(2)
  elseif scenario=='blocked waypoint' then
    tile(pos(105, 7))
    start({wp(100, 7), wp(107, 7)})
    waiting('No progress toward waypoint')
    player.position = pos(101, 7)
    waiting('No progress toward waypoint')
    corridor(7, 106, 107)
    cycles(3)
  elseif scenario=='player while waiting' then
    local stranger = {
      isPlayer = function() return true end, isLocalPlayer = function() return false end,
      isMonster = function() return false end,
    }
    env.g_map.getSpectators = function() return {stranger} end
    bot.onSettingChange('skipFightOnPlayer', true)
    local stair = tile(pos(102, 7), 428, pos(102, 8))
    function stair:isPathable() return true end
    start({wp(100, 7), wp(104, 7)})
    for _ = 1, 60 do tick() assert(bot.isCombatSuppressed()) end
    assert(bot.isRunning() and #failures == 1 and moves == 0)
    env.g_map.getSpectators = function() return {} end
    tick()
    assert(not bot.isCombatSuppressed())
  elseif scenario=='unconfigured stairs' or scenario=='manual stop' then
    local stair = tile(pos(102, 7), 428, pos(102, 8))
    function stair:isPathable() return true end
    start({wp(100, 7), wp(104, 7)})
    waiting('Unconfigured floor change')
    assert(moves == 0 and #log == 0)
    tile(pos(102, 7))
    if scenario=='manual stop' then
      bot.doToggle(false)
      for _ = 1, 100 do tick() end
      assert(not bot.isRunning() and moves == 0)
    else
      cycles(3)
    end
  elseif scenario=='wrong landing' then
    tile(pos(105, 8, 101), 1947, pos(150, 7))
    start(route)
    waiting('Unexpected floor landing')
  elseif scenario=='unsafe shortcut' then
    player.position = pos(104, 7)
    tile(pos(102, 7), 428, pos(102, 8))
    start({wp(100, 7), wp(104, 7)})
    waiting('No safe return path')
    assert(#log == 0 and moves == 0)
  end
end
for _, mode in ipairs({'Map Click','Keyboard'}) do
  for _, scenario in ipairs({'record','closing action','stairs','tools','dig return','pause','fight before Use','fight before stairs','landing stairs','edited action','closed','flat','one way',
      'no rope','wrong floor','denied use','wrong landing','blocked waypoint','unsafe shortcut',
      'unconfigured stairs','manual stop','first Walk','first Stand','first Node','first Use','manual retry',
      'resume waypoint','resume other floor','reconnect return','player while waiting','distant next waypoint',
      'resume on return stair','failed return stair','early manual retry','late landing',
      'reconnect use','reconnect landed','recorded return','unknown hole','ambiguous return'}) do
    run(mode, scenario)
  end
end
run('Map Click','loot during leg')
run('Map Click','loot walking')
run('Keyboard','queued')
run('Keyboard','rejected')
run('Keyboard','queued loot')
run('Keyboard','queued busy loot')
run('Keyboard','queued fight')
