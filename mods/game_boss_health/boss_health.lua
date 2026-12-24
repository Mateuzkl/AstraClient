local bossUIHealth = nil
local countdownEvent = nil
local hideEvent = nil
local g_timer = 0

-- The countdown and the delayed hide are independent: each owns its event, so
-- ending one never leaves the other running.
local function stopCountdown()
  removeEvent(countdownEvent)
  countdownEvent = nil
  g_timer = 0
end

local function cancelHide()
  removeEvent(hideEvent)
  hideEvent = nil
end

function init()
  bossUIHealth = g_ui.displayUI('boss_health')
  bossUIHealth:hide()

  connect(g_game, {
    onMonsterHealth = onMonsterHealth,
    onMonsterHealthHide = onMonsterHealthHide,
    onGameStart = hide,
    onGameEnd = hide
  })
end

function terminate()
  stopCountdown()
  cancelHide()

  if bossUIHealth then
      bossUIHealth:destroy()
      bossUIHealth = nil
  end

  disconnect(g_game, {
    onMonsterHealth = onMonsterHealth,
    onMonsterHealthHide = onMonsterHealthHide,
    onGameStart = hide,
    onGameEnd = hide
  })
end

function toggle()
  if bossUIHealth:isVisible() then
      bossUIHealth:hide()
  else
      bossUIHealth:show()
  end
end

function show()
  bossUIHealth:show()
end

function hide()
  bossUIHealth:hide()
  stopCountdown()
  cancelHide()
end

local function updateTimeLabel()
  local text = g_timer > 0 and os.date("%M:%S", g_timer) or ""
  bossUIHealth:recursiveGetChildById('timeLabel'):setText(text)
end

function decrementBossHealth()
  g_timer = math.max(0, g_timer - 1)
  updateTimeLabel()
  -- The bar stays until the server hides it; only the clock ends here.
  if g_timer <= 0 then
    stopCountdown()
  end
end

function onMonsterHealth(monsterId, health, maxhealth, timer)
  local monster = g_things.getMonsterList()[monsterId]
  stopCountdown()
  cancelHide()

  if not monster then return end
  show()

  bossUIHealth:recursiveGetChildById('nameLabel'):setText(string.capitalize(monster[1]))
  bossUIHealth:recursiveGetChildById("outfit"):setOutfit({type = monster[2], auxType = monster[3], head = monster[4], body = monster[5], legs = monster[6], feet = monster[7], addons = monster[8]})

  local percent = health / maxhealth * 100
  bossUIHealth:recursiveGetChildById('monsterLife'):setPercent(percent)
  bossUIHealth:recursiveGetChildById('healthLabel'):setText(string.format("%.2f%%", percent))

  g_timer = math.max(0, tonumber(timer) or 0)
  updateTimeLabel()
  if g_timer > 0 then
    countdownEvent = cycleEvent(decrementBossHealth, 1000)
  end
end

function onMonsterHealthHide()
  stopCountdown()
  cancelHide()
  hideEvent = scheduleEvent(hide, 5000)
end
