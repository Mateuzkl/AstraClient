ui = nil
updateEvent = nil

local keybindShowPing = KeyBind:getKeyBind("UI", "Show/hide FPS / Lag indicator")

function init()
  ui = g_ui.loadUI('stats', m_interface.getMapPanel())
  if g_app.isMobile() and g_platform.isBrowser() then
    ui:hide()
  end

  keybindShowPing:active(gameRootPanel)

  setPingVisible(m_settings.getOption("showPing"))
  setFpsVisible(m_settings.getOption("showFps"))

  -- Hidden panels do no work; showing one refreshes it at once. The signal also
  -- fires when a parent hides, so it covers every way of showing the panel.
  ui.onVisibilityChange = function(_, visible)
    if visible then
      update()
    else
      stopUpdates()
    end
  end
  if not ui:isHidden() then
    update()
  end
end

function terminate()
  keybindShowPing:deactive()
  stopUpdates()
  if ui then
    ui.onVisibilityChange = nil
    if not ui:isDestroyed() then
      ui:destroy()
    end
    ui = nil
  end
end

function stopUpdates()
  removeEvent(updateEvent)
  updateEvent = nil
end

function setPingVisible(visible)
  if not ui then return end
  ui.ping:setVisible(visible)
  ui.imagePing:setVisible(visible)
end

function setFpsVisible(visible)
  if not ui then return end
  ui.fps:setVisible(visible)
end

function update()
  stopUpdates()
  if not ui or ui:isHidden() then return end
  updateEvent = scheduleEvent(update, 500)

  local text = g_app.getFps() .. ' fps'
  ui.fps:setText(text)

  local ping = g_game.getPing()

  ui.worldName:setText(g_game.getWorldName())

  text = 'Ping: '
  if ping < 0 then
    text = "??"
    ui.imagePing:setImageSource('/images/latency/latency-medium')
  else
    if ping >= 500 then
      text = "High lag (".. ping .." ms)"
      ui.imagePing:setImageSource('/images/latency/latency-high')
    elseif ping >= 250 then
      text = "Medium lag (".. ping .." ms)"
      ui.imagePing:setImageSource('/images/latency/latency-medium')
    else
      text = "Low lag (".. ping .." ms)"
      ui.imagePing:setImageSource('/images/latency/latency-low')
    end
  end

  local player = g_game.getLocalPlayer()
  if player and player:getGroupType() >= 4 and player:getGroupType() <= 6 then
    local spectators = g_map.getSpectators(player:getPosition(), false)
    local playerCount = 0
    local monsterCount = 0
    local npcCount = 0
    for _, spec in pairs(spectators) do
      if spec:isPlayer() and spec ~= player then
        playerCount = playerCount + 1
      elseif spec:isMonster() and spec ~= player then
        monsterCount = monsterCount + 1
      elseif spec:isNpc() and spec ~= player then
        npcCount = npcCount + 1
      end
    end

    text = tr("%s\nPlayers: %s", text, playerCount)
    text = tr("%s\nMonsters: %s", text, monsterCount)
    text = tr("%s\nNPcs: %s", text, npcCount)
  end

  if g_game.isRecord() then
    if g_game.getCamViewerSpeed() == 0 then
      text = tr("%s\nRecord Speed: Paused", text)
    else
      text = tr("%s\nRecord Speed: %s%%", text, 100 + (100 - (100 * g_game.getCamViewerSpeed())))
    end

    local duration = math.floor(g_game.getRecordDuration() / 1000) -- segundos
    local hours = math.floor(duration / 3600)
    local minutes = math.floor((duration % 3600) / 60)
    local seconds = duration % 60

    local currentDuration = math.floor(g_game.getRecordCurrentFrame() / 1000) -- segundos
    local currentHours = math.floor(currentDuration / 3600)
    local currentMinutes = math.floor((currentDuration % 3600) / 60)
    local currentSeconds = currentDuration % 60

    text = tr("%s\n%02d:%02d:%02d/%02d:%02d:%02d", text, currentHours, currentMinutes, currentSeconds, hours, minutes, seconds)
  end

  ui.ping:setText(text)
end

function show()
  if g_app.isMobile() and g_platform.isBrowser() then
    if ui then ui:setVisible(false) end
    return
  end
  if not ui then return end
  if ui:isHidden() then
    ui:setVisible(true)
  else
    ui:setVisible(false)
  end
end

function hide()
  if ui then ui:setVisible(false) end
end
