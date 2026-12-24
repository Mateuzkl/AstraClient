-- Runs the production modules on a simulated clock and checks that timers end
-- with the work, the window or the session they belong to.
-- Usage: luajit .github/tests/session_timers.lua [checkout root]
local root = arg[1] or '.'
local now, sequence, queue = 0, 0, {}

local function push(callback, delay, cyclic)
  sequence = sequence + 1
  local event = {callback = callback, delay = delay or 0, at = now + (delay or 0), order = sequence, cyclic = cyclic}
  function event:cancel() self.cancelled = true end
  queue[#queue + 1] = event
  return event
end

local function active(cyclic)
  local count = 0
  for _, event in ipairs(queue) do
    if not event.cancelled and (cyclic == nil or event.cyclic == cyclic) then count = count + 1 end
  end
  return count
end

local function advance(ms)
  local finish = now + ms
  while true do
    local nextIndex
    for i, event in ipairs(queue) do
      local best = queue[nextIndex]
      if event.at <= finish and (not best or event.at < best.at or (event.at == best.at and event.order < best.order)) then
        nextIndex = i
      end
    end
    if not nextIndex then break end
    local event = table.remove(queue, nextIndex)
    if not event.cancelled then
      now = math.max(now, event.at)
      event.callback()
      -- Like the dispatcher: a cyclic event goes on until somebody cancels it.
      if event.cyclic and not event.cancelled then
        event.at = now + event.delay
        queue[#queue + 1] = event
      end
    end
  end
  now = finish
end

-- A widget that accepts any call. Children are created when they are asked for.
local Widget = {}
Widget.__index = function(_, key)
  return Widget[key] or (type(key) == 'string' and key:match('^[gs]et%u') and function() end) or nil
end
local function widget(fields)
  return setmetatable(fields or {children = {}, visible = true}, Widget)
end
function Widget:getChildById(id)
  self.children = rawget(self, 'children') or {}
  if not self.children[id] then self.children[id] = widget() end
  return self.children[id]
end
Widget.recursiveGetChildById = Widget.getChildById
function Widget:setVisible(value)
  value = value and true or false
  if rawget(self, 'visible') == value then return end
  self.visible = value
  local handler = rawget(self, 'onVisibilityChange')
  if handler then handler(self, value) end
end
function Widget:show() self:setVisible(true) end
function Widget:hide() self:setVisible(false) end
function Widget:isVisible() return rawget(self, 'visible') and true or false end
function Widget:isHidden() return not rawget(self, 'visible') end
function Widget:destroy() self.destroyed = true end
function Widget:isDestroyed() return rawget(self, 'destroyed') == true end
function Widget:raise() end
function Widget:setText(value) self.text = value; self.writes = (rawget(self, 'writes') or 0) + 1 end
function Widget:getText() return rawget(self, 'text') or '' end
function Widget:setColor(value) self.color = value end
function Widget:setActionId(value) self.actionId = value end
function Widget:getActionId() return rawget(self, 'actionId') or 0 end
function Widget:close() end
function Widget:lower() end
function Widget:removeTooltip() end

local function load(path, env, from, to)
  local file = assert(io.open(root .. '/' .. path, 'rb'))
  local source = file:read('*a'):gsub('\r\n', '\n')
  file:close()
  if from then
    local first = assert(source:find(from, 1, true), path .. ': missing ' .. from)
    local last = to and assert(source:find(to, first, true), path .. ': missing ' .. to) - 1
    source = source:sub(first, last)
  end
  local chunk = assert(loadstring(source, '@' .. path))
  setfenv(chunk, env)
  return chunk()
end

-- Every scenario starts from an empty dispatcher and its own environment.
local function newEnv(fields)
  local env = {
    online = true, connect = function() end, disconnect = function() end,
    scheduleEvent = function(callback, delay) return push(callback, delay, false) end,
    addEvent = function(callback) return push(callback, 0, false) end,
    cycleEvent = function(callback, delay) return push(callback, delay, true) end,
    removeEvent = function(event) if event then event:cancel() end end,
    tr = function(text, ...) return select('#', ...) > 0 and string.format(text, ...) or text end,
    consoleln = function() end, modules = {}, g_logger = {warning = function() end},
    g_clock = {millis = function() return now end}
  }
  env.g_game = {isOnline = function() return env.online end}
  env._G = env
  for key, value in pairs(fields or {}) do env[key] = value end
  return setmetatable(env, {__index = _G})
end

local failures, total = 0, 0
local function scenario(name, run)
  now, queue = 1000000, {}
  total = total + 1
  local ok, message = pcall(run)
  if not ok then failures = failures + 1 end
  print((ok and 'PASS ' or 'FAIL ') .. name .. (ok and '' or '\n     ' .. tostring(message)))
end
local function equal(actual, expected, what)
  if actual ~= expected then error(('%s: expected %s, got %s'):format(what, tostring(expected), tostring(actual)), 2) end
end

-- Chat -----------------------------------------------------------------------
local function newTab(name)
  local labels, order = {}, 0
  local env = newEnv({MAX_LINES = 200, MAX_MESSAGE_PER_SECOND = 20, MessageTypes = {}, SPELL_CHANNEL_ID = 0xFFF1,
    LOCAL_CHAT_NAME = 'Local Chat', SERVER_LOG_NAME = 'Server Log', NPC_NAME_CHAT = 'NPCs', SPELL_CHANNEL_NAME = 'Spells'})
  env.m_settings = {getOption = function() return true end}
  env.Message = {new = function()
    local message = {}
    function message:setup(_, _, _, text) self.text = text end
    function message:clear() self.text = nil end
    function message:updateLabel(label) label.text = self.text end
    return message
  end}
  for i = 1, 200 do labels[i] = widget({index = i}) end
  local buffer = {moveChildToIndex = function() order = order + 1 end}
  load('modules/game_console/classes/TabMessages.lua', env)
  local tab
  env.g_chat = {getLabels = function() return labels end, getBuffer = function() return buffer end,
    reorderChildren = function() end, getCurrentTab = function() return tab end}
  local bar = {addTab = function() return widget() end, updateNavigation = function() end, removeTab = function() end}
  tab = env.TabMessages.new(name or 'Server Log', bar)
  tab:setCurrent(true)
  tab.rebuilds = 0
  local updateLabels = tab.updateLabels
  function tab:updateLabels() self.rebuilds = self.rebuilds + 1; return updateLabels(self) end
  return tab, labels, env
end
local function talk(tab, count, interval)
  for i = 1, count do
    tab:addMessage('Tester', 1, 1, 'message ' .. i, 0)
    if i < count then advance(interval) end
  end
end

scenario('chat: 19 messages in 190 ms stay normal', function()
  local tab = newTab(); talk(tab, 19, 10)
  equal(tab:isInSlowMode(), false, 'slow mode')
end)
scenario('chat: 20 messages 2 s apart stay normal', function()
  local tab = newTab(); talk(tab, 20, 2000)
  equal(tab:isInSlowMode(), false, 'slow mode')
end)
scenario('chat: two messages per second for a minute stay normal', function()
  local tab = newTab(); talk(tab, 120, 500)
  equal(tab:isInSlowMode(), false, 'slow mode')
end)
for _, count in ipairs({20, 21}) do
  scenario('chat: a burst of ' .. count .. ' slows down, then silence ends the timer', function()
    local tab, labels = newTab(); talk(tab, count, 10)
    equal(tab:isInSlowMode(), true, 'slow mode in the burst')
    advance(5000)
    equal(tab:isInSlowMode(), false, 'slow mode after silence')
    equal(active(), 0, 'active timers')
    equal(labels[200].text, 'message ' .. count, 'last line')
    local rebuilds = tab.rebuilds
    advance(10000)
    equal(tab.rebuilds, rebuilds, 'rebuilds while idle')
  end)
end
for age, slow in pairs({[999] = true, [1000] = false, [1001] = false}) do
  scenario('chat: the first of 20 messages is ' .. age .. ' ms old', function()
    local tab = newTab()
    talk(tab, 1, 0); advance(age - 18); talk(tab, 19, 1)
    equal(tab:isInSlowMode(), slow, 'slow mode')
  end)
end
scenario('chat: 1000 messages, order kept, silence settles', function()
  local tab, labels = newTab(); talk(tab, 1000, 1); advance(3000)
  for i = 1, 200 do equal(labels[i].text, 'message ' .. (800 + i), 'line ' .. i) end
  equal(active(), 0, 'active timers')
end)
scenario('chat: tabs count separately', function()
  local first, second = newTab(), newTab('World Chat')
  talk(first, 19, 5); talk(second, 19, 5)
  equal(first:isInSlowMode() or second:isInSlowMode(), false, 'slow mode')
end)
scenario('chat: logout during a burst ends the timer', function()
  local tab, _, env = newTab(); talk(tab, 30, 5)
  equal(active(), 1, 'timers in the burst')
  env.online = false; tab:offline()
  equal(active(), 0, 'active timers')
end)

-- Experience rate ------------------------------------------------------------
local function newSkills()
  local env = newEnv({LocalPlayer = {}, ExtendedIds = {}, ProtocolGame = {unregisterExtendedJSONOpcode = function() end}})
  env.Skill = {Fist = 0, Fishing = 6}
  env.formatTimeBySeconds = tostring
  load('modules/game_skills/skills.lua', env)
  env.skillsWindow, env.storeXPButton, env.resetPercentVisibility = widget(), widget(), function() end
  env.player = {}
  for _, getter in ipairs({'getBaseExpRate', 'getLowLevelRate', 'getExpBoostRate', 'getStaminaRate'}) do
    env.player[getter] = function() return 100 end
  end
  env.player.getBaseExpRate = function() return 100 end
  function env.highlight() env.onUpdateGainRate(env.player, 100, 0, 0, 100) end
  return env
end
scenario('xp: the highlight ends by itself with the final color', function()
  local env = newSkills(); env.highlight(); advance(1000)
  equal(active(), 1, 'timers while it blinks')
  advance(6000)
  equal(active(), 0, 'active timers')
  equal(env.skillsWindow:getChildById('gainLabel').color, '#c0c0c0', 'color')
end)
scenario('xp: logout during the highlight leaves no timer', function()
  local env = newSkills(); env.highlight(); advance(200)
  env.online = false; env.offline()
  equal(active(), 0, 'active timers')
  equal(env.skillsWindow:getChildById('gainLabel').color, '#c0c0c0', 'color')
end)
scenario('xp: only the new session blinks after a relog', function()
  local env = newSkills(); env.highlight(); advance(200)
  env.online = false; env.offline(); env.online = true
  env.highlight(); advance(200)
  equal(active(true), 1, 'cyclic timers')
  advance(7000)
  equal(active(), 0, 'active timers')
end)
scenario('xp: logout with a store boost drops the player timer', function()
  local env = newSkills(); env.onExpBoostChange(env.player, 600, false); advance(100)
  env.online = false; env.offline()
  equal(active(), 0, 'active timers')
end)

-- Boss bar -------------------------------------------------------------------
local function newBoss()
  local env = newEnv({g_things = {getMonsterList = function() return {{'boss', 1}, {'other', 2}} end}})
  env.string = setmetatable({capitalize = function(text) return text end}, {__index = string})
  env.bar = widget()
  env.g_ui = {displayUI = function() return env.bar end}
  load('mods/game_boss_health/boss_health.lua', env); env.init()
  return env
end
scenario('boss: a 2 s clock stops at zero and keeps the bar', function()
  local env = newBoss(); env.onMonsterHealth(1, 50, 100, 2)
  equal(active(), 1, 'timers while it counts'); advance(3500)
  equal(active(), 0, 'active timers')
  equal(env.bar:isVisible(), true, 'bar'); equal(env.bar:getChildById('timeLabel').text, '', 'clock')
end)
for name, timer in pairs({zero = 0, negative = -5, invalid = 'x', missing = false}) do
  scenario('boss: ' .. name .. ' clock starts no timer', function()
    local env = newBoss(); env.onMonsterHealth(1, 50, 100, timer or nil)
    equal(active(), 0, 'active timers'); equal(env.bar:isVisible(), true, 'bar')
  end)
end
scenario('boss: fast updates keep one clock', function()
  local env = newBoss()
  for i = 1, 50 do env.onMonsterHealth(1, 100 - i, 100, 60); advance(20) end
  equal(active(), 1, 'active timers')
end)
scenario('boss: a new boss cancels the pending hide', function()
  local env = newBoss(); env.onMonsterHealth(1, 50, 100, 30); env.onMonsterHealthHide(); advance(4000)
  env.onMonsterHealth(2, 50, 100, 0); advance(6000)
  equal(env.bar:isVisible(), true, 'bar'); equal(active(), 0, 'active timers')
end)
scenario('boss: hide, logout and unload leave no timer', function()
  local env = newBoss(); env.onMonsterHealth(1, 50, 100, 30); env.onMonsterHealthHide(); advance(5000)
  equal(env.bar:isVisible(), false, 'bar'); equal(active(), 0, 'timers after hide')
  env.onMonsterHealth(1, 50, 100, 30); env.hide(); equal(active(), 0, 'timers after logout')
  env.onMonsterHealth(1, 50, 100, 30); env.terminate(); equal(active(), 0, 'timers after unload')
end)

-- FPS and ping panel ---------------------------------------------------------
local function newStats(ping, fps)
  local env = newEnv({KeyBind = {getKeyBind = function() return {active = function() end, deactive = function() end} end}})
  env.g_app = {isMobile = function() return false end, getFps = function() return 60 end}
  env.g_platform = {isBrowser = function() return false end}
  env.m_settings = {getOption = function(key) return ({showPing = ping, showFps = fps})[key] end}
  env.m_interface = {getMapPanel = function() end}
  env.g_game.getPing = function() return 10 end
  env.g_game.getWorldName = function() return 'World' end
  env.g_game.getLocalPlayer = function() end
  env.g_game.isRecord = function() return false end
  env.panel = widget({children = {}, visible = false, fps = widget(), ping = widget(), imagePing = widget(), worldName = widget()})
  env.g_ui = {loadUI = function() return env.panel end}
  load('modules/game_stats/stats.lua', env); env.init()
  return env
end
for _, options in ipairs({{true, true}, {true, false}, {false, true}, {false, false}}) do
  scenario(('stats: showPing=%s showFps=%s'):format(tostring(options[1]), tostring(options[2])), function()
    local env = newStats(options[1], options[2])
    equal(env.panel.ping:isVisible(), options[1], 'ping'); equal(env.panel.imagePing:isVisible(), options[1], 'ping icon')
    equal(env.panel.fps:isVisible(), options[2], 'fps')
  end)
end
scenario('stats: hidden does nothing, shown refreshes at once with one timer', function()
  local env = newStats(true, true); advance(2000)
  equal(active(), 0, 'timers while hidden')
  env.show(); equal(env.panel.fps.text, '60 fps', 'text when shown')
  env.panel:setVisible(false); env.panel:setVisible(true); advance(5000)
  equal(active(), 1, 'timers while visible')
  env.hide(); equal(active(), 0, 'timers after hide')
  env.show(); env.terminate(); equal(active(), 0, 'timers after unload'); equal(env.panel:isDestroyed(), true, 'panel destroyed')
end)

-- Login background -----------------------------------------------------------
local function newBackground()
  local env = newEnv({requests = 0})
  env.g_settings = {get = function() end}
  env.background = widget({children = {}, visible = true})
  env.background.loadAfter = widget({children = {}, visible = true, boostedScroll = widget(), openingScroll = widget(), informationScroll = widget()})
  env.g_ui = {displayUI = function() return env.background end}
  env.HTTP = {postJSON = function(_, _, callback) env.requests = env.requests + 1; env.reply = callback; if env.fail then callback(nil, 'down') end end}
  load('modules/client_background/background.lua', env); env.init(); env.online = false
  return env
end
scenario('background: a server that is down keeps a single retry timer', function()
  local env = newBackground(); env.fail = true
  env.updateStatus({clientServicesLink = 'http://localhost'})
  advance(5 * 60000 + 1000)
  equal(env.requests, 6, 'requests in 5 minutes'); equal(active(), 1, 'active timers')
  env.terminate(); equal(active(), 0, 'timers after unload')
end)
scenario('background: a late answer after unload is ignored', function()
  local env = newBackground(); env.updateStatus({clientServicesLink = 'http://localhost'})
  env.terminate(); env.reply({}); equal(active(), 0, 'active timers')
end)

-- Walking --------------------------------------------------------------------
scenario('walking: a queued step does not reach the next session', function()
  local env, steps = newEnv(), 0
  env.g_settings = {getNumber = function() return 0 end, getBoolean = function() return false end}
  env.g_game.cancelWalkQueue = function() end
  env.g_game.walk = function() steps = steps + 1; return true end
  env.g_game.isDead = function() return false end
  env.g_game.getLocalPlayer = function() return {isDead = function() return false end, isWalkLocked = function() return false end, isWalking = function() return false end} end
  load('modules/game_walking/walking.lua', env)
  env.nextWalkDir, env.smartWalkDirs = 1, {1}
  env.onWalkFinish(); env.resetWalkState(); advance(100)
  equal(steps, 0, 'steps after logout'); equal(active(), 0, 'active timers')
  env.onWalkFinish(); advance(100); equal(steps, 0, 'steps in the new session')
end)

-- Action bars ----------------------------------------------------------------
scenario('action bar: a rebuilt smart button is indexed once', function()
  local env = newEnv({cachedItemWidget = {}, activeActionBars = {}})
  local file = assert(io.open(root .. '/modules/game_actionbar/actionbar.lua', 'rb'))
  local source = file:read('*a'):gsub('\r\n', '\n'); file:close()
  local first = source:find('-- One entry per button in the item index.', 1, true)
  local last = source:find('local function cancelPendingUpdates()', first, true) - 1
  local chunk = assert(loadstring(source:sub(first, last) .. '\nreturn indexButtonItem, unindexButtonItem, setActionBarActive'))
  local index, unindex, setActive = setfenv(chunk, env)()
  local button = {cache = {itemId = 3051}}
  for _ = 1, 20 do index(button, 3051); button.cache.itemId = 3088 end
  equal(#env.cachedItemWidget[3051], 1, 'entries'); unindex(button)
  equal(next(env.cachedItemWidget), nil, 'index after removal')
  -- A multi action button goes from item to spell and back.
  first = source:find('local function renderSlotOnWidget', 1, true)
  last = source:find('-- The classic manager', first, true) - 1
  env.indexButtonItem, env.unindexButtonItem = index, unindex
  env.Spells = {getSpellDataByParamWords = function() end}
  env.UseTypes = {Use = 1, chatText = 2}
  for _, name in ipairs({'localGetActionName', 'getActionItemCount', 'updateActionButtonItem', 'setupButtonTooltip'}) do env[name] = function() return name == 'getActionItemCount' and 1 or nil end end
  env.table = setmetatable({empty = function(t) return next(t) == nil end}, {__index = table})
  local render = setfenv(assert(loadstring(source:sub(first, last) .. '\nreturn renderSlotOnWidget')), env)()
  local multi = {cache = {}, item = widget({text = widget()})}
  for _ = 1, 3 do
    render(multi, {useObject = 3051}, true); equal(#(env.cachedItemWidget[3051] or {}), 1, 'entries with the item')
    render(multi, {chatText = 'exura'}, true); equal(next(env.cachedItemWidget), nil, 'entries with the spell')
  end
  render(multi, {useObject = 3051}, false); equal(next(env.cachedItemWidget), nil, 'entries of a panel slot')
  local bars = {}
  for i = 1, 9 do bars[i] = {getId = function() return 'actionbar.' .. i end} end
  setActive(bars[1], true); setActive(bars[4], true); setActive(bars[4], true)
  equal(#env.activeActionBars, 2, 'active bars'); setActive(bars[4], false)
  equal(#env.activeActionBars, 1, 'active bars after hiding one'); equal(env.activeActionBars[1], bars[1], 'bar left')
end)

-- Helper ---------------------------------------------------------------------
scenario('helper: spectators are read once per cycle and only on demand', function()
  local queries = 0
  local env = newEnv({_Helper = {}, engineSpectatorsStale = true, lastEngineSpectators = {}})
  env.g_game.getLocalPlayer = function() return env.online and {getPosition = function() return {} end} or nil end
  env.g_map = {getSpectatorsInRange = function() queries = queries + 1; return {queries} end}
  load('mods/game_helper/helper.lua', env, '_Helper.getSpectators = function()', '_Helper.getAutoTargetModes')
  for _ = 1, 5 do env._Helper.getSpectators() end
  equal(queries, 1, 'queries in one cycle')
  env.engineSpectatorsStale = true
  equal(env._Helper.getSpectators()[1], 2, 'snapshot of the next cycle')
  env.online, env.engineSpectatorsStale = false, true
  equal(#env._Helper.getSpectators(), 0, 'spectators after logout')
  local file = assert(io.open(root .. '/mods/game_helper/helper.lua', 'rb'))
  local source = file:read('*a'); file:close()
  local cycle = source:match('\nfunction helperCycleEvent%(%).-\nend')
  equal(cycle:find('g_map', 1, true), nil, 'map query in every cycle')
end)

-- Battle list ----------------------------------------------------------------
for _, name in ipairs({'auto_stamina', 'paralyze_cure'}) do
  scenario('helper: ' .. name .. ' stops at logout and starts once at login', function()
    local config = {{id = 1, enabled = false, stamina = 30}}
    local env = newEnv({_Helper = {getHelperConfig = function() return {staminaFood = config[1], paralyzeCure = config} end,
      getToolsPanel = function() return widget() end}})
    load('mods/game_helper/classes/' .. name .. '.lua', env)
    local api = env._Helper.AutoStaminaFood or env._Helper.ParalyzeCure
    for _ = 1, 10 do
      api.loadToUI(); api.loadToUI()
      equal(active(true), 1, 'one check while logged in')
      api.stop()
      equal(active(), 0, 'no check after logout')
    end
  end)
end

scenario('battle: sorting reads each creature once and keeps the order', function()
  local reads = 0
  local function creature(id, name, health)
    return {getId = function() return id end, getName = function() reads = reads + 1; return name end,
      getHealthPercent = function() reads = reads + 1; return health end,
      getPosition = function() reads = reads + 1; return {x = id * 7 % 5, y = 0, z = 7} end}
  end
  local env = newEnv({battleAges = {}})
  local file = assert(io.open(root .. '/modules/game_battle/battle.lua', 'rb'))
  local source = file:read('*a'):gsub('\r\n', '\n'); file:close()
  local first = source:find('local function getDistanceBetween', 1, true)
  local last = source:find('local function isFilterChecked', first, true) - 1
  local sortFirst = source:find('local function sortCreaturesForBattle', 1, true)
  local sortLast = source:find('local function updateBattleCreatures', sortFirst, true) - 1
  local sort = setfenv(assert(loadstring(source:sub(first, last) .. source:sub(sortFirst, sortLast) .. '\nreturn sortCreaturesForBattle')), env)()
  local playerPos = {x = 0, y = 0, z = 7}
  playerPos.getPosition = function() return playerPos end
  for _, mode in ipairs({'byName', 'byHitpoints', 'byDistance', 'byAge'}) do
    for _, direction in ipairs({'Ascending', 'Descending'}) do
      local list, keys = {}, {}
      for i = 1, 30 do
        list[i] = creature(i, 'M' .. i % 4, i % 7); env.battleAges[i] = (i * 11) % 31
        keys[list[i]] = ({byName = 'M' .. i % 4, byHitpoints = i % 7, byDistance = i * 7 % 5, byAge = env.battleAges[i]})[mode]
      end
      reads = 0
      sort({sortType = {mode .. direction}}, list, playerPos)
      if reads > 30 then error(mode .. direction .. ': ' .. reads .. ' reads for 30 creatures') end
      for i = 2, 30 do
        local a, b = keys[list[i - 1]], keys[list[i]]
        if a == b then a, b = env.battleAges[list[i - 1].getId()], env.battleAges[list[i].getId()] end
        if direction == 'Ascending' then assert(a <= b, mode .. ' order') else assert(a >= b, mode .. ' order') end
      end
    end
  end
end)

print(('%d scenarios, %d failed'):format(total, failures))
os.exit(failures == 0 and 0 or 1)
