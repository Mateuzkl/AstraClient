-- Colours of the loot messages: ItemsDatabase.lootMessageColors, used by the chat tabs and by
-- the text on the screen. Run from the repository root.
local function read(path) return assert(io.open(path)):read("*a"):gsub("\r\n", "\n") end
local loadstring = loadstring or load

connect = function() end
MAX_SERVER_ITEM_ID = MAX_SERVER_ITEM_ID or 65535
g_game = { isOnline = function() return true end }
assert(loadstring(read("modules/gamelib/items.lua"), "items.lua"))()
local WHITE, GREY, ORANGE = "#FFFFFF", "#A0A0A0", "#FE6500"
ItemsDatabase.getItemColor = function(id) return "item" .. id end
ItemsDatabase.getColorForValue = function(value) return "value" .. value end

local colors = ItemsDatabase.lootMessageColors
assert(colors.prefix == WHITE and colors.empty == WHITE, "both white by default")
colors.empty = GREY

local function join(parts)
  local out = {}
  for i = 1, #parts, 2 do out[#out + 1] = parts[i] .. "<" .. parts[i + 1] .. ">" end
  return table.concat(out)
end
local function check(got, expected) assert(got == expected, "\n got: " .. got .. "\nwant: " .. expected) end
local function colour(text, fromPlayer) return join(ItemsDatabase.setColorLootMessage(text, ORANGE, fromPlayer)) end

for _, text in ipairs({
  "Loot of a rat: nothing.", "Loot of a rat: nothing", "Loot of a rat: nothing (due to low stamina)",
  "Loot de um rato: nada.", "Loot of a rat (3x): nothing.", "Loot of a rat:  Nothing .",
  "Loot of a rat: nothing (Prey Improved Loot +12%) (Bounty More Loot +2.5%).",
}) do check(colour(text), text .. "<" .. GREY .. ">") end

check(colour("Loot of a dragon (3x): 50 gold coins."),
  "Loot of a dragon (3x):<#FFFFFF> 50 gold coins.<" .. ORANGE .. ">")
check(colour("Loot of a dragon: {3031:50|50 gold coins}, {3416|a shield}."),
  "Loot of a dragon:<#FFFFFF> <#FFFFFF>50 gold coins<value50>, <#FFFFFF>a shield<item3416>.<#FFFFFF>")
check(colour("Loot of a dragon: {3416|a shield} (Prey Improved Loot +12%)."),
  "Loot of a dragon:<#FFFFFF> <#FFFFFF>a shield<item3416> (Prey Improved Loot +12%).<#FFFFFF>")
-- An item with the word in its name is not an empty loot.
check(colour("Loot of a rat: nothing special ring."), "Loot of a rat:<#FFFFFF> nothing special ring.<" .. ORANGE .. ">")

-- Other messages, and players that copy the text, keep their colour.
for _, text in ipairs({ "You see a rat.", "Loot of the day", "Nothing: nothing." }) do
  check(colour(text), text .. "<" .. ORANGE .. ">")
end
check(colour("Loot of a rat: nothing.", true), "Loot of a rat: nothing.<" .. ORANGE .. ">")

for _, bad in ipairs({ "grey", "#12", "#FFFFFF00", "", 5, false }) do
  colors.empty = bad
  check(colour("Loot of a rat: nothing."), "Loot of a rat: nothing.<#FFFFFF>")
end
ItemsDatabase.lootMessageColors = nil
check(colour("Loot of a rat: nothing."), "Loot of a rat: nothing.<#FFFFFF>")
ItemsDatabase.lootMessageColors = { prefix = WHITE, empty = GREY }

-- The chat tab, with the real addMessage.
MessageTypes = { [1] = { color = ORANGE }, [2] = { color = WHITE, colored = true, screenTarget = "label" },
  [3] = { color = "#00EB00", screenTarget = "label" }, [254] = { color = ORANGE, screenTarget = "label" } }
MessageModes = { Loot = 2, HotkeyUse = 9 }
SpeakTypesSettings = {}
m_settings = { getOption = function() return true end }
assert(loadstring(read("modules/corelib/string.lua"), "string.lua"))()
local source = read("modules/game_console/classes/TabMessages.lua")
TabMessages, MAX_LINES = {}, 1
assert(loadstring(assert(source:match("(function TabMessages:addMessage.-\nend)\n"))))()
local line
local tab = setmetatable({ messages = { { setup = function(_, _, _, _, text) line = text end } }, activeLabels = 0,
  isMuted = function() return false end, recordMessage = function() end, isCurrent = function() return false end,
  isFixed = function() return false end }, { __index = TabMessages })
local function chat(name, mode, text)
  tab:addMessage(name, 0, mode, text)
  return type(line) == "table" and join(line) or line
end
for mode = 1, 2 do
  check(chat("", mode, "Loot of a rat: nothing."), "Loot of a rat: nothing.<" .. GREY .. ">")
end
check(chat("Bob", 1, "Loot of a rat: nothing."), "Loot of a rat: nothing.")
check(chat("", 3, "You see a rat."), "You see a rat.")

-- The text on the screen, with the real displayMessage.
local shown
local label = { setColoredText = function(_, parts) shown = join(parts) end, setColorText = function(_, text) shown = text end,
  setVisible = function() end }
messagesPanel = { recursiveGetChildById = function() return label end }
g_game = { isOnline = function() return true end }
removeEvent, scheduleEvent = function() end, function() end
assert(loadstring(assert(read("modules/game_textmessage/textmessage.lua"):match("(function displayMessage.-\nend)\n"))))()
for mode = 2, 3 do
  displayMessage(mode, "Loot of a rat: nothing.")
  check(shown, "Loot of a rat: nothing.<" .. GREY .. ">")
end
displayMessage(3, "You see a rat.")
check(shown, "[color=#00EB00]You see a rat.[/color]")
displayMessage(254, "Loot of a rat: nothing.")
check(shown, "[color=" .. ORANGE .. "]Loot of a rat: nothing.[/color]")
print("loot message colour tests OK")
