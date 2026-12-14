-- Only inventory-rooted paths are eligible. No ground/depot searches or item moves.
ContainerPersistence = {}
local P = ContainerPersistence
local paths, requests = {}, {}
local timer, session = nil, 0
local restoring, ended, deathSaved = false, false, false
local queue, attempts, cursor = {}, 0, 1
local automatic, desired = {}, {}
local savedColumns = nil
local widgetLayout = {}
local windowRefs = {}
local pendingUse
local browserOpen, browserParent, browserOpenContainer
function P.installBrowserHooks()
  if not (g_platform and g_platform.isBrowser and g_platform.isBrowser()) then return end
  browserOpen, browserParent = g_game.open, g_game.openParent
  browserOpenContainer = g_game.openContainer
  g_game.open = function(item, previous)
    local pos = item:getPosition()
    local position = {x = pos.x, y = pos.y, z = pos.z}
    local itemId = item:getId()
    local id = browserOpen(item, previous)
    if type(id) == 'number' and id >= 0 then P.request(position, itemId, id) end
    return id
  end
  g_game.openContainer = function(item) return g_game.open(item) end
  g_game.openParent = function(container)
    P.parent(container:getId())
    return browserParent(container)
  end
end
function P.removeBrowserHooks()
  if browserOpen then
    g_game.open, g_game.openParent = browserOpen, browserParent
    g_game.openContainer = browserOpenContainer
    browserOpen, browserParent = nil, nil
  end
end
local function ordered(value)
  local keys, result = {}, {}
  if type(value) ~= 'table' then return result end
  for k in pairs(value) do
    local n = tonumber(k)
    if n and n >= 1 and n % 1 == 0 then keys[#keys + 1] = {key = k, number = n} end
  end
  table.sort(keys, function(a, b) return a.number < b.number end)
  for _, k in ipairs(keys) do result[#result + 1] = value[k.key] end
  return result
end
local function copy(path)
  local result = {}
  for i, part in ipairs(path) do result[i] = {slot = part.slot, id = part.id} end
  return result
end
local function key()
  local char = g_game.getCharacterName()
  if not char or char == '' then return nil end
  return g_game.getWorldName() .. '/' .. char
end
local function signature(path)
  local parts = {}
  for _, p in ipairs(path) do parts[#parts + 1] = p.slot .. ':' .. p.id end
  return table.concat(parts, '/')
end
local function geometry(w)
  local parent = w:getParent()
  local filters = w:getChildById('filterPanel')
  return {id = w:getId(), height = w.minimized and w.maximizedHeight or w:getHeight(),
    filtersHidden = filters and not filters:isExplicitlyVisible() or false,
    minimized = w.minimized == true,
    -- UIMiniWindow exposes the lock state through its draggable state.  Its
    -- lock()/unlock() methods are setters without a boolean argument.
    locked = w.isDraggable and not w:isDraggable() or false,
    panel = parent:getId(),
    index = parent:getChildIndex(w)}
end
local function saveWidgetLayout()
  local result = {}
  for _, side in ipairs({'gameRightPanels', 'gameLeftPanels'}) do
    local holder = rootWidget:recursiveGetChildById(side)
    if holder and holder.getChildren then
      for _, panel in ipairs(holder:getChildren()) do
        for _, w in ipairs(panel:getChildren()) do
          if #result < 64 and w.getType and w:getType() ~= 'container' and w.isOpened and w:isOpened() then
            windowRefs[w:getId()] = w
            result[#result + 1] = geometry(w)
          end
        end
      end
    end
  end
  return result
end
function P.beforeGameEnd()
  P.save()
  ended = true
end
function P.request(pos, itemId, containerId)
  requests[containerId] = nil
  if pos.x ~= 65535 then return end
  local path
  if pos.y >= 64 then
    local parent = paths[pos.y - 64]
    if not parent or #parent >= 16 then return end
    path = copy(parent)
    path[#path + 1] = {slot = pos.z, id = itemId}
  elseif pos.y >= 1 and pos.y <= 10 then
    path = {{slot = pos.y, id = itemId}}
  end
  if path then requests[containerId] = path end
end
function P.open(container)
  container.persistenceReady = false
  local id = container:getId()
  paths[id], requests[id] = requests[id], nil
  local openedItem = container:getContainerItem()
  if not paths[id] and pendingUse and openedItem and pendingUse.itemId == openedItem:getId() then
    paths[id] = copy(pendingUse.path)
  end
  pendingUse = nil
  -- Containers can also be opened by the server (including restored admin
  -- sessions), without a client use-item request. Recover only a matching
  -- inventory root; never search ground containers.
  if not paths[id] then
    local player = g_game.getLocalPlayer()
    local item = container:getContainerItem()
    if player and item then
      for slot = 1, 10 do
        local root = player:getInventoryItem(slot)
        if root and root:isContainer() and root:getId() == item:getId() then
          paths[id] = {{slot = slot, id = item:getId()}}
          break
        end
      end
    end
  end
end
function P.use(pos, itemId)
  local item
  if pos.x ~= 65535 then return end
  if pos.y >= 64 then
    local parent = g_game.getContainers()[pos.y - 64]
    if parent then item = parent:getItem(pos.z) end
  else
    local player = g_game.getLocalPlayer()
    if player then item = player:getInventoryItem(pos.y) end
  end
  -- Potion/rune uses must not overwrite a pending backpack open request.
  if not item or not item:isContainer() then return end
  P.request(pos, itemId, -1)
  if requests[-1] then
    pendingUse = {itemId = itemId, path = copy(requests[-1])}
    requests[-1] = nil
  end
end
function P.ready(container)
  container.persistenceReady = true
end
function P.parent(id)
  requests[id] = nil
  if paths[id] and #paths[id] > 1 then
    requests[id] = copy(paths[id])
    table.remove(requests[id])
  end
end
function P.close(container)
  -- Native logout closes containers before emitting onGameEnd. Capture the
  -- first close while the window/path still exist and prevent an empty save.
  if not g_game.isOnline() and not ended then
    P.save()
    ended = true
  end
  -- A replacement opens before the old object closes, often with the same ID.
  if g_game.getContainers()[container:getId()] ~= container and g_game.getContainers()[container:getId()] ~= nil then return end
  paths[container:getId()], requests[container:getId()] = nil, nil
end
function P.place(container, window)
  if not restoring then return false end
  local path = paths[container:getId()]
  local entry
  if path then
    for _, candidate in ipairs(queue) do
      if candidate.path and signature(candidate.path) == signature(path) then entry = candidate; break end
    end
  end
  local parent = entry and rootWidget:recursiveGetChildById(entry.panel or '')
  if not parent or parent:getStyleName() ~= 'GameSidePanel' then parent = m_interface.getContainerPanel() end
  if not parent then return false end
  window:setParent(parent)
  window:open()
  return true
end
function P.save()
  if ended or restoring then return end
  local character = key()
  if not character then return end
  local saved, seen = {}, {}
  for id, container in pairs(g_game.getContainers()) do
    local path = paths[id]
    if path and container.window and #saved < 32 then
      local sig = signature(path)
      if not seen[sig] then
        seen[sig] = true
        local w = container.window
        local entry = geometry(w)
        entry.path = copy(path)
        saved[#saved + 1] = entry
      end
    end
  end
  local all = g_settings.getNode('OpenInventoryContainers') or {}
  saved.leftPanels = g_settings.getNumber('leftPanels')
  saved.rightPanels = g_settings.getNumber('rightPanels')
  saved.widgetLayout = saveWidgetLayout()
  all[character] = saved
  g_settings.setNode('OpenInventoryContainers', all)
  g_settings.save()
end
function P.death()
  P.save()
  deathSaved = true
end
function P.exit()
  -- Capture windows before modules destroy them during application shutdown.
  P.save()
  ended = true
end
function P.stop()
  if not deathSaved then P.save() end
  ended, restoring = true, false
  session = session + 1
  if timer then removeEvent(timer); timer = nil end
  paths, requests = {}, {}
  pendingUse = nil
  automatic, desired = {}, {}
end
local function samePath(a, b)
  return a and signature(a) == signature(b)
end
local function applyWindow(container, entry)
  local w = container.window
  if not w then return end
  local battleId = tonumber((entry.id or ''):match('^BattleWindow_(%d+)$'))
  local filterPanel = w:getChildById('filterPanel')
  if battleId and filterPanel and modules.game_battle then
    if entry.filtersHidden == true or entry.filtersHidden == 'true' then
      if filterPanel:isExplicitlyVisible() then modules.game_battle.hideFilterPanel(battleId) end
    else
      if not filterPanel:isExplicitlyVisible() then modules.game_battle.showFilterPanel(battleId) end
    end
  end
  local parent = rootWidget:recursiveGetChildById(entry.panel or '')
  if parent and parent:getStyleName() == 'GameSidePanel' then
    if parent ~= w:getParent() then w:setParent(parent) end
    local count = #parent:getChildren()
    parent:moveChildToIndex(w, math.min(math.max(1, count), math.max(1, tonumber(entry.index) or 1)))
  end
  local height = tonumber(entry.height)
  if w.minimized then w:maximize() end
  if height and height >= 30 and height <= 1200 then w:setHeight(height) end
  if entry.minimized == true or entry.minimized == 'true' then w:minimize() end
  if entry.locked == true or entry.locked == 'true' then
    w:lock()
  elseif w.unlock then
    w:unlock()
  end
end
function P.start()
  session = session + 1
  local token = session
  ended, deathSaved, restoring = false, false, true
  paths, requests = {}, {}
  local all = g_settings.getNode('OpenInventoryContainers') or {}
  local saved = all[key()] or {}
  savedColumns = {left = tonumber(saved.leftPanels), right = tonumber(saved.rightPanels)}
  queue = ordered(saved)
  widgetLayout = ordered(saved.widgetLayout)
  automatic, desired = {}, {}
  for _, entry in ipairs(queue) do
    if type(entry.path) == 'table' then
      entry.path = ordered(entry.path)
      for _, part in ipairs(entry.path) do
        part.slot, part.id = tonumber(part.slot), tonumber(part.id)
        if not part.slot or not part.id then entry.path = nil; break end
      end
      if entry.path then desired[signature(entry.path)] = true end
    end
  end
  cursor, attempts = 1, 0
  local function restoreWidgets()
    for _, entry in ipairs(widgetLayout) do
      local w = rootWidget:recursiveGetChildById(entry.id or '') or windowRefs[entry.id]
      if not w and entry.id == 'skillWindow' and modules.game_skills then
        w = modules.game_skills.skillsWindow
      end
      if w and w.open then
        applyWindow({window = w}, entry)
        w:open()
      end
    end
  end
  local function step()
    timer = nil
    if token ~= session or not g_game.isOnline() then return end
    if savedColumns then
      local left, right = savedColumns.left, savedColumns.right
      savedColumns = nil
      if left and right and left >= 0 and left <= 4 and right >= 1 and right <= 4 then
        g_settings.set('leftPanels', left)
        g_settings.set('rightPanels', right)
        m_interface.refreshViewMode()
      end
    end
    attempts = attempts + 1
    -- Local panels need no server response; show them before opening bags.
    if attempts == 1 then restoreWidgets() end
    if cursor > math.min(#queue, 32) or attempts > 400 then
      -- Ancestors opened only to reach a nested bag were not necessarily visible before logout.
      for id in pairs(automatic) do
        local c = g_game.getContainers()[id]
        if c and paths[id] and not desired[signature(paths[id])] then
          g_game.doThing(false)
          pcall(g_game.close, c)
          g_game.doThing(true)
        end
      end
      -- Apply the complete layout after all windows have run their own setup.
      for _, entry in ipairs(queue) do
        if entry.path then
          for id, c in pairs(g_game.getContainers()) do
            if samePath(paths[id], entry.path) and c.persistenceReady then applyWindow(c, entry) end
          end
        end
      end
      for _, entry in ipairs(widgetLayout) do
        local w = rootWidget:recursiveGetChildById(entry.id or '') or windowRefs[entry.id]
        if not w and entry.id == 'skillWindow' and modules.game_skills then
          w = modules.game_skills.skillsWindow
        end
        if w and w.open then
          -- Other modules may close their windows while setting up the login UI.
          -- Restore the saved open state after that setup, as well as geometry.
          applyWindow({window = w}, entry)
          w:open()
        end
      end
      restoring = false
      return
    end
    local entry = queue[cursor]
    local path = entry.path
    if type(path) ~= 'table' or #path < 1 or #path > 16 then
      cursor = cursor + 1
    else
      local containers = g_game.getContainers()
      local found, parent, depth = nil, nil, 0
      for id, container in pairs(containers) do
        if samePath(paths[id], path) then found = container; break end
        local p = paths[id]
        if p and #p < #path and #p > depth then
          local prefix = true
          for i, part in ipairs(p) do
            if part.slot ~= path[i].slot or part.id ~= path[i].id then prefix = false; break end
          end
          if prefix then parent, depth = container, #p end
        end
      end
      if found then
        if found.persistenceReady then
          applyWindow(found, entry)
          cursor = cursor + 1
        end
      elseif not next(requests) then
        local item
        if parent then item = parent:getItem(tonumber(path[depth + 1].slot))
        else
          local player = g_game.getLocalPlayer()
          if player then item = player:getInventoryItem(tonumber(path[1].slot)) end
        end
        local expected = tonumber(path[depth + 1].id)
        if item and item:getId() == expected and item:isContainer() then
          g_game.doThing(false)
          local ok, result = pcall(g_game.open, item)
          g_game.doThing(true)
          if not ok then
            g_logger.warning('Container restore stopped: ' .. tostring(result))
            restoring = false
            return
          end
          if type(result) == 'number' and result >= 0 then automatic[result] = true end
        else cursor = cursor + 1 end
      end
    end
    timer = scheduleEvent(step, 50)
  end
  -- Run after the login callbacks have initialized their windows.
  timer = scheduleEvent(step, 50)
end
