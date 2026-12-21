-- Multi-world: the world filter of the server selector (filterCharactersByWorld).
-- It keeps the selected world's characters and its own Account Manager, accepts lists
-- that are not a 1..n sequence, warns when `world` matches no character, and leaves
-- entries without `world` untouched. Run from the repository root.
local src = io.open(arg[1] or "modules/client_entergame/entergame.lua"):read("*a")
local body = src:match("(local function filterCharactersByWorld.-\nend)\r?\n")
assert(body, "function not found")
local warnings = {}
G = { server = "Nexa Server" }
g_logger = { warning = function(m) warnings[#warnings + 1] = m end }
local servers = { ["Nexa Server"] = { name = "Nexa Server", world = "Nexa Server" }, ["Typo"] = { name = "Typo", world = "Nexa" }, ["All"] = { name = "All" } }
local env = setmetatable({ getServerInfoByName = function(n) return servers[n] end }, { __index = _G })
local filter = load(body .. "\nreturn filterCharactersByWorld", "filter", "t", env)()
local list = {
  { name = "Account Manager", worldName = "Astra Server" }, { name = "Account Manager", worldName = "Nexa Server" },
  { name = "Astra Knight", worldName = "Astra Server" }, { name = "Nexa Knight", worldName = "Nexa Server" } }
local function names(t) local r = {} for _, c in pairs(t) do r[#r + 1] = c.name .. "@" .. c.worldName end table.sort(r) return table.concat(r, ",") end
assert(names(filter(list)) == "Account Manager@Nexa Server,Nexa Knight@Nexa Server", names(filter(list)))
local sparse = { [0] = list[1], [5] = list[2], [9] = list[4] }
assert(names(filter(sparse)) == "Account Manager@Nexa Server,Nexa Knight@Nexa Server", "sparse")
G.server = "Typo"; assert(#filter(list) == 0 and #warnings == 1 and warnings[1]:find("'Nexa Server'"), "typo warning")
G.server = "All"; assert(filter(list) == list, "no world: unchanged")
-- A shared Account Manager (world "Account Manager") is kept by every world entry, and
-- does not hide a typo.
local shared = { { name = "Account Manager", worldName = "Account Manager" },
  { name = "Astra Knight", worldName = "Astra Server" }, { name = "Nexa Knight", worldName = "Nexa Server" } }
G.server = "Nexa Server"
assert(names(filter(shared)) == "Account Manager@Account Manager,Nexa Knight@Nexa Server", names(filter(shared)))
G.server = "Typo"; warnings = {}
local typo = filter(shared)
assert(names(typo) == "Account Manager@Account Manager" and #warnings == 1, "typo with shared manager")
assert(not warnings[1]:find("'Account Manager'"), "the shared manager is not a world")
print("filter tests OK")
