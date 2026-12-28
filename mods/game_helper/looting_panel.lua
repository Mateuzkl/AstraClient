-- Looting tab of the Helper. The work is done by classes/auto_loot.lua.
local lootingPanel = {}
modules.game_helper = modules.game_helper or {}
modules.game_helper.lootingPanel = lootingPanel

local AutoLoot = _Helper.AutoLoot

local LIST_LABELS = {
  { id = 'items', option = 'Loot', title = 'Items to loot', help = 'Items that are taken from the corpses.' },
  { id = 'ignored', option = 'Ignore', title = 'Items to ignore', help = 'Never taken, not even with Loot All.' },
  { id = 'containers', option = 'Backpack', title = 'Backpacks',
    help = 'Where the loot goes. They are opened when needed, also the ones inside a full one.\n' ..
      'With an empty list the loot goes to your main backpack.' },
}
local CHECKS = { 'lootAll', 'walkInCombat' }

local panel = nil
local grabber = nil
local editing = nil -- { list, index }
local loading = false

local function child(id) return panel:recursiveGetChildById(id) end

local function selectedList()
  local option = child('listType'):getCurrentOption()
  return option and option.data or 'items'
end

local function showFormItem(text)
  local id = tonumber(tostring(text):match('^%s*(%d+)%s*$')) or AutoLoot.findIdByName(text)
  if id and not g_things.isValidDatId(id, ThingCategoryItem) then id = nil end
  child('form'):recursiveGetChildById('item'):setItemId(id or 0)
end

local function markEditing()
  for _, info in ipairs(LIST_LABELS) do
    for index, row in ipairs(child(info.id):getChildById('list'):getChildren()) do
      row:setOn(editing ~= nil and editing.list == info.id and editing.index == index)
    end
  end
  child('addButton'):setText(editing and tr('Save') or tr('Add'))
  child('cancelButton'):setText(editing and tr('Cancel') or tr('Clear'))
end

function lootingPanel.clearForm()
  if not panel then return end
  editing = nil
  child('itemText'):setText('')
  showFormItem('')
  markEditing()
end

local function editEntry(listName, index)
  local entry = AutoLoot.getProfile()[listName][index]
  if not entry then return end
  editing = { list = listName, index = index }
  for _, info in ipairs(LIST_LABELS) do
    if info.id == listName then child('listType'):setCurrentOption(tr(info.option)) end
  end
  child('itemText'):setText(entry.id and tostring(entry.id) or entry.name)
  markEditing()
end

local function refreshList(info)
  local list = child(info.id):getChildById('list')
  list:destroyChildren()
  for index, entry in ipairs(AutoLoot.getProfile()[info.id]) do
    local row = g_ui.createWidget('LootingEntry', list)
    row:getChildById('icon'):setItemId(entry.id or 0)
    row:getChildById('name'):setText(AutoLoot.getItemLabel(entry))
    row:setTooltip(entry.id and string.format('%s (id %d)', AutoLoot.getItemLabel(entry), entry.id) or
      tr('%s (by name)', entry.name))
    row.onClick = function() editEntry(info.id, index) end
    row:getChildById('remove').onClick = function()
      AutoLoot.removeEntry(info.id, index)
      lootingPanel.refresh()
    end
  end
end

function lootingPanel.refresh()
  if not panel then return end
  local profile = AutoLoot.getProfile()
  if not profile then return end
  loading = true
  child('enableAutoLoot'):setChecked(AutoLoot.isEnabled())
  for _, id in ipairs(CHECKS) do child(id):setChecked(profile[id]) end
  for id in pairs(AutoLoot.LIMITS) do child(id):setText(tostring(profile[id])) end
  loading = false
  for _, info in ipairs(LIST_LABELS) do refreshList(info) end
  lootingPanel.clearForm()
  child('status'):setText(tr('Status: %s', tr(AutoLoot.getStatus())))
  AutoLoot.askNextName()
end

-- Writes the names that the server has just told, without touching the form.
local function refreshNames()
  local profile = AutoLoot.getProfile()
  if not panel or not panel:isVisible() or not profile then return end
  for _, info in ipairs(LIST_LABELS) do
    for index, row in ipairs(child(info.id):getChildById('list'):getChildren()) do
      local entry = profile[info.id][index]
      if entry and entry.id then
        local label = AutoLoot.getItemLabel(entry)
        row:getChildById('name'):setText(label)
        row:setTooltip(string.format('%s (id %d)', label, entry.id))
      end
    end
  end
  AutoLoot.askNextName()
end

function lootingPanel.loadPresets()
  local manager = modules.game_helper.presetManager
  if manager and panel then manager.loadProfileOptions(manager.getLootContext()) end
end

local function submitForm()
  local listName, text = selectedList(), child('itemText'):getText()
  local target = editing
  local sameList = target and target.list == listName
  local ok, message = AutoLoot.setEntry(listName, text, sameList and target.index or nil)
  if not ok then
    modules.game_textmessage.displayFailureMessage(tr(message))
    return
  end
  -- Saved in another list: the old place loses it.
  if target and not sameList then AutoLoot.removeEntry(target.list, target.index) end
  lootingPanel.refresh()
end

local function onPick(mousePosition)
  local widget = g_ui.getRootWidget():recursiveGetChildByPos(mousePosition, false)
  local item = nil
  if widget and widget:getClassName() == 'UIItem' and not widget:isVirtual() then
    item = widget:getItem()
  elseif widget and widget:getClassName() == 'UIGameMap' then
    local tile = widget:getTile(mousePosition)
    local thing = tile and tile:getTopMoveThing()
    if thing and thing:isItem() then item = thing end
  end
  if not item then
    modules.game_textmessage.displayFailureMessage(tr('No item selected!'))
    return
  end
  child('itemText'):setText(tostring(item:getId()))
end

local function pickItem()
  local window = _Helper.getHelperWindow()
  grabber:grabMouse()
  window:hide()
  g_mouse.pushCursor('target')
  grabber.onMouseRelease = function(_, mousePosition)
    grabber.onMouseRelease = nil
    grabber:ungrabMouse()
    g_mouse.popCursor('target')
    window:show()
    onPick(mousePosition)
  end
end

function lootingPanel.init(container)
  panel = container
  grabber = g_ui.createWidget('UIWidget')
  grabber:setVisible(false)
  grabber:setFocusable(false)

  for _, info in ipairs(LIST_LABELS) do
    child('listType'):addOption(tr(info.option), info.id)
    child(info.id):getChildById('title'):setText(tr(info.title))
    child(info.id):getChildById('help'):setTooltip(tr(info.help))
  end

  child('enableAutoLoot').onCheckChange = function(_, checked)
    if not loading then AutoLoot.setEnabled(checked) end
  end
  for _, id in ipairs(CHECKS) do
    child(id).onCheckChange = function(_, checked)
      if not loading then AutoLoot.setOption(id, checked) end
    end
  end
  for id, limit in pairs(AutoLoot.LIMITS) do
    local input = child(id)
    _Helper.setupNumericInput(input, limit.min, limit.max)
    local filter = input.onTextChange
    input.onTextChange = function(widget, text, ...)
      filter(widget, text, ...)
      local value = tonumber(widget:getText())
      if not loading and value and value >= limit.min then AutoLoot.setOption(id, value) end
    end
  end

  child('setKeyButton').onClick = function() manageHotkeys('Enable/Disable Auto Loot') end
  child('pickItem').onClick = pickItem
  child('itemText').onTextChange = function(_, text) showFormItem(text) end
  child('itemText').onEnter = submitForm
  child('addButton').onClick = submitForm
  child('cancelButton').onClick = lootingPanel.clearForm

  local manager = modules.game_helper.presetManager
  local context = manager.buildLootContext()
  context.presetsPanel = child('presetsSection')
  manager.setLootContext(context)
  manager.initPresets(context)

  connect(g_game, { onItemDetails = refreshNames })
  AutoLoot.setStatusCallback(function(text)
    if panel then child('status'):setText(tr('Status: %s', tr(text))) end
  end)
  AutoLoot.onProfileLoaded = lootingPanel.refresh
  AutoLoot.onEnabledChange = function(enabled)
    loading = true
    if panel then child('enableAutoLoot'):setChecked(enabled) end
    loading = false
  end
end

function lootingPanel.terminate()
  disconnect(g_game, { onItemDetails = refreshNames })
  AutoLoot.setStatusCallback(nil)
  AutoLoot.onProfileLoaded = nil
  AutoLoot.onEnabledChange = nil
  if grabber then
    grabber:destroy()
    grabber = nil
  end
  panel = nil
  editing = nil
end
