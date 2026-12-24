smartWalkDirs = {}
smartWalkDir = nil
wsadWalking = false
nextWalkDir = nil
lastWalkDir = nil
lastFinishedStep = 0
autoWalkEvent = nil
firstStep = true
walkLock = 0
walkEvent = nil
lastWalk = 0
lastTurn = 0
lastTurnDirection = 0
lastStop = 0
lastManualWalk = 0
autoFinishNextServerWalk = 0
turnKeys = {}
walkTeleportDelay = 0
walkStairsDelay = 0
walkFirstStepDelay = 50
walkTurnDelay = 0
walkCtrlTurnDelay = 0

local FastTurnRepeatDelay = 50

local data = {
  ["ctrlCheckBox"] = {"Ctrl"},
  ["shiftCheckBox"] = {"Shift"},
  ["altCheckBox"] = {"Alt", "Ctrl+Alt"}
}

local function migrateClassicWalkDefaults()
  if g_settings.getBoolean("astraClassicWalkDefaultsV1") then
    return
  end

  if g_settings.getNumber("walkTeleportDelay") == 200 then
    g_settings.set("walkTeleportDelay", 0)
  end

  if g_settings.getNumber("walkFirstStepDelay") == 200 then
    g_settings.set("walkFirstStepDelay", 50)
  end

  g_settings.set("astraClassicWalkDefaultsV1", true)
end

local function migrateDirectTurnWalk()
  if g_settings.getBoolean("astraDirectTurnWalkV1") then
    return
  end

  if g_settings.getNumber("walkTurnDelay") == 100 then
    g_settings.set("walkTurnDelay", 0)
  end

  g_settings.set("astraDirectTurnWalkV1", true)
end

local function migrateDirectWalkDefaults()
  if g_settings.getBoolean("astraDirectWalkDefaultsV2") then
    return
  end

  if g_settings.getBoolean("hotkeyDelayNative") then
    g_settings.set("hotkeyDelayNative", false)
  end

  if table.contains({80, 120, 200, 250}, g_settings.getNumber("hotkeyDelay")) then
    g_settings.set("hotkeyDelay", 50)
  end

  if table.contains({50, 100, 200}, g_settings.getNumber("walkTeleportDelay")) then
    g_settings.set("walkTeleportDelay", 0)
  end

  if table.contains({50, 100, 200}, g_settings.getNumber("walkStairsDelay")) then
    g_settings.set("walkStairsDelay", 0)
  end

  if table.contains({100, 200}, g_settings.getNumber("walkFirstStepDelay")) then
    g_settings.set("walkFirstStepDelay", 50)
  end

  if table.contains({10, 100}, g_settings.getNumber("walkTurnDelay")) then
    g_settings.set("walkTurnDelay", 0)
  end

  if table.contains({10, 150, 200}, g_settings.getNumber("walkCtrlTurnDelay")) then
    g_settings.set("walkCtrlTurnDelay", 0)
  end

  g_settings.set("astraDirectWalkDefaultsV2", true)
end

local function migrateSmoothWalkDefaults()
  if g_settings.getBoolean("astraSmoothWalkDefaultsV3") then
    return
  end

  if g_settings.getBoolean("astraDirectWalkDefaultsV2") and g_settings.getNumber("hotkeyDelay") == 5 then
    g_settings.set("hotkeyDelay", 50)
  end

  g_settings.set("astraSmoothWalkDefaultsV3", true)
end

local previousFocusHandler = nil

-- A step or a held key of one session must not move the next character.
function resetWalkState()
  removeEvent(autoWalkEvent)
  autoWalkEvent = nil
  removeEvent(walkEvent)
  walkEvent = nil
  walkLock = 0
  firstStep = true
  lastWalkDir = nil
  stopSmartWalk()
end

local function applyDirectWalkRuntimeOptions()
  local gameRootPanel = rootWidget and rootWidget:getChildById("gameRootPanel")
  if gameRootPanel then
    local delay = g_settings.getBoolean("hotkeyDelayNative") and 250 or math.max(0, g_settings.getNumber("hotkeyDelay"))
    gameRootPanel:setAutoRepeatDelay(delay)
  end

  g_game.setMaxPreWalkingSteps(1)
end

function setWalkDelayOption(key, value)
  value = math.max(0, tonumber(value) or 0)

  if key == 'walkTeleportDelay' then
    walkTeleportDelay = value
  elseif key == 'walkStairsDelay' then
    walkStairsDelay = value
  elseif key == 'walkTurnDelay' then
    walkTurnDelay = value
  elseif key == 'walkFirstStepDelay' then
    walkFirstStepDelay = value
  elseif key == 'walkCtrlTurnDelay' then
    walkCtrlTurnDelay = value
  end
end

function init()
  migrateClassicWalkDefaults()
  migrateDirectTurnWalk()
  migrateDirectWalkDefaults()
  migrateSmoothWalkDefaults()
  applyDirectWalkRuntimeOptions()

  connect(g_game, {
    onGameStart = rebindTurnKeys,
    onGameEnd = resetWalkState,
    onTeleport = onTeleport
  })
  connect(LocalPlayer, {
    onPositionChange = onPositionChange,
    onWalk = onWalk,
    onWalkFinish = onWalkFinish,
    onCancelWalk = onCancelWalk
  })

  local rootPanel = m_interface.getRootPanel()
  previousFocusHandler = rootPanel.onFocusChange
  rootPanel.onFocusChange = stopSmartWalk
  bindKeys()
  rebindTurnKeys()
end

function terminate()
  disconnect(g_game, {
    onGameStart = rebindTurnKeys,
    onGameEnd = resetWalkState,
    onTeleport = onTeleport
  })

  disconnect(LocalPlayer, {
    onPositionChange = onPositionChange,
    onWalk = onWalk,
    onWalkFinish = onWalkFinish,
    onCancelWalk = onCancelWalk
  })
  resetWalkState()
  local rootPanel = m_interface.getRootPanel()
  if rootPanel and rootPanel.onFocusChange == stopSmartWalk then
    rootPanel.onFocusChange = previousFocusHandler
  end
  previousFocusHandler = nil
  unbindKeys()
  unbindBoundTurnKeys()
  disableWSAD()

  local keybindNorthEast = KeyBind:getKeyBind("Movement", "Go North-East")
  local keybindNorthWest = KeyBind:getKeyBind("Movement", "Go North-West")
  local keybindSouthEast = KeyBind:getKeyBind("Movement", "Go South-East")
  local keybindSouthWest = KeyBind:getKeyBind("Movement", "Go South-West")
  keybindNorthEast:deactive()
  keybindNorthWest:deactive()
  keybindSouthEast:deactive()
  keybindSouthWest:deactive()
end

local boundTurnKeys = {}

function unbindBoundTurnKeys()
  for key in pairs(boundTurnKeys) do
    unbindTurnKey(key)
  end
  boundTurnKeys = {}
end

local TURN_ARROW_KEYS = {
  { 'Up', North },
  { 'Right', East },
  { 'Down', South },
  { 'Left', West },
  { 'NUp', North },
  { 'NRight', East },
  { 'NDown', South },
  { 'NLeft', West }
}

function rebindTurnKeys()
  unbindBoundTurnKeys()

  for box, modifiers in pairs(data) do
    local enabled = m_settings.getOption(box)
    if enabled == nil and box == "ctrlCheckBox" then
      enabled = true
    end

    if enabled then
      for _, modifier in ipairs(modifiers) do
        for _, arrow in ipairs(TURN_ARROW_KEYS) do
          local combo = modifier .. "+" .. arrow[1]
          bindTurnKey(combo, arrow[2])
        end
      end
    end
  end

  if KeyBinds and KeyBinds.Hotkeys and KeyBinds.Hotkeys["Movement"] then
    local movementMap = {
      ["Go North"] = North,
      ["Go South"] = South,
      ["Go East"] = East,
      ["Go West"] = West
    }
    for actionName, dir in pairs(movementMap) do
      local hotkeyData = KeyBinds.Hotkeys["Movement"][actionName]
      if hotkeyData then
        for _, key in ipairs({ hotkeyData.firstKey, hotkeyData.secondKey }) do
          if key and key ~= "" and not key:find("%+") then
            for box, modifiers in pairs(data) do
              local enabled = m_settings.getOption(box)
              if enabled == nil and box == "ctrlCheckBox" then
                enabled = true
              end
              if enabled then
                for _, modifier in ipairs(modifiers) do
                  local combo = modifier .. "+" .. key
                  bindTurnKey(combo, dir)
                end
              end
            end
          end
        end
      end
    end
  end
end

function updateTurnKey(direction, key, remove)
  local dirs = {
    ["Go North"] = North,
    ["Go South"] = South,
    ["Go East"] = East,
    ["Go West"] = West
  }

  if not dirs[direction] or not key or key == "" then
    return
  end

  for box, modifiers in pairs(data) do
    local mode = m_settings.getOption(box)
    if mode == nil and box == "ctrlCheckBox" then
      mode = true
    end
    for _, modifier in pairs(modifiers) do
      local combo = modifier .. "+" .. key
      if not mode or remove then
        unbindTurnKey(combo)
      else
        bindTurnKey(combo, dirs[direction])
      end
    end
  end
end

function configureRotateKeys(mode, enabled)
  rebindTurnKeys()
end

function bindKeys()
  bindWalkKey('Up', North)
  bindWalkKey('Right', East)
  bindWalkKey('Down', South)
  bindWalkKey('Left', West)

  bindWalkKey('NUp', North)
  bindWalkKey('NPgUp', NorthEast)
  bindWalkKey('NRight', East)
  bindWalkKey('NPgDown', SouthEast)
  bindWalkKey('NDown', South)
  bindWalkKey('NEnd', SouthWest)
  bindWalkKey('NLeft', West)
  bindWalkKey('NHome', NorthWest)
end

function unbindKeys()
  unbindWalkKey('Up', North)
  unbindWalkKey('Right', East)
  unbindWalkKey('Down', South)
  unbindWalkKey('Left', West)

  unbindWalkKey('NUp', North)
  unbindWalkKey('NPgUp', NorthEast)
  unbindWalkKey('NRight', East)
  unbindWalkKey('NPgDown', SouthEast)
  unbindWalkKey('NDown', South)
  unbindWalkKey('NEnd', SouthWest)
  unbindWalkKey('NLeft', West)
  unbindWalkKey('NHome', NorthWest)
end

function isEnableWSAD()
  return wsadWalking
end

function enableWSAD(force)
  if wsadWalking and not force then
    return
  end
  wsadWalking = true
  local player = g_game.getLocalPlayer()
  if player then
    player:lockWalk(100) -- 100 ms walk lock for all directions
  end

  g_keyboard.unbindKeyDown('Ctrl+S')

  local keybindEast = KeyBind:getKeyBind("Movement", "Go East")
  local keybindNorth = KeyBind:getKeyBind("Movement", "Go North")
  local keybindSouth = KeyBind:getKeyBind("Movement", "Go South")
  local keybindWest = KeyBind:getKeyBind("Movement", "Go West")
  keybindEast:active(m_interface.getRootPanel(), true)
  keybindNorth:active(m_interface.getRootPanel(), true)
  keybindSouth:active(m_interface.getRootPanel(), true)
  keybindWest:active(m_interface.getRootPanel(), true)

  local keybindNorthEast = KeyBind:getKeyBind("Movement", "Go North-East")
  local keybindNorthWest = KeyBind:getKeyBind("Movement", "Go North-West")
  local keybindSouthEast = KeyBind:getKeyBind("Movement", "Go South-East")
  local keybindSouthWest = KeyBind:getKeyBind("Movement", "Go South-West")
  keybindNorthEast:active(m_interface.getRootPanel())
  keybindNorthWest:active(m_interface.getRootPanel())
  keybindSouthEast:active(m_interface.getRootPanel())
  keybindSouthWest:active(m_interface.getRootPanel())
end

function disableWSAD()
  if not wsadWalking then
    return
  end

  wsadWalking = false
  g_keyboard.bindKeyDown('Ctrl+S', modules.game_skills.toggle)

  local keybindEast = KeyBind:getKeyBind("Movement", "Go East")
  local keybindNorth = KeyBind:getKeyBind("Movement", "Go North")
  local keybindSouth = KeyBind:getKeyBind("Movement", "Go South")
  local keybindWest = KeyBind:getKeyBind("Movement", "Go West")

  keybindEast:deactive()
  keybindNorth:deactive()
  keybindSouth:deactive()
  keybindWest:deactive()

  local keybindNorthEast = KeyBind:getKeyBind("Movement", "Go North-East")
  local keybindNorthWest = KeyBind:getKeyBind("Movement", "Go North-West")
  local keybindSouthEast = KeyBind:getKeyBind("Movement", "Go South-East")
  local keybindSouthWest = KeyBind:getKeyBind("Movement", "Go South-West")
  keybindNorthEast:deactive()
  keybindNorthWest:deactive()
  keybindSouthEast:deactive()
  keybindSouthWest:deactive()
end

function bindWalkKey(key, dir)
  if dir == NorthEast or dir == SouthEast or dir == NorthWest or dir == SouthWest then
    g_ui.addDiagonalKey(getKeyCode(key))
  end

  local gameRootPanel = m_interface.getRootPanel()
  g_keyboard.bindKeyDown(key, function()
    if g_keyboard.getModifiers() ~= KeyboardNoModifier then
      return
    end
    changeWalkDir(dir)
  end, gameRootPanel, true)

  g_keyboard.bindKeyUp(key, function()
    changeWalkDir(dir, true)
  end, gameRootPanel, true)

  g_keyboard.bindKeyPress(key, function(c, k, ticks)
    if g_keyboard.getModifiers() == KeyboardNoModifier then
      smartWalk(dir, ticks)
    end
  end, gameRootPanel)
end

function unbindWalkKey(key)
  if g_ui.isDiagonalKey(getKeyCode(key)) then
    g_ui.removeDiagonalKey(getKeyCode(key))
  end
  local gameRootPanel = m_interface.getRootPanel()
  g_keyboard.unbindKeyDown(key, gameRootPanel)
  g_keyboard.unbindKeyUp(key, gameRootPanel)
  g_keyboard.unbindKeyPress(key, gameRootPanel)
end

function bindTurnKey(key, dir)
  unbindTurnKey(key)

  local gameRootPanel = m_interface.getRootPanel()
  local handlers = {
    down = function()
      turn(dir, false)
      return false
    end,
    press = function()
      turn(dir, true)
      return false
    end,
    up = function()
      local player = g_game.getLocalPlayer()
      if player then
        local ctrlTurnDelay = g_settings.getNumber("walkCtrlTurnDelay")
        if ctrlTurnDelay > 0 then
          player:lockWalk(ctrlTurnDelay)
        end
      end
      stopSmartWalk()
      return false
    end
  }

  boundTurnKeys[key] = handlers
  turnKeys[key] = dir

  g_keyboard.bindKeyDown(key, handlers.down, gameRootPanel)
  g_keyboard.bindKeyPress(key, handlers.press, gameRootPanel)
  g_keyboard.bindKeyUp(key, handlers.up, gameRootPanel)
end

function unbindTurnKey(key)
  local handlers = boundTurnKeys[key]
  if not handlers then
    return
  end

  boundTurnKeys[key] = nil
  turnKeys[key] = nil

  local gameRootPanel = m_interface.getRootPanel()
  g_keyboard.unbindKeyDown(key, handlers.down, gameRootPanel)
  g_keyboard.unbindKeyPress(key, handlers.press, gameRootPanel)
  g_keyboard.unbindKeyUp(key, handlers.up, gameRootPanel)
end

function stopSmartWalk()
  smartWalkDirs = {}
  smartWalkDir = nil
  nextWalkDir = nil
  g_game.cancelWalkQueue()
end

function changeWalkDir(dir, pop)
  while table.removevalue(smartWalkDirs, dir) do end
  if pop then
    if #smartWalkDirs == 0 then
      stopSmartWalk()
      return
    end
  else
    table.insert(smartWalkDirs, 1, dir)
  end

  smartWalkDir = smartWalkDirs[1]
  if m_settings.getOption("smartWalk") and #smartWalkDirs > 1 then
    for _,d in pairs(smartWalkDirs) do
      if (smartWalkDir == North and d == West) or (smartWalkDir == West and d == North) then
        smartWalkDir = NorthWest
        break
      elseif (smartWalkDir == North and d == East) or (smartWalkDir == East and d == North) then
        smartWalkDir = NorthEast
        break
      elseif (smartWalkDir == South and d == West) or (smartWalkDir == West and d == South) then
        smartWalkDir = SouthWest
        break
      elseif (smartWalkDir == South and d == East) or (smartWalkDir == East and d == South) then
        smartWalkDir = SouthEast
        break
      end
    end
  end

  nextWalkDir = smartWalkDir
  g_game.cancelWalkQueue()
end

function smartWalk(dir, ticks)
  removeEvent(walkEvent)
  walkEvent = nil

  if g_keyboard.getModifiers() == KeyboardNoModifier then
    return walk(smartWalkDir or dir, ticks)
  end

  return true
end

function canChangeFloorDown(pos)
  pos.z = pos.z + 1
  toTile = g_map.getTile(pos)
  return toTile and toTile:hasElevation(3)
end

function canChangeFloorUp(pos)
  pos.z = math.max(0, pos.z - 1)
  toTile = g_map.getTile(pos)
  return toTile and toTile:isWalkable()
end

function onPositionChange(player, newPos, oldPos)
end

function onWalk(player, newPos, oldPos)
  if autoFinishNextServerWalk + 200 > g_clock.millis() then
    player:finishServerWalking()
  end
end

function onTeleport(player, newPos, oldPos)
  if not newPos or not oldPos then
    return
  end
  local delay = 0
  if math.abs(newPos.x - oldPos.x) >= 3 or math.abs(newPos.y - oldPos.y) >= 3 or math.abs(newPos.z - oldPos.z) >= 2 then
    delay = g_settings.getNumber("walkTeleportDelay")
  else
    delay = g_settings.getNumber("walkStairsDelay")
  end

  walkLock = delay > 0 and g_clock.millis() + delay or 0

  nextWalkDir = nil
  g_game.cancelWalkQueue()
end

function onWalkFinish(player)
  lastFinishedStep = g_clock.millis()
  if nextWalkDir ~= nil then
    removeEvent(autoWalkEvent)
    autoWalkEvent = addEvent(function() if nextWalkDir ~= nil then walk(nextWalkDir, 0) end end, false)
  end
end

function onCancelWalk(player)
  nextWalkDir = nil
  g_game.cancelWalkQueue()
  player:lockWalk(50)
end

function walk(dir, ticks)
  ticks = ticks or 0
  local player = g_game.getLocalPlayer()
  local now = g_clock.millis()
  lastManualWalk = now

  if not player or g_game.isDead() or player:isDead() then
    return false
  end

  if player:isWalkLocked() then
    nextWalkDir = nil
    return false
  end

  if now <= walkLock then
    nextWalkDir = nil
    return false
  end

  if firstStep and lastWalkDir == dir and now < lastWalk + g_settings.getNumber("walkFirstStepDelay") then
    firstStep = false
    walkLock = lastWalk + g_settings.getNumber("walkFirstStepDelay")
    return false
  end

  local firstStepDelay = g_settings.getNumber("walkFirstStepDelay")
  firstStep = not player:isWalking() and lastFinishedStep + firstStepDelay < now and walkLock + firstStepDelay < now

  removeEvent(autoWalkEvent)
  autoWalkEvent = nil

  if not g_game.walk(dir, true) then
    if player:isWalking() or player:isPreWalking() or player:isServerWalking() then
      nextWalkDir = dir
    else
      nextWalkDir = nil
    end
    return false
  end

  nextWalkDir = nil

  local turnDelay = g_settings.getNumber("walkTurnDelay")
  if turnDelay > 0 and not firstStep and lastWalkDir ~= dir then
    walkLock = now + turnDelay
  end

  lastWalkDir = dir
  lastWalk = now

  return true
end

function turn(dir, repeated)
  local player = g_game.getLocalPlayer()
  if not player then
    return
  end

  removeEvent(walkEvent)
  walkEvent = nil

  nextWalkDir = nil
  stopSmartWalk()

  if player:isWalking() and player:getWalkDirection() == dir and not player:isServerWalking() then
    return
  end

  if not repeated or lastTurn + FastTurnRepeatDelay < g_clock.millis() then
    g_game.turn(dir)

    lastTurn = g_clock.millis()
    lastTurnDirection = dir

    local ctrlTurnDelay = g_settings.getNumber("walkCtrlTurnDelay")
    if ctrlTurnDelay > 0 then
      player:lockWalk(ctrlTurnDelay)
    end
  end
end

function checkTurn()
  for keys, direction in pairs(turnKeys) do
    if g_keyboard.areKeysPressed(keys) then
      turn(direction, false)
    end
  end
end

function isBlockWalk()
return (not rootWidget:getChildById("gameRootPanel"):isFocused() or m_interface.isPanelFocused())
end
