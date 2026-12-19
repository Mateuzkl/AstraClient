-- Astra Web Mobile v4 — Dedicated Touch HUD, Compact Vitals, Collapsible Hunting Analyser,
-- Top-Right Toolbar + Equipment/Containers Sync, Left Utility/Stance Cluster, Right Combat Row,
-- Floating Chat Feed & Scrollable Mobile Settings.
-- Preserves Desktop & Native Mobile paths completely (only activates full v4 layout on mobile browser).

local overlay
local mobileVitalsHud
local mobileTargetBar
local mobileTopRightBar
local mobileMenuPanel
local mobileAnalyserPanel
local leftQuickCluster
local rightAuxCol
local rightCombatRow
local mobileChatFeed
local settingsDrawer

local touchStart = 0
local updateCursorEvent
local initScaleEvent
local resizeScaleEvent
local statusTickerEvent

local leftClusterPage = 1 -- 1 = Utilities, 2 = Combat Stances
local actionMode = nil -- nil | 'look' | 'use'
local lastUseTapMs = 0
local analyserVisible = true
local analyserCollapsed = false
local equipOpen = true
local joystickSide = 'left' -- 'left' | 'right'
local scaleMode = 'auto' -- 'auto' | 'compact' | 'large'
local showFpsInHud = false
local drawLightsEnabled = true
local lastPingMs = -1
local chatFeedEntries = {}
local chatUnreadCount = 0
local applyingScale = false
local lastAppliedScale = 0
local hudStarted = false
local activateMobileHud
local modalWatcherEvent
local mobileModalBackdrop
local mobileModalBar
local activeModalWindow
local lastModalBridgePayload = '0'
local lastModalStackKey = ''
local overlayHiddenForModal = false
local origWindowOnDragMove

local FEED_MAX_LINES = 4
local FEED_DURATION_MS = 12000

local function isMobileWeb()
  return g_app ~= nil and g_platform ~= nil and g_app.isMobile ~= nil and g_platform.isBrowser ~= nil
    and g_app.isMobile() and g_platform.isBrowser()
end

local function getBoolSetting(key, defaultVal)
  if g_settings.exists and g_settings.exists(key) then
    return g_settings.getBoolean(key)
  end
  return defaultVal == true
end

local function getStringSetting(key, defaultVal)
  if g_settings.exists and g_settings.exists(key) then
    local v = g_settings.getString(key)
    if v and v ~= '' then return v end
  end
  return defaultVal
end

local function getNumberSetting(key, defaultVal)
  if g_settings.exists and g_settings.exists(key) then
    return g_settings.getNumber(key)
  end
  return defaultVal
end

local function hideMobileHelperShortcutBar()
  if not isMobileWeb() then return end
  if _Helper and _Helper.Shortcut and _Helper.Shortcut.setVisible then
    pcall(function() _Helper.Shortcut.setVisible(false) end)
  end
  local root = g_ui.getRootWidget()
  if root then
    local sp = root:recursiveGetChildById('helperShortcutPanel')
    if sp then sp:hide() end
    local gs = root:recursiveGetChildById('game_stats')
    if gs then gs:hide() end
  end
end

local function clamp(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

local function formatCompactNumber(n)
  n = math.floor(tonumber(n) or 0)
  local sign = n < 0 and '-' or ''
  local a = math.abs(n)
  if a >= 10000000 then
    return string.format('%s%.1fM', sign, a / 1000000)
  elseif a >= 999500 then -- Would round up to 1000k.
    return string.format('%s%.2fM', sign, a / 1000000)
  elseif a >= 100000 then
    return string.format('%s%.0fk', sign, a / 1000)
  elseif a >= 10000 then
    return string.format('%s%.1fk', sign, a / 1000)
  end
  return tostring(n)
end

local function formatDurationHHMM(seconds)
  seconds = math.max(0, math.floor(tonumber(seconds) or 0))
  local h = math.floor(seconds / 3600)
  local m = math.floor((seconds % 3600) / 60)
  return string.format('%02d:%02dh', h, m)
end

local function callBrowserBridge(action, arg)
  if not isMobileWeb() then return end
  -- Communicates cleanly via window title pulse or dedicated command channel watched by profile-v4.js
  -- Wait: profile-v4.js registers a bridge via document.title marker only when needed,
  -- or even better, uses g_window.setTitle pulse that profile-v4.js intercepts immediately and restores!
  if g_window and g_window.setTitle then
    local payload = 'ASTRA_MOBILE_CMD:' .. tostring(action) .. (arg ~= nil and (':' .. tostring(arg)) or '')
    g_window.setTitle(payload)
    scheduleEvent(function()
      if g_window and g_window.setTitle then
        g_window.setTitle(g_game.isOnline() and 'Astra Client · Em jogo' or 'Astra Web Mobile')
      end
    end, 30)
  end
end

local function computeResponsiveScale()
  local size = g_window.getSize()
  if not size or size.width <= 0 or size.height <= 0 then
    return 1.0
  end
  -- Map 1 logical unit ~= 1 CSS px on standard phones (640..960 x 360..440) so touch buttons are ~40-44 CSS px,
  -- HUD clusters never collide, and joystick CSS size aligns 1:1 with leftQuickCluster margin!
  local dpr = (g_window.getDisplayDensity and g_window.getDisplayDensity()) or 1.0
  if dpr <= 0 then dpr = 1.0 end
  local cssW = size.width / dpr
  local cssH = size.height / dpr

  local mult = 1.0
  if scaleMode == 'compact' then
    mult = 0.88
  elseif scaleMode == 'large' then
    mult = 1.12
  elseif cssH >= 600 then
    -- Gently scale up on tablets (e.g. 1024x768) so touch controls stay comfortable
    mult = 1.20
  end

  local desired = dpr * mult
  -- Aim for a logical viewport of at least 620x350 so HUD clusters do not collide. The 0.85 floor keeps
  -- text readable on narrower screens (portrait), where the rotate hint covers the game.
  local maxByW = size.width / 620.0
  local maxByH = size.height / 350.0
  desired = math.min(desired, maxByW, maxByH)
  desired = clamp(math.floor(desired * 20 + 0.5) / 20, 0.85, 2.50)
  return desired
end

local function computeLogicalStickEdge(rh)
  local size = g_window.getSize()
  local dpr = (g_window.getDisplayDensity and g_window.getDisplayDensity()) or 1.0
  if dpr <= 0 then dpr = 1.0 end
  local cssH = (size and size.height > 0) and (size.height / dpr) or rh
  if cssH <= 0 then cssH = rh end
  local cssStickRight = clamp(cssH * 0.305, 100, 134) + 12
  return math.floor(cssStickRight * (rh / cssH) + 0.5)
end

local SETTINGS_CHIP_ROWS = {
  { width = 74, 'cfgZoomIn', 'cfgZoomAuto', 'cfgZoomOut' },
  { width = 112, 'cfgArcsOn', 'cfgArcsOff' },
  { width = 112, 'cfgJoyLeft', 'cfgJoyRight' },
  { width = 74, 'cfgScaleAuto', 'cfgScaleCompact', 'cfgScaleLarge' },
  { width = 74, 'cfgFps30', 'cfgFps45', 'cfgFps60' },
  { width = 112, 'cfgLights', 'cfgShowFps' },
  { width = 74, 'cfgWebFullscreen', 'cfgWebOptions', 'cfgWebDesktop' }
}

-- A row keeps 136 units for its label, the padding and the scroll bar.
local function fitSettingsChips(drawerWidth)
  for _, row in ipairs(SETTINGS_CHIP_ROWS) do
    local width = math.min(row.width, math.floor((drawerWidth - 136 - 5 * (#row - 1)) / #row))
    for _, id in ipairs(row) do
      local chip = settingsDrawer:recursiveGetChildById(id)
      if chip and chip:getWidth() ~= width then chip:setWidth(width) end
    end
  end
end

local function clampDrawersToViewport()
  local root = g_ui.getRootWidget()
  if not root then return end
  local rw = root:getWidth()
  local rh = root:getHeight()
  if rw <= 0 or rh <= 0 then return end

  if settingsDrawer and not settingsDrawer:isDestroyed() then
    local maxW = math.min(368, math.max(300, rw - 20))
    local maxH = math.min(296, math.max(210, rh - 20))
    settingsDrawer:setSize({ width = maxW, height = maxH })
    fitSettingsChips(maxW)
  end

  if mobileMenuPanel and not mobileMenuPanel:isDestroyed() then
    local maxH = math.min(248, math.max(150, rh - 52))
    mobileMenuPanel:setHeight(maxH)
  end

  local stickEdge = computeLogicalStickEdge(rh)
  if leftQuickCluster and not leftQuickCluster:isDestroyed() then
    if joystickSide == 'right' then
      leftQuickCluster:setMarginRight(stickEdge)
    else
      leftQuickCluster:setMarginLeft(stickEdge)
    end
  end

  if modules.game_interface and modules.game_interface.getBottomPanel then
    local bp = modules.game_interface.getBottomPanel()
    if bp and not bp:isDestroyed() then
      local leftM = (joystickSide == 'right') and 220 or stickEdge
      local rightM = (joystickSide == 'right') and stickEdge or 224
      local maxChatW = math.max(260, math.min(460, rw - leftM - rightM - 8))
      local maxChatH = math.max(120, math.min(156, rh - 180))
      bp:setMarginLeft(leftM)
      bp:setMarginBottom(92)
      bp:setSize({ width = maxChatW, height = maxChatH })
    end
  end
end

local IGNORED_MODAL_IDS = {
  gameRootPanel = true,
  background = true,
  mobileModalBackdrop = true,
  mobileModalBar = true,
  mobileMenuPanel = true,
  mobileSettingsDrawer = true,
  charactersWindow = true,
  enterGame = true,
  helperShortcutPanel = true,
  topMenu = true,
}

local function isWidgetInContainerOrActionBar(w)
  local cur = w
  while cur do
    local id = cur:getId() or ''
    if cur.mobileFloatingContainer or cur.containerWindow or id:match('^container%d+$') or id:match('^actionbar%.') then
      return true
    end
    cur = cur:getParent()
  end
  return false
end

local function clampOversizedModalPos(w, x, y)
  local root = g_ui.getRootWidget()
  if not root or not w or w:isDestroyed() then return x, y end
  local rw, rh = root:getWidth(), root:getHeight()
  local ww, wh = w:getWidth(), w:getHeight()
  local minX = math.min(0, rw - ww)
  local maxX = math.max(0, rw - ww)
  local minY = math.min(0, rh - wh)
  local maxY = math.max(0, rh - wh)
  return math.floor(clamp(x, minX, maxX)), math.floor(clamp(y, minY, maxY))
end

local function installOversizedDragHook()
  if not UIWindow or origWindowOnDragMove then return end
  origWindowOnDragMove = UIWindow.onDragMove
  UIWindow.onDragMove = function(self, mousePos, mouseMoved)
    if isMobileWeb() and not self.static and self.movingReference and self:getParent() == g_ui.getRootWidget() then
      local root = g_ui.getRootWidget()
      if root and (self:getWidth() > root:getWidth() or self:getHeight() > root:getHeight()) then
        local nx, ny = clampOversizedModalPos(self, mousePos.x - self.movingReference.x, mousePos.y - self.movingReference.y)
        self:setPosition({ x = nx, y = ny })
        self.mobileModalUserPos = { x = nx, y = ny }
        return true
      end
    end
    return origWindowOnDragMove(self, mousePos, mouseMoved)
  end
end

local function uninstallOversizedDragHook()
  if origWindowOnDragMove and UIWindow then
    UIWindow.onDragMove = origWindowOnDragMove
    origWindowOnDragMove = nil
  end
end

local function isModalCandidate(w)
  if not w or w:isDestroyed() or not w:isVisible() then return false end
  if w == overlay or w == mobileModalBar then return false end
  local id = w:getId() or ''
  if IGNORED_MODAL_IDS[id] then return false end
  if w.mobileFloatingContainer or w.mobileFloatingPanel or w.containerWindow or w.mobileCharacterList then return false end
  local cls = w:getClassName()
  if cls ~= 'UIWindow' and cls ~= 'UIMiniWindow' and cls ~= 'UIMessageBox' then return false end
  local ww, wh = w:getWidth(), w:getHeight()
  if ww < 150 or wh < 80 then return false end
  -- Ignore full-screen transparent wrappers
  local root = g_ui.getRootWidget()
  if root and ww >= root:getWidth() and wh >= root:getHeight() and w:isPhantom() then
    return false
  end
  return true
end

local function findVisibleModalWindows()
  local list = {}
  if not g_game.isOnline() then return list end
  local root = g_ui.getRootWidget()
  if not root then return list end
  local children = root:getChildren()
  for i = 1, #children do
    local w = children[i]
    if isModalCandidate(w) then
      list[#list + 1] = w
    end
  end
  return list
end

local function findTopmostModalWindow()
  local list = findVisibleModalWindows()
  return list[#list]
end

local function raiseVisiblePopupsAboveModal()
  local root = g_ui.getRootWidget()
  if not root then return end
  for _, ch in ipairs(root:getChildren()) do
    if ch and not ch:isDestroyed() and ch:isVisible() then
      local cls = ch:getClassName()
      if cls == 'UIPopupMenu' or cls == 'UIComboBoxPopupMenu' or cls == 'UIToolTip' then
        ch:raise()
      end
    end
  end
end

local function closeActiveModal()
  local w = activeModalWindow
  if not w or w:isDestroyed() or not w:isVisible() then
    if mobileModalBar and not mobileModalBar:isDestroyed() then mobileModalBar:hide() end
    return
  end
  local id = w:getId() or ''
  if id == 'helperWindow' and modules.game_helper and modules.game_helper.hide then
    pcall(modules.game_helper.hide)
  elseif id == 'battlePassWindow' and modules.game_battlepass and modules.game_battlepass.BattlePass and modules.game_battlepass.BattlePass.hide then
    pcall(modules.game_battlepass.BattlePass.hide)
  elseif id == 'taskHuntWindow' and modules.game_task_hunt and modules.game_task_hunt.hide then
    pcall(modules.game_task_hunt.hide)
  elseif id == 'imbuingWindow' then
    local imb = (modules.game_imbuing and modules.game_imbuing.Imbuement) or (modules.game_tibia_imbui and modules.game_tibia_imbui.Imbuement)
    if imb and imb.close then pcall(imb.close) else w:hide() end
  elseif id == 'quicklootWindow' and modules.game_quickloot and modules.game_quickloot.hideQuickLoot then
    pcall(modules.game_quickloot.hideQuickLoot)
  elseif id == 'storeWindow' and modules.game_store and modules.game_store.requestCloseStore then
    pcall(modules.game_store.requestCloseStore)
  elseif id == 'preyWindow' and modules.game_prey and modules.game_prey.hide then
    pcall(modules.game_prey.hide, true)
  elseif id == 'huntingWindow' and modules.game_prey_hunting and modules.game_prey_hunting.hide then
    pcall(modules.game_prey_hunting.hide)
  elseif id == 'questLogWindow' and modules.game_questlog and modules.game_questlog.hide then
    pcall(modules.game_questlog.hide)
  elseif id == 'cyclopediaWindow' and modules.game_cyclopedia and modules.game_cyclopedia.toggle then
    pcall(modules.game_cyclopedia.toggle)
  elseif id == 'dailyrewardWindow' and modules.game_dailyreward and modules.game_dailyreward.closeDaily then
    pcall(modules.game_dailyreward.closeDaily, modules.game_dailyreward)
  elseif id == 'highscoresWindow' and modules.game_highscores and modules.game_highscores.hide then
    pcall(modules.game_highscores.hide)
  elseif id == 'compendiumWindow' and modules.game_compendium and modules.game_compendium.hide then
    pcall(modules.game_compendium.hide)
  elseif id == 'wheelWindow' and modules.game_wheel and modules.game_wheel.hide then
    pcall(modules.game_wheel.hide)
  elseif id == 'forgeWindow' and modules.game_forge and modules.game_forge.hideForge then
    pcall(modules.game_forge.hideForge)
  elseif w:getChildById('options') and w:getChildById('option') and modules.client_settings and modules.client_settings.closeOptions then
    pcall(modules.client_settings.closeOptions, modules.client_settings)
  elseif w.onEscape then
    pcall(w.onEscape, w)
  else
    local closeBtn = w:recursiveGetChildById('closeButton') or w:recursiveGetChildById('closeWindowButton')
      or w:recursiveGetChildById('closeBtn') or w:recursiveGetChildById('close')
      or w:recursiveGetChildById('cancelButton') or w:recursiveGetChildById('buttonCancel')
      or w:recursiveGetChildById('okButton') or w:recursiveGetChildById('buttonOk')
    if closeBtn and closeBtn.onClick then
      pcall(closeBtn.onClick, closeBtn)
    else
      w:hide()
    end
  end
  if g_client and g_client.setInputLockWidget then
    pcall(g_client.setInputLockWidget, nil)
  end
  if w and not w:isDestroyed() and w:isVisible() then
    w:hide()
  end
  scheduleEvent(function()
    if modules.client_mobile and modules.client_mobile.syncModalViewport then
      modules.client_mobile.syncModalViewport()
    end
  end, 30)
end

local function adaptModalForMobile(modal)
  if not isMobileWeb() or not modal or modal:isDestroyed() then return end
  local id = modal:getId() or ''

  -- Strip ONLY overhanging decorative leaf crests (margin-top <= -25, 0 children, empty UIWidget).
  -- NEVER touch real content panels that use small negative margins (e.g. Highscores filters -6, Blessings top panel)!
  if not modal.mobileCrestStripped then
    modal.mobileCrestStripped = true
    if modal:getMarginTop() < -20 then modal:setMarginTop(0) end
    if modal:getMarginLeft() < -20 then modal:setMarginLeft(0) end
    for _, child in ipairs(modal:getChildren()) do
      if child:isPhantom() and child:getMarginTop() <= -25 and child:getChildCount() == 0
          and child:getClassName() == 'UIWidget' and (child:getText() or '') == '' then
        child:setVisible(false)
      end
    end
  end

  -- Release input lock on Imbuements so the floating X Fechar pill stays 1-tap clickable
  if id == 'imbuingWindow' and g_client and g_client.setInputLockWidget then
    pcall(g_client.setInputLockWidget, nil)
  end
end

local function panActiveModal(dxFrac, dyFrac)
  local w = activeModalWindow
  local root = g_ui.getRootWidget()
  if not w or w:isDestroyed() or not w:isVisible() or not root then return end
  w:breakAnchors()
  local dx = math.floor(root:getWidth() * dxFrac)
  local dy = math.floor(root:getHeight() * dyFrac)
  local nx, ny = clampOversizedModalPos(w, w:getX() + dx, w:getY() + dy)
  w:setPosition({ x = nx, y = ny })
  w.mobileModalUserPos = { x = nx, y = ny }
end

local function getLiveScale()
  local size = g_window and g_window.getSize and g_window.getSize()
  local root = g_ui and g_ui.getRootWidget and g_ui.getRootWidget()
  if size and root and size.height > 0 and root:getHeight() > 0 then
    return size.height / root:getHeight()
  end
  return lastAppliedScale > 0 and lastAppliedScale or 1.0
end

local function applyLiveScale(targetScale)
  targetScale = math.max(1.0, targetScale) -- the engine never scales below this
  local live = getLiveScale()
  if math.abs(targetScale - live) <= 0.02 then
    lastAppliedScale = targetScale
    return false
  end
  applyingScale = true
  lastAppliedScale = targetScale
  g_app.scale(targetScale)
  applyingScale = false
  return true
end

local function computeModalStackSize(modals)
  local maxW, maxH = 0, 0
  local hasLarge = false
  for _, m in ipairs(modals) do
    if m and not m:isDestroyed() and m:isVisible() then
      local mw = m:getWidth() or 0
      local mh = m:getHeight() or 0
      if mw > maxW then maxW = mw end
      if mh > maxH then maxH = mh end
      if mw >= 460 or mh >= 340 then hasLarge = true end
    end
  end
  return maxW, maxH, hasLarge
end

-- Native touch events keep pinch coordinates in backing pixels while UI scale changes.
local helperPinchZoom=1
local helperPinchPoints={}
local helperPinch
local helperPinchReleaseEvent
local helperZoomResetButton
local function visiblePinchHelper()
  local root=g_ui.getRootWidget()
  local w=root and root:recursiveGetChildById('helperWindow')
  return w and not w:isDestroyed() and w:isVisible() and w or nil
end
local function backingTouchPoint(pos)
  local root=g_ui.getRootWidget()
  local size=g_window.getSize()
  local scale=g_app.getScale and g_app.getScale() or (root and size.height/math.max(1,root:getHeight()) or 1)
  return {x=pos.x*scale,y=pos.y*scale}
end
local function helperPinchDistance()
  local a,b=helperPinchPoints[MouseTouch],helperPinchPoints[MouseTouch2]
  if not a or not b then return nil end
  return math.sqrt((a.x-b.x)^2+(a.y-b.y)^2)
end
local function finishHelperPinch()
  removeEvent(helperPinchReleaseEvent);helperPinchReleaseEvent=nil
  local state=helperPinch;helperPinch=nil;helperPinchPoints={}
  if state then
    if state.shield and not state.shield:isDestroyed() then state.shield:ungrabMouse();state.shield:destroy() end
    if state.pressed and not state.pressed:isDestroyed() then state.pressed:setEnabled(true) end
    if state.window and not state.window:isDestroyed() then state.window.static=state.previousStatic end
  end
end
function resetHelperPinchZoom()
  finishHelperPinch()
  helperPinchZoom=1
  local w=visiblePinchHelper()
  if w then w.mobileModalUserPos=nil end
  syncModalViewport()
end
local function withHelperPinchZoom(scale,modals,size)
  for _,w in ipairs(modals or {}) do
    if w:getId()=='helperWindow' and w:isVisible() then
      -- Match the native scale ceiling; repeated out-of-range requests would keep resizing.
      local ceiling=math.max(2,math.min(math.floor(size.height/180),math.floor(size.width/280)))/2
      return math.min(ceiling,math.floor(scale*helperPinchZoom*20+0.5)/20)
    end
  end
  return scale
end
function onHelperPinchPress(pos,button)
  if not isMobileWeb() or not g_game.isOnline() then return end
  if button~=MouseTouch and button~=MouseTouch2 then return end
  if helperPinchReleaseEvent then finishHelperPinch() end -- The previous pinch must not close this one.
  local w=visiblePinchHelper()
  if not w then return end
  local r=w:getRect()
  if not helperPinch and (pos.x<r.x or pos.x>r.x+r.width or pos.y<r.y or pos.y>r.y+r.height) then return end
  helperPinchPoints[button]=backingTouchPoint(pos)
  local distance=helperPinchDistance()
  if not helperPinch and distance and distance>=24 then
    removeEvent(helperPinchReleaseEvent);helperPinchReleaseEvent=nil
    if modules.game_helper.closeMobileHealingPercentPicker then modules.game_helper.closeMobileHealingPercentPicker() end
    if modules.game_helper.HelperPotionPicker then modules.game_helper.HelperPotionPicker.close() end
    local pressed=g_ui.getPressedWidget(MouseLeftButton)
    if pressed and pressed~=w and pressed:isEnabled() then pressed:setEnabled(false) else pressed=nil end
    local shield=g_ui.createWidget('UIWidget',g_ui.getRootWidget())
    shield:addAnchor(AnchorTop,'parent',AnchorTop);shield:addAnchor(AnchorBottom,'parent',AnchorBottom)
    shield:addAnchor(AnchorLeft,'parent',AnchorLeft);shield:addAnchor(AnchorRight,'parent',AnchorRight)
    shield:setId('helperPinchShield')
    shield.onMousePress=function()return true end
    shield.onMouseRelease=function()return true end
    shield.onMouseMove=function()return true end
    shield:setFocusable(true);shield:raise();shield:focus();shield:grabMouse()
    helperPinch={startDistance=distance,startZoom=helperPinchZoom,shield=shield,pressed=pressed,lastUpdate=0,window=w,previousStatic=w.static}
    w.static=true
    if g_window.consumeTouchGesture then g_window.consumeTouchGesture() end
  end
end
function onHelperPinchMove(pos,moved,button)
  if not helperPinchPoints[button] then return end
  helperPinchPoints[button]=backingTouchPoint(pos)
  local state=helperPinch
  if not state then return end
  local distance=helperPinchDistance()
  if not distance then return end
  helperPinchZoom=math.max(1,math.min(1.5,state.startZoom*distance/state.startDistance))
  local now=g_clock.millis()
  if now-state.lastUpdate>=40 then
    state.lastUpdate=now
    local w=visiblePinchHelper()
    if w then w.mobileModalUserPos=nil end
    syncModalViewport()
  end
end
function onHelperPinchRelease(pos,button)
  if button~=MouseTouch and button~=MouseTouch2 then return end
  helperPinchPoints[button]=nil
  if helperPinch and not helperPinchPoints[MouseTouch] and not helperPinchPoints[MouseTouch2] then
    syncModalViewport()
    -- Let native mouse release/pressed-widget cleanup finish before unblocking controls.
    helperPinchReleaseEvent=scheduleEvent(finishHelperPinch,40)
  elseif not helperPinch and not helperPinchPoints[MouseTouch] and not helperPinchPoints[MouseTouch2] then
    helperPinchPoints={}
  end
end

local function computeModalFitScale(modals, baseScale)
  if not modals or #modals == 0 then return baseScale end
  local size = g_window.getSize()
  if not size or size.width <= 0 or size.height <= 0 then return baseScale end
  local mw, mh = computeModalStackSize(modals)
  if mw <= 0 or mh <= 0 then return baseScale end
  local baseW = size.width / baseScale
  local baseH = size.height / baseScale
  -- Only zoom out when the modal wouldn't fit cleanly with comfortable margins at gameplay scale
  if mw <= baseW - 36 and mh <= baseH - 36 then
    return withHelperPinchZoom(baseScale,modals,size)
  end
  local fitW = size.width / (mw + 180)
  local fitH = size.height / (mh + 40)
  local desired = math.min(baseScale, fitW, fitH)
  desired = clamp(math.floor(desired * 20 + 0.5) / 20, math.min(1.0, baseScale), baseScale)
  return withHelperPinchZoom(desired,modals,size)
end

local function updateModalBarAndPosition(modals)
  if not mobileModalBar or mobileModalBar:isDestroyed() then return end
  local root = g_ui.getRootWidget()
  local modal = modals and modals[#modals] or nil
  if not modal or modal:isDestroyed() or not modal:isVisible() or not root then
    lastModalStackKey = ''
    mobileModalBar:hide()
    if mobileModalBackdrop and not mobileModalBackdrop:isDestroyed() then
      mobileModalBackdrop:hide()
    end
    if overlayHiddenForModal and overlay and not overlay:isDestroyed() then
      overlayHiddenForModal = false
      if g_game.isOnline() then
        overlay:show()
        overlay:raise()
      end
    end
    return
  end

  local stackParts = {}
  for _, m in ipairs(modals) do
    adaptModalForMobile(m)
    stackParts[#stackParts + 1] = tostring(m)
  end
  local stackKey = table.concat(stackParts, '|')

  local rw, rh = root:getWidth(), root:getHeight()
  local maxW, maxH, hasLargeModal = computeModalStackSize(modals)
  local mw, mh = modal:getWidth(), modal:getHeight()
  local overW = mw > rw - 6
  local overH = mh > rh - 6

  local stackChanged = (stackKey ~= lastModalStackKey)
  lastModalStackKey = stackKey

  -- Dim background & hide gameplay HUD clutter when ANY large modal is open.
  -- IMPORTANT: Only raise backdrop/modals when the modal stack actually changes so ComboBox
  -- dropdowns, PopupMenus, and Tooltips opened inside a modal are NEVER buried on the 220ms tick!
  if hasLargeModal then
    if overlay and not overlay:isDestroyed() and overlay:isVisible() then
      overlay:hide()
      overlayHiddenForModal = true
    end
    if mobileModalBackdrop and not mobileModalBackdrop:isDestroyed() then
      local wasHidden = not mobileModalBackdrop:isVisible()
      if wasHidden then
        mobileModalBackdrop:show()
      end
      if stackChanged or wasHidden then
        mobileModalBackdrop:raise()
        for _, m in ipairs(modals) do
          if m and not m:isDestroyed() and m:isVisible() then
            m:raise()
          end
        end
      end
    end
  else
    if mobileModalBackdrop and not mobileModalBackdrop:isDestroyed() and mobileModalBackdrop:isVisible() then
      mobileModalBackdrop:hide()
    end
    if stackChanged then
      modal:raise()
    end
  end

  -- Keep every visible modal cleanly centered inside the proportionally scaled viewport
  for _, m in ipairs(modals) do
    if m and not m:isDestroyed() and m:isVisible() and not m.mobileModalUserPos then
      local w, h = m:getWidth(), m:getHeight()
      local oW = w > rw - 6
      local oH = h > rh - 6
      local tx = oW and math.min(4, math.max(rw - w, math.floor((rw - w) / 2))) or math.floor((rw - w) / 2)
      local ty = oH and 4 or math.max(6, math.floor((rh - h) / 2))
      if math.abs(m:getX() - tx) > 2 or math.abs(m:getY() - ty) > 2 then
        m:breakAnchors()
        m:setPosition({ x = tx, y = ty })
      end
    end
  end

  -- Scale X Fechar button cleanly when zoomed out so it always stays comfortable to tap with a thumb
  local closeBtn = mobileModalBar:getChildById('modalCloseBtn')
  if closeBtn then
    local zoomFactor = clamp(rh / 460.0, 1.0, 1.65)
    local bw = math.floor(66 * zoomFactor + 0.5)
    local bh = math.floor(26 * zoomFactor + 0.5)
    closeBtn:setSize({ width = bw, height = bh })
    mobileModalBar:setHeight(bh + 2)
  end

  local pinchHelper=visiblePinchHelper()
  if pinchHelper and not helperZoomResetButton then
    helperZoomResetButton=g_ui.createWidget('MobileV4ModalPanBtn',mobileModalBar)
    helperZoomResetButton:setText('100%')
    helperZoomResetButton:setWidth(52)
    helperZoomResetButton:setTooltip('Restaurar tamanho do Helper')
    helperZoomResetButton.onClick=resetHelperPinchZoom
    mobileModalBar:moveChildToIndex(helperZoomResetButton,mobileModalBar:getChildCount()-1)
  end
  if helperZoomResetButton then helperZoomResetButton:setVisible(pinchHelper~=nil and helperPinchZoom>1.02) end

  local pL = mobileModalBar:getChildById('modalPanLeft')
  local pR = mobileModalBar:getChildById('modalPanRight')
  local pU = mobileModalBar:getChildById('modalPanUp')
  local pD = mobileModalBar:getChildById('modalPanDown')
  if pL then pL:setVisible(overW) end
  if pR then pR:setVisible(overW) end
  if pU then pU:setVisible(overH) end
  if pD then pD:setVisible(overH) end

  local barWasHidden = not mobileModalBar:isVisible()
  mobileModalBar:show()
  if stackChanged or barWasHidden then
    mobileModalBar:raise()
  end
  raiseVisiblePopupsAboveModal()
end

function syncModalViewport()
  if not isMobileWeb() then return end
  local modals = findVisibleModalWindows()
  local modal = modals[#modals]
  local changed = (modal ~= activeModalWindow)
  if changed and activeModalWindow and not activeModalWindow:isDestroyed() then
    activeModalWindow.mobileModalUserPos = nil
  end
  activeModalWindow = modal

  local isOpen = (modal ~= nil)
  if isOpen then
    for _, m in ipairs(modals) do
      adaptModalForMobile(m)
    end
  end

  local nextPayload = '0'
  if isOpen then
    local maxW, maxH, hasLarge = computeModalStackSize(modals)
    if maxW > 0 and maxH > 0 then
      -- Reserve horizontal room for X Fechar pill + vertical breathing room so every modal fits 100% centered
      local padX = hasLarge and 180 or 48
      local padY = 40
      nextPayload = '1:' .. tostring(maxW + padX) .. 'x' .. tostring(maxH + padY)
    else
      nextPayload = '1'
    end
  end

  local payloadChanged = (nextPayload ~= lastModalBridgePayload)
  if payloadChanged then
    lastModalBridgePayload = nextPayload
    callBrowserBridge('modal', nextPayload)
    -- Wait for BrowserWindow::updateSize + GraphicalApplication::resize to settle before scaling
    scheduleEvent(function()
      if isMobileWeb() then
        local curModals = findVisibleModalWindows()
        local bScale = computeResponsiveScale()
        local tScale = (#curModals > 0) and computeModalFitScale(curModals, bScale) or bScale
        applyLiveScale(tScale)
        updateModalBarAndPosition(curModals)
        if #curModals == 0 and overlay and not overlay:isDestroyed() then
          clampDrawersToViewport()
          overlay:raise()
        end
      end
    end, 60)
    return
  end

  local baseScale = computeResponsiveScale()
  local targetScale = isOpen and computeModalFitScale(modals, baseScale) or baseScale
  if applyLiveScale(targetScale) then
    scheduleEvent(function()
      if isMobileWeb() then
        local curModals = findVisibleModalWindows()
        local bScale = computeResponsiveScale()
        local tScale = (#curModals > 0) and computeModalFitScale(curModals, bScale) or bScale
        applyLiveScale(tScale)
        updateModalBarAndPosition(curModals)
        if #curModals == 0 and overlay and not overlay:isDestroyed() then
          clampDrawersToViewport()
          overlay:raise()
        end
      end
    end, 60)
    return
  end

  if isOpen then
    updateModalBarAndPosition(modals)
  else
    updateModalBarAndPosition(nil)
    if changed and overlay and not overlay:isDestroyed() then
      clampDrawersToViewport()
      overlay:raise()
    end
  end
end

local function applyResponsiveScale()
  if not isMobileWeb() or applyingScale then return end
  applyingScale = true
  local baseScale = computeResponsiveScale()
  local modals = findVisibleModalWindows()
  local modal = modals[#modals]
  activeModalWindow = modal
  local target = math.max(1.0, modal and computeModalFitScale(modals, baseScale) or baseScale)
  local live = getLiveScale()
  if math.abs(target - live) > 0.02 then
    lastAppliedScale = target
    g_app.scale(target)
  end
  clampDrawersToViewport()
  if modules.client_entergame and CharacterList and CharacterList.fitMobileViewport then
    CharacterList.fitMobileViewport()
  end
  if modules.game_interface and modules.game_interface.updateSize then
    modules.game_interface.updateSize()
  end
  if modal then
    updateModalBarAndPosition(modals)
  elseif mobileModalBar and not mobileModalBar:isDestroyed() then
    mobileModalBar:hide()
  end
  applyingScale = false
end

local function hasOpenContainers()
  if not g_game.getContainers then return false end
  for _ in pairs(g_game.getContainers()) do
    return true
  end
  return false
end

local function updateTopRightDocking()
  if not isMobileWeb() then return end
  -- Containers float freely below the top-right bar on mobile web, so the bar stays rock-steady at right=4!
  local rightMargin = 4

  if modules.game_interface and modules.game_interface.syncMobileRightPanels then
    modules.game_interface.syncMobileRightPanels(false, equipOpen, rightMargin)
  end

  if mobileTopRightBar and not mobileTopRightBar:isDestroyed() then
    mobileTopRightBar:setMarginRight(rightMargin)
    local eqBtn = mobileTopRightBar:getChildById('topEquipToggle')
    if eqBtn then
      eqBtn:setChecked(equipOpen)
    end
    local lockBtn = mobileTopRightBar:getChildById('topLockBtn')
    if lockBtn and g_game.isSafeFight then
      local safe = g_game.isSafeFight()
      lockBtn:setChecked(not safe)
      lockBtn:setIcon(safe and '/images/game/mobile_v4/icon_lock_closed' or '/images/game/mobile_v4/icon_lock_open')
    end
  end

  if leftQuickCluster and not leftQuickCluster:isDestroyed() and leftClusterPage == 1 then
    local b4 = leftQuickCluster:getChildById('leftBtn4')
    if b4 then b4:setChecked(equipOpen) end
  end
end

local function applyJoystickSideLayout()
  if not isMobileWeb() then return end
  local isRight = (joystickSide == 'right')
  callBrowserBridge('joystick', joystickSide)

  if leftQuickCluster and not leftQuickCluster:isDestroyed() then
    local root = g_ui.getRootWidget()
    local rh = (root and root:getHeight() > 0) and root:getHeight() or 390
    local stickEdge = computeLogicalStickEdge(rh)
    leftQuickCluster:breakAnchors()
    leftQuickCluster:addAnchor(AnchorBottom, 'parent', AnchorBottom)
    leftQuickCluster:setMarginBottom(6)
    if isRight then
      leftQuickCluster:addAnchor(AnchorRight, 'parent', AnchorRight)
      leftQuickCluster:setMarginRight(stickEdge)
      leftQuickCluster:setMarginLeft(0)
    else
      leftQuickCluster:addAnchor(AnchorLeft, 'parent', AnchorLeft)
      leftQuickCluster:setMarginLeft(stickEdge)
      leftQuickCluster:setMarginRight(0)
    end
  end

  if rightCombatRow and not rightCombatRow:isDestroyed() then
    rightCombatRow:breakAnchors()
    rightCombatRow:addAnchor(AnchorBottom, 'parent', AnchorBottom)
    rightCombatRow:setMarginBottom(6)
    if isRight then
      rightCombatRow:addAnchor(AnchorLeft, 'parent', AnchorLeft)
      rightCombatRow:setMarginLeft(6)
      rightCombatRow:setMarginRight(0)
    else
      rightCombatRow:addAnchor(AnchorRight, 'parent', AnchorRight)
      rightCombatRow:setMarginRight(6)
      rightCombatRow:setMarginLeft(0)
    end
  end

  if rightAuxCol and not rightAuxCol:isDestroyed() then
    rightAuxCol:breakAnchors()
    rightAuxCol:addAnchor(AnchorBottom, 'parent', AnchorBottom)
    rightAuxCol:setMarginBottom(48)
    if isRight then
      rightAuxCol:addAnchor(AnchorLeft, 'parent', AnchorLeft)
      rightAuxCol:setMarginLeft(174)
      rightAuxCol:setMarginRight(0)
    else
      rightAuxCol:addAnchor(AnchorRight, 'parent', AnchorRight)
      rightAuxCol:setMarginRight(174)
      rightAuxCol:setMarginLeft(0)
    end
  end

  if modules.game_interface and modules.game_interface.setMobileActionBarSide then
    modules.game_interface.setMobileActionBarSide(isRight and 'left' or 'right')
  end
end

local function updateVitalsHud()
  if not mobileVitalsHud or mobileVitalsHud:isDestroyed() then return end
  local player = g_game.getLocalPlayer()
  if not player or not g_game.isOnline() then
    mobileVitalsHud:hide()
    return
  end
  if isMobileWeb() and not hudStarted and activateMobileHud then
    activateMobileHud()
  end
  mobileVitalsHud:show()

  local hp = math.max(0, player:getHealth() or 0)
  local maxHp = math.max(1, player:getMaxHealth() or 1)
  local mp = math.max(0, player:getMana() or 0)
  local maxMp = math.max(1, player:getMaxMana() or 1)
  local level = player:getLevel() or 1
  local lvlPct = clamp(player:getLevelPercent() or 0, 0, 100)

  local hpTrack = mobileVitalsHud:getChildById('hpTrack')
  local hpFill = mobileVitalsHud:recursiveGetChildById('hpFill')
  local hpText = mobileVitalsHud:getChildById('hpText')
  if hpTrack and hpFill then
    local innerW = math.max(1, hpTrack:getWidth() - 2)
    hpFill:setWidth(math.floor(innerW * clamp(hp / maxHp, 0, 1)))
  end
  if hpText then hpText:setText(formatCompactNumber(hp)) end

  local mpTrack = mobileVitalsHud:getChildById('mpTrack')
  local mpFill = mobileVitalsHud:recursiveGetChildById('mpFill')
  local mpText = mobileVitalsHud:getChildById('mpText')
  if mpTrack and mpFill then
    local innerW = math.max(1, mpTrack:getWidth() - 2)
    mpFill:setWidth(math.floor(innerW * clamp(mp / maxMp, 0, 1)))
  end
  if mpText then mpText:setText(formatCompactNumber(mp)) end

  local xpTrack = mobileVitalsHud:getChildById('xpTrack')
  local xpFill = mobileVitalsHud:recursiveGetChildById('xpFill')
  local levelText = mobileVitalsHud:getChildById('levelText')
  if xpTrack and xpFill then
    local innerW = math.max(1, xpTrack:getWidth() - 2)
    xpFill:setWidth(math.floor(innerW * (lvlPct / 100.0)))
  end
  if levelText then levelText:setText(tostring(level)) end

  local ping = (g_game.getPing and g_game.getPing()) or lastPingMs
  local pingIcon = mobileVitalsHud:getChildById('pingIcon')
  local pingText = mobileVitalsHud:getChildById('pingText')
  if ping and ping >= 0 then
    lastPingMs = ping
  end
  local p = lastPingMs
  if pingIcon then
    if p < 0 or p < 160 then
      pingIcon:setImageSource('/images/game/mobile_v4/icon_ping_good')
    elseif p < 320 then
      pingIcon:setImageSource('/images/game/mobile_v4/icon_ping_med')
    else
      pingIcon:setImageSource('/images/game/mobile_v4/icon_ping_bad')
    end
  end
  if pingText then
    local pStr = p >= 0 and (tostring(p) .. 'ms') or '--ms'
    if showFpsInHud and g_app.getFps then
      pStr = pStr .. '  ' .. tostring(g_app.getFps()) .. 'fps'
    end
    pingText:setText(pStr)
  end
end

local function updateTargetBar()
  if not mobileTargetBar or mobileTargetBar:isDestroyed() then return end
  local target = g_game.isOnline() and g_game.getAttackingCreature() or nil
  if rightCombatRow and not rightCombatRow:isDestroyed() then
    local atkBtn = rightCombatRow:getChildById('btnAttack')
    if atkBtn then atkBtn:setOn(target ~= nil) end
    local followBtn = rightCombatRow:getChildById('btnFollow')
    if followBtn then
      local following = (g_game.getFollowingCreature and g_game.getFollowingCreature() ~= nil)
        or (g_game.getChaseMode and g_game.getChaseMode() == ChaseOpponent)
      followBtn:setChecked(following)
    end
  end
  if not target then
    mobileTargetBar:hide()
    return
  end
  mobileTargetBar:show()
  local pct = clamp(target:getHealthPercent() or 0, 0, 100)
  local nameLbl = mobileTargetBar:getChildById('targetNameLabel')
  local pctLbl = mobileTargetBar:getChildById('targetPctLabel')
  local track = mobileTargetBar:getChildById('targetHpTrack')
  local fill = mobileTargetBar:recursiveGetChildById('targetHpFill')
  if nameLbl then nameLbl:setText(target:getName() or 'Target') end
  if pctLbl then pctLbl:setText(tostring(pct) .. '%') end
  if track and fill then
    local innerW = math.max(1, track:getWidth() - 2)
    fill:setWidth(math.floor(innerW * (pct / 100.0)))
  end
end

local function setAnalyserRow(rowId, keyText, valText, valColor)
  if not mobileAnalyserPanel or mobileAnalyserPanel:isDestroyed() then return end
  local row = mobileAnalyserPanel:recursiveGetChildById(rowId)
  if not row then return end
  local k = row:getChildById('rowKey')
  local v = row:getChildById('rowVal')
  if k then k:setText(keyText) end
  if v then
    v:setText(valText)
    if valColor then v:setColor(valColor) end
  end
end

local function updateAnalyserPanel()
  if not mobileAnalyserPanel or mobileAnalyserPanel:isDestroyed() then return end
  if not g_game.isOnline() or not analyserVisible then
    mobileAnalyserPanel:hide()
    return
  end
  mobileAnalyserPanel:show()
  local body = mobileAnalyserPanel:getChildById('analyserBody')
  local collapseBtn = mobileAnalyserPanel:recursiveGetChildById('analyserCollapseBtn')
  if collapseBtn then
    collapseBtn:setText(analyserCollapsed and '> Hunting' or 'v Hunting')
  end
  if analyserCollapsed then
    if body then body:hide() end
    mobileAnalyserPanel:setHeight(20)
    return
  end
  if body then body:show() end
  mobileAnalyserPanel:setHeight(118)

  local ha = modules.game_analyser and modules.game_analyser.HuntingAnalyser
  local sessionSec = 0
  local xpGain = 0
  local xpHour = 0
  local loot = 0
  local supplies = 0
  local balance = 0
  local damage = 0
  if ha then
    if ha.session and ha.session > 0 then
      sessionSec = math.max(0, os.time() - ha.session)
    end
    xpGain = ha.xpGain or 0
    xpHour = ha.xpHour or 0
    loot = ha.loot or 0
    supplies = ha.supplies or 0
    balance = ha.balance or (loot - supplies)
    damage = ha.damage or 0
  end

  setAnalyserRow('rowSession', 'Sessao:', formatDurationHHMM(sessionSec), '#e6ecf6')
  setAnalyserRow('rowXpGain', 'XP:', formatCompactNumber(xpGain), '#e6ecf6')
  setAnalyserRow('rowXpHour', 'XP/h:', formatCompactNumber(xpHour), '#9bd4ff')
  setAnalyserRow('rowLoot', 'Loot:', formatCompactNumber(loot), '#f4d468')
  setAnalyserRow('rowSupplies', 'Supr.:', formatCompactNumber(supplies), '#e8a282')
  setAnalyserRow('rowBalance', 'Saldo:', formatCompactNumber(balance), balance >= 0 and '#88e690' or '#ff857a')
  setAnalyserRow('rowDamage', 'Dano:', formatCompactNumber(damage), '#e6ecf6')
end

local function updateLeftClusterVisuals()
  if not leftQuickCluster or leftQuickCluster:isDestroyed() then return end
  local pageBtn = leftQuickCluster:getChildById('leftPageBtn')
  local b1 = leftQuickCluster:getChildById('leftBtn1')
  local b2 = leftQuickCluster:getChildById('leftBtn2')
  local b3 = leftQuickCluster:getChildById('leftBtn3')
  local b4 = leftQuickCluster:getChildById('leftBtn4')
  local b5 = leftQuickCluster:getChildById('leftBtn5')
  local b6 = leftQuickCluster:getChildById('leftBtn6')

  if pageBtn then
    pageBtn:setText(tostring(leftClusterPage) .. '/2')
  end

  if leftClusterPage == 1 then
    if b1 then b1:setIcon('/images/game/mobile_v4/icon_store'); b1:setText(''); b1:setChecked(false); b1:setOn(false) end
    if b2 then b2:setIcon('/images/game/mobile_v4/icon_battlepass'); b2:setText(''); b2:setChecked(false); b2:setOn(false) end
    if b3 then b3:setIcon('/images/game/mobile_v4/icon_autoloot'); b3:setText(''); b3:setChecked(false); b3:setOn(false) end
    if b4 then b4:setIcon('/images/game/mobile_v4/icon_equip'); b4:setText(''); b4:setChecked(equipOpen); b4:setOn(false) end
    if b5 then b5:setIcon('/images/game/mobile_v4/icon_backpack'); b5:setText(''); b5:setChecked(false); b5:setOn(false) end
    if b6 then b6:setIcon('/images/game/mobile_v4/icon_analyser'); b6:setText(''); b6:setChecked(analyserVisible); b6:setOn(false) end
  else
    local fm = g_game.getFightMode and g_game.getFightMode() or FightBalanced
    local safe = not g_game.isSafeFight or g_game.isSafeFight()
    local chase = g_game.getChaseMode and g_game.getChaseMode() == ChaseOpponent or false
    if b1 then b1:setIcon('/images/game/mobile_v4/icon_stance_off'); b1:setText(''); b1:setChecked(fm == FightOffensive); b1:setOn(false) end
    if b2 then b2:setIcon('/images/game/mobile_v4/icon_stance_bal'); b2:setText(''); b2:setChecked(fm == FightBalanced); b2:setOn(false) end
    if b3 then b3:setIcon('/images/game/mobile_v4/icon_stance_def'); b3:setText(''); b3:setChecked(fm == FightDefensive); b3:setOn(false) end
    if b4 then b4:setIcon(safe and '/images/game/mobile_v4/icon_lock_closed' or '/images/game/mobile_v4/icon_lock_open'); b4:setText(''); b4:setChecked(not safe); b4:setOn(false) end
    if b5 then b5:setIcon('/images/game/mobile_v4/icon_follow'); b5:setText(''); b5:setChecked(chase); b5:setOn(false) end
    if b6 then b6:setIcon('/images/game/mobile_v4/icon_stop'); b6:setText(''); b6:setChecked(false); b6:setOn(false) end
  end
end

local function updateActionModeVisuals()
  if not rightCombatRow or rightCombatRow:isDestroyed() then return end
  local lookBtn = rightCombatRow:getChildById('btnLook')
  local useBtn = rightCombatRow:getChildById('btnUse')
  if lookBtn then lookBtn:setChecked(actionMode == 'look') end
  if useBtn then useBtn:setChecked(actionMode == 'use') end

  if rightAuxCol and not rightAuxCol:isDestroyed() then
    local editBtn = rightAuxCol:getChildById('btnEditSlots')
    if editBtn and modules.game_actionbar and modules.game_actionbar.isMobileEdit then
      editBtn:setChecked(modules.game_actionbar.isMobileEdit())
    end
  end
end

local function updateChatFeedVisuals()
  if not mobileChatFeed or mobileChatFeed:isDestroyed() then return end
  local chatOpen = modules.game_console and modules.game_console.isMobileChatOpen and modules.game_console.isMobileChatOpen() or false
  local now = g_clock.millis()
  local active = {}
  for _, entry in ipairs(chatFeedEntries) do
    if now - entry.at <= FEED_DURATION_MS then
      active[#active + 1] = entry
    end
  end
  chatFeedEntries = active

  if chatOpen or #chatFeedEntries == 0 or not g_game.isOnline() then
    mobileChatFeed:hide()
  else
    mobileChatFeed:show()
    local startIdx = math.max(1, #chatFeedEntries - FEED_MAX_LINES + 1)
    for i = 1, FEED_MAX_LINES do
      local lbl = mobileChatFeed:getChildById('feedLine' .. i)
      local e = chatFeedEntries[startIdx + i - 1]
      if lbl then
        if e then
          lbl:setText(e.text)
          lbl:setColor(e.color or '#f2f5fa')
          lbl:show()
        else
          lbl:setText('')
          lbl:hide()
        end
      end
    end
  end

  if leftQuickCluster and not leftQuickCluster:isDestroyed() then
    local badge = leftQuickCluster:recursiveGetChildById('chatUnreadBadge')
    local badgeTxt = leftQuickCluster:recursiveGetChildById('chatUnreadText')
    local chatBtn = leftQuickCluster:getChildById('leftChatBtn')
    if chatBtn then chatBtn:setChecked(chatOpen) end
    if badge and badgeTxt then
      if chatUnreadCount > 0 and not chatOpen then
        badge:show()
        badgeTxt:setText(chatUnreadCount > 9 and '9+' or tostring(chatUnreadCount))
      else
        badge:hide()
      end
    end
  end
end

local function closeMenuPanel()
  if mobileMenuPanel and not mobileMenuPanel:isDestroyed() then
    mobileMenuPanel:hide()
  end
  if mobileTopRightBar and not mobileTopRightBar:isDestroyed() then
    local b = mobileTopRightBar:getChildById('topMenuToggle')
    if b then b:setChecked(false) end
  end
end

local function syncSettingsHighlights()
  if not settingsDrawer or settingsDrawer:isDestroyed() then return end
  local function mark(id, on)
    local w = settingsDrawer:recursiveGetChildById(id)
    if w then w:setOn(on == true) end
  end

  local zOff = (modules.game_interface and modules.game_interface.getMobileZoomOffset)
    and modules.game_interface.getMobileZoomOffset() or 0
  mark('cfgZoomIn', zOff < 0)
  mark('cfgZoomAuto', zOff == 0)
  mark('cfgZoomOut', zOff > 0)

  local arcsOn = true
  if modules.game_healthcircle and modules.game_healthcircle.isMobileArcsEnabled then
    arcsOn = modules.game_healthcircle.isMobileArcsEnabled()
  end
  mark('cfgArcsOn', arcsOn)
  mark('cfgArcsOff', not arcsOn)

  mark('cfgJoyLeft', joystickSide == 'left')
  mark('cfgJoyRight', joystickSide == 'right')

  mark('cfgScaleAuto', scaleMode == 'auto')
  mark('cfgScaleCompact', scaleMode == 'compact')
  mark('cfgScaleLarge', scaleMode == 'large')

  local fps = (g_app.getMaxFps and g_app.getMaxFps()) or 0
  if fps <= 0 then fps = getNumberSetting('mobileV4Fps', 45) end
  mark('cfgFps30', fps <= 32)
  mark('cfgFps45', fps > 32 and fps <= 50)
  mark('cfgFps60', fps > 50)

  local lightsBtn = settingsDrawer:recursiveGetChildById('cfgLights')
  if lightsBtn then
    lightsBtn:setText(drawLightsEnabled and 'Luzes: On' or 'Luzes: Off')
    lightsBtn:setOn(drawLightsEnabled)
  end
  local fpsBtn = settingsDrawer:recursiveGetChildById('cfgShowFps')
  if fpsBtn then
    fpsBtn:setText(showFpsInHud and 'FPS: On' or 'FPS: Off')
    fpsBtn:setOn(showFpsInHud)
  end
end

local function applyMapGraphicsOptions()
  if modules.game_interface and modules.game_interface.getMapPanel then
    local mapPanel = modules.game_interface.getMapPanel()
    if mapPanel and mapPanel.setDrawLights then
      mapPanel:setDrawLights(drawLightsEnabled)
    end
  end
end

local function toggleSettingsDrawer()
  if not settingsDrawer or settingsDrawer:isDestroyed() then return end
  local show = not settingsDrawer:isVisible()
  if show then closeMenuPanel() end
  settingsDrawer:setVisible(show)
  if show then
    clampDrawersToViewport()
    if overlay then overlay:raise() end
    settingsDrawer:raise()
    settingsDrawer:focus()
    syncSettingsHighlights()
  end
end

local function toggleMenuPanel()
  if not mobileMenuPanel or mobileMenuPanel:isDestroyed() then return end
  local show = not mobileMenuPanel:isVisible()
  if show and settingsDrawer then settingsDrawer:hide() end
  mobileMenuPanel:setVisible(show)
  if mobileTopRightBar then
    local b = mobileTopRightBar:getChildById('topMenuToggle')
    if b then b:setChecked(show) end
  end
  if show then
    clampDrawersToViewport()
    if overlay then overlay:raise() end
    mobileMenuPanel:raise()
  end
end

local function openMainBackpack()
  if not g_game.isOnline() then return end
  local player = g_game.getLocalPlayer()
  if not player then return end
  local bp = player:getInventoryItem(InventorySlotBack)
  if bp then
    g_game.use(bp)
  else
    toggleEquipment()
  end
end

function toggleEquipment()
  if not isMobileWeb() or not g_game.isOnline() then return end
  equipOpen = not equipOpen
  g_settings.set('mobileV4EquipOpen', equipOpen)
  updateTopRightDocking()
  updateLeftClusterVisuals()
end

local function attackNearestOrCycle()
  if not g_game.isOnline() then return end
  local player = g_game.getLocalPlayer()
  local current = g_game.getAttackingCreature()
  -- Try game_battle list first
  if modules.game_battle and modules.game_battle.getAttackableCreatures then
    local list = modules.game_battle.getAttackableCreatures()
    if list and #list > 0 then
      local nextTarget = list[1]
      for i = 1, #list do
        if list[i] == current then
          nextTarget = list[(i % #list) + 1]
          break
        end
      end
      if nextTarget then
        g_game.attack(nextTarget)
        updateTargetBar()
        return
      end
    end
  end
  -- Fallback: scan nearby visible monsters directly via g_map.getSpectators
  if player and g_map.getSpectators then
    local pos = player:getPosition()
    local specs = g_map.getSpectators(pos, false)
    local monsters = {}
    for _, cr in pairs(specs or {}) do
      if cr and cr ~= player and cr:isMonster() and not cr:isDead() then
        local cp = cr:getPosition()
        local dist = math.max(math.abs(cp.x - pos.x), math.abs(cp.y - pos.y))
        monsters[#monsters + 1] = { cr = cr, dist = dist }
      end
    end
    table.sort(monsters, function(a, b) return a.dist < b.dist end)
    if #monsters > 0 then
      local pick = monsters[1].cr
      for i = 1, #monsters do
        if monsters[i].cr == current then
          pick = monsters[(i % #monsters) + 1].cr
          break
        end
      end
      g_game.attack(pick)
      updateTargetBar()
      return
    end
  end
  if modules.game_battle and modules.game_battle.chooseNextCreature then
    modules.game_battle.chooseNextCreature()
  end
end

local function turnClockwise()
  if not g_game.isOnline() then return end
  local player = g_game.getLocalPlayer()
  if not player then return end
  local dir = player:getDirection()
  local nextDir = North
  if dir == North then nextDir = East
  elseif dir == East then nextDir = South
  elseif dir == South then nextDir = West
  else nextDir = North end
  g_game.turn(nextDir)
end

local function toggleFollowOrChase()
  if not g_game.isOnline() then return end
  local target = g_game.getAttackingCreature()
  if g_game.getFollowingCreature and g_game.getFollowingCreature() then
    g_game.cancelFollow()
  elseif target then
    g_game.follow(target)
  elseif g_game.getChaseMode and g_game.setChaseMode then
    local mode = g_game.getChaseMode()
    g_game.setChaseMode(mode == ChaseOpponent and DontChase or ChaseOpponent)
  end
  updateTargetBar()
  updateLeftClusterVisuals()
end

local function useObjectInFront()
  if not g_game.isOnline() then return end
  local player = g_game.getLocalPlayer()
  if not player then return end
  local dir = player:getDirection()
  local pos = player:getPosition()
  local targetPos = { x = pos.x, y = pos.y, z = pos.z }
  if dir == North then targetPos.y = targetPos.y - 1
  elseif dir == East then targetPos.x = targetPos.x + 1
  elseif dir == South then targetPos.y = targetPos.y + 1
  elseif dir == West then targetPos.x = targetPos.x - 1 end
  local tile = g_map.getTile(targetPos)
  if tile then
    local thing = tile:getTopUseThing()
    if thing then
      g_game.use(thing)
      return true
    end
  end
  return false
end

local function openAutoOrQuickLoot()
  if modules.game_autoloot and modules.game_autoloot.open then
    modules.game_autoloot.open()
  elseif modules.game_quickloot and modules.game_quickloot.showQuickLoot then
    modules.game_quickloot.showQuickLoot()
  elseif modules.game_autoloot and modules.game_autoloot.toggleLoot then
    modules.game_autoloot.toggleLoot()
  end
end

local function toggleSafeFight()
  if not g_game.isOnline() or not g_game.isSafeFight or not g_game.setSafeFight then return end
  g_game.setSafeFight(not g_game.isSafeFight())
  updateTopRightDocking()
  updateLeftClusterVisuals()
end

local function bindMenuAndSettings()
  if mobileTopRightBar then
    local bMenu = mobileTopRightBar:getChildById('topMenuToggle')
    if bMenu then bMenu.onClick = toggleMenuPanel end
    local bLock = mobileTopRightBar:getChildById('topLockBtn')
    if bLock then bLock.onClick = toggleSafeFight end
    local bCfg = mobileTopRightBar:getChildById('topSettingsBtn')
    if bCfg then bCfg.onClick = toggleSettingsDrawer end
    local bEq = mobileTopRightBar:getChildById('topEquipToggle')
    if bEq then bEq.onClick = toggleEquipment end
  end

  if mobileAnalyserPanel then
    local colBtn = mobileAnalyserPanel:recursiveGetChildById('analyserCollapseBtn')
    if colBtn then
      colBtn.onClick = function()
        analyserCollapsed = not analyserCollapsed
        g_settings.set('mobileV4AnalyserCollapsed', analyserCollapsed)
        updateAnalyserPanel()
      end
    end
    local menuBtn = mobileAnalyserPanel:recursiveGetChildById('analyserMenuBtn')
    if menuBtn then
      menuBtn.onClick = function()
        local menu = g_ui.createWidget('PopupMenu')
        menu:setGameMenu(true)
        menu:addOption('Resetar Sessao', function()
          local ha = modules.game_analyser and modules.game_analyser.HuntingAnalyser
          if ha and ha.reset then
            ha:reset()
            updateAnalyserPanel()
          end
        end)
        if modules.game_analyser and modules.game_analyser.toggle then
          menu:addOption('Abrir Analisadores', function() modules.game_analyser:toggle() end)
        end
        menu:addOption('Ocultar Painel', function()
          analyserVisible = false
          g_settings.set('mobileV4AnalyserVisible', false)
          updateAnalyserPanel()
          updateLeftClusterVisuals()
        end)
        menu:display(g_window.getMousePosition())
      end
    end
  end

  if leftQuickCluster then
    local pBtn = leftQuickCluster:getChildById('leftPageBtn')
    if pBtn then
      pBtn.onClick = function()
        leftClusterPage = (leftClusterPage == 1) and 2 or 1
        updateLeftClusterVisuals()
      end
    end

    local b1 = leftQuickCluster:getChildById('leftBtn1')
    if b1 then
      b1.onClick = function()
        if leftClusterPage == 1 then
          if modules.game_store then
            g_game.openStore()
            if modules.game_store.Store and modules.game_store.Store.openHome then
              modules.game_store.Store:openHome()
            elseif modules.game_store.toggle then
              modules.game_store.toggle()
            end
          end
        else
          if g_game.setFightMode then g_game.setFightMode(FightOffensive) end
          updateLeftClusterVisuals()
        end
      end
    end

    local b2 = leftQuickCluster:getChildById('leftBtn2')
    if b2 then
      b2.onClick = function()
        if leftClusterPage == 1 then
          if modules.game_sidebuttons and modules.game_sidebuttons.openBattlePassWindow then
            modules.game_sidebuttons.openBattlePassWindow()
          end
        else
          if g_game.setFightMode then g_game.setFightMode(FightBalanced) end
          updateLeftClusterVisuals()
        end
      end
    end

    local b3 = leftQuickCluster:getChildById('leftBtn3')
    if b3 then
      b3.onClick = function()
        if leftClusterPage == 1 then
          openAutoOrQuickLoot()
        else
          if g_game.setFightMode then g_game.setFightMode(FightDefensive) end
          updateLeftClusterVisuals()
        end
      end
    end

    local b4 = leftQuickCluster:getChildById('leftBtn4')
    if b4 then
      b4.onClick = function()
        if leftClusterPage == 1 then
          toggleEquipment()
        else
          toggleSafeFight()
        end
      end
    end

    local b5 = leftQuickCluster:getChildById('leftBtn5')
    if b5 then
      b5.onClick = function()
        if leftClusterPage == 1 then
          openMainBackpack()
        else
          if g_game.getChaseMode and g_game.setChaseMode then
            g_game.setChaseMode(g_game.getChaseMode() == ChaseOpponent and DontChase or ChaseOpponent)
          end
          updateLeftClusterVisuals()
          updateTargetBar()
        end
      end
    end

    local b6 = leftQuickCluster:getChildById('leftBtn6')
    if b6 then
      b6.onClick = function()
        if leftClusterPage == 1 then
          analyserVisible = not analyserVisible
          if analyserVisible then analyserCollapsed = false end
          g_settings.set('mobileV4AnalyserVisible', analyserVisible)
          g_settings.set('mobileV4AnalyserCollapsed', analyserCollapsed)
          updateAnalyserPanel()
          updateLeftClusterVisuals()
        else
          g_game.stop()
          g_game.cancelAttackAndFollow()
          updateTargetBar()
        end
      end
    end

    local bChat = leftQuickCluster:getChildById('leftChatBtn')
    if bChat then
      bChat.onClick = function()
        if modules.game_console and modules.game_console.toggleMobileChat then
          modules.game_console.toggleMobileChat()
        end
        chatUnreadCount = 0
        updateChatFeedVisuals()
      end
    end
  end

  if rightAuxCol then
    local bHelper = rightAuxCol:getChildById('btnHelper')
    if bHelper then
      bHelper.onClick = function()
        if modules.game_helper and modules.game_helper.toggle then
          modules.game_helper.toggle()
        end
      end
    end
    local bEdit = rightAuxCol:getChildById('btnEditSlots')
    if bEdit then
      bEdit.onClick = function()
        if modules.game_actionbar and modules.game_actionbar.toggleMobileEdit then
          modules.game_actionbar.toggleMobileEdit()
          updateActionModeVisuals()
        end
      end
    end
  end

  if rightCombatRow then
    local bLook = rightCombatRow:getChildById('btnLook')
    if bLook then
      bLook.onClick = function()
        actionMode = actionMode ~= 'look' and 'look' or nil
        updateActionModeVisuals()
      end
    end
    local bTurn = rightCombatRow:getChildById('btnTurn')
    if bTurn then bTurn.onClick = turnClockwise end
    local bFollow = rightCombatRow:getChildById('btnFollow')
    if bFollow then bFollow.onClick = toggleFollowOrChase end
    local bUse = rightCombatRow:getChildById('btnUse')
    if bUse then
      bUse.onClick = function()
        local now = g_clock.millis()
        if now - lastUseTapMs <= 320 then
          lastUseTapMs = 0
          actionMode = nil
          useObjectInFront()
        else
          lastUseTapMs = now
          actionMode = actionMode ~= 'use' and 'use' or nil
        end
        updateActionModeVisuals()
      end
    end
    local bAtk = rightCombatRow:getChildById('btnAttack')
    if bAtk then bAtk.onClick = attackNearestOrCycle end
  end

  -- Menu popover actions (every button maps to a REAL Astra Client module!)
  local function bindMenu(id, fn)
    if not mobileMenuPanel then return end
    local w = mobileMenuPanel:recursiveGetChildById(id)
    if not w then return end
    w.onClick = function()
      closeMenuPanel()
      fn()
    end
  end

  bindMenu('menuStore', function()
    if modules.game_store then
      g_game.openStore()
      if modules.game_store.Store and modules.game_store.Store.openHome then
        modules.game_store.Store:openHome()
      elseif modules.game_store.toggle then
        modules.game_store.toggle()
      end
    end
  end)
  bindMenu('menuBattlePass', function()
    if modules.game_sidebuttons and modules.game_sidebuttons.openBattlePassWindow then
      modules.game_sidebuttons.openBattlePassWindow()
    end
  end)
  bindMenu('menuTaskHunt', function()
    if modules.game_task_hunt and modules.game_task_hunt.toggle then
      modules.game_task_hunt.toggle()
    end
  end)
  bindMenu('menuAutoLoot', openAutoOrQuickLoot)
  bindMenu('menuBosstiary', function()
    if modules.game_cyclopedia and modules.game_cyclopedia.Bosstiary and modules.game_cyclopedia.Bosstiary.onSideButtonRedirect then
      modules.game_cyclopedia.Bosstiary.onSideButtonRedirect()
    elseif modules.game_cyclopedia and modules.game_cyclopedia.toggle then
      modules.game_cyclopedia:toggle()
    end
  end)
  bindMenu('menuSkills', function()
    if modules.game_skills and modules.game_skills.toggle then modules.game_skills.toggle()
    elseif modules.game_skills and modules.game_skills.open then modules.game_skills:open() end
  end)
  bindMenu('menuBattle', function()
    if modules.game_battle and modules.game_battle.toggle then modules.game_battle.toggle()
    elseif modules.game_battle and modules.game_battle.open then modules.game_battle:open() end
  end)
  bindMenu('menuVip', function()
    if modules.game_viplist and modules.game_viplist.toggle then modules.game_viplist.toggle() end
  end)
  bindMenu('menuParty', function()
    if modules.game_party_list and modules.game_party_list.toggle then modules.game_party_list.toggle() end
  end)
  bindMenu('menuAnalyser', function()
    analyserVisible = true
    analyserCollapsed = false
    g_settings.set('mobileV4AnalyserVisible', true)
    g_settings.set('mobileV4AnalyserCollapsed', false)
    updateAnalyserPanel()
    updateLeftClusterVisuals()
  end)
  bindMenu('menuCyclopedia', function()
    if modules.game_cyclopedia and modules.game_cyclopedia.toggle then modules.game_cyclopedia:toggle() end
  end)
  bindMenu('menuPrey', function()
    if modules.game_prey and modules.game_prey.toggle then modules.game_prey.toggle() end
  end)
  bindMenu('menuForge', function()
    if modules.game_forge and modules.game_forge.toggle then modules.game_forge:toggle() end
  end)
  bindMenu('menuImbuing', function()
    local imb = (modules.game_imbuing and modules.game_imbuing.Imbuement) or (modules.game_tibia_imbui and modules.game_tibia_imbui.Imbuement)
    if imb then
      if imb.onOpenImbuementWindow then
        imb.onOpenImbuementWindow()
      elseif imb.show then
        imb.show()
      end
    end
  end)
  bindMenu('menuQuests', function()
    g_game.requestQuestLog()
    if modules.game_questlog and modules.game_questlog.toggle then modules.game_questlog:toggle() end
  end)
  bindMenu('menuSpells', function()
    if modules.game_spells and modules.game_spells.toggle then modules.game_spells.toggle() end
  end)
  bindMenu('menuWheel', function()
    if modules.game_wheel and modules.game_wheel.toggle then modules.game_wheel:toggle() end
  end)
  bindMenu('menuProficiency', function()
    if modules.game_proficiency and modules.game_proficiency.requestOpenWindow then
      modules.game_proficiency.requestOpenWindow()
    end
  end)
  bindMenu('menuDailyReward', function()
    if g_game.openDailyReward then g_game.openDailyReward() end
  end)
  bindMenu('menuHighscores', function()
    if modules.game_highscores and modules.game_highscores.show then
      modules.game_highscores:show(true)
    end
  end)
  bindMenu('menuCompendium', function()
    if modules.game_compendium and modules.game_compendium.show then
      modules.game_compendium:show(true)
    end
  end)
  bindMenu('menuBlessings', function()
    if modules.game_blessing and modules.game_blessing.show then
      modules.game_blessing.show()
    elseif modules.game_inventory and modules.game_inventory.openBlessedWindow then
      modules.game_inventory.openBlessedWindow()
    end
  end)
  bindMenu('menuOutfit', function()
    if g_game.requestOutfit then g_game.requestOutfit() end
  end)
  bindMenu('menuHelper', function()
    if modules.game_helper and modules.game_helper.toggle then modules.game_helper.toggle() end
  end)
  bindMenu('menuGameOptions', function()
    if modules.client_settings and modules.client_settings.toggle then
      modules.client_settings.toggle()
    end
  end)
  bindMenu('menuFullscreen', function()
    callBrowserBridge('fullscreen')
  end)
  bindMenu('menuWebOptions', function()
    callBrowserBridge('weboptions')
  end)
  bindMenu('menuSettings', toggleSettingsDrawer)
  bindMenu('menuLogout', function()
    if modules.game_interface and modules.game_interface.tryLogout then
      modules.game_interface.tryLogout(true)
    end
  end)

  -- Settings drawer bindings
  local function bindCfg(id, fn)
    if not settingsDrawer then return end
    local w = settingsDrawer:recursiveGetChildById(id)
    if w then w.onClick = fn end
  end

  bindCfg('settingsCloseBtn', function() settingsDrawer:hide() end)
  bindCfg('cfgZoomIn', function()
    if modules.game_interface and modules.game_interface.setMobileZoomOffset then
      modules.game_interface.setMobileZoomOffset(-2)
    end
    syncSettingsHighlights()
  end)
  bindCfg('cfgZoomAuto', function()
    if modules.game_interface and modules.game_interface.setMobileZoomOffset then
      modules.game_interface.setMobileZoomOffset(0)
    end
    syncSettingsHighlights()
  end)
  bindCfg('cfgZoomOut', function()
    if modules.game_interface and modules.game_interface.setMobileZoomOffset then
      modules.game_interface.setMobileZoomOffset(2)
    end
    syncSettingsHighlights()
  end)
  bindCfg('cfgArcsOn', function()
    g_settings.set('mobileV4ArcsEnabled', true)
    if modules.game_healthcircle and modules.game_healthcircle.setMobileArcsEnabled then
      modules.game_healthcircle.setMobileArcsEnabled(true)
    end
    syncSettingsHighlights()
  end)
  bindCfg('cfgArcsOff', function()
    g_settings.set('mobileV4ArcsEnabled', false)
    if modules.game_healthcircle and modules.game_healthcircle.setMobileArcsEnabled then
      modules.game_healthcircle.setMobileArcsEnabled(false)
    end
    syncSettingsHighlights()
  end)
  bindCfg('cfgJoyLeft', function()
    joystickSide = 'left'
    g_settings.set('mobileV4JoystickSide', joystickSide)
    applyJoystickSideLayout()
    syncSettingsHighlights()
  end)
  bindCfg('cfgJoyRight', function()
    joystickSide = 'right'
    g_settings.set('mobileV4JoystickSide', joystickSide)
    applyJoystickSideLayout()
    syncSettingsHighlights()
  end)
  bindCfg('cfgScaleAuto', function()
    scaleMode = 'auto'
    g_settings.set('mobileV4ScaleMode', scaleMode)
    lastAppliedScale = 0
    applyResponsiveScale()
    syncSettingsHighlights()
  end)
  bindCfg('cfgScaleCompact', function()
    scaleMode = 'compact'
    g_settings.set('mobileV4ScaleMode', scaleMode)
    lastAppliedScale = 0
    applyResponsiveScale()
    syncSettingsHighlights()
  end)
  bindCfg('cfgScaleLarge', function()
    scaleMode = 'large'
    g_settings.set('mobileV4ScaleMode', scaleMode)
    lastAppliedScale = 0
    applyResponsiveScale()
    syncSettingsHighlights()
  end)
  bindCfg('cfgFps30', function()
    g_app.setMaxFps(30)
    g_settings.set('mobileV4Fps', 30)
    syncSettingsHighlights()
  end)
  bindCfg('cfgFps45', function()
    g_app.setMaxFps(45)
    g_settings.set('mobileV4Fps', 45)
    syncSettingsHighlights()
  end)
  bindCfg('cfgFps60', function()
    g_app.setMaxFps(60)
    g_settings.set('mobileV4Fps', 60)
    syncSettingsHighlights()
  end)
  bindCfg('cfgLights', function()
    drawLightsEnabled = not drawLightsEnabled
    g_settings.set('mobileV4DrawLights', drawLightsEnabled)
    applyMapGraphicsOptions()
    syncSettingsHighlights()
  end)
  bindCfg('cfgShowFps', function()
    showFpsInHud = not showFpsInHud
    g_settings.set('mobileV4ShowFps', showFpsInHud)
    updateVitalsHud()
    syncSettingsHighlights()
  end)
  bindCfg('cfgWebFullscreen', function()
    settingsDrawer:hide()
    callBrowserBridge('fullscreen')
  end)
  bindCfg('cfgWebOptions', function()
    settingsDrawer:hide()
    callBrowserBridge('weboptions')
  end)
  bindCfg('cfgWebDesktop', function()
    settingsDrawer:hide()
    callBrowserBridge('desktop')
  end)
end

local function isWidgetDescendantOf(widget, ancestor)
  local cur = widget
  while cur do
    if cur == ancestor then return true end
    cur = cur:getParent()
  end
  return false
end

local function handlePendingMapAction(pos)
  if not actionMode then return false end
  if not modules.game_interface or not modules.game_interface.getMapPanel then return false end
  local mapPanel = modules.game_interface.getMapPanel()
  if not mapPanel or not mapPanel:isVisible() then return false end
  local root = g_ui.getRootWidget()
  local hit = root and root:recursiveGetChildByPos(pos, false)
  if not hit or not isWidgetDescendantOf(hit, mapPanel) then
    return false
  end
  local tile = mapPanel:getTile(pos)
  if not tile then return false end
  if actionMode == 'look' then
    local thing = tile:getTopLookThing()
    if thing then g_game.look(thing) end
    actionMode = nil
    updateActionModeVisuals()
    return true
  elseif actionMode == 'use' then
    local thing = tile:getTopUseThing()
    if thing then g_game.use(thing) end
    actionMode = nil
    updateActionModeVisuals()
    return true
  end
  return false
end

function onContainersChanged()
  scheduleEvent(updateTopRightDocking, 30)
end

-- The small HUD font has no glyphs for the bytes 224-255, where the lower case accents are.
local HUD_LOWER_ACCENTS = 'aaaaaaaceeeeiiiidnooooo/ouuuuypy'

local function toHudText(text)
  text = text:gsub('\195([\128-\191])', function(c) return string.char(c:byte() + 64) end)
  return (text:gsub('[\224-\255]', function(c)
    local index = c:byte() - 223
    return HUD_LOWER_ACCENTS:sub(index, index)
  end))
end

function onChatMessage(name, text, isPrivate)
  if not isMobileWeb() or not g_game.isOnline() then return end
  if not text or text == '' then return end
  local line = toHudText((name and name ~= '') and (name .. ': ' .. text) or text)
  if #line > 54 then
    line = line:sub(1, 51) .. '...'
  end
  chatFeedEntries[#chatFeedEntries + 1] = {
    text = line,
    color = isPrivate and '#8ce0ff' or '#f4f6fa',
    at = g_clock.millis()
  }
  while #chatFeedEntries > 8 do
    table.remove(chatFeedEntries, 1)
  end
  local chatOpen = modules.game_console and modules.game_console.isMobileChatOpen and modules.game_console.isMobileChatOpen() or false
  if not chatOpen then
    chatUnreadCount = chatUnreadCount + 1
  end
  updateChatFeedVisuals()
end

function onChatVisibilityChanged(isOpen)
  if isOpen then
    chatUnreadCount = 0
  end
  updateChatFeedVisuals()
end

function refreshActionEditState()
  updateActionModeVisuals()
end

function openMobileMenu()
  toggleMenuPanel()
end

local function statusTick()
  if not g_game.isOnline() then
    statusTickerEvent = nil
    return
  end
  updateVitalsHud()
  updateTargetBar()
  updateAnalyserPanel()
  updateChatFeedVisuals()
  statusTickerEvent = scheduleEvent(statusTick, 1000)
end

activateMobileHud = function()
  if not overlay then return end
  if hudStarted and isMobileWeb() then return end
  hudStarted = true
  actionMode = nil
  chatUnreadCount = 0
  if isMobileWeb() then
    if mobileVitalsHud then mobileVitalsHud:show() end
    if mobileTopRightBar then mobileTopRightBar:show() end
    if leftQuickCluster then leftQuickCluster:show() end
    if rightAuxCol then rightAuxCol:show() end
    if rightCombatRow then rightCombatRow:show() end
    if mobileAnalyserPanel then updateAnalyserPanel() end
    applyResponsiveScale()
    applyJoystickSideLayout()
    updateTopRightDocking()
    updateLeftClusterVisuals()
    updateActionModeVisuals()
    updateTargetBar()
    updateChatFeedVisuals()
    applyMapGraphicsOptions()
    hideMobileHelperShortcutBar()
    if modules.game_healthcircle and modules.game_healthcircle.setMobileArcsEnabled then
      modules.game_healthcircle.setMobileArcsEnabled(getBoolSetting('mobileV4ArcsEnabled', true))
    end
    overlay:raise()
    removeEvent(statusTickerEvent)
    statusTickerEvent = scheduleEvent(statusTick, 1000)
    scheduleEvent(function()
      applyResponsiveScale()
      applyJoystickSideLayout()
      updateTopRightDocking()
      updateAnalyserPanel()
      hideMobileHelperShortcutBar()
      if overlay and not activeModalWindow then overlay:raise() end
      syncModalViewport()
    end, 350)
  end
end

local function deactivateMobileHud()
  hudStarted = false
  removeEvent(statusTickerEvent)
  statusTickerEvent = nil
  actionMode = nil
  chatFeedEntries = {}
  chatUnreadCount = 0
  if mobileVitalsHud then mobileVitalsHud:hide() end
  if mobileTargetBar then mobileTargetBar:hide() end
  if mobileTopRightBar then mobileTopRightBar:hide() end
  if mobileMenuPanel then mobileMenuPanel:hide() end
  if mobileAnalyserPanel then mobileAnalyserPanel:hide() end
  if leftQuickCluster then leftQuickCluster:hide() end
  if rightAuxCol then rightAuxCol:hide() end
  if rightCombatRow then rightCombatRow:hide() end
  if mobileChatFeed then mobileChatFeed:hide() end
  if settingsDrawer then settingsDrawer:hide() end
  if mobileModalBackdrop and not mobileModalBackdrop:isDestroyed() then mobileModalBackdrop:hide() end
  if mobileModalBar and not mobileModalBar:isDestroyed() then mobileModalBar:hide() end
  overlayHiddenForModal = false
  activeModalWindow = nil
  lastModalStackKey = ''
  if lastModalBridgePayload ~= '0' then
    lastModalBridgePayload = '0'
    callBrowserBridge('modal', '0')
  end
  if isMobileWeb() then
    lastAppliedScale = 0
    applyResponsiveScale()
  end
end

-- Bitmap fonts are indexed by cp1252, so accented labels are written as byte escapes.
local ACCENTED_LABELS = {
  ['Configuracoes Mobile'] = 'Configura\231\245es Mobile',
  ['Opcoes Jogo'] = 'Op\231\245es Jogo',
  ['Opcoes Web'] = 'Op\231\245es Web',
  ['FPS Maximo'] = 'FPS M\225ximo',
  ['Graficos'] = 'Gr\225ficos'
}

local function applyAccentedLabels(widget)
  local label = ACCENTED_LABELS[widget:getText()]
  if label then widget:setText(label) end
  for _, child in ipairs(widget:getChildren()) do
    applyAccentedLabels(child)
  end
end

local function onPingBack(ping)
  lastPingMs = ping
  updateVitalsHud()
end

function init()
  if not g_app.isMobile() then return end
  if not isMobileWeb() then return NativeMobile.init() end

  equipOpen = getBoolSetting('mobileV4EquipOpen', true)
  analyserVisible = getBoolSetting('mobileV4AnalyserVisible', true)
  analyserCollapsed = getBoolSetting('mobileV4AnalyserCollapsed', false)
  joystickSide = getStringSetting('mobileV4JoystickSide', 'left')
  if joystickSide ~= 'left' and joystickSide ~= 'right' then joystickSide = 'left' end
  scaleMode = getStringSetting('mobileV4ScaleMode', 'auto')
  showFpsInHud = getBoolSetting('mobileV4ShowFps', false)
  drawLightsEnabled = getBoolSetting('mobileV4DrawLights', true)

  overlay = g_ui.displayUI('mobile')
  applyAccentedLabels(overlay)
  mobileVitalsHud = overlay:getChildById('mobileVitalsHud')
  mobileTargetBar = overlay:getChildById('mobileTargetBar')
  mobileTopRightBar = overlay:getChildById('mobileTopRightBar')
  mobileMenuPanel = overlay:getChildById('mobileMenuPanel')
  mobileAnalyserPanel = overlay:getChildById('mobileAnalyserPanel')
  leftQuickCluster = overlay:getChildById('leftQuickCluster')
  rightAuxCol = overlay:getChildById('rightAuxCol')
  rightCombatRow = overlay:getChildById('rightCombatRow')
  mobileChatFeed = overlay:getChildById('mobileChatFeed')
  settingsDrawer = overlay:getChildById('mobileSettingsDrawer')
  if isMobileWeb() then
    mobileModalBackdrop = g_ui.createWidget('MobileV4ModalBackdrop', g_ui.getRootWidget())
    mobileModalBar = g_ui.createWidget('MobileV4ModalBar', g_ui.getRootWidget())
    if mobileModalBar then
      local cBtn = mobileModalBar:getChildById('modalCloseBtn')
      if cBtn then cBtn.onClick = closeActiveModal end
      local pL = mobileModalBar:getChildById('modalPanLeft')
      if pL then pL.onClick = function() panActiveModal(0.45, 0) end end
      local pR = mobileModalBar:getChildById('modalPanRight')
      if pR then pR.onClick = function() panActiveModal(-0.45, 0) end end
      local pU = mobileModalBar:getChildById('modalPanUp')
      if pU then pU.onClick = function() panActiveModal(0, 0.45) end end
      local pD = mobileModalBar:getChildById('modalPanDown')
      if pD then pD.onClick = function() panActiveModal(0, -0.45) end end
    end
    installOversizedDragHook()
    connect(g_ui,{onMousePress=onHelperPinchPress,onTouchMove=onHelperPinchMove,onMouseRelease=onHelperPinchRelease})
    initTouchScroll()
    removeEvent(modalWatcherEvent)
    modalWatcherEvent = cycleEvent(function()
      if isMobileWeb() then
        syncModalViewport()
      end
    end, 220)
    bindMenuAndSettings()
    applyJoystickSideLayout()
  end

  initScaleEvent = scheduleEvent(function()
    initScaleEvent = nil
    if isMobileWeb() then
      if modules.client_topmenu and modules.client_topmenu.hide then
        modules.client_topmenu.hide()
      end
      local savedFps = getNumberSetting('mobileV4Fps', 45)
      if savedFps ~= 30 and savedFps ~= 45 and savedFps ~= 60 then savedFps = 45 end
      g_app.setMaxFps(savedFps)
      applyResponsiveScale()
      applyMapGraphicsOptions()
      hideMobileHelperShortcutBar()
    end
  end, 120)

  connect(rootWidget, {
    onMousePress = onMousePress,
    onMouseRelease = onMouseRelease,
    onGeometryChange = onRootGeometryChange
  })
  connect(g_game, {
    onGameStart = activateMobileHud,
    onGameEnd = offline,
    onAttackingCreatureChange = updateTargetBar,
    onFollowingCreatureChange = updateTargetBar,
    onPingBack = onPingBack
  })
  connect(LocalPlayer, {
    onHealthChange = updateVitalsHud,
    onManaChange = updateVitalsHud,
    onLevelChange = updateVitalsHud
  })

  if g_game.isOnline() then
    activateMobileHud()
  end
end

function terminate()
  if not g_app.isMobile() then return end
  if not isMobileWeb() then return NativeMobile.terminate() end
  removeEvent(initScaleEvent)
  removeEvent(resizeScaleEvent)
  removeEvent(updateCursorEvent)
  removeEvent(statusTickerEvent)
  removeEvent(modalWatcherEvent)
  uninstallOversizedDragHook()
  disconnect(g_ui,{onMousePress=onHelperPinchPress,onTouchMove=onHelperPinchMove,onMouseRelease=onHelperPinchRelease})
  terminateTouchScroll()
  finishHelperPinch()
  initScaleEvent = nil
  resizeScaleEvent = nil
  updateCursorEvent = nil
  statusTickerEvent = nil
  modalWatcherEvent = nil
  activeModalWindow = nil
  hudStarted = false

  disconnect(rootWidget, {
    onMousePress = onMousePress,
    onMouseRelease = onMouseRelease,
    onGeometryChange = onRootGeometryChange
  })
  disconnect(g_game, {
    onGameStart = activateMobileHud,
    onGameEnd = offline,
    onAttackingCreatureChange = updateTargetBar,
    onFollowingCreatureChange = updateTargetBar,
    onPingBack = onPingBack
  })
  disconnect(LocalPlayer, {
    onHealthChange = updateVitalsHud,
    onManaChange = updateVitalsHud,
    onLevelChange = updateVitalsHud
  })

  if mobileModalBackdrop and not mobileModalBackdrop:isDestroyed() then mobileModalBackdrop:destroy() end
  mobileModalBackdrop = nil
  if mobileModalBar and not mobileModalBar:isDestroyed() then mobileModalBar:destroy() end
  mobileModalBar = nil
  if overlay then overlay:destroy() end
  overlay = nil
end

function onRootGeometryChange()
  if not isMobileWeb() then return end
  removeEvent(resizeScaleEvent)
  resizeScaleEvent = scheduleEvent(function()
    resizeScaleEvent = nil
    applyResponsiveScale()
  end, 25)
end

function hide()
  if not isMobileWeb() then return NativeMobile.hide() end
  if overlay then overlay:hide() end
end

function show()
  if not isMobileWeb() then return NativeMobile.show() end
  if overlay then overlay:show() end
end

function online()
  activateMobileHud()
end

function offline()
  finishHelperPinch()
  helperPinchZoom=1
  deactivateMobileHud()
end

function onMousePress(widget, pos, button)
  if not overlay then return end
  if isMobileWeb() and g_game.isOnline() then
    -- Close menu popover when tapping outside it
    if mobileMenuPanel and mobileMenuPanel:isVisible() then
      local onToggleBar = mobileTopRightBar and mobileTopRightBar:isVisible() and mobileTopRightBar:containsPoint(pos)
      if not mobileMenuPanel:containsPoint(pos) and not onToggleBar then
        closeMenuPanel()
      end
    end
    if handlePendingMapAction(pos) then
      if g_window.consumeTouchGesture then g_window.consumeTouchGesture() end
      return true
    end
  end
  if not isMobileWeb() then
    overlay:raise()
  end
  if button == MouseTouch then
    local cursor = overlay:getChildById('cursor')
    if cursor then
      cursor:show()
      cursor:setX(pos.x - 27)
      cursor:setY(pos.y - 27)
    end
    touchStart = g_clock.millis()
    updateCursor()
  else
    local cursor = overlay:getChildById('cursor')
    if cursor then cursor:hide() end
    removeEvent(updateCursorEvent)
  end
end

function onMouseRelease(widget, pos, button)
  if not overlay then return end
  if button == MouseTouch then
    local cursor = overlay:getChildById('cursor')
    if cursor then cursor:hide() end
    removeEvent(updateCursorEvent)
  end
end

function updateCursor()
  removeEvent(updateCursorEvent)
  if not g_mouse.isPressed(MouseTouch) then return end
  local cursor = overlay and overlay:getChildById('cursor')
  if not cursor then return end
  local percent = 100 - math.max(0, math.min(100, (g_clock.millis() - touchStart) / 5))
  cursor:setPercent(percent)
  if percent > 0 then
    cursor:setOpacity(0.5)
    updateCursorEvent = scheduleEvent(updateCursor, 10)
  else
    cursor:setOpacity(0.8)
  end
end

function isEquipOpen()
  return equipOpen == true
end
