-- Account loyalty. The server applies the bonus and already includes it in every skill and
-- magic level it sends; the levels here are only the loyalty part, used to explain the total.
-- Channel ExtendedIds.Loyalty, see docs/loyalty.pt-BR.md in the server repository:
--   server -> client {"v":1,"offer":true}   only while the system is on
--   client -> server "1"
--   server -> client the details, again after every change

Loyalty = {
  Version = 1,
  SkillCount = 7 -- fist, club, sword, axe, distance, shielding, fishing
}

local info = nil
local owner = nil -- id of the character of info

local function isCount(value, max)
  return type(value) == 'number' and value >= 0 and value <= max and math.floor(value) == value
end

local function isTitle(value)
  return type(value) == 'string' and #value <= 32
end

-- The details when every field is present and inside its limits, otherwise nil.
function Loyalty.parse(data)
  if type(data) ~= 'table' or data.v ~= Loyalty.Version or type(data.on) ~= 'boolean' then
    return nil
  end
  if not (isCount(data.points, 4294967295) and isCount(data.percent, 100) and isCount(data.nextPercent, 100)
      and isCount(data.nextTitlePoints, 4294967295) and isCount(data.nextPercentPoints, 4294967295)
      and isCount(data.magic, 65535) and isTitle(data.title) and isTitle(data.nextTitle)) then
    return nil
  end
  if type(data.skills) ~= 'table' or #data.skills ~= Loyalty.SkillCount then
    return nil
  end
  -- By index: ipairs stops at a missing entry.
  for skill = 1, Loyalty.SkillCount do
    if not isCount(data.skills[skill], 65535) then
      return nil
    end
  end
  return data
end

-- Details of the current character, nil without them.
function Loyalty.get()
  local player = g_game.getLocalPlayer()
  return player and player:getId() == owner and info or nil
end

local function onDetails(protocol, opcode, data)
  if type(data) ~= 'table' or data.v ~= Loyalty.Version then
    return
  end
  if data.offer == true then
    protocol:sendExtendedOpcode(ExtendedIds.Loyalty, tostring(Loyalty.Version))
    return
  end

  local details = Loyalty.parse(data)
  local player = g_game.getLocalPlayer()
  if not details or not player then
    return
  end
  info = details.on and details or nil
  owner = player:getId()
  player:setLoyalty(details.magic, details.skills)
end

-- value: the level the server uses, with everything. baseValue: the trained level.
-- loyalty: the part of value that comes from loyalty. Returns tooltip and color; the tooltip
-- is empty when there is nothing to explain.
function Loyalty.describeLevel(value, baseValue, loyalty)
  loyalty = loyalty or 0
  local others = value - baseValue - loyalty
  local color = '#bbbbbb'
  if others > 0 then
    color = '#44ad25'
  elseif others < 0 then
    color = '#c00000'
  end

  if loyalty <= 0 then
    if others > 0 then
      return tr('%s = %s +%s', value, baseValue, others), color
    elseif others < 0 then
      return baseValue .. ' ' .. others, color
    end
    return '', color
  end

  local tooltip = tr('%s = %s (+%s Loyalty)', value, baseValue, loyalty)
  if others > 0 then
    tooltip = tooltip .. ' +' .. others
  elseif others < 0 then
    tooltip = tooltip .. ' ' .. others
  end
  return tooltip, color
end

-- Title, bonus and next goals, one per line.
function Loyalty.describe(details)
  local lines = {
    details.title ~= '' and tr('Loyalty title: %s', details.title) or tr('No loyalty title yet'),
    tr('Skill bonus: %s%%', details.percent)
  }
  if details.nextTitlePoints > details.points then
    table.insert(lines, tr('Next title: %s in %s points', details.nextTitle, details.nextTitlePoints - details.points))
  else
    table.insert(lines, tr('You have the highest title'))
  end
  if details.nextPercentPoints > details.points then
    table.insert(lines, tr('Next bonus: %s%% in %s points', details.nextPercent, details.nextPercentPoints - details.points))
  elseif details.percent > 0 then
    table.insert(lines, tr('You have the highest bonus'))
  end
  return table.concat(lines, '\n')
end

function Loyalty.reset()
  info = nil
  owner = nil
end

ProtocolGame.registerExtendedJSONOpcode(ExtendedIds.Loyalty, onDetails)
connect(g_game, { onGameEnd = Loyalty.reset })
