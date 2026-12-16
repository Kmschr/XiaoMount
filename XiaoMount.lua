local _, ns = ...
local XM = ns.XM

local TICK = .25
local MOUNT_DELAY = .3     -- dismount blips (flight paths, zoning) shouldn't swap gear back and forth
local DRY_DELAY = 2        -- hopping out of water for a moment keeps the swim set on
local SETTLE = 1           -- equips are async; wait before judging the result

local function print(msg)
  DEFAULT_CHAT_FRAME:AddMessage("|cff33ffccXiao|cffffffffMount|r: " .. msg)
end

local function tooltipLines(data)
  local lines = {}
  for _, line in ipairs(data and data.lines or {}) do
    if type(line.leftText) == "string" then lines[#lines + 1] = line.leftText end
  end
  return lines
end

local function describe(link, data, equippedIn)
  local id, enchant = XM.ParseLink(link)
  local equipLoc = id and select(4, C_Item.GetItemInfoInstant(id))
  return {
    link = link, id = id, equippedIn = equippedIn,
    slots = XM.SlotsFor(equipLoc),
    score = XM.Score(tooltipLines(data), enchant),
  }
end

-- Every worn and carried item: { link, equippedIn } or { link, bag, bagSlot }
local function owned()
  local items = {}
  for slot = 1, 19 do
    local link = GetInventoryItemLink("player", slot)
    if link then items[#items + 1] = { link = link, equippedIn = slot } end
  end
  for bag = 0, NUM_BAG_SLOTS do
    for slot = 1, C_Container.GetContainerNumSlots(bag) do
      local link = C_Container.GetContainerItemLink(bag, slot)
      if link then items[#items + 1] = { link = link, bag = bag, bagSlot = slot } end
    end
  end
  return items
end

local function inventory()
  local items = {}
  for i, item in ipairs(owned()) do
    local data = item.equippedIn and C_TooltipInfo.GetInventoryItem("player", item.equippedIn)
      or C_TooltipInfo.GetBagItem(item.bag, item.bagSlot)
    items[i] = describe(item.link, data, item.equippedIn)
  end
  return items
end

-- Equipping by link can pick any copy of the item, so when copies differ (same boots, other
-- enchant) the exact one is moved from its bag slot instead.
local function equip(link, slot)
  local id, exact, differs = XM.ParseLink(link), nil, false
  for _, item in ipairs(owned()) do
    if XM.SameCopy(item.link, link) then
      if item.bag then exact = exact or item end
    elseif XM.ParseLink(item.link) == id then
      differs = true
    end
  end
  if not (exact and differs) then return C_Item.EquipItemByName(link, slot) end
  local info = C_Container.GetContainerItemInfo(exact.bag, exact.bagSlot)
  if info and info.isLocked then return end -- still moving; the retry gets it
  C_Container.PickupContainerItem(exact.bag, exact.bagSlot)
  if CursorHasItem() then EquipCursorItem(slot) end
end

-- Slots whose original item should go back, except slots the new set is about to fill. They
-- stay pending until the item is seen back in place: the game silently refuses gear swaps in
-- combat, and dismounting can race the combat flag.
local function restore(keep)
  for slot, link in pairs(XiaoMountCharDB.restore) do
    if not keep[slot] then
      XiaoMountCharDB.pending[slot] = link
      XiaoMountCharDB.restore[slot] = nil
    end
  end
end

local function equipPlan(plan)
  for slot, item in pairs(plan) do
    XiaoMountCharDB.restore[slot] = XiaoMountCharDB.restore[slot] or XiaoMountCharDB.pending[slot]
      or GetInventoryItemLink("player", slot)
    XiaoMountCharDB.pending[slot] = nil
    equip(item.link, slot)
  end
end

-- Mount speed boots worn since before mounting have no original to go back to; the copy meant
-- for walking takes their place
local function dressForWalking(items)
  for slot, item in pairs(XM.OnFoot(items)) do
    if not XiaoMountCharDB.restore[slot] and not XiaoMountCharDB.pending[slot] then
      XiaoMountCharDB.pending[slot] = item.link
    end
  end
end

local function apply(context)
  local dismounted = XiaoMountCharDB.active == "mount"
  local items = (context or dismounted) and inventory() or {}
  local plan = context and XM.Plan(context, items) or {}
  restore(plan)
  if dismounted then dressForWalking(items) end
  equipPlan(plan)
  XiaoMountCharDB.active = context
end

local MAX_TRIES = 5
local tries = {}

-- Equips pending restores again; true when anything was (re)tried
local function settlePending()
  if not next(XiaoMountCharDB.pending) then return false end
  local due = XM.Unrestored(XiaoMountCharDB.pending, owned())
  for slot, link in pairs(XiaoMountCharDB.pending) do
    tries[slot] = due[slot] and (tries[slot] or 0) + 1 or nil
    if not due[slot] or tries[slot] > MAX_TRIES then
      if due[slot] then print("couldn't put back " .. link) end
      XiaoMountCharDB.pending[slot], tries[slot] = nil, nil
    else
      equip(link, slot)
    end
  end
  return next(XiaoMountCharDB.pending) ~= nil
end

-- cast info can be secret; an unreadable cast counts as casting
local function casting()
  local cast, channel = UnitCastingInfo("player"), UnitChannelInfo("player")
  if issecretvalue(cast) or issecretvalue(channel) then return true end
  return cast ~= nil or channel ~= nil
end

local function blocked()
  return InCombatLockdown() or UnitAffectingCombat("player") or UnitIsDeadOrGhost("player") or casting()
    or GetCursorInfo() ~= nil
end

local function wanted()
  return XM.Context({
    mounted = IsMounted() and not UnitOnTaxi("player"),
    stealthed = IsStealthed(),
    stealthGear = XiaoMountDB.stealth,
    swimming = IsSwimming(),
  })
end

local seen, seenSince, settleUntil, verify = nil, 0, 0, false
local function tick()
  local now = GetTime()
  -- disabled counts as "nothing to dress for", so the gear goes back the same way
  local context = XiaoMountDB.enabled and wanted() or nil
  if context ~= seen then seen, seenSince = context, now end
  if now < settleUntil or blocked() then return end
  if context ~= XiaoMountCharDB.active then
    local delay = (XiaoMountCharDB.active == "swim" and not context) and DRY_DELAY or MOUNT_DELAY
    if now - seenSince < delay then return end
    apply(context)
    verify, settleUntil = true, now + SETTLE
    return
  end
  -- one re-plan after each swap catches set items the game refused to equip
  if verify and context then equipPlan(XM.Plan(context, inventory())) end
  verify = false
  if settlePending() then settleUntil = now + SETTLE end
end

local function report()
  local found = false
  for _, item in ipairs(inventory()) do
    local score = item.score
    if item.slots and (score.mount > 0 or score.swim > 0 or score.stealth > 0) then
      found = true
      print(string.format("%s  mount %s  swim %s  stealth %s%s", item.link, score.mount, score.swim,
        score.stealth, item.equippedIn and "  (worn)" or ""))
    end
  end
  if not found then print("no mount, swim or stealth items found in bags or worn") end
end

local commands = {
  on = function() XiaoMountDB.enabled = true; print("enabled") end,
  off = function() XiaoMountDB.enabled = false; print("disabled") end,
  scan = report,
  stealth = function()
    XiaoMountDB.stealth = not XiaoMountDB.stealth
    print("stealth gear " .. (XiaoMountDB.stealth and "on" or "off"))
  end,
}

SLASH_XIAOMOUNT1, SLASH_XIAOMOUNT2 = "/xiaomount", "/xm"
SlashCmdList.XIAOMOUNT = function(msg)
  local command = commands[strtrim(msg or ""):lower()]
  if command then return command() end
  print((XiaoMountDB.enabled and "enabled" or "disabled") .. ". /xm on | off | scan | stealth")
end

-- Gear state is per character: logging out mounted on one character must not let another
-- character's login hand those items back (or give up on them because it doesn't own them).
local function loadState()
  XiaoMountDB = XiaoMountDB or {}
  if XiaoMountDB.enabled == nil then XiaoMountDB.enabled = true end
  if XiaoMountDB.stealth == nil then XiaoMountDB.stealth = true end
  if not XiaoMountCharDB then
    -- 2.1.x kept it account-wide; the first character to log in takes it over
    XiaoMountCharDB = { restore = XiaoMountDB.restore, pending = XiaoMountDB.pending, active = XiaoMountDB.active }
    XiaoMountDB.restore, XiaoMountDB.pending, XiaoMountDB.active = nil, nil, nil
  end
  XiaoMountCharDB.restore = XiaoMountCharDB.restore or {}
  XiaoMountCharDB.pending = XiaoMountCharDB.pending or {}
end

-- bags and worn items aren't readable yet when saved variables load: a restore judged then
-- would count the item as gone and give it up
local LOGIN_SETTLE = 2

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:SetScript("OnEvent", function(self, event, name)
  if event == "ADDON_LOADED" then
    if name ~= "XiaoMount" then return end
    self:UnregisterEvent("ADDON_LOADED")
    loadState()
    return
  end
  self:UnregisterEvent("PLAYER_ENTERING_WORLD")
  C_Timer.After(LOGIN_SETTLE, function() C_Timer.NewTicker(TICK, tick) end)
end)
