-- Weekly Tasks: steps of the reward multiplier and the reward tooltips. Run from the repository root.
local function read(path) return (assert(io.open(path)):read("*a"):gsub("\r\n", "\n")) end
local loadstring = loadstring or load

-- The counts of the server: x2, x3, x5 and x8 from 5, 9, 13 and 17 tasks.
local weekly = read("modules/game_task_hunt/classes/weekly-tasks.lua")
assert(weekly:find("THRESHOLDS = { 0, 5, 9, 13, 17, 18 }", 1, true), "progress bar steps")
local labels = {}
for text in read("modules/game_task_hunt/styles/weekly-tasks.otui"):match("id: countRow(.-)Weekly Rewards"):gmatch("\n%s+text: (%d+)") do
  labels[#labels + 1] = text
end
assert(table.concat(labels, ",") == "0,5,9,13,17,18", table.concat(labels, ","))
local parser = {}
for count, multiplier in read("src/client/protocolgameparse.cpp"):gmatch("totalCompleted >= (%d+)%) rewardMultiplier = (%d+)") do
  parser[#parser + 1] = count .. "x" .. multiplier
end
assert(table.concat(parser, ",") == "17x8,13x5,9x3,5x2", table.concat(parser, ","))

TaskWeekly = {}
assert(loadstring(assert(weekly:match("(function TaskWeekly.getPointsTooltip.-\nend)\n"))))()
assert(loadstring(assert(weekly:match("(function TaskWeekly.getSoulsealsTooltip.-\nend)\n"))))()
local function data(points, soulseals)
  return { completedKillTasks = 3, completedDeliveryTasks = 2, killTaskPoints = 25, deliveryTaskPoints = 75,
    soulsealPointsPerTask = 1, rewardMultiplier = 2, pointsEarned = points, soulsealsEarned = soulseals }
end

local normal = TaskWeekly.getPointsTooltip(data(450, 5))
assert(normal:find("= 225  base points\nx 2  reward multiplier\n= 450  Hunting Task Points", 1, true), normal)
-- With a server rate of 1.5 the sum would be wrong: only the total of the server is shown.
local rated = TaskWeekly.getPointsTooltip(data(675, 5))
assert(rated:find("= 675  Hunting Task Points", 1, true) and not rated:find("multiplier", 1, true), rated)
assert(TaskWeekly.getSoulsealsTooltip(data(450, 5)):find("1 Soulseal for each completed task.", 1, true))
assert(TaskWeekly.getSoulsealsTooltip(data(450, 10)):find("10 Soulseals for 5 completed tasks.", 1, true))
print("task reward display tests OK")
