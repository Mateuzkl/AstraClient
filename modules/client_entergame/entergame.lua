EnterGame = {}

-- private variables
local loadBox
local enterGame
local logpass
local twofactor
local protocolLogin
local loginEvent
local characterListEvent
local settingsSaveEvent
local startupEvent
local autoLoginEvent
local webLoginVisible = false

local customServerSelectorPanel
local serverSelectorPanel
local serverSelector
local clientVersionSelector
local serverHostTextEdit
local rememberPasswordBox
local rememberEmailBox

local function setWebLogin(visible)
  if not g_app.isMobile() or not g_platform.setMobileLogin then return false end
  -- The web form has no server list, so keep the local window when there is a choice to make.
  if visible and (ALLOW_CUSTOM_SERVERS or (serverSelector and serverSelector:getOptionsCount() > 1)) then
    visible = false
  end
  local account = visible and enterGame.accountNameTextEdit:getText() or ''
  local remember = visible and rememberEmailBox:isChecked() or false
  webLoginVisible = g_platform.setMobileLogin(visible, account, remember) and visible
  return webLoginVisible
end
local autoLoginBox
local protos = { "860", "1524" }

-- Google Configuration
local googleSession = ""
local awaitingGoogleAuth = nil

-- Generation tokens. An HTTP response can arrive after the attempt that asked
-- for it was cancelled, the server was changed, or the module was terminated.
-- Cancelling a scheduleEvent is not enough once the request is already on the
-- wire, so every in-flight callback carries the generation it belongs to and
-- returns early when it no longer matches.
local loginGeneration = 0
local googleGeneration = 0
local httpOperationId = nil

-- server name currently selected (was an accidental global)
local serverName
local isButtonPressed = false

-- forward declaration: terminate() needs it, the Google flow defines it
local cancelGoogleAuthFlow

local keybindChangeChar = KeyBind:getKeyBind("Misc.", "Change Character")

-- private functions
local function onProtocolError(protocol, message, errorCode)
  if errorCode then
    return EnterGame.onError(message)
  end
  return EnterGame.onLoginError(message)
end

local function onSessionKey(protocol, sessionKey)
  G.sessionKey = sessionKey
end

local function getServerInfoByName(name)
  if Servers then
    for _, server in pairs(Servers) do
      if name == server.name then
        return server
      end
    end
  end
  return nil
end

local function getDefaultClientVersion()
  local clientVersion = g_settings.get('client-version')
  if clientVersion and clientVersion ~= "" then
    return tostring(clientVersion)
  end
  return protos[1]
end

local function ensureThingsLoaded()
  local gameThings = modules.game_things
  if not gameThings or gameThings.isLoaded() then
    return nil
  end

  if G.clientVersion then
    g_game.setClientVersion(G.clientVersion)
    g_game.setStringVersion(GameInfo.strVersion)
    g_game.setProtocolVersion(g_game.getClientProtocolVersion(G.clientVersion))
  end

  if not gameThings.isLoading() and gameThings.load then
    gameThings.load()
  end

  if gameThings.isLoaded() then
    return nil
  end

  if gameThings.getLoadError then
    return gameThings.getLoadError()
  end

  if gameThings.getMissing860Message then
    return gameThings.getMissing860Message()
  end

  return tr('Please place the Tibia 8.60 asset files in data/things/860 (Tibia.dat and Tibia.spr).')
end

local function normalizeServers()
  if not Servers then return end

  local normalized = {}
  for name, server in pairs(Servers) do
    if type(server) == 'table' then
      if not server.name then server.name = tostring(name) end
      if not server.host then server.host = "" end
      if not server.port then server.port = 7171 end
      if not server.version then server.version = GameInfo.version end
      if not server.loginLink and server.host ~= "" then
        server.loginLink = string.format('%s:%d:%d', server.host, server.port, server.version)
      end
      if not server.clientServicesLink then server.clientServicesLink = Services and Services.status or "" end
      if not server.googleLogin or server.googleLogin == "" then
        server.googleLogin = server.clientServicesLink ~= "" and server.clientServicesLink or server.loginLink
      end
      if not server.hintsJson then server.hintsJson = "" end
      table.insert(normalized, server)
    elseif type(server) == 'string' then
      local params = server:split(':')
      table.insert(normalized, {
        name = tostring(name),
        loginLink = server,
        host = params[1],
        port = tonumber(params[2]) or 7171,
        version = tonumber(params[3]) or GameInfo.version,
        clientServicesLink = Services and Services.status or '',
        googleLogin = server,
        hintsJson = ''
      })
    end
  end
  Servers = normalized
end

local function getGoogleLoginUrl(server)
  if not server then
    return nil
  end

  local url = server.googleLogin or server.clientServicesLink or server.loginLink
  if type(url) ~= 'string' or url == '' then
    return nil
  end

  if not ClientSecurity.canSendCredentials(url) then return nil end

  return url:gsub('/+$', '')
end

local function finishCharacterList(characters, account, otui)
  if rememberEmailBox:isChecked() then
    local account = g_crypt.encrypt(G.account)
    g_settings.set('account', account)
  else
    g_settings.remove('account')
  end

  if not ClientSecurity.isBrowser() and rememberPasswordBox:isChecked() and (G.gtoken == '' or G.gtoken == nil) then
    local password = g_crypt.encrypt(G.password)
    g_settings.set('password', password)
  elseif ClientSecurity.isBrowser() or not rememberPasswordBox:isChecked() then
    g_settings.remove('password')
  end

  for _, characterInfo in pairs(characters) do
    if characterInfo.previewState and characterInfo.previewState ~= PreviewState.Default then
      characterInfo.worldName = characterInfo.worldName .. ', Preview'
    end
  end

  if loadBox then
    loadBox:destroy()
    loadBox = nil
  end

  if twofactor then
    twofactor:destroy()
    twofactor = nil
  end

  modules.client_background.toggleLogo(false)
  if account.boostedCreature or account.boostedBoss then
    modules.client_background.updateBoostedInfo(account.boostedCreature, account.boostedBoss)
  end
  CharacterList.create(characters, account, otui)
  CharacterList.show()

  if settingsSaveEvent then
    removeEvent(settingsSaveEvent)
  end
  settingsSaveEvent = scheduleEvent(function()
    settingsSaveEvent = nil
    g_settings.save()
  end, 1)
end

-- A multi-world server has one login service for every world. An entry of Servers
-- with `world = "<world name>"` shows only that world's characters, including
-- that world's own Account Manager; entries without `world` show every character,
-- each as "Name (World)". A shared Account Manager (TFS accountManagerWorld > 0) is
-- listed with "Account Manager" as its world and is kept by every entry.
local function filterCharactersByWorld(characters)
  local chosenServer = G.server and getServerInfoByName(G.server) or nil
  local wanted = chosenServer and chosenServer.world
  if type(wanted) ~= 'string' or wanted == '' or type(characters) ~= 'table' then
    return characters
  end
  local wantedLower = wanted:lower()
  local filtered, worldsSeen, total, matched = {}, {}, 0, 0
  -- pairs, like finishCharacterList: the list is not always a 1..n sequence.
  for _, character in pairs(characters) do
    local worldName = tostring(character.worldName or '')
    if character.name == 'Account Manager' and worldName == 'Account Manager' then
      table.insert(filtered, character)
    else
      total = total + 1
      worldsSeen[worldName] = true
      if worldName:lower() == wantedLower then
        matched = matched + 1
        table.insert(filtered, character)
      end
    end
  end
  if total > 0 and matched == 0 then
    -- Usually a typo: `world` must match the world's name on the server exactly.
    local names = {}
    for name in pairs(worldsSeen) do
      table.insert(names, "'" .. name .. "'")
    end
    table.sort(names)
    g_logger.warning(string.format("Servers entry '%s': no character of world '%s'. Worlds in the character list: %s",
      tostring(G.server), wanted, table.concat(names, ', ')))
  end
  return filtered
end

local function onCharacterList(protocol, characters, account, otui)
  characters = filterCharactersByWorld(characters)
  if characterListEvent then
    removeEvent(characterListEvent)
  end
  characterListEvent = scheduleEvent(function()
    characterListEvent = nil
    finishCharacterList(characters, account, otui)
  end, 1)
end

local function onUpdateNeeded(protocol, signature)
  return EnterGame.onError(tr('Your client needs updating, try redownloading it.'))
end

local function onProxyList(protocol, proxies)
  for _, proxy in ipairs(proxies) do
    g_proxy.addProxy(proxy["host"], proxy["port"], proxy["priority"])
  end
end

local function parseFeatures(features)
  for feature_id, value in pairs(features) do
    if value == "1" or value == "true" or value == true then
      g_game.enableFeature(feature_id)
    else
      g_game.disableFeature(feature_id)
    end
  end
end

local worlds = {}
function getWorldInfo(id)
  return worlds[id]
end

local function onTibia12HTTPResult(session, playdata)
  local characters = {}
  local account = {
    status = 0,
    subStatus = 0,
    premDays = 0,
  }

  if table.empty(playdata["characters"]) then
    return EnterGame.onError("No characters found on this account.")
  end

  if session["status"] ~= "active" then
    account.status = 1
  end
  if session["ispremium"] then
    account.subStatus = 1 -- premium
  end
  if session["premiumuntil"] > g_clock.seconds() then
    account.subStatus = math.floor((session["premiumuntil"] - g_clock.seconds()) / 86400)
  end

  if session["viptime"] and session["viptime"] > os.time() then
    account.premDays = math.max(0, math.ceil((session["viptime"] - os.time()) / 86400))
    account.subStatus = SubscriptionStatus.Premium -- premium
  else
    account.subStatus = SubscriptionStatus.Free
  end
  G.clientVersion = session["version"]

  onSessionKey(nil, session["sessionkey"])

  -- rebuilt per login: keeping entries from a previously selected server would
  -- let a stale world id resolve against the wrong host
  worlds = {}

  Worlds:loadWorlds(playdata)
  for _, world in pairs(playdata["worlds"]) do
    worlds[world.id] = {
      name = world.name,
      port = world.externalportunprotected or world.externalportprotected or world.externaladdress,
      address = world.externaladdressunprotected or world.externaladdressprotected or world.externalport,
      pvptype = world.pvptype
    }
  end

  for _, character in pairs(playdata["characters"]) do
    local world = worlds[character.worldid]
    if world then
      table.insert(characters, {
        name = character.name,
        worldName = world.name,
        worldIp = world.address,
        worldPort = world.port,
        pvpType = world.pvptype,
        mainCharacter = character.ismaincharacter,
        dailyRewardState = character.dailyrewardstate,
        level = character.level,
        vocation = character.vocation,
        worldId = character.worldid,
        outfit = {
          type = character.outfitid,
          head = character.headcolor,
          body = character.torsocolor,
          legs = character.legscolor,
          feet = character.detailcolor,
          addons = character.addonsflags,
        },
      })
    end
  end

  -- proxies
  if g_proxy then
    Proxies:loadProxyConfig(playdata)
  end

  g_game.setCustomProtocolVersion(0)
  g_game.chooseRsa(G.host)
  g_game.setCustomOs(-1)  -- disable
  if not g_game.getFeature(GameExtendedOpcode) then
    g_game.setCustomOs(5) -- set os to windows if opcodes are disabled
  end

  onCharacterList(nil, characters, account, nil)
end

local function onHTTPResult(data, err)
  httpOperationId = nil

  if err then
    return EnterGame.onError(err)
  end

  if data['errorCode'] == 6 then
    if loadBox then
      loadBox:destroy()
      loadBox = nil
    end

    -- both handlers are wired to two triggers each (onEscape/cancelButton and
    -- onEnter/okButton), so they must tolerate being fired twice
    local doCancelLogin = function()
      if not twofactor then return end
      g_client.setInputLockWidget(nil)
      twofactor:destroy()
      twofactor = nil
      EnterGame.show()
    end

    local doEnterGame = function()
      if not twofactor then return end
      local token = twofactor.tokenEnter:getText()
      g_client.setInputLockWidget(nil)
      twofactor:destroy()
      twofactor = nil
      EnterGame.doLogin(G.account, G.password, token, G.host, G.gtoken)
    end

    twofactor = g_ui.displayUI('twofactor')
    twofactor.onEscape = doCancelLogin
    twofactor.onEnter = doEnterGame
    twofactor.cancelButton.onClick = doCancelLogin
    twofactor.okButton.onClick = doEnterGame
    g_client.setInputLockWidget(twofactor)
    return
  end

  if data['error'] and data['error']:len() > 0 then
    return EnterGame.onLoginError(data['error'])
  elseif data['errorMessage'] and data['errorMessage']:len() > 0 then
    return EnterGame.onLoginError(data['errorMessage'])
  end

  if type(data["session"]) == "table" and type(data["playdata"]) == "table" then
    return onTibia12HTTPResult(data["session"], data["playdata"])
  end

  local characters = data["characters"]
  local account = data["account"]
  local session = data["session"]

  local version = data["version"]
  local things = data["things"]
  local customProtocol = data["customProtocol"]

  local features = data["features"]
  local settings = data["settings"]
  local rsa = data["rsa"]
  local proxies = data["proxies"]

  -- custom protocol
  g_game.setCustomProtocolVersion(0)
  if customProtocol ~= nil then
    customProtocol = tonumber(customProtocol)
    if customProtocol ~= nil and customProtocol > 0 then
      g_game.setCustomProtocolVersion(customProtocol)
    end
  end

  -- force player settings
  if settings ~= nil then
    for option, value in pairs(settings) do
      m_settings.setOption(option, value, true)
    end
  end

  -- version
  G.clientVersion = version
  g_game.setClientVersion(version)
  g_game.setStringVersion(GameInfo.strVersion)
  g_game.setProtocolVersion(g_game.getClientProtocolVersion(version))
  g_game.setCustomOs(-1) -- disable

  if rsa ~= nil then
    g_game.setRsa(rsa)
  end

  if features ~= nil then
    parseFeatures(features)
  end

  if session ~= nil and session:len() > 0 then
    onSessionKey(nil, session)
  end

  -- proxies
  if g_proxy then
    g_proxy.clear()
    if proxies then
      for i, proxy in ipairs(proxies) do
        g_proxy.addProxy(proxy["host"], tonumber(proxy["port"]), tonumber(proxy["priority"]))
      end
    end
  end

  onCharacterList(nil, characters, account, nil)
end


function EnterGame.addTestServer()
  -- Servidores remotos HTTP de teste nao recebem credenciais de jogadores.
  return EnterGame.onError(tr('Legacy HTTP test servers are disabled. Configure a verified HTTPS endpoint in init.lua.'))
end

-- public functions
function EnterGame.init()
  if USE_NEW_ENERGAME then return end
  enterGame = g_ui.displayUI('entergame')
  if LOGPASS ~= nil then
    logpass = g_ui.loadUI('logpass', enterGame:getParent())
  end

  keybindChangeChar:active(rootWidget)

  serverSelectorPanel = enterGame:getChildById('serverSelectorPanel')
  customServerSelectorPanel = enterGame:getChildById('customServerSelectorPanel')

  serverSelector = serverSelectorPanel:getChildById('serverSelector')
  rememberEmailBox = enterGame:getChildById('rememberEmailBox')
  rememberPasswordBox = enterGame:getChildById('rememberPasswordBox')
  serverHostTextEdit = customServerSelectorPanel:getChildById('serverHostTextEdit')
  clientVersionSelector = customServerSelectorPanel:getChildById('clientVersionSelector')

  normalizeServers()

  if Servers ~= nil then
    for i, server in pairs(Servers) do
      serverSelector:addOption(server.name)
    end
  end
  if serverSelector:getOptionsCount() == 0 or ALLOW_CUSTOM_SERVERS then
    serverSelector:addOption(tr("Another"))
  end
  for i, proto in pairs(protos) do
    clientVersionSelector:addOption(proto)
  end

  local account = g_crypt.decrypt(g_settings.get('account'))
  ClientSecurity.clearSavedCredentials()
  local password = not ClientSecurity.isBrowser() and g_crypt.decrypt(g_settings.get('password')) or ''
  local hiddenEmail = g_settings.get('hiddenEmail')
  local server = g_settings.get('server')
  local host = g_settings.get('host')

  if serverSelector:isOption(server) then
    local serverInfo = getServerInfoByName(server)
    serverSelector:setCurrentOption(server, false)
    if Servers == nil then
      serverHostTextEdit:setText(host)
    end
    clientVersionSelector:setOption(serverInfo and serverInfo.version and tostring(serverInfo.version) or getDefaultClientVersion())
  else
    server = ""
    host = ""
  end


  enterGame:getChildById('accountPasswordTextEdit'):setText(password)

  local accountWidget = enterGame:getChildById('accountNameTextEdit')
  accountWidget:setText(account)
  accountWidget:setCursorPos(#account)
  rememberEmailBox:setChecked(#account > 0)

  rememberPasswordBox:setChecked(#password > 0)
  autoLoginBox = enterGame:getChildById('autoLoginBox')
  autoLoginBox:setChecked(g_settings.getBoolean('autologin'))
  if ClientSecurity.isBrowser() then
    rememberPasswordBox:setChecked(false)
    rememberPasswordBox:setEnabled(false)
    rememberPasswordBox:setTooltip(tr('Passwords are never saved in the browser.'))
    autoLoginBox:setChecked(false)
    autoLoginBox:setEnabled(false)
  end
  EnterGame.onAutoLoginChange()
  if hiddenEmail == "1" then
    enterGame.accountNameTextEdit:setTextHidden(true)
  end

  if g_game.isOnline() then
    return EnterGame.hide()
  end

  -- The phone login form is a page element: it can open now, while the engine
  -- still works through the startup tasks queued behind this module (shader
  -- textures and programs take many seconds on a slow phone). The player types
  -- meanwhile; EnterGame.show() below then finds the form already open.
  if ClientSecurity.isBrowser() and setWebLogin(true) then
    enterGame:hide()
  end

  startupEvent = scheduleEvent(function()
    startupEvent = nil
    if not EnterGame then return end
    if g_game.isOnline() or g_game.isLogging() or G.characters or CharacterList.isVisible()
        or loginEvent or loadBox or protocolLogin or characterListEvent
        or httpOperationId then
      return
    end
    EnterGame.show()
    if not ClientSecurity.isBrowser() and #account > 0 and #password > 0 and g_settings.getBoolean('autologin') then
      autoLoginEvent = addEvent(function()
        autoLoginEvent = nil
        if #g_crypt.decrypt(g_settings.get('account')) == 0
            or #g_crypt.decrypt(g_settings.get('password')) == 0 then
          autoLoginBox:setChecked(false)
          autoLoginBox:setEnabled(false)
          g_settings.set('autologin', false)
          return
        end
        if not g_settings.getBoolean('autologin')
            or not rememberEmailBox:isChecked() or not rememberPasswordBox:isChecked()
            or g_game.isOnline() or g_game.isLogging() or G.characters or CharacterList.isVisible()
            or loginEvent or loadBox or protocolLogin or characterListEvent
            or httpOperationId then
          return
        end
        EnterGame.doLogin()
      end)
    end
  end, 100)

  connect(g_game, {
    onGameStart = EnterGame.onGameStart,
    onGameEnd = EnterGame.onGameEnd
  })
end

function EnterGame.onGameStart(...)
  local benchmark = g_clock.millis()
  if g_game.isOnline() then
    g_keyboard.bindKeyDown("Alt+F4", function() m_interface.tryExit() end, gameRootPanel)
    return EnterGame.hide()
  end
  consoleln("EnterGame loaded in " .. (g_clock.millis() - benchmark) / 1000 .. " seconds.")
end

function EnterGame.onGameEnd(...)
  g_keyboard.unbindKeyDown("Alt+F4", nil, gameRootPanel)
end

function EnterGame.terminate()
  setWebLogin(false)
  if ClientSecurity.isBrowser() and not g_game.isOnline() and not g_game.isLogging() then
    G.password, G.gtoken, G.authenticatorToken, G.sessionKey = '', '', '', ''
  end
  -- module-global resources are released unconditionally: they can exist even
  -- when `enterGame` is nil (init() returns early when already online), and a
  -- skipped cleanup here leaves events and signals running against dead state
  if loginEvent then
    removeEvent(loginEvent)
    loginEvent = nil
  end
  if characterListEvent then
    removeEvent(characterListEvent)
    characterListEvent = nil
  end
  if settingsSaveEvent then
    removeEvent(settingsSaveEvent)
    settingsSaveEvent = nil
  end
  if startupEvent then
    removeEvent(startupEvent)
    startupEvent = nil
  end
  if autoLoginEvent then
    removeEvent(autoLoginEvent)
    autoLoginEvent = nil
  end

  cancelGoogleAuthFlow()

  -- invalidate any login response still on the wire
  loginGeneration = loginGeneration + 1
  if httpOperationId then
    HTTP.cancel(httpOperationId)
    httpOperationId = nil
  end

  disconnect(g_game, {
    onGameStart = EnterGame.onGameStart,
    onGameEnd = EnterGame.onGameEnd
  })

  keybindChangeChar:deactive()

  if not enterGame then
    EnterGame = nil
    return
  end

  g_keyboard.unbindKeyDown("Ctrl+Alt+T", enterGame)

  if logpass then
    logpass:destroy()
    logpass = nil
  end

  enterGame:destroy()
  enterGame = nil
  if loadBox then
    loadBox:destroy()
    loadBox = nil
  end
  if twofactor then
    -- the 2FA window installs itself as the input lock; releasing it here keeps
    -- a destroyed widget from staying pinned in g_ui's lock slot
    g_client.setInputLockWidget(nil)
    twofactor:destroy()
    twofactor = nil
  end
  if protocolLogin then
    protocolLogin:cancelLogin()
    protocolLogin.onLoginError = nil
    protocolLogin.onSessionKey = nil
    protocolLogin.onCharacterList = nil
    protocolLogin.onUpdateNeeded = nil
    protocolLogin.onProxyList = nil
    protocolLogin = nil
  end

  customServerSelectorPanel = nil
  serverSelectorPanel = nil
  serverSelector = nil
  clientVersionSelector = nil
  serverHostTextEdit = nil
  rememberPasswordBox = nil
  rememberEmailBox = nil
  autoLoginBox = nil

  EnterGame = nil
end

function EnterGame.submitMobileWebLogin(account, password, remember)
  if not webLoginVisible or not enterGame or g_game.isOnline() or loginEvent or loadBox then return end
  enterGame.accountNameTextEdit:setText(account)
  rememberEmailBox:setChecked(remember)
  setWebLogin(false)
  EnterGame.doLogin(account, password)
end

function EnterGame.show()
  G.characters = nil
  -- Uma nova tela de login encerra a tentativa anterior. Reconnect/character list
  -- preservam as credenciais em RAM enquanto a sessao ainda precisar delas.
  if ClientSecurity.isBrowser() and not g_game.isOnline() and not g_game.isLogging() then
    G.password, G.gtoken, G.authenticatorToken, G.sessionKey = '', '', '', ''
  end
  if not enterGame then return end
  if setWebLogin(true) then
    enterGame:hide()
    return
  end
  enterGame:show()
  enterGame:raise()
  enterGame:focus()
  enterGame:getChildById('accountNameTextEdit'):focus()
  if logpass then
    logpass:show()
    logpass:raise()
    logpass:focus()
  end
end

function EnterGame.hide()
  setWebLogin(false)
  if not enterGame then return end
  if not rememberPasswordBox:isChecked() then
    enterGame:getChildById('accountPasswordTextEdit'):clearText()
    g_settings.remove('password')
  end
  enterGame:hide()
  if logpass then
    logpass:hide()
    if modules.logpass then
      modules.logpass:hide()
    end
  end
end

function EnterGame.openWindow()
  if g_game.isLogging() then
    return
  end

  if g_game.isOnline() then
    CharacterList.show()
    return
  end

  if G.characters then
    CharacterList.show()
  elseif not CharacterList.isVisible() then
    EnterGame.show()
  end
end

function EnterGame.clearAccountFields()
  if not rememberEmailBox:isChecked() then
    enterGame:getChildById('accountNameTextEdit'):clearText()
    enterGame:getChildById('accountNameTextEdit'):focus()
    g_settings.remove('account')
  end
  if not rememberPasswordBox:isChecked() then
    enterGame:getChildById('accountPasswordTextEdit'):clearText()
    g_settings.remove('password')
  end
  enterGame:getChildById('accountTokenTextEdit'):clearText()
  enterGame:getChildById('accountNameTextEdit'):focus()
end

function EnterGame.onServerChange()
  serverName = serverSelector:getText()
  local serverInfo = Servers and getServerInfoByName(serverName) or nil
  if serverInfo and serverInfo.name == tr("Another") then
    if not customServerSelectorPanel:isOn() then
      serverHostTextEdit:setText("")
      customServerSelectorPanel:setOn(true)
    end
  elseif serverInfo then
    customServerSelectorPanel:setOn(false)
  end
  if serverInfo then
    serverHostTextEdit:setText(serverInfo.name)
    clientVersionSelector:setOption(serverInfo.version and tostring(serverInfo.version) or getDefaultClientVersion())
    modules.client_background.updateStatus(serverInfo)
  end
end

local function performLogin(account, password, token, host, gtoken)
  if g_game.isOnline() then
    local errorBox = displayErrorBox(tr('Login Error'), tr('Cannot login while already in game.'))
    connect(errorBox, { onOk = EnterGame.show })
    return
  end


  G.account = account or enterGame:getChildById('accountNameTextEdit'):getText()
  G.password = password or enterGame:getChildById('accountPasswordTextEdit'):getText()
  G.authenticatorToken = token or enterGame:getChildById('accountTokenTextEdit'):getText()
  G.gtoken = gtoken or ""
  G.stayLogged = true
  G.server = serverSelector:getText():trim()
  local chosenServer = getServerInfoByName(G.server)
  G.host = chosenServer and chosenServer.loginLink or serverHostTextEdit:getText()
  G.clientVersion = chosenServer and chosenServer.version or tonumber(clientVersionSelector:getText())

  if G.password == "" then
    return
  end

  local thingsError = ensureThingsLoaded()
  if thingsError then
    return EnterGame.onError(thingsError)
  end

  if rememberEmailBox:isChecked() then
    g_settings.set('account', g_crypt.encrypt(G.account))
  else
    g_settings.remove('account')
  end

  if not ClientSecurity.isBrowser() and rememberPasswordBox:isChecked() and G.gtoken == '' then
    g_settings.set('password', g_crypt.encrypt(G.password))
  end

  g_settings.set('host', G.host)
  g_settings.set('server', G.server)
  g_settings.set('client-version', G.clientVersion)
  g_settings.set('hiddenEmail', enterGame.accountNameTextEdit:isTextHidden() and 1 or 0)

  local server_params = G.host:split(":")
  if G.host:lower():find("http") ~= nil then
    if #server_params >= 4 then
      G.host = server_params[1] .. ":" .. server_params[2] .. ":" .. server_params[3]
      G.clientVersion = tonumber(server_params[4])
    elseif #server_params >= 3 then
      if tostring(tonumber(server_params[3])) == server_params[3] then
        G.host = server_params[1] .. ":" .. server_params[2]
        G.clientVersion = tonumber(server_params[3])
      end
    end
    return EnterGame.doLoginHttp()
  end

  local server_ip = server_params[1]
  local server_port = 7171
  if #server_params >= 2 then
    server_port = tonumber(server_params[2])
  end

  if #server_params >= 3 then
    G.clientVersion = tonumber(server_params[3])
  end
  if type(server_ip) ~= 'string' or server_ip:len() <= 3 or not server_port or not G.clientVersion then
    return EnterGame.onError("Invalid server, it should be in format IP:PORT or it should be http url to login script")
  end

  protocolLogin = ProtocolLogin.create()
  protocolLogin.onLoginError = onProtocolError
  protocolLogin.onSessionKey = onSessionKey
  protocolLogin.onCharacterList = onCharacterList
  protocolLogin.onUpdateNeeded = onUpdateNeeded
  protocolLogin.onProxyList = onProxyList

  EnterGame.hide()
  -- capture THIS attempt's protocol. Reading the `protocolLogin` upvalue at
  -- click time would cancel whatever login happens to be current, which after a
  -- retry is a different connection than the one this box belongs to.
  local loginProtocol = protocolLogin

  loadBox = displayCancelBox(tr('Please wait'), tr('Connecting to login server...'))
  connect(loadBox, {
    onCancel = function(msgbox)
      loadBox = nil
      if loginProtocol then
        loginProtocol:cancelLogin()
      end
      EnterGame.show()
    end
  })

  if G.clientVersion == 1000 then -- some people don't understand that Astra 10 uses 1100 protocol
    G.clientVersion = 1100
  end
  -- if you have custom rsa or protocol edit it here
  g_game.setClientVersion(G.clientVersion)
  g_game.setStringVersion(GameInfo.strVersion)
  g_game.setProtocolVersion(g_game.getClientProtocolVersion(G.clientVersion))
  g_game.setCustomProtocolVersion(0)
  g_game.setCustomOs(-1) -- disable
  g_game.chooseRsa(G.host)
  if #server_params <= 3 and not g_game.getFeature(GameExtendedOpcode) then
    g_game.setCustomOs(2) -- set os to windows if opcodes are disabled
  end

  -- extra features from init.lua
  for i = 4, #server_params do
    g_game.enableFeature(tonumber(server_params[i]))
  end

  -- proxies
  if g_proxy then
    g_proxy.clear()
  end

  if modules.game_things.isLoaded() then
    g_logger.info("Connecting to: " .. server_ip .. ":" .. server_port)
    protocolLogin:login(server_ip, server_port, G.account, G.password, G.authenticatorToken, G.stayLogged)
  else
    local thingsError = ensureThingsLoaded() or tr('Please place the Tibia 8.60 asset files in data/things/860 (Tibia.dat and Tibia.spr).')
    return EnterGame.onError(thingsError)
  end
end

function EnterGame.doLogin(account, password, token, host, gtoken)
  if autoLoginEvent then
    removeEvent(autoLoginEvent)
    autoLoginEvent = nil
  end
  if loginEvent then
    return
  end

  loginEvent = scheduleEvent(function()
    loginEvent = nil
    performLogin(account, password, token, host, gtoken)
  end, 1)
end

function EnterGame.doLoginHttp()
  if G.host == nil or G.host:len() < 10 then
    return EnterGame.onError("Invalid server url: " .. G.host)
  end
  local chosenServer = Servers and getServerInfoByName(serverSelector:getText()) or nil
  if not chosenServer or not ClientSecurity.canSendCredentials(chosenServer.loginLink) then
    return EnterGame.onError(tr('Secure login requires a verified HTTPS endpoint. No credentials were sent.'))
  end

  -- supersede any previous attempt: a response already on the wire must not be
  -- allowed to apply its features/rsa/version onto this new session
  loginGeneration = loginGeneration + 1
  local generation = loginGeneration
  if httpOperationId then
    HTTP.cancel(httpOperationId)
    httpOperationId = nil
  end

  loadBox = displayCancelBox(tr('Please wait'), tr('Connecting to login server...'))
  connect(loadBox, {
    onCancel = function(msgbox)
      loadBox = nil
      loginGeneration = loginGeneration + 1
      if httpOperationId then
        HTTP.cancel(httpOperationId)
        httpOperationId = nil
      end
      EnterGame.show()
    end
  })

  local data = {
    type = "login",
    account = G.account,
    accountname = G.account,
    email = G.account,
    password = G.password,
    gtoken = G.gtoken,
    token = G.authenticatorToken,
    version = APP_VERSION,
    uid = G.UUID,
    stayloggedin = true
  }

  if chosenServer then
    local loginLink = chosenServer.loginLink
    httpOperationId = HTTP.postJSON(loginLink, data, function(result, err)
      if generation ~= loginGeneration then
        return -- cancelled, superseded, or the module was terminated
      end
      onHTTPResult(result, err)
    end)
  end
  EnterGame.hide()
end

function EnterGame.onError(err)
  if loadBox then
    loadBox:destroy()
    loadBox = nil
  end
  local errorBox = displayErrorBox(tr('Login Error'), err)
  errorBox.onOk = EnterGame.show
end

function EnterGame.onLoginError(err)
  if loadBox then
    loadBox:destroy()
    loadBox = nil
  end
  local errorBox = displayErrorBox(tr('Login Error'), err)
  errorBox.onOk = EnterGame.show
  if err:lower():find("invalid") or err:lower():find("not correct") or err:lower():find("or password") then
    EnterGame.clearAccountFields()
  end
end

function chooseTextMode()
  local hiddenButton = enterGame:getChildById('hidden')
  local hidden = enterGame.accountNameTextEdit:isTextHidden()

  isButtonPressed = not isButtonPressed

  if isButtonPressed then
    hiddenButton:setImageSource("/images/ui/hidden-button-down")
    enterGame.accountNameTextEdit:setTextHidden(false)
  else
    hiddenButton:setImageSource("/images/ui/hidden-button")
    enterGame.accountNameTextEdit:setTextHidden(true)
  end
end

function chooseButtonVisibility()
  local checkboxEmail = enterGame:getChildById('rememberEmailBox')
  local checkbox = enterGame:getChildById('rememberPasswordBox')
  local buttonMail = enterGame:getChildById('buttonInformation')
  local buttonPass = enterGame:getChildById('passwordInformation')

  if checkboxEmail:isChecked() then
    buttonMail:setVisible(true)
  else
    buttonMail:setVisible(false)
  end

  if checkbox:isChecked() then
    buttonPass:setVisible(true)
  else
    buttonPass:setVisible(false)
  end
  if autoLoginBox then
    EnterGame.onAutoLoginChange()
  end
end

function EnterGame.onAutoLoginChange()
  if ClientSecurity.isBrowser() then
    autoLoginBox:setChecked(false)
    autoLoginBox:setEnabled(false)
    g_settings.remove('autologin')
    return
  end
  local canAutoLogin = rememberEmailBox:isChecked() and rememberPasswordBox:isChecked()
  autoLoginBox:setEnabled(canAutoLogin)
  if not canAutoLogin then
    autoLoginBox:setChecked(false)
  end
  g_settings.set('autologin', autoLoginBox:isChecked())
end

local function isValidEmail(value)
  return value == "" or (string.len(value) > 3 and string.find(value, "@"))
end

function onTextChange()
  if not isValidEmail(enterGame.accountNameTextEdit:getText()) then
    enterGame.emailStatus:setVisible(true)
  else
    enterGame.emailStatus:setVisible(false)
  end
end

-- OAuth state: genUUID usa a fonte segura da plataforma (Web Crypto/OpenSSL).
-- Nao recorre a math.random se a fonte segura estiver indisponivel.
--
-- This value is a correlation id for one authorization attempt, not a secret:
-- it travels in the browser URL and in an HTTPS check.php query string. The
-- server remains responsible for binding it to a single account, expiring it,
-- and rejecting reuse - the client cannot enforce any of that.
local function newGoogleSessionId()
  if not g_crypt or not g_crypt.genUUID then return nil end
  local ok, uuid = pcall(g_crypt.genUUID)
  if not ok or type(uuid) ~= 'string' then return nil end
  local nonce = uuid:gsub('-', '')
  if #nonce ~= 32 or nonce:find('[^%x]') then return nil end
  return 'google_' .. nonce
end

-- the authorization poll used to re-arm itself with no ceiling, so an
-- unattended login window polled the server every 2s forever
local GOOGLE_MAX_POLLS = 150 -- 150 * 2s = 5 minutes
local googlePollsLeft = 0
local googleHttpOperationId = nil

local pollGoogleAuth

cancelGoogleAuthFlow = function()
  if awaitingGoogleAuth then
    removeEvent(awaitingGoogleAuth)
    awaitingGoogleAuth = nil
  end
  -- the generation guard makes a late response harmless, but cancelling the
  -- request as well stops the client waiting on a socket nobody reads
  if googleHttpOperationId then
    HTTP.cancel(googleHttpOperationId)
    googleHttpOperationId = nil
  end
  -- bumping the generation kills any check.php request already on the wire:
  -- removing the scheduled poll alone does not stop a response in flight
  googleGeneration = googleGeneration + 1
  googleSession = ""
  googlePollsLeft = 0
end

local function onGoogleLoginResult(generation, data, err)
  if generation ~= googleGeneration then
    return -- superseded by a cancel, a new attempt, or terminate()
  end

  googleHttpOperationId = nil

  if awaitingGoogleAuth then
    removeEvent(awaitingGoogleAuth)
    awaitingGoogleAuth = nil
  end

  if err then
    return EnterGame.onError("Google login failed: " .. err)
  end

  if data.pending then
    -- Still waiting for authorization, check again
    if googlePollsLeft <= 0 then
      cancelGoogleAuthFlow()
      if loadBox then
        loadBox:destroy()
        loadBox = nil
      end
      return EnterGame.onError("Google authorization timed out.")
    end
    googlePollsLeft = googlePollsLeft - 1
    awaitingGoogleAuth = scheduleEvent(function()
      awaitingGoogleAuth = nil
      pollGoogleAuth(generation)
    end, 2000)
    return
  end

  if loadBox then
    loadBox:destroy()
    loadBox = nil
  end

  if data.success and data.account then
    -- Login successful, proceed with game login using returned credentials
    G.account = data.account.email
    G.password = data.account.ptoken or ""  -- Password may not be returned, handle accordingly
    G.gtoken = data.account.gtoken or ""
    G.authenticatorToken = ""

    -- Save to settings if remember is checked
    if rememberEmailBox:isChecked() then
      g_settings.set('account', g_crypt.encrypt(G.account))
    end

    if not ClientSecurity.isBrowser() then
      g_settings.set('gtoken', g_crypt.encrypt(G.gtoken))
    end

    -- Now proceed with regular HTTP login
    EnterGame.doLoginHttp()
  else
    EnterGame.onError(data.error or "Google authentication failed")
  end
end

pollGoogleAuth = function(generation)
  if generation ~= googleGeneration then
    return
  end

  local server = serverSelector and serverSelector:getText() or nil
  local chosenServer = (server and Servers) and getServerInfoByName(server) or nil
  local googleLogin = getGoogleLoginUrl(chosenServer)
  if not googleLogin then
    return
  end

  googleHttpOperationId = HTTP.getJSON(
    googleLogin .. "/webservices/gauth/check.php?session=" .. googleSession,
    function(data, err) onGoogleLoginResult(generation, data, err) end)
end

function EnterGame.onGoogleClick()
  if g_game.isOnline() then
    local errorBox = displayErrorBox(tr("Login Error"), tr("Cannot login while already in game."))
    connect(errorBox, { onOk = EnterGame.show })
    return
  end

  G.stayLogged = true
  G.server = serverSelector:getText():trim()
  local chosenServer = getServerInfoByName(G.server)
  local googleLogin = getGoogleLoginUrl(chosenServer)
  if not googleLogin then
    return EnterGame.onError("Google login is not configured for this server.")
  end
  G.host = chosenServer and chosenServer.loginLink or serverHostTextEdit:getText()
  G.clientVersion = tonumber(clientVersionSelector:getText())

  -- supersede any previous attempt still in flight, then open a new generation
  cancelGoogleAuthFlow()
  googlePollsLeft = GOOGLE_MAX_POLLS
  local generation = googleGeneration

  -- Generate session ID for Google OAuth
  googleSession = newGoogleSessionId()
  if not googleSession then
    return EnterGame.onError('Secure randomness is unavailable. Google login was not started.')
  end
  EnterGame.hide()

  loadBox = displayCancelBox(tr('Google Authorization'), tr('Awaiting authorization in browser...'))
  connect(loadBox, {
    onCancel = function(msgbox)
      if loadBox then
        loadBox:destroy()
        loadBox = nil
      end
      cancelGoogleAuthFlow()
      EnterGame.show()
    end
  })

  -- Open Google OAuth URL with client-specific callback
  local googleAuthUrl = googleLogin .. "/webservices/gauth/login_client.php?state=" .. googleSession
  g_platform.openUrl(googleAuthUrl)

  -- Start polling for login result
  awaitingGoogleAuth = scheduleEvent(function()
    awaitingGoogleAuth = nil
    pollGoogleAuth(generation)
  end, 3000)
end

function EnterGame.doGoogleLogin()
  pollGoogleAuth(googleGeneration)
end
