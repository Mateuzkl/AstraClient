-- Finger scrolling for every list that owns a vertical scroll bar.
-- The browser window reports a drag before turning it into a mouse drag; claiming it here
-- keeps the row under the finger from being clicked.
local FRICTION = 0.94
local FRAME_MS = 16
local MIN_SPEED = 0.06 -- UI pixels per millisecond

local active
local glideEvent

local function stopGlide()
  removeEvent(glideEvent)
  glideEvent = nil
end

local function scrollRange(scrollBar)
  return scrollBar:getMaximum() - scrollBar:getMinimum()
end

-- Returns the scroll bar a drag starting at pos should move, if any.
local function scrollBarAbove(widget)
  while widget do
    local id = widget:getId() or ''
    if widget.mobileNoTouchScroll or widget.mobileFloatingContainer or widget.containerWindow
        or id:match('^container%d+$') or id:match('^actionbar%.') then
      return nil
    end
    local scrollBar = widget.verticalScrollBar
    if scrollBar and not scrollBar:isDestroyed() and scrollRange(scrollBar) > 0 then
      return scrollBar
    end
    -- Items, windows and sliders keep their own drag behaviour.
    local class = widget:getClassName()
    if widget:isDraggable() or class == 'UIScrollBar' or class == 'UITextEdit' then return nil end
    widget = widget:getParent()
  end
end

local function findScrollBar(pos)
  local root = g_ui.getRootWidget()
  if not root then return nil end
  -- The space between two rows belongs to the phantom panel that holds them.
  return scrollBarAbove(root:recursiveGetChildByPos(pos, false) or root:recursiveGetChildByPos(pos, true))
end

local function setValue(state, value)
  local scrollBar = state.scrollBar
  if scrollBar:isDestroyed() then return false end
  local minimum, maximum = scrollBar:getMinimum(), scrollBar:getMaximum()
  state.value = math.max(minimum, math.min(maximum, value))
  scrollBar:setValue(math.floor(state.value + 0.5))
  return state.value > minimum and state.value < maximum
end

local function glide(state)
  glideEvent = nil
  state.speed = state.speed * FRICTION
  if math.abs(state.speed) < MIN_SPEED then return end
  if setValue(state, state.value + state.speed * FRAME_MS) then
    glideEvent = scheduleEvent(function() glide(state) end, FRAME_MS)
  end
end

function onTouchScrollStart(startPos, pos)
  if active or math.abs(pos.y - startPos.y) <= math.abs(pos.x - startPos.x) then return end
  local scrollBar = findScrollBar(startPos)
  if not scrollBar then return end
  g_window.consumeTouchGesture()
  active = { scrollBar = scrollBar, value = scrollBar:getValue(), lastY = startPos.y, lastTime = g_clock.millis(), speed = 0, started = false }
end

function onTouchScrollPress(pos, button)
  if button == MouseTouch then
    stopGlide()
    active = nil
  end
end

function onTouchScrollMove(pos, moved, button)
  if not active or button ~= MouseTouch then return end
  local now = g_clock.millis()
  local delta = active.lastY - pos.y
  local elapsed = math.max(1, now - active.lastTime)
  -- The first move carries the distance that started the drag, not a finger speed.
  if active.started then active.speed = active.speed * 0.6 + (delta / elapsed) * 0.4 end
  active.started = true
  active.lastY = pos.y
  active.lastTime = now
  setValue(active, active.value + delta)
end

function onTouchScrollRelease(pos, button)
  if not active or button ~= MouseTouch then return end
  local state = active
  active = nil
  -- A finger that rested before lifting should leave the list where it is.
  if g_clock.millis() - state.lastTime < 80 then glide(state) end
end

local HOOKS = {
  onMousePress = onTouchScrollPress,
  onTouchDragStart = onTouchScrollStart,
  onTouchMove = onTouchScrollMove,
  onMouseRelease = onTouchScrollRelease
}

function initTouchScroll()
  connect(g_ui, HOOKS)
end

function terminateTouchScroll()
  stopGlide()
  active = nil
  disconnect(g_ui, HOOKS)
end
