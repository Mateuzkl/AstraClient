local dialogScript = assert(arg[1], 'missing npcdialog.lua')
local events, cancelled = {}, {}
local function schedule(callback, delay)
  local event = { callback = callback, delay = delay }
  events[#events + 1] = event
  return event
end
addEvent, scheduleEvent = schedule, schedule
removeEvent = function(event) cancelled[event] = true end

local function widget()
  local self = { children = {}, visible = false, pointerCursorActive = false }
  function self:isDestroyed() return false end
  function self:isVisible() return self.visible end
  function self:show() self.visible = true end
  function self:hide() self.visible = false end
  function self:getChildren() return self.children end
  function self:getChildCount() return #self.children end
  function self:destroyChildren() self.children = {} end
  function self:getWidth() return 800 end
  function self:getHeight() return 500 end
  function self:getParent() return nil end
  function self:recursiveGetChildById(id)
    self[id] = rawget(self, id) or widget()
    return self[id]
  end
  function self:getChildById(id) return self:recursiveGetChildById(id) end
  function self:isEnabled() return true end
  function self:clearText() self.text = '' end
  function self:setColoredText(parts) self.text = table.concat(parts, ' ') end
  return setmetatable(self, { __index = function() return function() end end })
end

local root, dialog = widget(), widget()
g_ui = {
  getRootWidget = function() return root end,
  loadUI = function() return dialog end,
  createWidget = function(_, parent)
    local child = widget()
    if parent then parent.children[#parent.children + 1] = child end
    return child
  end
}
local sent, tradeHidden = 0, 0
g_game = {
  isOnline = function() return true end,
  getLocalPlayer = function() return { getPosition = function() return { x = 100, y = 100, z = 7 } end } end,
  getCharacterName = function() return 'Player' end,
  closeNpcChannel = function() sent = sent + 1 end
}
g_map = { getSpectators = function() return {} end }
local now = 0
g_clock = { millis = function() return now end }
m_settings = { getOption = function() return false end }
local chat, dialogDisabled = {}, false
modules = { client_settings = { getOption = function() return dialogDisabled end }, game_console = {
  addNpcReply = function(text, _, name) chat[#chat + 1] = name .. ': ' .. text end,
  isChatEnabled = function() return true end,
  sendNpcMessage = function() sent = sent + 1; return true end
} }
MessageModes = { NpcFrom = 1, NpcFromStartBlock = 2, Failure = 3 }
ExtendedIds = { NpcConversationEnd = 213 }
local extendedCallbacks = {}
ProtocolGame = {
  registerExtendedOpcode = function(opcode, callback)
    assert(not extendedCallbacks[opcode], 'duplicate conversation-end registration')
    extendedCallbacks[opcode] = callback
  end,
  unregisterExtendedOpcode = function(opcode) extendedCallbacks[opcode] = nil end
}
registerMessageMode = function() end
unregisterMessageMode = function() end
tr = function(text, ...) return string.format(text, ...) end
setStringColor = function(parts, text) parts[#parts + 1] = text end
string.trim = function(text) return text:match('^%s*(.-)%s*$') end
isTrading = function() return false end
local shopCloses = 0
closeNpcTrade = function() shopCloses = shopCloses + 1 end
hide = function() tradeHidden = tradeHidden + 1 end

assert(loadfile(dialogScript))()
initNpcDialog()
onNpcPlayerTalk('hi')
assert(tryHandleNpcDialogMessage('Captain', 0, MessageModes.NpcFrom, 'Choose your destination.'))
assert(dialog.visible)

local origin = { x = 100, y = 100, z = 7 }
onNpcDialogPositionChange(nil, { x = 101, y = 101, z = 7 }, origin)
assert(dialog.visible and tradeHidden == 0, 'normal steps closed the NPC dialog')
onNpcDialogPositionChange(nil, origin, { x = 65535, y = 65535, z = 255 })
assert(dialog.visible, 'initial map position closed the dialog')

onNpcDialogPositionChange(nil, { x = 733, y = 973, z = 6 }, origin)
assert(not dialog.visible and tradeHidden == 1, 'travel did not close both windows')
assert(sent == 0, 'travel sent farewell/channel packets to the arrival location')
for _, event in ipairs(events) do
  assert(cancelled[event], 'travel left a pending dialog event')
  event.callback() -- even a stale callback must not resurrect the old dialog
end
assert(not dialog.visible)
assert(not tryHandleNpcDialogMessage('Captain', 0, MessageModes.NpcFrom, 'Late travel reply.'))
assert(not dialog.visible, 'a late reply reopened the old NPC dialog')

onNpcPlayerTalk('hi')
assert(tryHandleNpcDialogMessage('New Captain', 0, MessageModes.NpcFrom, 'Welcome!'))
assert(dialog.visible, 'the next NPC could not open a fresh conversation')
onNpcDialogPositionChange(nil, { x = 100, y = 100, z = 6 }, origin)
assert(not dialog.visible and tradeHidden == 2, 'a floor change did not close the dialog')

-- A server timeout is independent of travel or a shop-close packet. Exercise
-- the registered handler and ensure stale farewell text cannot reopen the UI.
onNpcPlayerTalk('hi')
assert(tryHandleNpcDialogMessage('Captain', 0, MessageModes.NpcFrom, 'Welcome back!'))
local onEnd = assert(extendedCallbacks[213], 'conversation-end handler not registered')
onEnd(nil, 213, 'Another NPC')
onEnd(nil, 213, nil)
assert(dialog.visible and tradeHidden == 2, 'an unrelated release closed the current NPC')
onEnd(nil, 213, 'Captain')
assert(not dialog.visible and tradeHidden == 3, 'server timeout did not close both windows')
assert(sent == 0, 'server timeout sent a duplicate farewell/channel packet')
for _, event in ipairs(events) do
  assert(cancelled[event], 'server timeout left a pending dialog event')
  event.callback()
end
assert(not tryHandleNpcDialogMessage('Captain', 0, MessageModes.NpcFrom, 'Good bye.'))
onEnd(nil, 213, 'Captain')
assert(tradeHidden == 3, 'a duplicate timeout was not idempotent')
onNpcPlayerTalk('hi')
assert(tryHandleNpcDialogMessage('Captain', 0, MessageModes.NpcFrom, 'Hello again!'))
assert(dialog.visible, 'a fresh greeting after timeout could not reopen the UI')
-- On protocol 8.60 the farewell itself may arrive as a start block.
dialog.npcDialogInput.text = 'unsent'
local previousEvent = #events
closeNpcDialog()
closeNpcDialog()
assert(not dialog.visible and sent == 2 and shopCloses == 1, 'X must close once, with one bye and one channel close')
assert(tryHandleNpcDialogMessage('CAPTAIN', 0, MessageModes.NpcFromStartBlock, 'Farewell!'))
assert(not dialog.visible, 'a start-block farewell reopened the dialog after X')
assert(dialog.npcDialogInput.text == '', 'the old draft leaked into the next conversation')
assert(tryHandleNpcDialogMessage('Captain', 0, MessageModes.NpcFrom, 'Late reply.'),
       'a dismissed reply should not select the NPC console tab')
assert(#events == previousEvent, 'a late message scheduled focus or scrolling')
for _, event in ipairs(events) do event.callback() end
assert(not dialog.visible, 'a stale event restored the window')

-- Suppressing one NPC must not disable server greetings from other NPCs.
assert(tryHandleNpcDialogMessage('Banker', 0, MessageModes.NpcFromStartBlock, 'Welcome!'))
assert(dialog.visible)
local count = dialog.npcDialogBuffer:getChildCount()
assert(tryHandleNpcDialogMessage('Captain', 0, MessageModes.NpcFromStartBlock, 'Good bye.'))
assert(dialog.npcDialogBuffer:getChildCount() == count, 'a late farewell replaced the new NPC')
onEnd(nil, 213, 'Captain')
assert(dialog.visible, 'a late end packet closed another NPC')
onNpcPlayerTalk('bye')
assert(not dialog.visible and sent == 3, 'a typed bye must not send a second bye')
assert(tryHandleNpcDialogMessage('Banker', 0, MessageModes.NpcFromStartBlock, 'Farewell!'))
assert(not dialog.visible)
onNpcConversationAttempt('  HI ')
assert(tryHandleNpcDialogMessage('Banker', 0, MessageModes.NpcFromStartBlock, 'Welcome again!'))
assert(dialog.visible, 'local greeting did not rearm a dismissed NPC')
closeNpcDialog()
onNpcPlayerTalk('hello')
assert(tryHandleNpcDialogMessage('Banker', 0, MessageModes.NpcFromStartBlock, 'Farewell!'))
assert(not dialog.visible, 'a farewell that crossed the greeting reopened the dialog')
assert(tryHandleNpcDialogMessage('Banker', 0, MessageModes.NpcFrom, 'Hello!'))
assert(dialog.visible, 'NPC-channel greeting did not rearm a dismissed NPC')
local function runEvents()
  local pending = events
  events = {}
  for _, event in ipairs(pending) do
    if not cancelled[event] then event.callback() end
  end
end
local shown = dialog.npcDialogBuffer:getChildCount()
local lines = {}
for _, label in ipairs(dialog.npcDialogBuffer:getChildren()) do
  local said = rawget(label, 'text')
  if said and said:find('Banker says', 1, true) then lines[#lines + 1] = said end
end
assert(#lines == 2 and lines[1]:find('Farewell!', 1, true) and lines[2]:find('Hello!', 1, true),
       'both quick replies must be shown, in order')
runEvents()
assert(dialog.npcDialogBuffer:getChildCount() == shown, 'a held reply was shown twice')

-- Greeting one NPC must not let the late farewell of another one through.
for _, mode in ipairs({ MessageModes.NpcFrom, MessageModes.NpcFromStartBlock }) do
  closeNpcDialog()
  onNpcConversationAttempt('hi')
  assert(tryHandleNpcDialogMessage('Captain', 0, MessageModes.NpcFrom, 'Welcome!'))
  local lines = dialog.npcDialogBuffer:getChildCount()
  assert(tryHandleNpcDialogMessage('Banker', 0, mode, 'Farewell!'))
  assert(dialog.visible and dialog.npcDialogBuffer:getChildCount() == lines,
         'greeting an NPC let the farewell of another one replace it')
  runEvents()
  assert(dialog.npcDialogBuffer:getChildCount() == lines, 'a held farewell replaced the new NPC')
  assert(table.remove(chat) == 'Banker: Farewell!' and #chat == 0, 'a reply that the dialog cannot show goes to the chat')
  closeNpcDialog()
  assert(tryHandleNpcDialogMessage('Captain', 0, mode, 'Good bye.'))
  onNpcConversationAttempt('hi')
  assert(tryHandleNpcDialogMessage('Banker', 0, MessageModes.NpcFrom, 'Hello!'))
  assert(dialog.visible, 'only one farewell may be consumed')
end

-- An NPC that never says goodbye must still answer a later greeting.
closeNpcDialog()
onNpcConversationAttempt('hi')
now = now + 3000
assert(tryHandleNpcDialogMessage('Banker', 0, MessageModes.NpcFrom, 'Hello!'))
assert(dialog.visible, 'a farewell that never came swallowed a later greeting')

-- Even right after closing, the only reply is the greeting and must be shown.
closeNpcDialog()
now = now + 800
onNpcConversationAttempt('hi')
assert(tryHandleNpcDialogMessage('Banker', 0, MessageModes.NpcFrom, 'Hello!'))
assert(not dialog.visible and events[#events].delay == 1300, 'the first reply must wait for the gap between bye and hi')
runEvents()
assert(dialog.visible, 'a quick greeting stayed hidden')

-- The option may be turned off while a reply waits.
closeNpcDialog()
onNpcConversationAttempt('hi')
assert(tryHandleNpcDialogMessage('Banker', 0, MessageModes.NpcFrom, 'Hello!'))
dialogDisabled = true
runEvents()
dialogDisabled = false
assert(not dialog.visible and table.remove(chat) == 'Banker: Hello!', 'a waiting reply was lost with the dialog off')
assert(tryHandleNpcDialogMessage('Banker', 0, MessageModes.NpcFrom, 'Hello again!') and dialog.visible)

-- The end of the old conversation proves that the held reply was its farewell.
closeNpcDialog()
onNpcConversationAttempt('hi')
assert(tryHandleNpcDialogMessage('Banker', 0, MessageModes.NpcFromStartBlock, 'Farewell!'))
onEnd(nil, 213, 'Banker')
runEvents()
assert(not dialog.visible, 'a finished conversation came back')

-- The same holds for an NPC that the server closed.
onNpcConversationAttempt('hi')
assert(tryHandleNpcDialogMessage('Banker', 0, MessageModes.NpcFrom, 'Hello!'))
onEnd(nil, 213, 'Banker')
onNpcConversationAttempt('hi')
assert(tryHandleNpcDialogMessage('Captain', 0, MessageModes.NpcFrom, 'Welcome!'))
runEvents()
local captainLines = dialog.npcDialogBuffer:getChildCount()
assert(tryHandleNpcDialogMessage('Banker', 0, MessageModes.NpcFromStartBlock, 'Good bye.'))
runEvents()
assert(dialog.visible and dialog.npcDialogBuffer:getChildCount() == captainLines,
       'the late farewell of a timed out NPC replaced the new one')
closeNpcDialog()
onNpcDialogGameEnd()
assert(tryHandleNpcDialogMessage('Banker', 0, MessageModes.NpcFromStartBlock, 'Welcome!'))
assert(dialog.visible, 'dismissal survived a new session')
terminateNpcDialog()
assert(not extendedCallbacks[213], 'unloading left the conversation-end handler registered')
print('NPC travel, timeout, dismissal and greeting lifecycle passed')
