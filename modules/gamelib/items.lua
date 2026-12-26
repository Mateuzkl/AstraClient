ItemsDatabase = ItemsDatabase or {}

ItemsDatabase.rarityColors = ItemsDatabase.rarityColors or {
  gold = '#F0F000',
  yellow = '#F0F000',
  purple = '#FF68FF',
  blue = '#20A0FF',
  green = '#00F000',
  grey = '#AAAAAA',
  white = '#F0F0F0'
}

-- Colours of the loot messages, "#RRGGBB". The items keep their rarity colours.
ItemsDatabase.lootMessageColors = {
  prefix = '#FFFFFF', -- "Loot of a dragon:"
  empty = '#FFFFFF'   -- the whole "Loot of a rat: nothing." line; "#A0A0A0" makes it grey
}

ItemsDatabase.rarityFrameImage = '/images/ui/rarity_frames'
ItemsDatabase.rarityCornerFrameImage = '/images/ui/containerslot-coloredges'

local function isRarityImageSource(source)
  return type(source) == 'string' and (
    source:find('/images/ui/rarity_', 1, true) or
    source:find('/images/ui/containerslot-coloredges', 1, true)
  )
end

local function getRarityDefaultImageSource(widget)
  if widget.rarityDefaultImageSource ~= nil and not isRarityImageSource(widget.rarityDefaultImageSource) then
    return widget.rarityDefaultImageSource
  end

  if widget.getImageSource then
    local source = widget:getImageSource()
    if source ~= nil and not isRarityImageSource(source) then
      widget.rarityDefaultImageSource = source
      return source
    end
  end

  local className = widget.getClassName and widget:getClassName() or nil
  if className == 'Item' then
    widget.rarityDefaultImageSource = '/images/ui/item'
  elseif className == 'BigItem' then
    widget.rarityDefaultImageSource = '/images/ui/item66'
  else
    widget.rarityDefaultImageSource = ''
  end

  return widget.rarityDefaultImageSource
end

local function isRarityDisabledValue(value)
  return value == false or value == 'false' or value == 0 or value == '0'
end

local function shouldDrawRarityOnWidget(widget)
  local current = widget
  while current do
    if isRarityDisabledValue(current.drawRarity) then
      return false
    end
    current = current.getParent and current:getParent() or nil
  end
  return true
end

function ItemsDatabase.shouldDrawRarity(widget)
  return shouldDrawRarityOnWidget(widget)
end

local function isInventoryRarityWidget(widget)
  local current = widget
  while current do
    if current.getId and current:getId() == 'inventoryWindow' then
      return true
    end
    current = current.getParent and current:getParent() or nil
  end
  return false
end

local function getRarityClipForValue(value)
  value = tonumber(value) or 0

  if value >= 1000000 then
    return '128 0 32 32'
  elseif value >= 100000 then
    return '96 0 32 32'
  elseif value >= 10000 then
    return '64 0 32 32'
  elseif value >= 1000 then
    return '32 0 32 32'
  elseif value >= 50 then
    return '0 0 32 32'
  end

  return nil
end

local function toClipObject(clip)
  if not clip then
    return nil
  end

  local x, y, width, height = clip:match('(%d+) (%d+) (%d+) (%d+)')
  if not x then
    return nil
  end

  return { x = tonumber(x), y = tonumber(y), width = tonumber(width), height = tonumber(height) }
end

ItemsDatabase.fixedValues = ItemsDatabase.fixedValues or {
  [3031] = 1,
  [3035] = 100,
  [3043] = 10000
}

ItemsDatabase.serverValues = ItemsDatabase.serverValues or {}
ItemsDatabase.serverDetails = ItemsDatabase.serverDetails or {}
ItemsDatabase.lootValueState = ItemsDatabase.lootValueState or 1
ItemsDatabase.serverValueCacheLoaded = ItemsDatabase.serverValueCacheLoaded or false
ItemsDatabase.serverValueCacheSaveEvent = ItemsDatabase.serverValueCacheSaveEvent or nil
ItemsDatabase.serverValueCacheLoadEvent = ItemsDatabase.serverValueCacheLoadEvent or nil
ItemsDatabase.rarityFrameRefreshEvent = ItemsDatabase.rarityFrameRefreshEvent or nil
ItemsDatabase.serverValueCacheData = ItemsDatabase.serverValueCacheData or nil
ItemsDatabase.serverValueCacheDirty = ItemsDatabase.serverValueCacheDirty or false
ItemsDatabase.dirtyRarityItemIds = ItemsDatabase.dirtyRarityItemIds or {}
ItemsDatabase.refreshAllTrackedRarityWidgets = ItemsDatabase.refreshAllTrackedRarityWidgets or false
-- Track Lua records containing native weak references, not transient userdata
-- identities. The same C++ widget can be pushed as different Lua userdata.
ItemsDatabase.rarityWidgetsByItemId = {}
ItemsDatabase.rarityWidgetItemIds = {}
ItemsDatabase.rarityRefreshGeneration = (ItemsDatabase.rarityRefreshGeneration or 0) + 1

local SERVER_VALUE_CACHE_SCHEMA = 2
local SERVER_VALUE_CACHE_SAVE_DELAY = 5000
local MAX_SERVER_ITEM_ID = 0xFFFF
local PERSISTED_DETAIL_FIELDS = {
  'name',
  'defaultValue',
  'defaultBuyPrice',
  'averageMarketValue'
}

local function getServerValueCacheFile()
  if not LoadedPlayer or not LoadedPlayer.isLoaded or not LoadedPlayer:isLoaded() then
    return nil
  end

  if not g_resources.directoryExists("/characterdata/") then
    g_resources.makeDir("/characterdata/")
  end

  local directory = "/characterdata/" .. LoadedPlayer:getId() .. "/"
  if not g_resources.directoryExists(directory) then
    g_resources.makeDir(directory)
  end

  return directory .. "itemprices.json"
end

local function readServerValueCache()
  local file = getServerValueCacheFile()
  if not file or not g_resources.fileExists(file) then
    return {}
  end

  local ok, data = pcall(function()
    return json.decode(g_resources.readFileContents(file))
  end)

  if ok and type(data) == 'table' then
    return data
  end
  return {}
end

local function copyPersistedServerDetails(details)
  if type(details) ~= 'table' then
    return nil
  end

  local result = {}
  for _, field in ipairs(PERSISTED_DETAIL_FIELDS) do
    result[field] = details[field]
  end
  return result
end

local function persistedServerDetailsEqual(left, right)
  if type(left) ~= 'table' or type(right) ~= 'table' then
    return left == right
  end

  for _, field in ipairs(PERSISTED_DETAIL_FIELDS) do
    if left[field] ~= right[field] then
      return false
    end
  end
  return true
end

-- itemprices.json is shared with Cyclopedia. Keep the non-rarity sections intact,
-- while making ItemsDatabase the single owner of canonical server values/details.
function ItemsDatabase.prepareServerValueCacheData(data)
  data = type(data) == 'table' and data or {}
  data.primaryLootValueSources = data.primaryLootValueSources or {}
  data.customSalePrices = data.customSalePrices or {}
  data.serverValueSchema = SERVER_VALUE_CACHE_SCHEMA
  data.serverValues = {}
  data.serverDetails = {}

  for itemId, value in pairs(ItemsDatabase.serverValues or {}) do
    value = tonumber(value) or 0
    if value > 0 then
      data.serverValues[tostring(itemId)] = value
    end
  end

  for itemId, details in pairs(ItemsDatabase.serverDetails or {}) do
    local persisted = copyPersistedServerDetails(details)
    if persisted then
      data.serverDetails[tostring(itemId)] = persisted
    end
  end

  return data
end

function ItemsDatabase.adoptServerValueCacheData(data)
  if type(data) == 'table' then
    ItemsDatabase.serverValueCacheData = data
  end
end

function ItemsDatabase.loadServerValueCache()
  if ItemsDatabase.serverValueCacheLoaded then
    return
  end

  local data = readServerValueCache()
  ItemsDatabase.serverValueCacheData = data

  -- Older clients mixed per-stack loot totals into serverValues. Those values are
  -- intentionally ignored once and replaced by the canonical ItemValues packet.
  local cacheSchema = tonumber(data.serverValueSchema)
  if cacheSchema == SERVER_VALUE_CACHE_SCHEMA then
    for k, value in pairs(data.serverValues or {}) do
      local itemId = tonumber(k)
      local itemValue = tonumber(value)
      if itemId and itemId > 0 and itemId <= MAX_SERVER_ITEM_ID and
          itemValue and itemValue > 0 and itemValue < math.huge and
          not ItemsDatabase.serverValues[itemId] then
        ItemsDatabase.serverValues[itemId] = itemValue
      end
    end
  end

  local detailsSchemaCompatible = data.serverValueSchema == nil or
    (cacheSchema and cacheSchema <= SERVER_VALUE_CACHE_SCHEMA)
  if detailsSchemaCompatible then
    for k, details in pairs(data.serverDetails or {}) do
      local itemId = tonumber(k)
      if itemId and itemId > 0 and itemId <= MAX_SERVER_ITEM_ID and
          type(details) == 'table' and not ItemsDatabase.serverDetails[itemId] then
        ItemsDatabase.serverDetails[itemId] = details
      end
    end
  end

  ItemsDatabase.serverValueCacheLoaded = true
  ItemsDatabase.scheduleRarityFrameRefresh()
end

function ItemsDatabase.saveServerValueCache()
  if not ItemsDatabase.serverValueCacheDirty then
    return true
  end

  if type(ItemsDatabase.serverValueCacheData) ~= 'table' then
    return false
  end

  local file = getServerValueCacheFile()
  if not file then
    return false
  end

  local data = ItemsDatabase.prepareServerValueCacheData(ItemsDatabase.serverValueCacheData)
  ItemsDatabase.serverValueCacheData = data

  local ok, encoded = pcall(function()
    return json.encode(data)
  end)
  if not ok or not encoded then
    return false
  end

  local written, writeResult = pcall(function()
    return g_resources.writeFileContents(file, encoded)
  end)
  if not written or writeResult == false then
    return false
  end

  ItemsDatabase.serverValueCacheDirty = false
  return true
end

function ItemsDatabase.scheduleServerValueCacheSave()
  if not ItemsDatabase.serverValueCacheDirty then
    return
  end

  if ItemsDatabase.serverValueCacheSaveEvent then
    return
  end

  local generation = ItemsDatabase.rarityRefreshGeneration
  ItemsDatabase.serverValueCacheSaveEvent = scheduleEvent(function()
    if generation ~= ItemsDatabase.rarityRefreshGeneration then return end
    ItemsDatabase.serverValueCacheSaveEvent = nil
    ItemsDatabase.saveServerValueCache()
  end, SERVER_VALUE_CACHE_SAVE_DELAY)
end

function ItemsDatabase.markServerValueCacheDirty()
  ItemsDatabase.serverValueCacheDirty = true
  ItemsDatabase.scheduleServerValueCacheSave()
end

-- The debounced save and the rarity refresh belong to the character that scheduled them.
-- Left pending across a character switch, the save would write the outgoing character's
-- prices into the incoming character's file and the refresh would walk a torn-down UI.
function ItemsDatabase.cancelPendingCacheEvents()
  ItemsDatabase.rarityRefreshGeneration = ItemsDatabase.rarityRefreshGeneration + 1
  if ItemsDatabase.serverValueCacheSaveEvent then
    removeEvent(ItemsDatabase.serverValueCacheSaveEvent)
    ItemsDatabase.serverValueCacheSaveEvent = nil
  end

  if ItemsDatabase.serverValueCacheLoadEvent then
    removeEvent(ItemsDatabase.serverValueCacheLoadEvent)
    ItemsDatabase.serverValueCacheLoadEvent = nil
  end

  if ItemsDatabase.rarityFrameRefreshEvent then
    removeEvent(ItemsDatabase.rarityFrameRefreshEvent)
    ItemsDatabase.rarityFrameRefreshEvent = nil
  end
end

if not ItemsDatabase.serverValueCacheConnected then
  ItemsDatabase.serverValueCacheConnected = true
  connect(g_game, {
    onGameStart = function()
      ItemsDatabase.cancelPendingCacheEvents()
      ItemsDatabase.serverValues = {}
      ItemsDatabase.serverDetails = {}
      ItemsDatabase.serverValueCacheLoaded = false
      ItemsDatabase.serverValueCacheData = nil
      ItemsDatabase.serverValueCacheDirty = false
      ItemsDatabase.dirtyRarityItemIds = {}
      ItemsDatabase.refreshAllTrackedRarityWidgets = false
      ItemsDatabase.rarityWidgetsByItemId = {}
      ItemsDatabase.rarityWidgetItemIds = {}
      local generation = ItemsDatabase.rarityRefreshGeneration
      ItemsDatabase.serverValueCacheLoadEvent = scheduleEvent(function()
        if generation ~= ItemsDatabase.rarityRefreshGeneration then return end
        ItemsDatabase.serverValueCacheLoadEvent = nil
        ItemsDatabase.loadServerValueCache()
      end, 100)
    end,
    onGameEnd = function()
      -- Flush what is pending for this character before dropping the events.
      ItemsDatabase.saveServerValueCache()
      ItemsDatabase.cancelPendingCacheEvents()
      ItemsDatabase.dirtyRarityItemIds = {}
      ItemsDatabase.refreshAllTrackedRarityWidgets = false
      ItemsDatabase.rarityWidgetsByItemId = {}
      ItemsDatabase.rarityWidgetItemIds = {}
    end
  })
end

local function clampLootValueState(value)
  value = tonumber(value) or 0
  return math.min(math.max(value, 0), 2)
end

function g_game.setLootValueState(value)
  local state = clampLootValueState(value)
  if ItemsDatabase.lootValueState ~= state then
    ItemsDatabase.lootValueState = state
    ItemsDatabase.scheduleRarityFrameRefresh()
  end
end

g_game.getLootValueState = g_game.getLootValueState or function()
  return ItemsDatabase.lootValueState
end

local function getRarityItemId(item)
  local itemId = tonumber(item)
  if itemId then
    return itemId
  end

  if not item or not item.getId then
    return nil
  end

  local ok, id = pcall(function()
    return item:getId()
  end)
  return ok and tonumber(id) or nil
end

local function untrackRarityRecord(record)
  local oldItemId = ItemsDatabase.rarityWidgetItemIds[record]
  if not oldItemId then
    return
  end

  local bucket = ItemsDatabase.rarityWidgetsByItemId[oldItemId]
  if bucket then
    bucket[record] = nil
    if next(bucket) == nil then
      ItemsDatabase.rarityWidgetsByItemId[oldItemId] = nil
    end
  end
  ItemsDatabase.rarityWidgetItemIds[record] = nil
end

function ItemsDatabase.untrackRarityWidget(widget)
  local record = widget and widget.itemsDatabaseRarityRecord
  if record then untrackRarityRecord(record) end
end

function ItemsDatabase.trackRarityWidget(widget, item, corner)
  local itemId = getRarityItemId(item)
  if not itemId or itemId ~= itemId or itemId <= 0 or itemId > MAX_SERVER_ITEM_ID then
    ItemsDatabase.untrackRarityWidget(widget)
    return nil
  end

  local record = widget.itemsDatabaseRarityRecord
  if not record then
    if not widget.getItem then return nil end
    local resolve
    if widget.getWeakReference then
      resolve = widget:getWeakReference()
    else
      -- Compatibility for older executables; do not keep their widgets alive.
      local weak = setmetatable({widget}, { __mode = 'v' })
      resolve = function() return weak[1] end
    end
    record = {resolve = resolve, isDestroyed = widget.isDestroyed, getItem = widget.getItem}
    widget.itemsDatabaseRarityRecord = record
    connect(widget, { onDestroy = function() untrackRarityRecord(record) end })
  end
  local oldItemId = ItemsDatabase.rarityWidgetItemIds[record]
  if oldItemId and oldItemId ~= itemId then
    local oldBucket = ItemsDatabase.rarityWidgetsByItemId[oldItemId]
    if oldBucket then
      oldBucket[record] = nil
      if next(oldBucket) == nil then
        ItemsDatabase.rarityWidgetsByItemId[oldItemId] = nil
      end
    end
  end

  local bucket = ItemsDatabase.rarityWidgetsByItemId[itemId]
  if not bucket then
    bucket = {}
    ItemsDatabase.rarityWidgetsByItemId[itemId] = bucket
  end

  ItemsDatabase.rarityWidgetItemIds[record] = itemId
  record.corner = corner
  bucket[record] = true
  return itemId
end

local function refreshTrackedRarityWidget(record, expectedItemId)
  if ItemsDatabase.rarityWidgetItemIds[record] ~= expectedItemId then return end
  local widget = record.resolve()
  if not widget then untrackRarityRecord(record); return end
  -- Call the already resolved native methods: never enter userdata __index
  -- before proving that this widget is still alive in the current session.
  local ok, refreshed = pcall(function()
    if record.isDestroyed and record.isDestroyed(widget) then
      return false
    end
    local item = record.getItem(widget)
    if getRarityItemId(item) ~= expectedItemId then
      return false
    end
    ItemsDatabase.setRarityItem(widget, item, record.corner)
    return true
  end)
  if not ok or not refreshed then
    untrackRarityRecord(record)
  end
end

function ItemsDatabase.refreshVisibleRarityFrames(itemIds)
  if itemIds then
    for itemId in pairs(itemIds) do
      local bucket = ItemsDatabase.rarityWidgetsByItemId[itemId]
      if bucket then
        for record in pairs(bucket) do
          refreshTrackedRarityWidget(record, itemId)
        end
        if next(bucket) == nil then
          ItemsDatabase.rarityWidgetsByItemId[itemId] = nil
        end
      end
    end
    return
  end

  for record, itemId in pairs(ItemsDatabase.rarityWidgetItemIds) do
    refreshTrackedRarityWidget(record, itemId)
  end
end

function ItemsDatabase.scheduleRarityFrameRefresh(itemId)
  itemId = tonumber(itemId)
  if itemId and itemId > 0 then
    if not ItemsDatabase.rarityWidgetsByItemId[itemId] then
      return
    end
    ItemsDatabase.dirtyRarityItemIds[itemId] = true
  else
    ItemsDatabase.refreshAllTrackedRarityWidgets = true
  end

  if ItemsDatabase.rarityFrameRefreshEvent then
    return
  end

  local generation = ItemsDatabase.rarityRefreshGeneration
  ItemsDatabase.rarityFrameRefreshEvent = addEvent(function()
    if generation ~= ItemsDatabase.rarityRefreshGeneration then return end
    ItemsDatabase.rarityFrameRefreshEvent = nil
    local refreshAll = ItemsDatabase.refreshAllTrackedRarityWidgets
    local dirtyItemIds = ItemsDatabase.dirtyRarityItemIds
    ItemsDatabase.refreshAllTrackedRarityWidgets = false
    ItemsDatabase.dirtyRarityItemIds = {}
    if refreshAll then
      ItemsDatabase.refreshVisibleRarityFrames()
    else
      ItemsDatabase.refreshVisibleRarityFrames(dirtyItemIds)
    end
  end)
end

function ItemsDatabase.registerServerItemValue(itemId, value)
  itemId = tonumber(itemId)
  value = tonumber(value)
  if not itemId or itemId ~= itemId or itemId <= 0 or itemId > MAX_SERVER_ITEM_ID or
      not value or value ~= value or value <= 0 or value >= math.huge then
    return false
  end

  if ItemsDatabase.serverValues[itemId] == value then
    return false
  end

  ItemsDatabase.serverValues[itemId] = value
  ItemsDatabase.markServerValueCacheDirty()
  ItemsDatabase.scheduleRarityFrameRefresh(itemId)
  return true
end

function ItemsDatabase.registerServerItemDetails(itemId, details)
  itemId = tonumber(itemId)
  if not itemId or itemId ~= itemId or itemId <= 0 or itemId > MAX_SERVER_ITEM_ID or
      type(details) ~= 'table' then
    return false
  end

  local oldDetails = ItemsDatabase.serverDetails[itemId]
  local detailsChanged = not persistedServerDetailsEqual(oldDetails, details)
  ItemsDatabase.serverDetails[itemId] = details
  if detailsChanged then
    ItemsDatabase.markServerValueCacheDirty()
  end

  local value = tonumber(details.defaultValue) or 0
  if value <= 0 then
    value = tonumber(details.averageMarketValue) or 0
  end
  if value > 0 then
    return ItemsDatabase.registerServerItemValue(itemId, value) or detailsChanged
  end
  return detailsChanged
end

function ItemsDatabase.getServerItemDetails(itemId)
  return ItemsDatabase.serverDetails[tonumber(itemId) or 0]
end

function ItemsDatabase.hasServerItemDetails(itemId)
  return ItemsDatabase.getServerItemDetails(itemId) ~= nil
end

local function safeCall(object, method)
  if not object or not object[method] then
    return nil
  end

  local ok, value = pcall(function()
    return object[method](object)
  end)

  if ok then
    return tonumber(value) or 0
  end

  return nil
end

local function getNpcPriceValue(item)
  if not item or not item.getNPCSaleData then
    return 0
  end

  local ok, npcData = pcall(function()
    return item:getNPCSaleData()
  end)

  if not ok or type(npcData) ~= 'table' then
    return 0
  end

  local bestBuyPrice = 0
  local bestSellPrice = 0
  for _, offer in pairs(npcData) do
    if type(offer) == 'table' then
      local buyPrice = tonumber(offer.buyPrice or offer.buy or offer.itemBuyPrice) or 0
      local sellPrice = tonumber(offer.salePrice or offer.sellPrice or offer.sell or offer.itemSellPrice) or 0
      bestBuyPrice = math.max(bestBuyPrice, buyPrice)
      bestSellPrice = math.max(bestSellPrice, sellPrice)
    end
  end

  return bestSellPrice > 0 and bestSellPrice or bestBuyPrice
end

function ItemsDatabase.hasColorLootMarkup(text)
  return type(text) == 'string' and text:find('{%d+:?%d*|.-}') ~= nil
end

local function getLootMessageColor(name)
  local colors = ItemsDatabase.lootMessageColors
  local color = type(colors) == 'table' and colors[name]
  if type(color) == 'string' and (color:match('^#%x%x%x%x%x%x$') or color:match('^#%x%x%x%x%x%x%x%x$')) then
    return color
  end
  return '#FFFFFF'
end

-- Splits "Loot of a rat: nothing." after the colon. Returns nil for other messages.
local function splitLootMessage(text)
  if type(text) ~= 'string' or not (text:find('^Loot of ') or text:find('^Loot de ')) then
    return nil
  end
  return text:match('^([^{}]-:)(%s.*)$')
end

-- Only "nothing" or "nada", with punctuation and notes like "(due to low stamina)".
local function isEmptyLoot(content)
  content = content:lower():gsub('%b()', ''):gsub('[%s%.]+', '')
  return content == 'nothing' or content == 'nada'
end

function ItemsDatabase.isLootMessage(text)
  return splitLootMessage(text) ~= nil
end

function ItemsDatabase.getItemValue(itemOrId)
  local item = itemOrId
  local itemId = tonumber(itemOrId)

  if type(itemOrId) ~= 'number' and type(itemOrId) ~= 'string' and itemOrId and itemOrId.getId then
    local ok, id = pcall(function()
      return itemOrId:getId()
    end)

    if ok then
      itemId = tonumber(id)
    end
  end

  if itemId and ItemsDatabase.fixedValues[itemId] then
    return ItemsDatabase.fixedValues[itemId]
  end

  local details = itemId and ItemsDatabase.getServerItemDetails(itemId) or nil
  if details then
    local value = tonumber(details.defaultValue) or 0
    if value > 0 then
      return value
    end
    value = tonumber(details.averageMarketValue) or 0
    if value > 0 then
      return value
    end
  end

  if itemId and ItemsDatabase.serverValues[itemId] then
    return ItemsDatabase.serverValues[itemId]
  end

  local prices = Analyzer and Analyzer.analyzers and Analyzer.analyzers.customPrices or {}
  local customValue = itemId and (prices[tostring(itemId)] or prices[itemId])
  if tonumber(customValue) and tonumber(customValue) > 0 then
    return tonumber(customValue)
  end

  if type(itemOrId) == 'number' or type(itemOrId) == 'string' then
    item = itemId and Item and Item.create and Item.create(itemId, 1) or nil
  end

  local value = safeCall(item, 'getPriceValue')
  if value and value > 0 then
    return value
  end

  value = safeCall(item, 'getAverageMarketValue')
  if value and value > 0 then
    return value
  end

  value = safeCall(item, 'getDefaultValue')
  if value and value > 0 then
    return value
  end

  value = getNpcPriceValue(item)
  if value and value > 0 then
    return value
  end

  local cyclopediaItems = modules and modules.game_cyclopedia and modules.game_cyclopedia.CyclopediaItems
  if cyclopediaItems and cyclopediaItems.getCurrentItemValue and item then
    local ok, currentValue = pcall(function()
      return cyclopediaItems.getCurrentItemValue(item)
    end)

    if ok and tonumber(currentValue) and tonumber(currentValue) > 0 then
      return tonumber(currentValue)
    end
  end

  local thingType = itemId and g_things and g_things.findItemTypeByClientId and g_things.findItemTypeByClientId(itemId)
  value = safeCall(thingType, 'getMeanPrice')
  if value and value > 0 then
    return value
  end

  return 0
end

function ItemsDatabase.getRarityForValue(value)
  value = tonumber(value) or 0

  if value >= 1000000 then
    return 'gold'
  elseif value >= 100000 then
    return 'purple'
  elseif value >= 10000 then
    return 'blue'
  elseif value >= 1000 then
    return 'green'
  elseif value >= 50 then
    return 'white'
  end

  return nil
end

function ItemsDatabase.getColorForValue(value)
  value = tonumber(value) or 0

  if value >= 1000000 then
    return ItemsDatabase.rarityColors.gold
  elseif value >= 100000 then
    return ItemsDatabase.rarityColors.purple
  elseif value >= 10000 then
    return ItemsDatabase.rarityColors.blue
  elseif value >= 1000 then
    return ItemsDatabase.rarityColors.green
  elseif value >= 50 then
    return ItemsDatabase.rarityColors.grey
  end

  return ItemsDatabase.rarityColors.white
end

function ItemsDatabase.getItemColor(itemOrId)
  return ItemsDatabase.getColorForValue(ItemsDatabase.getItemValue(itemOrId))
end

function ItemsDatabase.getRarityFrame(itemOrId, corner)
  local clip, imagePath = ItemsDatabase.getClipAndImagePath(itemOrId, corner)
  return clip and imagePath or nil
end

function ItemsDatabase.getClipAndImagePath(itemOrId, corner, defaultImageSource)
  if not itemOrId then
    return nil, nil, nil
  end

  local state = ItemsDatabase.getLootValueState(corner)
  if state <= 0 then
    return nil, defaultImageSource, nil
  end

  local clip = getRarityClipForValue(ItemsDatabase.getItemValue(itemOrId))
  local imagePath = clip and (state == 2 and ItemsDatabase.rarityCornerFrameImage or ItemsDatabase.rarityFrameImage) or defaultImageSource

  return clip, imagePath, toClipObject(clip)
end

function ItemsDatabase.getLootValueState(corner)
  if corner ~= nil then
    return corner and 2 or 1
  end

  local state = ItemsDatabase.lootValueState
  if g_game.getLootValueState then
    local ok, value = pcall(function()
      return g_game.getLootValueState()
    end)

    if ok then
      state = value
    end
  end

  return clampLootValueState(state)
end

-- fromPlayer: somebody typed the text, so it is not a loot message even if it looks like one.
function ItemsDatabase.setColorLootMessage(text, defaultColor, fromPlayer)
  local result = {}
  local lastEnd = 1
  defaultColor = defaultColor or ItemsDatabase.rarityColors.white

  local function add(textPart, color)
    if textPart and textPart ~= '' then
      table.insert(result, textPart)
      table.insert(result, color or defaultColor)
    end
  end

  if type(text) ~= 'string' then
    return result
  end

  local prefix, content
  if not fromPlayer then
    prefix, content = splitLootMessage(text)
  end
  if prefix then
    if isEmptyLoot(content) then
      add(text, getLootMessageColor('empty'))
      return result
    end

    add(prefix, getLootMessageColor('prefix'))
    lastEnd = #prefix + 1
    if ItemsDatabase.hasColorLootMarkup(content) then
      defaultColor = getLootMessageColor('prefix')
    end
  end

  for start, itemId, itemValue, itemText, finish in text:gmatch('(){(%d+):?(%d*)|(.-)}()') do
    itemId = tonumber(itemId)
    itemValue = tonumber(itemValue)

    -- The markup value belongs to this loot stack (unit value * count). It is
    -- intentionally transient: canonical unit values arrive via ItemValues.
    local color
    if itemValue and itemValue > 0 and itemValue < math.huge then
      color = ItemsDatabase.getColorForValue(itemValue)
    elseif itemId and itemId > 0 and itemId <= MAX_SERVER_ITEM_ID then
      color = ItemsDatabase.getItemColor(itemId)
    else
      color = defaultColor
    end

    add(text:sub(lastEnd, start - 1), defaultColor)
    add(itemText, color)
    lastEnd = finish
  end

  add(text:sub(lastEnd), defaultColor)
  return result
end

local function applyRarityAppearance(widget, clip, imageSource)
  if widget.setImageClip and widget.itemsDatabaseRarityClip ~= clip then
    widget:setImageClip(clip)
    widget.itemsDatabaseRarityClip = clip
  end

  if widget.itemsDatabaseRarityImageSource ~= imageSource then
    widget:setImageSource(imageSource)
    widget.itemsDatabaseRarityImageSource = imageSource
  end
end

function ItemsDatabase.setRarityItem(widget, item, corner)
  if not widget or not widget.setImageSource then
    return
  end

  local defaultImageSource = getRarityDefaultImageSource(widget)
  local defaultImageClip = defaultImageSource == '/images/ui/item66' and '0 0 66 66' or '0 0 34 34'

  if not shouldDrawRarityOnWidget(widget) then
    ItemsDatabase.untrackRarityWidget(widget)
    applyRarityAppearance(widget, defaultImageClip, defaultImageSource or '')
    return
  end

  pcall(function()
    if isInventoryRarityWidget(widget) then
      ItemsDatabase.untrackRarityWidget(widget)
      return
    end

    local enabled = not g_game.getFeature or g_game.getFeature(GameColorizedLootValue)
    local clip, imagePath
    if enabled then
      ItemsDatabase.trackRarityWidget(widget, item, corner)
      clip, imagePath = ItemsDatabase.getClipAndImagePath(item, corner, defaultImageSource)
    else
      ItemsDatabase.untrackRarityWidget(widget)
    end

    applyRarityAppearance(widget, clip or defaultImageClip, imagePath or defaultImageSource or '')
  end)
end

local function clampTier(tier, maxTier)
  tier = tonumber(tier) or 0
  return math.min(math.max(tier, 0), maxTier)
end

function ItemsDatabase.getTierClip(tier, big)
  local width = big and 18 or 9
  local height = big and 16 or 8
  local normalizedTier = clampTier(tier, 10)

  if normalizedTier <= 0 then
    return nil
  end

  return {
    x = (normalizedTier - 1) * width,
    y = 0,
    width = width,
    height = height
  }
end

function ItemsDatabase.setTier(widget, item, big)
  if not widget or not widget.tier then
    return
  end

  if not g_game.getFeature(GameThingUpgradeClassification) and not g_game.getFeature(GameItemTierByte) then
    widget.tier:setVisible(false)
    return
  end

  if big == nil then
    big = widget:getWidth() > 34
  end

  local tier = 0
  if type(item) == 'number' then
    tier = item
  elseif item and item.getTier then
    local ok, itemTier = pcall(function() return item:getTier() end)
    if ok then
      tier = itemTier or 0
    end
  end

  local clip = ItemsDatabase.getTierClip(tier, big)
  if not clip then
    widget.tier:setVisible(false)
    return
  end

  local size = big and '18 16' or '9 8'
  widget.tier:setImageSource(big and '/images/game/items/tiers-strip-big' or '/images/game/items/tiers-strip')
  widget.tier:setImageClip(clip)
  widget.tier:setImageSize(size)
  widget.tier:setSize(size)
  widget.tier:setVisible(true)
end
