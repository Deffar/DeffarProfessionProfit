-- Deffar Profession Profit: the long cooldowns of a profession (Transmute, Mooncloth, Salt Shaker) in a button at the right end of the tab row,
-- where Cooking's Rank button is (the two never show together). Its text is the craft and the time left: "Transmute: 10h 16m", "Mooncloth: READY".
--
-- Where the numbers come from (FOR-0218, seen in game 2026-11-28):
--   * a spell: C_Spell.GetSpellCooldown(spellID) -> { startTime, duration, isEnabled, ... }; the time left is startTime + duration - GetTime()
--     (a 0 start is ready). The Transmutes that have a cooldown share ONE (the same start and duration, 169200 s = 47 h), so one entry covers them.
--   * an item (the Salt Shaker, which an Engineer makes and a Leatherworker uses): C_Container.GetItemCooldown(itemID) -> start, duration, 1
--     (C_Item.GetItemCooldown(itemID) gives the same). The cooldown is in the item, not in the profession window.
--   * a cooldown of 10 s or less is the global cooldown, not a craft's, and is ignored.
-- An entry shows only when the character knows one of its recipes (a spell) or holds the item (bags and bank). An item kept only in the bank is read from its
-- bank slot (BankSlotCooldown) when the item's own reading says nothing is cooling.
local _, F = ...
local D = {}
F.Cooldowns = D

-- Per profession tab: { name = the button's word, spells = { recipe IDs sharing the cooldown }, craft = the recipe a click makes } or item = itemID
-- (a click uses it).
-- Mooncloth's spell is 18560; the Transmutes are all of the catalog's (every Transmute has a cooldown).
D.LIST = {
    alchemy = { { name = "Transmute", craft = 17187, result = 12360, spells = { 11479, 11480, 17187, 17559, 17560, 17561, 17562, 17563, 17564, 17565, 17566, 25146, 1317279 } } },
    tailoring = { { name = "Mooncloth", craft = 18560, result = 14342, spells = { 18560 } } },
    leatherworking = { { name = "Salt Shaker", item = 15846 } },
}
D.MIN_SECONDS = 10   -- shorter than this is the global cooldown
D.WRAP = 4294967.296   -- the seconds of 2^32 milliseconds, where GetTime starts again

-- Whether a recipe's own craft waits days before it can be made again (Mooncloth, the Transmutes). Another craft that uses its result buys it like any
-- material and never counts it as made on the way: one every few days cannot supply a batch, and the cast time says nothing about the wait.
function D.Gated(id, recipe)
    for _, list in pairs(D.LIST) do
        for _, entry in ipairs(list) do
            for _, spell in ipairs(entry.spells or {}) do
                if spell == id then return true end
            end
        end
    end
    return F.Transmutes ~= nil and F.Transmutes.Is(recipe)   -- (by name too: a Transmute the list does not know yet)
end

local function Now()
    return type(_G.GetTime) == "function" and _G.GetTime() or 0
end

-- The real clock (the server's time): GetTime is the PC's own and starts again with the PC, so a saved end is kept on this one.
local function WallNow()
    if type(_G.GetServerTime) == "function" then return _G.GetServerTime() end
    if type(_G.time) == "function" then return _G.time() end
    return nil
end

-- Seconds left of a start and duration (and the duration); 0 when ready or not a craft's cooldown.
local function Left(start, duration)
    if not (F.Number(start) and F.Number(duration)) or start <= 0 or duration <= D.MIN_SECONDS then return 0, 0 end
    local left = start + duration - Now()
    -- GetTime counts milliseconds in 32 bits: a PC that has run for 49.7 days starts it again from 0 while a cooldown started before keeps the old reading, so
    -- the time left comes out 4294967 s (49 d 17 h) too long ("Transmute: 49d 18h"). A cooldown cannot be longer than its own length: take the wrap off.
    if left > duration + 60 then left = left - D.WRAP end
    if left > duration + 60 then return 0, 0 end   -- (still impossible: the reading is not believed, as for a global cooldown)
    return math.max(0, left), duration
end

-- The game can report 0 0 ("ready") for a craft whose cooldown is running, at least in the first moments after a login ("is ready!" was shown for a
-- Transmute with 8 h 40 m left; the cause is not seen, `/dpp cooldowns` prints the raw reading). So when a reading is cooling, its end is saved
-- (F.db.cdEnds, per character, on the real clock), and a later "ready" reading that comes while that saved end is still ahead is not believed. A saved end
-- further ahead than its own duration is thrown away. The end is kept on the real clock (the server's time), so a restart of the PC changes nothing.
local function Remember(key, left, duration)
    local clock = WallNow()
    if not (F.db and clock) then return left end   -- (no real clock: nothing is remembered, the reading stands as it is)
    if type(F.db.cdEnds) ~= "table" then F.db.cdEnds = {} end
    local who = (F.CharKey and F.CharKey() or "?") .. "|" .. key
    if left > 0 then F.db.cdEnds[who] = { ends = clock + left, dur = duration, wall = true }; return left end
    local saved = F.db.cdEnds[who]
    if type(saved) == "table" and saved.wall == true and F.Number(saved.ends) and F.Number(saved.dur) then   -- (an end saved by an older build is on GetTime's clock: it is thrown away)
        local rest = saved.ends - clock
        if rest > 60 and rest <= saved.dur + 60 then return rest end
        F.db.cdEnds[who] = nil
    end
    return 0
end

local function SpellLeft(id)
    if not F.Has(_G.C_Spell, "GetSpellCooldown") then return nil end
    local info = _G.C_Spell.GetSpellCooldown(id)
    if type(info) ~= "table" then return nil end
    local left, duration = Left(info.startTime, info.duration)
    return Remember("s" .. id, left, duration)
end

-- The cooldown of the item as it lies in a bank slot (the bank container and the bank's bags), start and duration, or nil when there is none to read.
-- C_Container.GetItemCooldown(itemID) is the item's own reading; an item that is only in the bank is read from its slot too (the Salt
-- Shaker has to be readable with the bank open and while it is kept there).
local function BankSlotCooldown(id)
    local container = _G.C_Container
    if not (F.Has(container, "GetContainerNumSlots") and F.Has(container, "GetContainerItemID") and F.Has(container, "GetContainerItemCooldown")) then return nil end
    local bags = { F.Integer(_G.BANK_CONTAINER, -1, 0) and _G.BANK_CONTAINER or -1 }
    local first = (F.Integer(_G.NUM_BAG_SLOTS, 0, 20) and _G.NUM_BAG_SLOTS or 4) + 1
    local last = first + (F.Integer(_G.NUM_BANKBAGSLOTS, 0, 20) and _G.NUM_BANKBAGSLOTS or 7) - 1
    for bag = first, last do bags[#bags + 1] = bag end
    for _, bag in ipairs(bags) do
        local slots = container.GetContainerNumSlots(bag)
        if F.Integer(slots, 0, 1000) then
            for slot = 1, slots do
                if container.GetContainerItemID(bag, slot) == id then
                    local start, duration = container.GetContainerItemCooldown(bag, slot)
                    if type(start) == "table" then start, duration = start.startTime, start.duration end
                    if F.Number(start) and F.Number(duration) then return start, duration end
                end
            end
        end
    end
    return nil
end

local function ItemLeft(id)
    local start, duration
    if F.Has(_G.C_Container, "GetItemCooldown") then start, duration = _G.C_Container.GetItemCooldown(id)
    elseif F.Has(_G.C_Item, "GetItemCooldown") then start, duration = _G.C_Item.GetItemCooldown(id) end
    if start == nil and duration == nil then return nil end   -- (no item cooldown call at all: unknown, never "ready")
    local left, length = Left(start, duration)
    if left <= 0 and F.Owned(id) == 0 then   -- not carried (kept in the bank): the item's own reading may not see it, its slot does
        local bankStart, bankDuration = BankSlotCooldown(id)
        if bankStart then left, length = Left(bankStart, bankDuration) end
    end
    return Remember("i" .. id, left, length)
end

-- The entries of a tab this character has, each { name, left = seconds }; empty for a tab with none.
function D.Entries(prof)
    local out = {}
    local list = D.LIST[prof]
    if not list then return out end
    local recipes = F.RecipesOf(F.Char(), prof) or {}
    for _, entry in ipairs(list) do
        local left
        if entry.item then
            local count = F.Has(_G.C_Item, "GetItemCount") and _G.C_Item.GetItemCount(entry.item, true) or 0
            if F.Number(count) and count > 0 then left = ItemLeft(entry.item) end
        else
            for _, id in ipairs(entry.spells) do
                if type(recipes[id]) == "table" then
                    local one = SpellLeft(id)
                    if one then left = math.max(left or 0, one) end
                end
            end
        end
        if left then out[#out + 1] = { name = entry.name, left = left, craft = entry.craft, item = entry.item, result = entry.result or entry.item } end
    end
    return out
end

-- "3d 4h", "10h 16m", "25m", or "READY".
function D.Time(seconds)
    if not F.Number(seconds) or seconds <= 0 then return "READY" end
    local minutes = math.ceil(seconds / 60)
    local days = math.floor(minutes / 1440)
    local hours = math.floor((minutes % 1440) / 60)
    minutes = minutes % 60
    if days > 0 then return days .. "d " .. hours .. "h" end
    if hours > 0 then return hours .. "h " .. minutes .. "m" end
    return minutes .. "m"
end

-- The colour of a time left, the menu's palette (Style.lua): READY in the title gold, 12 hours or less green,
-- under 2 days orange, over 2 days red. Returns the colour code and its {r, g, b}.
D.GOLD, D.GREEN, D.ORANGE, D.RED = { 1, 0.82, 0 }, { 0.35, 0.90, 0.35 }, { 1, 0.65, 0.20 }, { 1, 0.40, 0.40 }
function D.Tone(seconds)
    local S = F.Style
    if not F.Number(seconds) or seconds <= 0 then return S.GOLDCODE, D.GOLD end
    if seconds <= 12 * 3600 then return S.GREEN, D.GREEN end
    if seconds <= 2 * 86400 then return "|cffffa633", D.ORANGE end
    return S.RED, D.RED
end

-- What one craft of a recipe lacks in the bags: { { id, need = how many more } } (a material several items can fill counts what is held of all of them,
-- and is named by its first item); empty when the bags hold it all.
function D.Lacking(recipe)
    local out = {}
    for _, reagent in ipairs(type(recipe) == "table" and type(recipe.r) == "table" and recipe.r or {}) do
        local have = 0
        for _, id in ipairs(type(reagent.ids) == "table" and reagent.ids or {}) do have = have + (F.Owned(id) or 0) end
        local need = (tonumber(reagent.qty) or 1) - have
        local id = type(reagent.ids) == "table" and reagent.ids[1] or nil
        if need > 0 and F.Integer(id, 1, 2147483647) then out[#out + 1] = { id = id, need = need } end
    end
    return out
end

function D.AddTip(tip, prof)
    local S = F.Style
    local entries = D.Entries(prof)
    if #entries == 0 then return false end
    for _, e in ipairs(entries) do
        S.Line(tip, e.name, S.Paint((D.Tone(e.left)), D.Time(e.left)))
    end
    local first = entries[1]
    tip:AddLine(" ")
    if first.item then S.Hint(tip, "Click: use it")
    elseif first.craft then
        local recipes = F.RecipesOf(F.Char(), prof)
        local recipe = recipes and recipes[first.craft]
        if type(recipe) ~= "table" then
            S.Missing(tip, "the recipe (not learned)")
        else
            -- as the Create All "+" says it (Craft.lua): "Craft: [icon] Item x1", then "Missing: [icon] Material xN" for each material the bags lack, or
            -- "You hold the materials.", then a requirement that is not met (known only while the profession's window is open)
            tip:AddLine(S.Paint(S.GOLDCODE, "Craft: ") .. S.ItemQty(recipe.out, recipe.name, 1, S.SAND), 1, 1, 1)
            local lacking = D.Lacking(recipe)
            for _, m in ipairs(lacking) do
                tip:AddLine(S.Paint(S.RED, "Missing:") .. " " .. S.ItemQty(m.id, F.ItemMeta(m.id).name or ("Item " .. m.id), m.need, S.SAGE), 1, 1, 1)
            end
            if #lacking == 0 then S.Good(tip, "You hold the materials.") end
            local unmet = F.Craft.Unmet(first.craft)
            if unmet then S.Missing(tip, unmet) end
            tip:AddLine(" ")
            S.Hint(tip, "Click: craft " .. (F.String(recipe.name) and recipe.name or first.name))
        end
    end
    return true
end

-- The click: the Salt Shaker is used; Transmute: Arcanite or Mooncloth is crafted once (the recipe the entry names) when the cooldown is over, the
-- recipe is learned, the bags hold its materials and the profession's window is open. Seen in game (2026-11-28): C_TradeSkillUI.CraftRecipe
-- started a craft with the profession window open and did nothing with it closed, and `/cast <recipe name>` did nothing, so a closed window is
-- opened and the click said to be repeated (a craft is asked for inside the click, FOR-0214). Using the item is C_Item.UseItemByName: whether an
-- addon's click may call it is NOT seen (UseItemByName as a global does not exist, FOR-0218); without it the player is told to use the item from
-- the bags.
function D.Click(prof)
    local e = D.Entries(prof)[1]
    if not e then return false end
    if type(_G.InCombatLockdown) == "function" and _G.InCombatLockdown() then F.Print("not in combat."); return false end
    if e.left > 0 then F.Print(e.name .. " is on cooldown: " .. D.Time(e.left) .. "."); return false end
    if e.item then
        if F.Owned(e.item) == 0 then F.Print("the " .. e.name .. " is in your bank: take it out of the bank to use it."); return false end
        if not F.Has(_G.C_Item, "UseItemByName") then F.Print("this client has no function to use an item: use the " .. e.name .. " from your bags."); return false end
        _G.C_Item.UseItemByName(e.item)
        F.Print("using the " .. e.name .. ".")
        return true
    end
    local recipes = F.RecipesOf(F.Char(), prof) or {}
    local recipe = recipes[e.craft]
    if type(recipe) ~= "table" then F.Print("you have not learned that recipe."); return false end
    local name = F.String(recipe.name) and recipe.name or e.name
    if F.Craft.Crafts(recipe) < 1 then F.Print("the bags do not hold the materials for " .. name .. "."); return false end
    if F.Craft.WindowProfession() ~= prof then
        local api = _G.C_TradeSkillUI
        if F.Has(api, "OpenTradeSkill") and F.ProfessionLine and F.ProfessionLine(prof) then
            api.OpenTradeSkill(F.ProfessionLine(prof))
            F.Print("opened your " .. F.PROFESSIONS[prof].name .. " window: click again to craft " .. name .. ".")
        else
            F.Print("open your " .. F.PROFESSIONS[prof].name .. " window, then click again to craft " .. name .. ".")
        end
        return false
    end
    local unmet = F.Craft.Unmet(e.craft)
    if unmet then F.Print(name .. " needs " .. unmet .. "."); return false end
    F.Craft.Start({ id = e.craft, name = name, recipe = recipe, crafts = 1, out = recipe.out }, "crafting " .. name .. ".")
    return true
end

-- "[icon] [Item]" for the item a cooldown craft makes (the Arcanite Bar, the Mooncloth) or is (the Salt Shaker): the icon, then a link in its quality colour.
function D.ItemText(id)
    local S = F.Style
    local meta = F.ItemMeta(id)
    local name = meta.name or ("Item " .. tostring(id))
    return (meta.icon and ("|T" .. tostring(meta.icon) .. ":14|t ") or "") .. S.QualityCode(meta.quality) .. "|Hitem:" .. id .. ":::::::::::::::|h[" .. name .. "]|h|r"
end

-- Says in chat "[icon] [Item] is ready!" (the rest in green) once for each cooldown that has just ended, and once for each that is already over when it is first
-- looked at (the login); "[icon] [Item] is ready in 25m!" once when 30 minutes or less are left. An entry seen cooling is announced again when it ends. Called every 10 s (D.Start).
-- True the first time the "ready in" notice is due for the cooldown that ends `left` seconds from now (and remembers it in the saved variables).
function D.NewNotice(key, left)
    if not F.db then return D.seen[key] ~= "soon" end   -- (no saved variables: once per session)
    if type(F.db.cdNotified) ~= "table" then F.db.cdNotified = {} end
    local who = (F.CharKey and F.CharKey() or "?") .. "|" .. key
    local ends = Now() + left
    local saved = F.db.cdNotified[who]
    if F.Number(saved) and math.abs(saved - ends) <= 60 then return false end
    F.db.cdNotified[who] = ends
    return true
end

D.SOON = 30 * 60   -- seconds left that earn the "ready in" message
D.seen = {}

-- The cooldowns of the OTHER characters ("Taric Protector: [Mooncloth] is ready in 25m!" while playing another character).
-- Each character saves when its running cooldowns end (F.db.cdAlts[character][entry] = { ends, result }) on the real clock (the server's time: GetTime
-- is the PC's own and says nothing about another session), and whichever character is played says the 30-minute and the ready notices for the others,
-- once each. A cooldown a character sees ready is dropped from its record (that character says it itself).
-- Saves this character's record of one entry: its end while it cools, nothing once it is ready (e is nil: not learned or not held now).
function D.Save(key, e)
    local wall, me = WallNow(), F.CharKey and F.CharKey()
    if not (F.db and wall and me) then return end
    if type(F.db.cdAlts) ~= "table" then F.db.cdAlts = {} end
    local mine = F.db.cdAlts[me]
    if not (e and e.left > 0 and e.result) then
        if type(mine) == "table" then
            mine[key] = nil
            if next(mine) == nil then F.db.cdAlts[me] = nil end
        end
        return
    end
    if type(mine) ~= "table" then mine = {}; F.db.cdAlts[me] = mine end
    local ends = wall + e.left
    local old = mine[key]
    if type(old) == "table" and F.Number(old.ends) and math.abs(old.ends - ends) <= 60 then return end   -- (the same cooldown: its notices stay as they were)
    mine[key] = { ends = ends, result = e.result }
end

-- "<Character>: [icon] [Item] is ready in 25m!" once when 30 minutes or less are left, "... is ready!" once when it is over, for each other character.
function D.CheckOthers()
    local wall, me = WallNow(), F.CharKey and F.CharKey()
    if not (F.db and wall and type(F.db.cdAlts) == "table") then return end
    local S = F.Style
    for who, mine in pairs(F.db.cdAlts) do
        if who ~= me then
            if type(mine) ~= "table" or type(F.db.chars) ~= "table" or type(F.db.chars[who]) ~= "table" then
                F.db.cdAlts[who] = nil
            else
                for key, rec in pairs(mine) do
                    if type(rec) ~= "table" or not F.Number(rec.ends) or not F.Integer(rec.result, 1, 2147483647) then
                        mine[key] = nil
                    else
                        local left = rec.ends - wall
                        local head = S.Paint(S.GOLDCODE, who .. ": ") .. D.ItemText(rec.result)
                        if left <= 0 then
                            F.Print(head .. S.Paint(S.GREEN, " is ready!"))
                            mine[key] = nil
                        elseif left <= D.SOON and not rec.soon then
                            rec.soon = true
                            F.Print(head .. S.Paint(S.GREEN, " is ready in " .. D.Time(left) .. "!"))
                        end
                    end
                end
            end
        end
    end
end

function D.Check()
    for prof in pairs(D.LIST) do
        local present = {}
        for _, e in ipairs(D.Entries(prof)) do
            local key = prof .. e.name
            present[key] = true
            D.Save(key, e)
            if e.left > 0 and e.left <= D.SOON then
                -- 30 minutes or less to go: "[item] is ready in 25m!", ONCE per cooldown, also across a /reload and a relog: the moment this cooldown
                -- ends (GetTime's clock, which a reload keeps) is saved per character, and a cooldown with the same end (within a minute) is not said again.
                -- (the notice is also kept in this character's record for the others: a character that already said it for this one's cooldown, and this one
                -- saying it when it is played, are one notice, not two)
                local me = F.CharKey and F.CharKey()
                local rec = F.db and type(F.db.cdAlts) == "table" and me and type(F.db.cdAlts[me]) == "table" and F.db.cdAlts[me][key] or nil
                local said = type(rec) == "table" and rec.soon == true
                if e.result and D.NewNotice(key, e.left) and not said then
                    F.Print(D.ItemText(e.result) .. F.Style.Paint(F.Style.GREEN, " is ready in " .. D.Time(e.left) .. "!"))
                end
                if type(rec) == "table" then rec.soon = true end
                D.seen[key] = "soon"
            elseif e.left > 0 then D.seen[key] = "cooling"
            elseif D.seen[key] ~= "ready" then
                D.seen[key] = "ready"
                if e.result then F.Print(D.ItemText(e.result) .. F.Style.Paint(F.Style.GREEN, " is ready!")) end
            end
        end
        for _, entry in ipairs(D.LIST[prof]) do
            if not present[prof .. entry.name] then
                D.seen[prof .. entry.name] = nil   -- (not learned or not held now)
                if not F.ProfessionKnown(prof) then D.Save(prof .. entry.name, nil) end   -- (a dropped profession: nothing to announce; a reading that is just not there yet keeps its record)
            end
        end
    end
    D.CheckOthers()
end

-- Starts the check: first after 10 s (the bags and the spell data are loaded by then), then every 10 s.
function D.Start()
    if D.ticker or type(_G.CreateFrame) ~= "function" then return end
    D.ticker = _G.CreateFrame("Frame")
    D.ticker.wait = -10
    D.ticker:SetScript("OnUpdate", function(self, elapsed)
        self.wait = self.wait + (tonumber(elapsed) or 0)
        if self.wait < 10 then return end
        self.wait = 0
        D.Check()
    end)
end

-- Makes the button at the right end of the tab row (the Rank button's place) and a ticker that keeps its time current while the window shows.
function D.Attach(frame, make, newTip, showLines, side, tabY)
    local button = make(frame, "", 140, 20)
    button:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -side, -(tabY + 2))
    button:SetScript("OnClick", function() D.Click(F.Tab()) end)
    button:HookScript("OnEnter", function(self)
        local tip = newTip()
        if D.AddTip(tip, F.Tab()) then showLines(self, tip) end
    end)
    button:HookScript("OnLeave", function() if type(_G.GameTooltip) == "table" then _G.GameTooltip:Hide() end end)
    button:Hide()
    frame.cooldownButton = button
    local ticker = _G.CreateFrame("Frame", nil, frame)
    ticker.wait = 0
    ticker:SetScript("OnUpdate", function(self, elapsed)
        self.wait = self.wait + (tonumber(elapsed) or 0)
        if self.wait < 15 then return end
        self.wait = 0
        D.Update(frame)
    end)
    frame.cooldownTicker = ticker
    return button
end

-- Sets the button for the tab in use: shown only when that tab has a cooldown craft this character has.
function D.Update(frame)
    local button = frame and frame.cooldownButton
    if not button then return end
    local entries = D.Entries(F.Tab())
    local first = entries[1]
    if not first then button:Hide(); return end
    button.label:SetText(first.name .. ": " .. D.Time(first.left))
    local _, rgb = D.Tone(first.left)
    button.accent = rgb   -- (the button repaints its text with `accent` on every hover, enter and leave: without it the click's hover turned the text white until the next update)
    button.label:SetTextColor(rgb[1], rgb[2], rgb[3])
    button:Show()
end

-- `/dpp cooldowns`: the raw readings behind the button (for when it or a chat notice looks wrong).
function D.Debug()
    F.Print("GetTime " .. string.format("%.1f", Now()))
    for prof, list in pairs(D.LIST) do
        for _, entry in ipairs(list) do
            if entry.item then
                local start, duration
                if F.Has(_G.C_Container, "GetItemCooldown") then start, duration = _G.C_Container.GetItemCooldown(entry.item) end
                local bankStart, bankDuration = BankSlotCooldown(entry.item)
                F.Print(prof .. " " .. entry.name .. " item " .. entry.item .. ": start " .. tostring(start) .. ", duration " .. tostring(duration)
                    .. "; in the bags " .. tostring(F.Owned(entry.item)) .. ", bank slot reading " .. (bankStart and (tostring(bankStart) .. " " .. tostring(bankDuration)) or "none"))
            else
                local recipes = F.RecipesOf(F.Char(), prof) or {}
                for _, id in ipairs(entry.spells) do
                    if type(recipes[id]) == "table" and F.Has(_G.C_Spell, "GetSpellCooldown") then
                        local info = _G.C_Spell.GetSpellCooldown(id)
                        local saved = F.db and type(F.db.cdEnds) == "table" and F.db.cdEnds[(F.CharKey and F.CharKey() or "?") .. "|s" .. id] or nil
                        F.Print(prof .. " " .. entry.name .. " spell " .. id .. ": start " .. tostring(info and info.startTime) .. ", duration " .. tostring(info and info.duration)
                            .. (type(saved) == "table" and (", saved end " .. string.format("%.1f", saved.ends)) or ""))
                    end
                end
            end
        end
    end
    local wall = WallNow()
    for who, mine in pairs(F.db and type(F.db.cdAlts) == "table" and F.db.cdAlts or {}) do
        for key, rec in pairs(type(mine) == "table" and mine or {}) do
            if type(rec) == "table" and F.Number(rec.ends) and wall then F.Print("saved " .. who .. " " .. key .. ": " .. D.Time(rec.ends - wall) .. " left") end
        end
    end
    for _, e in ipairs(D.Entries(F.Tab())) do F.Print(F.Tab() .. " " .. e.name .. " reads " .. D.Time(e.left) .. " (" .. string.format("%.0f", e.left) .. " s)") end
end
