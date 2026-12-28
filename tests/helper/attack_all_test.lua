-- Exercise the real Shooter controls against a minimal Helper window.
local config = {attackAllMonsters = false, targetMonsterList = 'Rat'}
local attacking, cancellations = nil, 0
local function widget()
  return {
    setText = function(self, text) self.text = text end,
    getText = function(self) return self.text end,
    setChecked = function(self, checked) self.checked = checked end,
    setEnabled = function(self, enabled) self.enabled = enabled end,
  }
end
local input, apply, checkbox = widget(), widget(), widget()
local root = {}
local widgets = {
  helperWindow = root, shooterPanel = root, magicShooterPanel = root,
  targetMonsterInput = input, applyTargetButton = apply, attackAllMonsters = checkbox,
}
function root:recursiveGetChildById(id) return widgets[id] end
local env = setmetatable({
  g_ui = {getRootWidget = function() return root end},
  g_game = {
    getAttackingCreature = function() return attacking end,
    cancelAttack = function() cancellations = cancellations + 1 end,
  },
  _Helper = {getHelperConfig = function() return config end, saveSettings = function() end},
  modules = {game_textmessage = {displayGameMessage = function() end}},
}, {__index = _G})
setfenv(assert(loadfile('mods/game_helper/magic_shooter_panel.lua')), env)()
local shooter = env.modules.game_helper.magicShooter
shooter.loadTargetMonsterList()
assert(not checkbox.checked and input.enabled and apply.enabled and input.text == 'Rat')
config = {attackAllMonsters = true, targetMonsterList = 'Dragon', currentLockedTargetId = 73}
shooter.loadTargetMonsterList()
assert(checkbox.checked and not input.enabled and not apply.enabled and input.text == 'Dragon')

attacking = {isMonster = function() return false end, getName = function() return 'Player' end}
shooter.toggleAttackAll(false)
shooter.applyTargetMonsterList()
assert(cancellations == 0 and config.currentLockedTargetId == 73)
assert(not checkbox.checked and input.enabled and apply.enabled)
attacking = {isMonster = function() return true end, getName = function() return 'Dragon' end}
shooter.applyTargetMonsterList()
assert(cancellations == 0)
input:setText('Rat')
shooter.applyTargetMonsterList()
assert(cancellations == 1 and config.currentLockedTargetId == 0)
print('Attack All: reload, manual PvP and monster filters passed')
