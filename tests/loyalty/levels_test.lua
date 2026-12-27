-- Loyalty in the client: the levels shown by the three screens and the details of the server.
-- Run from the repository root with Lua or LuaJIT: lua tests/loyalty/levels_test.lua
local handlers, sent, connected = {}, {}, {}
local env = setmetatable({}, {__index = _G})
env.tr = function(text, ...) return select('#', ...) > 0 and string.format(text, ...) or text end
env.g_game = {getLocalPlayer = function() return env.player end}
env.connect = function(_, events) for name, callback in pairs(events) do connected[name] = callback end end
env.ExtendedIds = {Loyalty = 154}
env.ProtocolGame = {registerExtendedJSONOpcode = function(id, callback) handlers[id] = callback end}
env.convertSkillPercent = function() return '50' end
env.comma_value = tostring
env.modules = {}

local function read(path)
  local file = assert(io.open(path, 'rb'))
  local text = file:read('*a'):gsub('\r\n', '\n')
  file:close()
  return text
end
local function run(text, name, target)
  if setfenv then
    return setfenv(assert(loadstring(text, name)), target or env)()
  end
  return assert(load(text, name, 't', target or env))()
end
-- The functions of a module between two markers, so the real code is tested without its windows.
local function part(path, first, last)
  local text = read(path)
  local from = assert(text:find(first, 1, true), first)
  return text:sub(from, assert(text:find(last, from, true), last) - 1)
end

run(read('modules/gamelib/loyalty.lua'), 'loyalty')
local Loyalty = env.Loyalty

local function newPlayer(value, base, loyalty)
  local player = {value = value, base = base, loyalty = loyalty or 0}
  function player:getSkillLevel() return self.value end
  function player:getSkillBaseLevel() return self.base end
  function player:getSkillLoyalty() return self.loyalty end
  function player:getSkillLevelPercent() return 5000 end
  function player:getMagicLevel() return self.value end
  function player:getBaseMagicLevel() return self.base end
  function player:getMagicLoyalty() return self.loyalty end
  function player:getMagicLevelPercent() return 5000 end
  function player:getId() return self.id or 1 end
  function player:setLoyalty(magic, skills) self.loyalty = magic; self.skills = skills end
  return player
end

local function newWidget()
  local widget = {children = {}}
  function widget:getChildById(id) return self:recursiveGetChildById(id) end
  function widget:recursiveGetChildById(id)
    self.children[id] = self.children[id] or newWidget()
    return self.children[id]
  end
  function widget:setText(text) self.text = tostring(text) end
  function widget:setColor(color) self.color = color end
  function widget:setTooltip(text) self.tooltip = text end
  function widget:removeTooltip() self.tooltip = nil end
  function widget:getPercent() return 50 end
  function widget:setPercent() end
  function widget:hide() end
  function widget:show() end
  return widget
end

-- The three screens with their own code.
env.skillsWindow = newWidget()
run(part('modules/game_skills/skills.lua', 'function setSkillBase(', '\nfunction setSkillValue('), 'skills base')
env.setSkillValue = function(id, value) env.skillsWindow:recursiveGetChildById(id):getChildById('value'):setText(value) end
env.setSkillPercent = function() end
run(part('modules/game_skills/skills.lua', 'function onMagicLevelChange(', '\nfunction onLoyaltyChange('), 'skills')
local side = {magic = env.onMagicLevelChange, skill = env.onSkillChange, base = env.setSkillBase}

local top = {}
for _, id in ipairs({'Magic', 'Fist', 'Club', 'Sword', 'Axe', 'Distance', 'Shielding', 'Fishing'}) do
  top[id] = {progress = newWidget(), level = newWidget()}
end
local topEnv = setmetatable({topBar = {skills = top}}, {__index = env})
topEnv.setSkillValue = function(id, value) top[id].level:setText(value) end
topEnv.setSkillPercent = function() end
run(part('modules/game_topbar/topbar.lua', 'function setSkillBase(', '\nfunction canUseManaShield('), 'topbar', topEnv)

env.Character = {}
run(part('mods/game_cyclopedia/classes/character.lua', 'local function describeWithProgress(', '\nfunction Character.onCyclopediaBaseInformation('), 'cyclopedia')

local green, red, grey = '#44ad25', '#c00000', '#bbbbbb'
local cases = {
  -- value, base, loyalty, tooltip, color
  {105, 100, 2, '105 = 100 (+2 Loyalty) +3', green},
  {102, 100, 2, '102 = 100 (+2 Loyalty)', grey},
  {99, 100, 2, '99 = 100 (+2 Loyalty) -3', red},
  {100, 100, 2, '100 = 100 (+2 Loyalty) -2', red},
  {103, 100, 0, '103 = 100 +3', green},
  {97, 100, 0, '100 -3', red},
  {100, 100, 0, '', grey},
  {1, 0, 1, '1 = 0 (+1 Loyalty)', grey},
}
for _, case in ipairs(cases) do
  local value, base, loyalty, tooltip, color = (unpack or table.unpack)(case)
  local player = newPlayer(value, base, loyalty)
  env.player = player
  local expected = (tooltip ~= '' and tooltip .. '\n' or '') .. 'You have 50 percent to go'

  env.setSkillBase = side.base
  side.skill(player, 2, value, 5000)
  side.magic(player, value, 5000)
  for _, id in ipairs({'skillId2', 'magiclevel'}) do
    local widget = env.skillsWindow:recursiveGetChildById(id)
    assert(widget:getChildById('value').text == tostring(value), id .. ' shows ' .. widget:getChildById('value').text)
    assert(widget.tooltip == expected, id .. ': ' .. widget.tooltip)
    assert(widget:getChildById('value').color == color, id .. ' color')
  end

  topEnv.onSkillChange(player, 2, value, 5000)
  topEnv.onMagicLevelChange(player, value, 5000)
  for _, id in ipairs({'Sword', 'Magic'}) do
    assert(top[id].level.text == tostring(value) and top[id].level.color == color, id .. ' ' .. top[id].level.text)
    assert(top[id].progress.tooltip == expected, id .. ': ' .. top[id].progress.tooltip)
  end

  for _, get in ipairs({function() return env.Character.getSkillValue(player, 2) end, function() return env.Character.getMagicSkillValue(player) end}) do
    local shown, text, shownColor = get()
    assert(shown == value and text == expected and shownColor == color, 'cyclopedia: ' .. text)
  end
end

-- Only the details change: the top bar explains the same total again.
local player = newPlayer(105, 100, 0)
env.Skill = {Fist = 0, Fishing = 6}
topEnv.onLoyaltyChange(player)
assert(top.Sword.progress.tooltip:find('105 = 100 +5', 1, true))
player.loyalty = 2
topEnv.onLoyaltyChange(player)
assert(top.Sword.progress.tooltip:find('105 = 100 (+2 Loyalty) +3', 1, true))

-- The bonus ends with the level at zero: the old explanation goes away.
player = newPlayer(1, 0, 1)
topEnv.onLoyaltyChange(player)
assert(top.Sword.progress.tooltip:find('1 = 0 (+1 Loyalty)', 1, true))
player.value, player.loyalty = 0, 0
topEnv.onLoyaltyChange(player)
assert(top.Sword.progress.tooltip == 'You have 50 percent to go' and top.Sword.level.color == grey)

-- Channel: silent until the offer, then one answer and the details.
local protocol = {sendExtendedOpcode = function(_, id, text) sent[#sent + 1] = id .. ':' .. text end}
local function details(change)
  local data = {v = 1, on = true, points = 720, percent = 10, title = 'Warden', nextTitle = 'Squire', nextTitlePoints = 1000,
    nextPercent = 15, nextPercentPoints = 1080, magic = 2, skills = {1, 2, 3, 4, 5, 6, 7}}
  for key, value in pairs(change or {}) do data[key] = value end
  return data
end
env.player = newPlayer(0, 0)
assert(#sent == 0 and Loyalty.get() == nil)
handlers[154](protocol, 154, {v = 1, offer = true})
assert(#sent == 1 and sent[1] == '154:1' and Loyalty.get() == nil)
handlers[154](protocol, 154, {v = 2, offer = true})
handlers[154](protocol, 154, {v = 1, offer = 0})
handlers[154](protocol, 154, {v = 1, offer = 'false'})
assert(#sent == 1)
handlers[154](protocol, 154, details())
assert(Loyalty.get().points == 720 and env.player.loyalty == 2 and env.player.skills[7] == 7)
assert(Loyalty.describe(Loyalty.get()) == 'Loyalty title: Warden\nSkill bonus: 10%\nNext title: Squire in 280 points\nNext bonus: 15% in 360 points')

for _, bad in ipairs({
  {v = 3}, {on = 1}, {points = -1}, {points = 1.5}, {points = 4294967296}, {percent = 101}, {magic = 65536}, {title = 5},
  {title = string.rep('x', 33)}, {skills = {1, 2, 3}}, {skills = {1, 2, 3, 4, 5, 6, 7, 8}}, {skills = {1, 2, 3, 4, 5, 6, 'x'}}, {skills = 7},
  {skills = {1, nil, 3, 4, 5, 6, 7}}
}) do
  assert(Loyalty.parse(details(bad)) == nil)
  handlers[154](protocol, 154, details(bad))
  assert(Loyalty.get().points == 720)
end
handlers[154](protocol, 154, 'text')

-- Switched off while online, and nothing left for the next character.
handlers[154](protocol, 154, details({on = false, points = 0, magic = 0, skills = {0, 0, 0, 0, 0, 0, 0}}))
assert(Loyalty.get() == nil and env.player.loyalty == 0)
handlers[154](protocol, 154, details())
env.player = newPlayer(0, 0)
env.player.id = 2 -- the login of the first one was cancelled
assert(Loyalty.get() == nil)
env.player.id = 1
assert(Loyalty.get().points == 720)
connected.onGameEnd()
assert(Loyalty.get() == nil)

local last = details({nextTitle = '', nextTitlePoints = 0, nextPercent = 0, nextPercentPoints = 0, points = 7000, percent = 50, title = 'Enlightened'})
assert(Loyalty.describe(last) == 'Loyalty title: Enlightened\nSkill bonus: 50%\nYou have the highest title\nYou have the highest bonus')
print('loyalty levels and details ok')
