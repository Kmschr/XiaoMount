-- Plays mounting and dismounting against a small fake client whose EquipItemByName, like the real
-- one may, grabs any copy of an item. Run from the addon folder: lua5.1 tests/swaps.lua
local root = arg[0]:match("^(.*)/tests/swaps.lua$") or "."
local SPURS, SPEED = "|Hitem:500:464|h[Boots]|h", "|Hitem:500:911|h[Boots]|h"
local CARROT, TRINKET = "|Hitem:11122:0|h[Carrot on a Stick]|h", "|Hitem:700:0|h[Trinket]|h"
local LINES = { [CARROT] = "Equip: Increases mount speed by 3%." }

local failed = 0
local function eq(got, want, label)
  if got ~= want then failed = failed + 1; print("FAIL " .. label .. ": expected " .. tostring(want) .. " got " .. tostring(got)) end
end

local function client(worn, bag, saved)
  local now, mounted, combat, cursor, ticker = 0, false, false, nil, nil
  local env = setmetatable({}, { __index = _G })
  local function id(link) return tonumber(link:match("item:(%d+)")) end
  local function tooltip(link) return { lines = { { leftText = "Item" }, { leftText = LINES[link] or "" } } } end
  local function no() return false end
  local function swap(bagSlot, slot)
    if combat then return end
    worn[slot], bag[bagSlot] = bag[bagSlot], worn[slot] or false
  end
  env.DEFAULT_CHAT_FRAME = { AddMessage = function(_, msg) failed = failed + 1; print("CHAT " .. msg) end }
  env.NUM_BAG_SLOTS, env.SlashCmdList, env.strtrim = 0, {}, function(s) return s end
  env.XiaoMountCharDB = saved
  env.GetTime = function() return now end
  env.GetInventoryItemLink = function(_, slot) return worn[slot] end
  env.C_Item = {
    GetItemInfoInstant = function(item) return item, nil, nil, item == 500 and "INVTYPE_FEET" or "INVTYPE_TRINKET" end,
    EquipItemByName = function(link, slot)
      if worn[slot] and id(worn[slot]) == id(link) then return end
      for i, item in ipairs(bag) do if item and id(item) == id(link) then return swap(i, slot) end end
    end,
  }
  env.C_TooltipInfo = {
    GetInventoryItem = function(_, slot) return tooltip(worn[slot]) end,
    GetBagItem = function(_, slot) return tooltip(bag[slot]) end,
  }
  env.C_Container = {
    GetContainerNumSlots = function() return #bag end,
    GetContainerItemLink = function(_, slot) return bag[slot] or nil end,
    GetContainerItemInfo = function() return { isLocked = false } end,
    PickupContainerItem = function(_, slot) cursor = slot end,
  }
  env.CursorHasItem = function() return cursor ~= nil end
  env.GetCursorInfo = function() return cursor end
  env.EquipCursorItem = function(slot) swap(cursor, slot); cursor = nil end
  env.IsMounted = function() return mounted end
  env.InCombatLockdown = function() return combat end
  env.UnitAffectingCombat, env.UnitOnTaxi, env.UnitIsDeadOrGhost, env.IsStealthed, env.IsSwimming, env.issecretvalue =
    env.InCombatLockdown, no, no, no, no, no
  env.UnitCastingInfo, env.UnitChannelInfo = function() end, function() end
  env.C_Timer = { After = function(_, fn) fn() end, NewTicker = function(_, fn) ticker = fn end }
  local onEvent
  env.CreateFrame = function()
    return { RegisterEvent = no, UnregisterEvent = no, SetScript = function(_, _, fn) onEvent = fn end }
  end
  local ns = {}
  for _, file in ipairs({ "Logic.lua", "XiaoMount.lua" }) do
    setfenv(assert(loadfile(root .. "/" .. file)), env)("XiaoMount", ns)
  end
  onEvent({ UnregisterEvent = no }, "ADDON_LOADED", "XiaoMount")
  onEvent({ UnregisterEvent = no }, "PLAYER_ENTERING_WORLD")
  local game = {}
  function game.wait(seconds) for _ = 1, seconds * 4 do now = now + .25; ticker() end end
  function game.mount(state) mounted = state; game.wait(4) end
  function game.combat(state) combat = state; game.wait(4) end
  return game
end

local worn = { [8] = SPEED, [13] = TRINKET }
local game = client(worn, { SPURS, CARROT })
for round = 1, 2 do
  game.mount(true)
  eq(worn[8], SPURS, "spurs while mounted, round " .. round)
  eq(worn[13], CARROT, "carrot while mounted, round " .. round)
  game.mount(false)
  eq(worn[8], SPEED, "run speed on foot, round " .. round)
  eq(worn[13], TRINKET, "trinket on foot, round " .. round)
end

game.mount(true)
game.combat(true)
game.mount(false)
eq(worn[8], SPURS, "no swap in combat")
game.combat(false)
eq(worn[8], SPEED, "run speed once combat ends")

worn = { [8] = SPURS }
game = client(worn, { SPEED })
game.mount(true)
eq(worn[8], SPURS, "spurs already worn")
game.mount(false)
eq(worn[8], SPEED, "spurs worn before mounting still come off")

print(failed == 0 and "swaps ok" or failed .. " swap check(s) failed")
if failed > 0 then os.exit(1) end
