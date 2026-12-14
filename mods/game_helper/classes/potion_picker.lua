HelperPotionPicker = {}
local picker
-- Legacy percentage potions are absent from this server's items and potion actions.
local unavailablePotions = { [46393]=true, [46394]=true, [46395]=true }
-- Helper vocation classes: Knight=1, Paladin=2, Sorcerer=3, Druid=4, Monk=5.
-- Restrictions mirror the server's potion actions, including Black promotions.
local restrictions = {
  [237]={1,2,3,4,5},
  [236]={1,2,5}, [239]={1,5}, [7643]={1,5}, [23375]={1,5}, [46393]={1,5},
  [238]={2,3,4,5}, [23373]={3,4}, [46394]={3,4},
  [7642]={2,5}, [23374]={2,5}, [46395]={2,5}, [53162]={2,3,4,5}
}

function HelperPotionPicker.options(whitelist, vocation)
  local available, seen={}, {}
  for _,potion in ipairs(whitelist or {}) do
    local allowed=restrictions[potion.id]
    local usable=not allowed
    for _,class in ipairs(allowed or {}) do
      if class==vocation then usable=true break end
    end
    if usable and not unavailablePotions[potion.id] and not seen[potion.id]
      and (potion.type=='health' or potion.type=='mana') then
      available[#available+1]=potion
      seen[potion.id]=true
    end
  end
  table.sort(available,function(a,b)
    if a.type~=b.type then return a.type=='health' end
    return a.id<b.id
  end)
  return available
end

function HelperPotionPicker.close()
  if picker then
    local old=picker
    picker=nil
    old:destroy()
  end
end

function HelperPotionPicker.open(whitelist,vocation,selectPotion)
  HelperPotionPicker.close()
  picker=g_ui.loadUI('/mods/game_helper/styles/potion_picker',g_ui.getRootWidget())
  if not picker then return false end
  local window=picker
  local list=window:recursiveGetChildById('potions')
  for _,potion in ipairs(HelperPotionPicker.options(whitelist,vocation)) do
    local entry=g_ui.createWidget('HelperPotionChoice',list)
    entry:recursiveGetChildById('item'):setItemId(potion.id)
    entry:recursiveGetChildById('name'):setText(potion.name)
    entry:setTooltip(potion.name)
    entry.onClick=function()
      local player=g_game.getLocalPlayer()
      if not player or not g_game.isOnline() then HelperPotionPicker.close();return end
      selectPotion(potion.id,potion.name)
      HelperPotionPicker.close()
    end
  end
  window.onEscape=HelperPotionPicker.close
  window:recursiveGetChildById('cancel').onClick=HelperPotionPicker.close
  window:show()
  window:raise()
  window:focus()
  return true
end
