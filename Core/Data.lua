-- Deffar Profession Profit: data. Accessible-value guards, price lookups, the saved vendor-price and recipe
-- caches, the Master Chef rank read, and the list of rows the window shows. No frames (UI.lua) and
-- no event registration (Core.lua). The arithmetic is in Calc.lua.
local addonName, F = ...
F.VERSION = "0.52.2"
F.CALLER = addonName   -- Auctionator wants the calling addon's name as its first argument
F.eventIssues = {}

-- Master Chef: legacy Professions tree 1187, node 110289, five ranks (FOR-0174).
F.RANK_TREE, F.RANK_NODE, F.RANK_MAX = 1187, 110289, 5
-- Cooked food: item class Consumable (0), subclass Food & Drink (5) (FOR-0176).
F.FOOD_CLASS, F.FOOD_SUBCLASS = 0, 5

local MAX_INT = 9007199254740991

-- Same accessible-value guards the other Forever addons use (FOR-0008/0009 pattern).
function F.SafetyAvailable()
    return type(issecretvalue) == "function" and type(canaccessvalue) == "function"
        and type(issecrettable) == "function" and type(canaccesstable) == "function"
end

function F.Readable(value)
    return F.SafetyAvailable() and not issecretvalue(value) and canaccessvalue(value)
end

function F.Table(value)
    return F.Readable(value) and type(value) == "table"
        and not issecrettable(value) and canaccesstable(value)
end

function F.Has(object, method)
    return F.Table(object) and F.Readable(object[method]) and type(object[method]) == "function"
end

function F.String(value)
    return F.Readable(value) and type(value) == "string"
end

function F.Number(value)
    return F.Readable(value) and type(value) == "number" and value == value
        and value ~= math.huge and value ~= -math.huge
end

function F.Integer(value, minimum, maximum)
    return F.Number(value) and value >= minimum and value <= maximum and value == math.floor(value)
end

function F.Print(message)
    print("|cffffd100DPP|r " .. message)
end

-- The hover tips can be switched off (the settings window: Hover tips; saved as db.hoverTips, on unless it is false). Every tooltip the addon shows
-- starts with F.TipOwner instead of GameTooltip:SetOwner: false means "show nothing", and the caller returns.
function F.TipsOn()
    return not (F.db and F.db.hoverTips == false)
end

function F.TipOwner(owner, anchor)
    if type(GameTooltip) ~= "table" or not F.TipsOn() then return false end
    GameTooltip:SetOwner(owner, anchor)
    return true
end

-- Spam guard: true when `key` has not been
-- let through in the last `seconds`, and then marks it as let through now. Without a clock it lets everything through.
local throttled = {}
function F.Throttle(key, seconds)
    if type(GetTime) ~= "function" then return true end
    local now = GetTime()
    local last = throttled[key]
    if last and now - last < seconds and now >= last then return false end
    throttled[key] = now
    return true
end

local function Now()
    return type(time) == "function" and time() or 0
end
F.Now = Now

---------------------------------------------------------------------------
-- Money text: gold / silver / copper coloured like the game's coins. Copper is dropped once there
-- is gold, to keep the columns narrow. A negative amount gets a red minus. Values are rounded to
-- the nearest copper (an expected profit is an average and is rarely a whole number).
---------------------------------------------------------------------------

local GOLD_C, SILVER_C, COPPER_C = "|cffffd700", "|cffc7c7cf", "|cffeda55f"
local PROFIT_C, LOSS_C, EVEN_C = "|cff59e659", "|cffff6666", "|cffb0b0b8"   -- the colours UI.lua uses for green, red, grey

function F.Money(copper)
    if not F.Number(copper) then return "?" end
    local negative = copper < 0
    local value = math.floor(math.abs(copper) + 0.5)
    local gold = math.floor(value / 10000)
    local silver = math.floor(value % 10000 / 100)
    local rest = value % 100
    local parts = {}
    if gold > 0 then parts[#parts + 1] = GOLD_C .. gold .. "g|r" end
    if silver > 0 then parts[#parts + 1] = SILVER_C .. silver .. "s|r" end
    if rest > 0 and gold == 0 then parts[#parts + 1] = COPPER_C .. rest .. "c|r" end
    local text = #parts == 0 and (COPPER_C .. "0c|r") or table.concat(parts, "")   -- (no space between gold, silver and copper: 3s20c)
    if negative and value > 0 then text = "|cffff6060-|r" .. text end
    return text
end

-- A profit or loss: one colour for the whole text (the coin colours of F.Money would override a cell's
-- colour), a "+" or "-" in front, green above zero, red below, grey at zero (after rounding to a copper).
function F.ProfitText(copper)
    if not F.Number(copper) then return "?" end
    local value = math.floor(math.abs(copper) + 0.5)
    if value == 0 then return EVEN_C .. "0c|r" end
    local gold = math.floor(value / 10000)
    local silver = math.floor(value % 10000 / 100)
    local rest = value % 100
    local parts = {}
    if gold > 0 then parts[#parts + 1] = gold .. "g" end
    if silver > 0 then parts[#parts + 1] = silver .. "s" end
    if rest > 0 and gold == 0 then parts[#parts + 1] = rest .. "c" end
    local text = table.concat(parts, "")
    if copper > 0 then return PROFIT_C .. "+" .. text .. "|r" end
    return LOSS_C .. "-" .. text .. "|r"
end

---------------------------------------------------------------------------
-- Character
---------------------------------------------------------------------------

-- The character's full name, saved without a realm. On Forever UnitName("player") returns only the
-- first word of a two-part name while GetUnitName("player", true) returns the whole name (FOR-0168);
-- everything runs on one realm, so a realm suffix is dropped, never keyed on.
function F.CharKey()
    if type(GetUnitName) ~= "function" then return nil end
    local name = GetUnitName("player", true)
    if not (F.String(name) and name ~= "") then return nil end
    return name:match("^[^-]+")
end

-- The professions the window has a tab for. `store` is the field of the character's entry that holds that profession's saved recipes;
-- `proc` is whether the profession has a chance of an extra result (only Cooking's Master Chef does). `line` is the skill line:
-- Cooking 185 is Wowhead Forever's (FOR-0177); Engineering 202 is the classic skill line and a HYPOTHESIS here until
-- the window reports it (FOR-0189): the open window is also recognised by its profession name.
F.TABS = { "cooking", "engineering", "tailoring", "leatherworking", "alchemy", "blacksmithing", "firstaid", "mining" }          -- the professions with saved recipes (their luck, their stores)
F.LUCK_TABS = { "cooking", "engineering", "tailoring", "leatherworking", "alchemy", "blacksmithing", "firstaid", "mining", "enchanting", "auction" }   -- the luck window's tabs: Enchanting counts disenchants (Luck.lua)
-- The main window's tabs: Enchanting is a buy list of auction-house gear (Disenchant.lua). This is only the order the tabs are made in and the
-- order of last resort: the tabs shown are put in the character's own order by F.VisibleTabs (Cooking, its two main professions, First Aid, Fishing).
F.TAB_ORDER = { "cooking", "engineering", "tailoring", "leatherworking", "alchemy", "blacksmithing", "mining", "firstaid", "enchanting" }
F.PROFESSIONS = {
    cooking = { key = "cooking", name = "Cooking", store = "recipes", proc = true, line = 185 },
    engineering = { key = "engineering", name = "Engineering", store = "engineering", proc = false, line = 202, gear = true },
    -- Tailoring works like Engineering: the learned recipes whose result a vendor buys, no rank and no extra
    -- result. 197 is the classic Tailoring skill line, the same family as Cooking 185 and Engineering 202: a HYPOTHESIS until the
    -- window reports it (FOR-0196); the open window is also recognised by its profession name.
    tailoring = { key = "tailoring", name = "Tailoring", store = "tailoring", proc = false, line = 197, gear = true },
    -- Leatherworking works like Tailoring: the learned recipes whose result a vendor buys. 165 is the skill line Wowhead Forever gives its rank spells
    -- (Leatherworking 3104 / 3811 / 10662: `skill` 165, read 2026-11-27); the open window is also recognised by its profession name.
    leatherworking = { key = "leatherworking", name = "Leatherworking", store = "leatherworking", proc = false, line = 165, gear = true, listUnsellable = true },
    -- Alchemy, Blacksmithing, First Aid and Mining work like Leatherworking: the learned recipes whose result a vendor buys (or the auction house pays for). The
    -- skill lines are the classic numbers (Alchemy 171, Blacksmithing 164, First Aid 129, Mining 186): HYPOTHESES until each window reports its own
    -- (Leatherworking's 165 was confirmed in game, FOR-0216); the open window is also recognised by its profession name. Only Blacksmithing makes gear
    -- (the Disenchant box). First Aid is one of the two "secondary" professions that go after the main ones in the tab row (F.VisibleTabs).
    alchemy = { key = "alchemy", name = "Alchemy", store = "alchemy", proc = false, line = 171 },
    blacksmithing = { key = "blacksmithing", name = "Blacksmithing", store = "blacksmithing", proc = false, line = 164, gear = true },
    firstaid = { key = "firstaid", name = "First Aid", store = "firstaid", proc = false, line = 129 },
    mining = { key = "mining", name = "Mining", store = "mining", proc = false, line = 186 },
    -- no recipes and no store: its rows are items from Auctionator's last scan. 333 is the classic Enchanting skill line,
    -- the same family as the verified Cooking 185 and Lockpicking 633 (FOR-0177, FOR-0151); not read on Forever yet.
    enchanting = { key = "enchanting", name = "Enchanting", proc = false, line = 333, disenchant = true },
}

-- The luck window's tab for what auctions really brought in. Not a profession: it has no
-- recipes, no skill line and no main-window tab, so it lives beside F.PROFESSIONS; F.TabDef finds either.
F.SALES_TAB = { key = "auction", name = "AH sales", proc = false, sales = true }
function F.TabDef(key)
    return F.PROFESSIONS[key] or (key == "auction" and F.SALES_TAB) or nil
end

-- The tab in use (saved), "cooking" when none or an unknown one is saved.
function F.Tab()
    local saved = F.db and F.db.tab
    return F.PROFESSIONS[saved] and saved or "cooking"
end

-- The rank of a skill line (C_SkillInfo.GetSkillLineInfoByID, official-declared: FOR-0151), 0 when the character has no
-- such skill, nil when it cannot be read at all (the API is missing or the call fails).
local function SkillRank(line)
    if not F.Has(C_SkillInfo, "GetSkillLineInfoByID") then return nil end
    local ok, info = pcall(C_SkillInfo.GetSkillLineInfoByID, line)
    if not ok then return nil end
    if F.Table(info) and F.Integer(info.rank, 0, 100000) then return info.rank end
    if info == nil then return 0 end
    return nil
end
F.SkillRank = SkillRank

-- The professions the game lists for this character right now: { lines = { [skill line] = true }, names = { [name] = true } }, nil when the client
-- cannot say or lists none. GetProfessions() answers the slots (prof1, prof2, archaeology, fishing, cooking, first aid) and GetProfessionInfo(slot) the
-- name (1st value) and skill line (7th): FOR-0216. A profession is matched by line or by name, so a skill line number that is only an assumption cannot hide it.
local function ListedProfessions()
    if type(_G.GetProfessions) ~= "function" or type(_G.GetProfessionInfo) ~= "function" then return nil end
    local listed, any = { lines = {}, names = {} }, false
    for index = 1, 6 do
        local slot = select(index, _G.GetProfessions())
        if slot then
            local name, _, _, _, _, _, line = _G.GetProfessionInfo(slot)
            if F.Integer(line, 1, 2147483647) then listed.lines[line] = true; any = true end
            if F.String(name) then listed.names[name] = true; any = true end
        end
    end
    return any and listed or nil
end

-- Whether this character has a profession NOW (one that was unlearned must not stay a tab, however many recipes of it are still saved).
-- The game's own profession list answers first; a profession it does not list still counts with a skill rank above 0 (a list that leaves out
-- Cooking or First Aid cannot hide them). Only a client with no list falls back to the saved recipes, then to the skill rank; a profession whose
-- skill cannot be read at all is treated as learned (a tab is never hidden on a guess, FOR-0189).
function F.ProfessionKnown(key)
    local def = F.PROFESSIONS[key]
    if not def then return false end
    local rank = SkillRank(def.line)
    local listed = ListedProfessions()
    if listed then
        return listed.lines[def.line] == true or listed.names[def.name] == true or (rank ~= nil and rank > 0)
    end
    local char = F.Char()
    local store = char and char[def.store]
    if type(store) == "table" and next(store) ~= nil then return true end
    if rank == nil then return true end
    return rank > 0
end

-- The character's two main professions in the order the game lists them (its first and second profession slot): { [skill line] = 1 or 2 }.
-- GetProfessions() answers the slots of the skill list (prof1, prof2, archaeology, fishing, cooking, first aid) and GetProfessionInfo(slot) the skill
-- line (its 7th value). That Forever has both is a HYPOTHESIS (plans/api-facts.md FOR-0216); without them the answer is empty and the tabs keep
-- F.TAB_ORDER.
function F.ProfessionSlots()
    local slots = {}
    if type(_G.GetProfessions) ~= "function" or type(_G.GetProfessionInfo) ~= "function" then return slots end
    local first, second = _G.GetProfessions()
    for slot, index in ipairs({ first or false, second or false }) do
        if index then
            local _, _, _, _, _, _, line = _G.GetProfessionInfo(index)
            if F.Integer(line, 1, 2147483647) then slots[line] = slot end
        end
    end
    return slots
end

-- Where a tab goes in the tab row: Cooking first, then the main professions in the character's slot order, then First
-- Aid, then Fishing; a tab that is none of those (the luck window's AH sales) last. The main professions the slots do not name keep F.TAB_ORDER.
local SECONDARY = { cooking = 0, firstaid = 3, fishing = 4 }
local function TabGroup(key, slots)
    if SECONDARY[key] then return SECONDARY[key], 0 end
    local def = F.PROFESSIONS[key]
    if not def then return 5, 0 end
    local slot = slots[def.line]
    if slot then return 1, slot end
    return 2, 0
end

-- The tabs to show, in order: the learned professions plus any `also(key)` says to keep (the luck window keeps a
-- profession that has counts), put in the order above. Never empty: Cooking stands in when nothing else qualifies.
function F.VisibleTabs(also, order)
    local list = {}
    for _, key in ipairs(order or F.TAB_ORDER) do
        if F.ProfessionKnown(key) or (also and also(key)) then list[#list + 1] = { key = key, at = #list + 1 } end
    end
    local slots = F.ProfessionSlots()
    for _, entry in ipairs(list) do entry.group, entry.slot = TabGroup(entry.key, slots) end
    table.sort(list, function(a, b)
        if a.group ~= b.group then return a.group < b.group end
        if a.slot ~= b.slot then return a.slot < b.slot end
        return a.at < b.at
    end)
    local keys = {}
    for index, entry in ipairs(list) do keys[index] = entry.key end
    if #keys == 0 then keys[1] = "cooking" end
    return keys
end

function F.IsVisibleTab(list, key)
    for _, shown in ipairs(list) do
        if shown == key then return true end
    end
    return false
end

-- This character's saved recipes of one profession (a table, or nil without a character).
function F.RecipesOf(char, prof)
    local def = F.PROFESSIONS[prof]
    return def and type(char) == "table" and char[def.store] or nil
end

-- The saved recipe a spell/recipe ID belongs to on this character, and its profession key; nil when none.
function F.FindRecipe(id)
    local char = F.Char()
    if not char then return nil end
    for _, key in ipairs(F.TABS) do
        local recipe = char[F.PROFESSIONS[key].store][id]
        if type(recipe) == "table" then return recipe, key end
    end
    return nil
end

-- This character's saved entry:
-- { recipes = { [recipeID] = recipe } (cooking), engineering = { [recipeID] = recipe }, rank = { value, seen },
--   cast = { [recipeID] = seconds measured }, castRod = { [recipeID] = seconds measured with the rod worn }, rodRatio = learned }.
function F.Char()
    local db = F.db
    if not db then return nil end
    local key = F.CharKey()
    if not key then return nil end
    local entry = db.chars[key]
    if type(entry) ~= "table" then entry = {}; db.chars[key] = entry end
    if type(entry.recipes) ~= "table" then entry.recipes = {} end
    for _, key in ipairs(F.TABS) do   -- one store per profession (cooking's is `recipes`)
        local store = F.PROFESSIONS[key].store
        if type(entry[store]) ~= "table" then entry[store] = {} end
    end
    if type(entry.cast) ~= "table" then entry.cast = {} end
    if type(entry.castRod) ~= "table" then entry.castRod = {} end   -- the same, measured with Cookie's Stirring Rod worn
    if type(entry.luck) ~= "table" then entry.luck = {} end
    return entry, key
end

-- A saved recipe a build cannot price (not a table, no output, a reagent slot that is not a table or has no id list or a quantity that is not a positive number) is
-- removed at load: the profession window saves it again when it is opened, and every module can rely on the shape. Returns how many were removed.
function F.SanitizeRecipes(db)
    local removed = 0
    if type(db) ~= "table" or type(db.chars) ~= "table" then return 0 end
    for _, char in pairs(db.chars) do
        if type(char) == "table" then
            for _, key in ipairs(F.TABS) do
                local store = char[F.PROFESSIONS[key].store]
                if type(store) == "table" then
                    for id, recipe in pairs(store) do
                        local good = type(recipe) == "table" and F.Integer(recipe.out, 1, 2147483647) and type(recipe.r) == "table"
                        if good then
                            for _, reagent in ipairs(recipe.r) do
                                local ids = type(reagent) == "table" and reagent.ids or nil
                                local idsGood = type(ids) == "table"
                                for _, id in ipairs(idsGood and ids or {}) do
                                    if not F.Integer(id, 1, 2147483647) then idsGood = false; break end   -- (an alternative that is not an item id would break the lookups)
                                end
                                if not (idsGood and F.QtyOf(reagent)) then good = false; break end
                            end
                        end
                        if not good then store[id] = nil; removed = removed + 1 end
                    end
                end
            end
        end
    end
    return removed
end

---------------------------------------------------------------------------
-- Items
---------------------------------------------------------------------------

local meta = {}

-- Name, quality, icon, vendor sell price and class of an item from the client's item cache, filled in
-- as it arrives (layout confirmed in FOR-0176). `sell` stays nil until the item is cached, so "not
-- loaded yet" is never mistaken for "cannot be sold" (sell == 0).
--
-- Before the client has the item (after every reload), the icon, quality and name come from a small saved cache
-- (`db.items[id] = { icon, quality, name }`, written whenever the item is read), and the icon and class also from
-- GetItemInfoInstant, which needs no item cache. `sell` is never taken from the saved cache, so "not loaded yet" stays
-- distinct from "cannot be sold".
function F.ItemMeta(id)
    local m = meta[id]
    if not m then
        m = { id = id }
        meta[id] = m
        local saved = F.db and type(F.db.items) == "table" and F.db.items[id]
        if type(saved) == "table" then
            if F.String(saved.name) and saved.name ~= "" then m.name = saved.name end
            if F.Integer(saved.quality, 0, 10) then m.quality = saved.quality end
            if saved.icon ~= nil and (type(saved.icon) == "number" or type(saved.icon) == "string") then m.icon = saved.icon end
            if F.Integer(saved.bind, 0, 10) then m.bind = saved.bind end   -- how it binds, as last read: shown at once, replaced when the game says otherwise
        end
    end
    if m.sell ~= nil and m.class ~= nil and m.name and m.bindRead then return m end
    if not m.icon and F.Has(C_Item, "GetItemInfoInstant") then
        local _, _, _, _, icon, classID, subclassID = C_Item.GetItemInfoInstant(id)
        if F.Readable(icon) and (type(icon) == "number" or type(icon) == "string") then m.icon = icon end
        if m.class == nil and F.Integer(classID, 0, 100) then m.class = classID end
        if m.subclass == nil and F.Integer(subclassID, 0, 100) then m.subclass = subclassID end
    end
    if F.Has(C_Item, "GetItemInfo") then
        local name, _, quality, _, _, _, _, stack, _, icon, sell, classID, subclassID, bindType = C_Item.GetItemInfo(id)
        if F.String(name) and name ~= "" then m.name = name end
        if F.Integer(stack, 1, 100000) then m.stack = stack end   -- the 8th return: how many fit in one bag slot
        if F.Integer(quality, 0, 10) then m.quality = quality end
        if F.Readable(icon) and (type(icon) == "number" or type(icon) == "string") then m.icon = icon end
        if F.Integer(sell, 0, MAX_INT) then m.sell = sell end
        if F.Integer(classID, 0, 100) then m.class = classID end
        if F.Integer(subclassID, 0, 100) then m.subclass = subclassID end
        if F.String(name) and name ~= "" then m.bindRead = true end   -- (read once the item is there, so the early return above does not skip it)
        if F.Integer(bindType, 0, 10) then m.bind = bindType end   -- the 14th return: 0 none, 1 on pickup, 2 on equip, 3 on use (FOR-0204, a HYPOTHESIS on Forever)
        if m.sell ~= nil and F.db and type(F.db.items) == "table" and m.name and m.quality and m.icon then
            local saved = F.db.items[id]   -- the item is really loaded now: keep what the next session needs
            if type(saved) ~= "table" then saved = {}; F.db.items[id] = saved end
            saved.name, saved.quality, saved.icon = m.name, m.quality, m.icon
            if m.bindRead and m.bind ~= nil then saved.bind = m.bind end   -- (only what the game itself said: a change replaces the kept value)
        end
    end
    if (m.sell == nil or not m.name) and F.Has(C_Item, "RequestLoadItemDataByID") then
        -- GET_ITEM_INFO_RECEIVED refreshes the window. Asked again every few seconds (up to 5 more times) while the item has still not come:
        -- thousands of requests made at once on a build of the Enchanting list are not all answered (observed 2026-11-26: the list stayed
        -- empty until the items were shown in the auction house panel, which loads them itself)
        local now = type(GetTime) == "function" and GetTime() or 0
        if not m.requested or ((m.asked or 0) < 5 and now - (m.askedAt or now) >= 5) then
            if m.requested then m.asked = (m.asked or 0) + 1 end
            m.requested, m.askedAt = true, now
            C_Item.RequestLoadItemDataByID(id)
        end
    end
    return m
end

-- An item for a chat line: its real link (clickable, quality-coloured, hoverable) when the game has the item, else its name. Every chat line that
-- names an item goes through this.
-- A Shift-click on an item, handled as the game handles it on a bag item or a link in the chat: HandleModifiedItemClick(link) puts the link in the
-- chat box when one is open and otherwise lets the addons that hook ChatEdit_InsertLink take it (the installed Auctionator searches its shopping
-- window for the item's name, Source\Shopping\Hooks.lua; TSM does the same on Browse). Returns true when a call was made.
function F.LinkItem(id)
    local link = F.ItemLink(id)
    if type(_G.HandleModifiedItemClick) == "function" then
        _G.HandleModifiedItemClick(link)
        return true
    end
    if type(_G.ChatEdit_InsertLink) == "function" then
        _G.ChatEdit_InsertLink(link)
        return true
    end
    return false
end

function F.ItemLink(id, name)
    if F.Integer(id, 1, MAX_INT) and F.Has(C_Item, "GetItemInfo") then
        local _, link = C_Item.GetItemInfo(id)
        if F.String(link) and link:find("|Hitem:", 1, true) then return link end   -- (a real item link, not a placeholder)
    end
    if F.String(name) and name ~= "" then return name end
    return id and ("item " .. tostring(id)) or "?"
end

function F.IsFood(m)
    return m ~= nil and m.class == F.FOOD_CLASS and m.subclass == F.FOOD_SUBCLASS
end

-- What the character carries: the bags only. A craft, the vendor "+" and "Owned mats free" must not count what sits in the bank, so every
-- optional place is switched off by name (C_Item.GetItemCount(item, includeBank, includeUses, includeReagentBank, includeAccountBank)):
-- a Create All that counted the bank started a craft the bags could not make (observed 2026-11-25). Whether Forever's own default
-- already left them out is unknown (FOR-0207, a HYPOTHESIS): asking for them off is right either way.
function F.Owned(id)
    local count
    if F.Has(C_Item, "GetItemCount") then count = C_Item.GetItemCount(id, false, false, false, false)
    elseif type(GetItemCount) == "function" then count = GetItemCount(id, false, false) end
    return F.Integer(count, 0, MAX_INT) and count or 0
end

-- What each way of counting says about one item (/dpp owned): the game's own count as it stands, with every optional place off, with the
-- bank on, and the slots of the carried bags added up by hand. The addon uses the second (F.Owned).
function F.OwnedReport(id)
    local lines = {}
    local function Say(label, count) lines[#lines + 1] = string.format("item %d, %s: %s", id, label, count == nil and "no answer" or tostring(count)) end
    if F.Has(C_Item, "GetItemCount") then
        Say("GetItemCount(item)", C_Item.GetItemCount(id))
        Say("GetItemCount(item, false x4), what the addon uses", C_Item.GetItemCount(id, false, false, false, false))
        Say("GetItemCount(item, bank on)", C_Item.GetItemCount(id, true, false, true, true))
    else
        Say("C_Item.GetItemCount", nil)
    end
    local container = _G.C_Container
    if F.Has(container, "GetContainerNumSlots") and F.Has(container, "GetContainerItemInfo") then
        local last = F.Integer(_G.NUM_BAG_SLOTS, 0, 20) and _G.NUM_BAG_SLOTS or 4
        local total = 0
        for bag = 0, last do
            local slots = container.GetContainerNumSlots(bag)
            for slot = 1, F.Integer(slots, 0, 1000) and slots or 0 do
                local info = container.GetContainerItemInfo(bag, slot)
                if F.Table(info) and info.itemID == id and F.Integer(info.stackCount, 1, 100000) then total = total + info.stackCount end
            end
        end
        Say("the carried bags added up slot by slot (bags 0-" .. last .. ")", total)
    else
        Say("the carried bags added up slot by slot", nil)
    end
    Say("F.Owned, what Create All counts", F.Owned(id))
    return lines
end

---------------------------------------------------------------------------
-- Prices
---------------------------------------------------------------------------

function F.AuctionatorLoaded()
    return F.Prices.AuctionatorLoaded()
end

-- Auctionator's price from your last scan (FOR-0166). Optional dependency: a missing addon or a call
-- that errors just means "no AH price".
function F.AuctionPrice(id)
    return F.Prices.Price(id)   -- (Auctionator's price or TradeSkillMaster's: Prices.lua)
end

-- The auction house keeps 5% of a sale; the profit figures use the price after it.
F.AH_CUT = 0.05

-- "Disenchant" mode: on while the box is ticked AND the tab makes gear (`gear` in F.PROFESSIONS). Cooking makes food, which cannot be
-- disenchanted, so the box is not there and a ticked box means nothing on that tab.
local buildingTab   -- the tab F.BuildRows is working on (it can differ from the one shown: the "+" button builds its own profession's rows)
function F.SellDE()
    return F.db ~= nil and F.db.sellDE == true and (F.PROFESSIONS[buildingTab or F.Tab()] or {}).gear == true
end

-- What one item brings in when sold: the vendor price, or in "Sell at AH" mode the Auctionator price less the
-- auction house's cut. 0 means it cannot be sold that way (no vendor price / no Auctionator price); nil: the item is
-- not loaded yet (vendor mode only).
function F.SellPrice(id)
    if F.SellDE() then
        return F.Disenchant.ValueOf(id)   -- the average of what it disenchants into (Disenchant.lua): nil while its data loads, 0 if it cannot be
    end
    if F.db and F.db.sellAH == true then return F.AHSellPrice(id) end
    return F.VendorSellPrice(id)
end

-- The two bases on their own (the compare columns show both at once): what one item brings in from a vendor, and from the auction house less its cut.
function F.VendorSellPrice(id)
    return F.ItemMeta(id).sell
end

function F.AHSellPrice(id)
    local ah = F.AuctionPrice(id)
    return ah and ah * (1 - F.AH_CUT) or 0   -- (the fraction of a copper is kept: 20 items at 1c are worth 19c, not 0; the money text rounds)
end

-- Days since the item was last seen in the auction house; nil when never seen or older than 21 days
-- (Auctionator\Source\API\v1\GetAuctionAge.lua).
function F.AuctionAge(id)
    return F.Prices.Age(id)
end

-- What a vendor of this character's side asks for one unit of an item, on average (copper), from the generated MaterialVendorData.lua: the Wowhead prices of
-- every seller without a stock limit, divided by the stack they are sold in, with no reputation or talent discount. nil when no such vendor sells it.
function F.VendorEstimate(id)
    local data = F.MATERIAL_VENDORS
    local row = type(data) == "table" and type(data.avg) == "table" and data.avg[id]
    if type(row) ~= "table" then return nil end
    local faction = type(_G.UnitFactionGroup) == "function" and _G.UnitFactionGroup("player") or nil
    if faction == "Alliance" then return row.A end
    if faction == "Horde" then return row.H end
    return row.A or row.H
end

-- What it costs to get one of an item: the vendor buy price saved when a merchant was visited, whenever a vendor sells it without a stock limit
-- (an auction listing at 1c for an item a vendor sells must not move the craft cost); otherwise the Auctionator price, and for a
-- limited-stock vendor item the cheaper of the two (the vendor runs out). Returns cost, source ("ah" or "vendor"), ah, vendor, estimated.
function F.UnitCost(id)
    local ah = F.AuctionPrice(id)
    local saved = F.db and F.db.vendorBuy and F.db.vendorBuy[id]
    local vendor = (type(saved) == "table" and F.Number(saved.c) and saved.c > 0) and saved.c or nil
    if vendor and saved.l ~= true then return vendor, "vendor", ah, vendor end
    -- a vendor sells it without a limit but no price is saved yet (a fresh character): the average of the vendors' listed prices until one is visited, never
    -- the AH price. The fifth value says the price is such an estimate.
    if not vendor then
        local estimate = F.VendorEstimate(id)
        if estimate then return estimate, "vendor", ah, estimate, true end
    end
    if ah and vendor then
        if ah <= vendor then return ah, "ah", ah, vendor end
        return vendor, "vendor", ah, vendor
    end
    if ah then return ah, "ah", ah, nil end
    if vendor then return vendor, "vendor", nil, vendor end
    return nil, nil, nil, nil
end

---------------------------------------------------------------------------
-- Vendor buy prices, saved whenever a merchant window is open.
-- C_MerchantFrame.GetItemInfo rows: name, price, stackCount, numAvailable (-1 = unlimited),
-- hasExtendedCost (FOR-0176). `price` is for a whole stack of `stackCount` (as ProfPlanner reads it),
-- so the saved value is per unit. Token-priced rows are skipped. The price shown may include a
-- reputation discount, so the time it was seen is saved with it.
---------------------------------------------------------------------------

local function IsGear(id)
    if not F.Has(C_Item, "GetItemInfoInstant") then return false end
    local _, _, _, _, _, classID = C_Item.GetItemInfoInstant(id)
    return F.Integer(classID, 0, 100) and (classID == 2 or classID == 4)   -- weapons and armour are never reagents
end

-- Returns how many rows were saved, or nil when the merchant API is missing.
function F.ScanMerchant()
    local db = F.db
    if not db or type(GetMerchantNumItems) ~= "function" or type(GetMerchantItemID) ~= "function"
        or not F.Has(C_MerchantFrame, "GetItemInfo") then
        return nil
    end
    local count = GetMerchantNumItems()
    if not F.Integer(count, 0, 1000) then return nil end
    local saved, stamp = 0, Now()
    for index = 1, count do
        local id = GetMerchantItemID(index)
        local info = C_MerchantFrame.GetItemInfo(index)
        if F.Integer(id, 1, 2147483647) and F.Table(info) and F.Integer(info.price, 1, MAX_INT)
            and info.hasExtendedCost ~= true and not IsGear(id) then
            local stack = F.Integer(info.stackCount, 1, 100000) and info.stackCount or 1
            local entry = { c = info.price / stack, t = stamp }
            if F.Integer(info.numAvailable, 0, MAX_INT) then entry.l = true end   -- limited stock
            db.vendorBuy[id] = entry
            saved = saved + 1
        end
    end
    return saved
end

---------------------------------------------------------------------------
-- Learned recipes, saved per character whenever a profession window lists them (FOR-0175).
-- Only learned recipes whose output is cooked food are kept. Existing entries are only changed or
-- removed by what the window reports, so opening another profession never empties the list.
---------------------------------------------------------------------------

-- A recipe's reagents: every slot that is not marked optional, as { qty, ids = { itemID, ... } }.
-- A recipe with no readable reagent is not saved at all: a missing cost would read as free food.
local function ReadReagents(schematic)
    local slots = schematic.reagentSlotSchematics
    if not F.Table(slots) then return nil end
    local reagents = {}
    for _, slot in ipairs(slots) do
        if F.Table(slot) and slot.required ~= false then
            local qty = slot.quantityRequired
            local options = slot.reagents
            if F.Integer(qty, 1, 100000) and F.Table(options) then
                local ids = {}
                for _, option in ipairs(options) do
                    if F.Table(option) and F.Integer(option.itemID, 1, 2147483647) then ids[#ids + 1] = option.itemID end
                end
                if #ids > 0 then reagents[#reagents + 1] = { qty = qty, ids = ids } end
            end
        end
    end
    if #reagents == 0 then return nil end
    return reagents
end

-- What a hotfix changed in a recipe: the lines that tell the player ("Small Egg 2 -> 1", "makes 1 -> 2", "+Salt x1", "-Pepper"), comparing
-- a recipe as it was saved with the one the game gives now. Empty when nothing differs or an entry is not readable. (Plain "->": the chat font
-- has no arrow glyph.) Blizzard changed Skywall Souffle's egg cost without a patch note, observed 2026-11-26.
local function ReagentMap(reagents)
    local map, order = {}, {}
    if not F.Table(reagents) then return nil end
    for _, slot in ipairs(reagents) do
        if F.Table(slot) and F.Integer(slot.qty, 1, 100000) and F.Table(slot.ids) and F.Integer(slot.ids[1], 1, 2147483647) then
            local key = slot.ids[1]
            if not map[key] then order[#order + 1] = key; map[key] = slot.qty end
        end
    end
    return map, order
end

local function ItemLabel(id)
    return F.ItemMeta(id).name or ("Item " .. id)
end

function F.RecipeChanges(old, new)
    local lines = {}
    if not (F.Table(old) and F.Table(new)) then return lines end
    local before, beforeOrder = ReagentMap(old.r)
    local after, afterOrder = ReagentMap(new.r)
    if not (before and after) then return lines end
    for _, id in ipairs(beforeOrder) do
        if not after[id] then
            lines[#lines + 1] = "-" .. ItemLabel(id)
        elseif after[id] ~= before[id] then
            lines[#lines + 1] = ItemLabel(id) .. " " .. before[id] .. " -> " .. after[id]
        end
    end
    for _, id in ipairs(afterOrder) do
        if not before[id] then lines[#lines + 1] = "+" .. ItemLabel(id) .. " x" .. after[id] end
    end
    local function Makes(recipe)
        local low = F.Integer(recipe.qMin, 1, 100000) and recipe.qMin or 1
        local high = F.Integer(recipe.qMax, low, 100000) and recipe.qMax or low
        return low == high and tostring(low) or (low .. "-" .. high)
    end
    if F.Integer(old.out, 1, 2147483647) and old.out ~= new.out then
        lines[#lines + 1] = "makes " .. ItemLabel(old.out) .. " -> " .. ItemLabel(new.out)
    elseif Makes(old) ~= Makes(new) then
        lines[#lines + 1] = "makes " .. Makes(old) .. " -> " .. Makes(new)
    end
    return lines
end

-- Keeps the recipe as last seen (account-wide, db.recipeSeen: an alt does not report the same change again) and notes what differs from it.
-- Before this check existed a recipe has no such copy: the character's own saved one is what it is compared with.
local function Remember(id, entry, before, result)
    local seen = F.db and F.db.recipeSeen
    if not F.Table(seen) then return end   -- (a read-only db keeps nothing)
    local old = seen[id]
    if old == nil and F.Table(before) then old = before end
    local lines = old ~= nil and F.RecipeChanges(old, entry) or {}
    if #lines > 0 then result.changes[#result.changes + 1] = { id = id, name = entry.name, lines = lines } end
    if seen[id] == nil or #lines > 0 then seen[id] = entry end
end

-- Which profession (other than Cooking) a profession window (C_TradeSkillUI.GetBaseProfessionInfo) is: by its skill line or its
-- parent's, else by its name (FOR-0189, FOR-0196); nil for any other window. The answer is only used to decide which saved list
-- a window feeds.
local function WindowProfession(info)
    if not F.Table(info) then return nil end
    local name = F.String(info.professionName) and info.professionName:lower() or ""
    for _, key in ipairs(F.TABS) do
        local def = F.PROFESSIONS[key]
        if key ~= "cooking" then
            if info.professionID == def.line or info.parentProfessionID == def.line then return key end
            if name:find(def.name:lower(), 1, true) ~= nil then return key end
        end
    end
    return nil
end

F.WindowProfession = WindowProfession   -- (Craft.lua: which saved profession the open window is)

-- Whether a recipe belongs to the profession of the open window: by what the game says about the recipe itself
-- (C_TradeSkillUI.GetTradeSkillLineForRecipe). On Forever it answers (a skill line number such as 2941, the NAME of the profession) for an
-- Engineering recipe, read from `/dpp status` on 2026-11-25 (FOR-0208): "2941/Engineering". The name is compared with the window's profession
-- name and the profession's own; a numeric parent (the retail answer) with the skill lines. A Blacksmithing recipe turned up on the
-- Engineering tab, observed 2026-11-25. True when the game does not say (no such function, no answer): nothing is left out on a guess.
local function Belongs(api, recipeID, window, key)
    if not F.Has(api, "GetTradeSkillLineForRecipe") then return true end
    local line, parent = api.GetTradeSkillLineForRecipe(recipeID)
    if F.String(parent) and parent ~= "" then
        local name = parent:lower()
        for _, wanted in ipairs({ F.PROFESSIONS[key].name:lower(), F.Table(window) and F.String(window.professionName) and window.professionName:lower() or "" }) do
            if wanted ~= "" and (name:find(wanted, 1, true) or wanted:find(name, 1, true)) then return true end
        end
        return false
    end
    if not F.Integer(line, 1, 2147483647) then return true end
    local wanted = { F.PROFESSIONS[key].line, F.Table(window) and window.professionID or nil }
    for _, known in ipairs({ wanted[1], wanted[2] }) do
        if line == known or parent == known then return true end
    end
    return false
end

-- /dpp recipes: the saved recipes of a profession grouped by the skill line (and parent) the game gives each, to see which profession each
-- belongs to and what the open window is.
function F.RecipeLinesReport(prof)
    local char = F.Char()
    local api = _G.C_TradeSkillUI
    local lines = {}
    if not char then return { "no character data yet." } end
    local window = F.Has(api, "GetBaseProfessionInfo") and api.GetBaseProfessionInfo() or nil
    lines[#lines + 1] = string.format("%s: %d saved recipe(s). The open window: %s (skill line %s, parent %s).", F.PROFESSIONS[prof].name,
        (function() local n = 0 for _ in pairs(char[F.PROFESSIONS[prof].store] or {}) do n = n + 1 end return n end)(),
        F.Table(window) and tostring(window.professionName) or "none", F.Table(window) and tostring(window.professionID) or "?",
        F.Table(window) and tostring(window.parentProfessionID) or "?")
    if not F.Has(api, "GetTradeSkillLineForRecipe") then
        lines[#lines + 1] = "the game gives no skill line per recipe (C_TradeSkillUI.GetTradeSkillLineForRecipe is missing)."
        return lines
    end
    local groups, order = {}, {}
    for id, recipe in pairs(char[F.PROFESSIONS[prof].store] or {}) do
        local line, parent = api.GetTradeSkillLineForRecipe(id)
        local key = tostring(line) .. "/" .. tostring(parent)
        if not groups[key] then groups[key] = {}; order[#order + 1] = key end
        groups[key][#groups[key] + 1] = type(recipe) == "table" and recipe.name or tostring(id)
    end
    table.sort(order)
    for _, key in ipairs(order) do
        table.sort(groups[key])
        local shown = {}
        for index = 1, math.min(6, #groups[key]) do shown[index] = groups[key][index] end
        lines[#lines + 1] = "line " .. key .. " (" .. #groups[key] .. "): " .. table.concat(shown, ", ") .. (#groups[key] > 6 and ", ..." or "")
    end
    return lines
end

-- A recipe the window lists that the character has NOT learned: its materials and quantities as the game gives them now, kept in
-- db.catalogLive[prof][id] when they differ from the built-in list (Catalog.lua, read from Wowhead), so a hotfix to a recipe nobody here has
-- learned is priced too. Only the materials and the quantity made are taken; the rest of the entry stays the catalog's. A recipe the game
-- gives as the catalog does has no override (an old one is taken out). Counted in result.live / result.liveChanged for /dpp status.
local function ReadCatalogLive(api, id, prof, result)
    local entry = F.CATALOG and F.CATALOG[prof] and F.CATALOG[prof][id]
    local live = F.db and F.db.catalogLive
    if not (F.Table(entry) and F.Table(live)) then return end
    local schematic = api.GetRecipeSchematic(id, false)
    local reagents = F.Table(schematic) and ReadReagents(schematic) or nil
    if not reagents then return end
    local qMin = F.Integer(schematic.quantityMin, 1, 100000) and schematic.quantityMin or 1
    local qMax = F.Integer(schematic.quantityMax, qMin, 100000) and schematic.quantityMax or qMin
    result.live = result.live + 1
    local lines = F.RecipeChanges(entry, { out = entry.out, qMin = qMin, qMax = qMax, r = reagents })
    if #lines == 0 then
        if F.Table(live[prof]) then live[prof][id] = nil end
        return
    end
    if not F.Table(live[prof]) then live[prof] = {} end
    live[prof][id] = { qMin = qMin, qMax = qMax, r = reagents }
    result.liveChanged = result.liveChanged + 1
    result.liveLines[#result.liveLines + 1] = (entry.name or ("recipe " .. id)) .. ": " .. table.concat(lines, ", ")
end

-- Returns { seen = recipes listed, saved = kept, removed = dropped, pending = outputs not cached yet, prof = the
-- profession the window was taken for }, or nil and a reason ("api", "character"). An Engineering window feeds
-- the engineering list (any learned recipe whose output a vendor buys); every other window feeds the cooking
-- list exactly as before (food only).
function F.CacheRecipes()
    local api = _G.C_TradeSkillUI
    if not (F.Has(api, "GetAllRecipeIDs") and F.Has(api, "GetRecipeInfo") and F.Has(api, "GetRecipeSchematic")) then
        return nil, "api"
    end
    local char = F.Char()
    if not char then return nil, "character" end
    local ids = api.GetAllRecipeIDs()
    if not F.Table(ids) then return nil, "api" end
    if F.Stations then F.Stations.Scan() end   -- the camp tier of every recipe the window lists, learned or not (db.recipeTier)
    local window = F.Has(api, "GetBaseProfessionInfo") and api.GetBaseProfessionInfo() or nil
    local profession = WindowProfession(window)   -- nil: the Cooking window, or any other (food only)
    local store = profession and char[F.PROFESSIONS[profession].store] or char.recipes
    F.lastWindow = F.Table(window) and { id = window.professionID, parent = window.parentProfessionID,
        name = window.professionName, engineering = profession == "engineering", prof = profession or "cooking" } or nil
    local result = { seen = 0, saved = 0, removed = 0, pending = 0, rejected = 0, prof = profession or "cooking", changes = {},
        live = 0, liveChanged = 0, liveLines = {},
        lineCheck = F.Has(api, "GetTradeSkillLineForRecipe"), lines = {} }
    -- The skill-line check is only trusted when it agrees with the window on most of the learned recipes it lists: if it would leave out more
    -- than half of them, the window and the lines disagree about which profession this is, and nothing is left out (an Engineering tab with
    -- only Blacksmithing recipes was the result of trusting it, observed 2026-11-25). What lines the recipes gave is kept for /dpp status.
    local reliable = true
    if profession and result.lineCheck then
        local learned, outside = 0, 0
        for _, id in ipairs(ids) do
            local info = F.Integer(id, 1, 2147483647) and api.GetRecipeInfo(id) or nil
            if F.Table(info) and info.learned == true then
                learned = learned + 1
                local line, parent = api.GetTradeSkillLineForRecipe(id)
                local key = tostring(line) .. "/" .. tostring(parent)
                local entry = result.lines[key]
                if not entry then entry = { count = 0, sample = F.String(info.name) and info.name or tostring(id) }; result.lines[key] = entry end
                entry.count = entry.count + 1
                if not Belongs(api, id, window, profession) then outside = outside + 1 end
            end
        end
        if learned > 0 and outside * 2 > learned then reliable = false end
    end
    result.lineReliable = reliable
    for _, id in ipairs(ids) do
        if F.Integer(id, 1, 2147483647) then
            result.seen = result.seen + 1
            local info = api.GetRecipeInfo(id)
            if F.Table(info) then
                if info.learned == true then
                    local schematic = api.GetRecipeSchematic(id, false)
                    local output = F.Table(schematic) and schematic.outputItemID or nil
                    if F.Integer(output, 1, 2147483647) then
                        local item = F.ItemMeta(output)
                        if item.class == nil then
                            result.pending = result.pending + 1
                        elseif profession and reliable and not Belongs(api, id, window, profession) then
                            -- another profession's recipe that this window lists: not kept, and taken out if an earlier scan kept it
                            result.rejected = result.rejected + 1
                            if store[id] then
                                store[id] = nil
                                result.removed = result.removed + 1
                            end
                        elseif profession then
                            -- Kept even when no vendor buys the result: it may be a material of another recipe the player can
                            -- make (blasting powder, a bolt of cloth); F.BuildRows leaves such a recipe out of the list.
                            local reagents = ReadReagents(schematic)
                            if reagents then
                                local qMin = F.Integer(schematic.quantityMin, 1, 100000) and schematic.quantityMin or 1
                                local qMax = F.Integer(schematic.quantityMax, qMin, 100000) and schematic.quantityMax or qMin
                                local before = store[id]
                                store[id] = { name = F.String(info.name) and info.name or item.name,
                                    out = output, qMin = qMin, qMax = qMax, r = reagents }
                                Remember(id, store[id], before, result)
                                result.saved = result.saved + 1
                            elseif store[id] then
                                store[id] = nil
                                result.removed = result.removed + 1
                            end
                        elseif F.IsFood(item) then
                            local reagents = ReadReagents(schematic)
                            local qMin = F.Integer(schematic.quantityMin, 1, 100000) and schematic.quantityMin or 1
                            local qMax = F.Integer(schematic.quantityMax, qMin, 100000) and schematic.quantityMax or qMin
                            if reagents then
                                local before = char.recipes[id]
                                char.recipes[id] = { name = F.String(info.name) and info.name or item.name,
                                    out = output, qMin = qMin, qMax = qMax, r = reagents }
                                Remember(id, char.recipes[id], before, result)
                                result.saved = result.saved + 1
                            end
                        end
                    end
                elseif info.learned == false then
                    if store[id] then
                        store[id] = nil
                        result.removed = result.removed + 1
                    end
                    ReadCatalogLive(api, id, profession or "cooking", result)
                end
            end
        end
    end
    -- What an earlier scan kept that is not this profession's (a Blacksmithing recipe saved from a window taken for Engineering): taken out,
    -- whatever the window lists now, by the recipe's own profession.
    if profession and reliable and result.lineCheck then
        local gone = {}
        for id in pairs(store) do
            if not Belongs(api, id, window, profession) then gone[#gone + 1] = id end
        end
        for _, id in ipairs(gone) do
            store[id] = nil
            result.removed = result.removed + 1
        end
    end
    -- A window that listed cooked food is the Cooking window: remember its skill line so a click on a
    -- recipe can open it again (Pick.lua).
    if result.saved > 0 and F.Table(window) and F.Integer(window.professionID, 1, 2147483647) then
        if profession then F.db[profession .. "Line"] = window.professionID else F.db.cookingLine = window.professionID end
    end
    return result
end

---------------------------------------------------------------------------
-- Master Chef rank
---------------------------------------------------------------------------

-- Reads the rank from the traits system. FOR-0174: C_Traits.GetConfigIDByTreeID(1187) and
-- C_Traits.GetNodeInfo(config, 110289) gave currentRank 3 / maxRanks 5 with the legacy window never
-- opened. The node is only trusted when it reports five ranks, the shape that was observed.
-- Returns the rank, or nil and a reason.
function F.ReadRank()
    local traits = _G.C_Traits
    if not (F.Has(traits, "GetConfigIDByTreeID") and F.Has(traits, "GetNodeInfo")) then return nil, "api" end
    local config = traits.GetConfigIDByTreeID(F.RANK_TREE)
    if not F.Integer(config, 1, MAX_INT) then return nil, "config" end
    local node = traits.GetNodeInfo(config, F.RANK_NODE)
    if not F.Table(node) then return nil, "node" end
    if F.Integer(node.currentRank, 0, F.RANK_MAX) and node.maxRanks == F.RANK_MAX then
        return node.currentRank
    end
    return nil, "shape"
end

-- The rank the numbers use, and where it came from: "manual" (override), "game" (read now), "saved"
-- (the last good read for this character) or "unknown" (nothing readable: rank 0 is used).
function F.CurrentRank()
    local db = F.db
    if db and F.Integer(db.rankOverride, 0, F.RANK_MAX) then return db.rankOverride, "manual" end
    local live = F.ReadRank()
    local char = F.Char()
    if live then
        if char then char.rank = { value = live, seen = Now() } end
        return live, "game"
    end
    if char and type(char.rank) == "table" and F.Integer(char.rank.value, 0, F.RANK_MAX) then
        return char.rank.value, "saved", char.rank.seen
    end
    return 0, "unknown"
end

---------------------------------------------------------------------------
-- Time per craft, for the profit-per-hour column. In order of trust:
--   measured: the time between UNIT_SPELLCAST_START and _SUCCEEDED of the recipe's own cast, saved per
--             character the first time the recipe is cooked (a recipe's ID is its spell ID: the Basic
--             Campfire recipe 1229737 is Wowhead Forever's spell 1229737, FOR-0177);
--   game:     C_Spell.GetSpellInfo(recipeID).castTime in milliseconds, when the client returns one
--             (returned on Forever for a Cooking, an Engineering and a Tailoring recipe; the last two are 5125 ms, not 3 s: FOR-0177);
--   default:  3 seconds. Every one of 53 cooking recipe spells read on Wowhead Forever is a "3 sec
--             cast" (the Basic Campfire, not food, is 10 sec): COMMUNITY-REPORTED, FOR-0177.
---------------------------------------------------------------------------

F.DEFAULT_CAST = 3
local MIN_CAST, MAX_CAST = 0.3, 60   -- a measured time outside this is a glitch (interrupted, lagged), not a cast

-- Cookie's Stirring Rod:
-- a cast measured with it worn is kept apart (char.castRod), so wearing or removing it never makes a saved time wrong. A recipe measured
-- only without (or only with) the rod is scaled by the ratio between the two: learned from a recipe measured both ways (char.rodRatio),
-- until then 1/1.25 = 0.8. HYPOTHESIS (FOR-0199): "25% faster" is read as casting 1.25 times as fast.
F.ROD_ITEM = 5198
F.ROD_RATIO = 0.8
local rodWorn   -- cached; PLAYER_EQUIPMENT_CHANGED clears it (F.RodChanged)

function F.RodChanged() rodWorn = nil end
function F.RodCached() return rodWorn end   -- what was last read (nil: not read since the last equipment change)

function F.RodWorn()
    if rodWorn ~= nil then return rodWorn end
    if type(GetInventoryItemID) ~= "function" then return false end   -- (not cached: the game may not be ready)
    local found = false
    for slot = 1, 19 do
        if GetInventoryItemID("player", slot) == F.ROD_ITEM then found = true; break end
    end
    rodWorn = found
    return found
end

function F.RodRatio()
    local char = F.Char()
    local learned = char and char.rodRatio
    if F.Number(learned) and learned >= 0.4 and learned <= 0.95 then return learned end
    return F.ROD_RATIO
end

function F.RecordCast(id, seconds)
    local char = F.Char()
    if not (char and F.Integer(id, 1, 2147483647) and F.Number(seconds)) then return false end
    if seconds < MIN_CAST or seconds > MAX_CAST then return false end
    -- the rod speeds up Cooking only (FOR-0199): another profession's time is one time, and only a cooking recipe teaches the ratio
    local _, prof = F.FindRecipe(id)
    local cooking = prof == "cooking"
    local store = (cooking and F.RodWorn()) and char.castRod or char.cast
    store[id] = seconds
    -- a recipe timed both ways teaches the ratio (used for the recipes timed only one way)
    local plain, fast = char.cast[id], char.castRod[id]
    if cooking and F.Number(plain) and F.Number(fast) and plain > 0 then
        local ratio = fast / plain
        if ratio >= 0.4 and ratio <= 0.95 then char.rodRatio = ratio end
    end
    return true
end

-- Returns seconds, source ("fixed" for cooking, else "measured", "scaled", "game" or "default").
local function Valid(seconds) return F.Number(seconds) and seconds >= MIN_CAST and seconds <= MAX_CAST end

function F.CraftSeconds(id)
    local char = F.Char()
    local rod = F.RodWorn()
    -- Cooking: every recipe is a 3 s cast, and Cookie's Stirring Rod makes it faster by a fixed ratio (no measuring, it only added noise to the per-hour
    -- figures). The measured times are still kept (F.RecordCast), because they teach the rod's ratio.
    local _, prof = F.FindRecipe(id)
    if prof == "cooking" then return F.DEFAULT_CAST * (rod and F.RodRatio() or 1), "fixed" end
    local measured = char and char.cast[id]
    if Valid(measured) then return measured, "measured" end
    -- (a time saved with the rod worn before the rod was known to affect Cooking only: used as it is, never scaled)
    local legacy = char and char.castRod[id]
    if Valid(legacy) then return legacy, "measured" end
    if F.Has(_G.C_Spell, "GetSpellInfo") then
        local info = _G.C_Spell.GetSpellInfo(id)
        local ms = F.Table(info) and info.castTime or nil
        if F.Number(ms) and ms > 0 and ms / 1000 <= MAX_CAST then return ms / 1000, "game" end
    end
    return F.DEFAULT_CAST, "default"
end

---------------------------------------------------------------------------
-- How long a batch of crafts takes. The profession window's Create All / Create N calls
-- C_TradeSkillUI.CraftRecipe(recipeID, numCasts, ...) (a HYPOTHESIS on Forever until seen: FOR-0195), which is watched with a
-- post-hook; the time is the number of casts x the recipe's cast time (F.CraftSeconds: measured, else the game's, else 3 s).
---------------------------------------------------------------------------

-- 900 -> "15m", 3920 -> "1h 5m 20s", 45 -> "45s": the parts that are zero are left out.
function F.DurationText(seconds)
    if not F.Number(seconds) or seconds < 0 then return "?" end
    seconds = math.floor(seconds + 0.5)
    local hours, minutes, rest = math.floor(seconds / 3600), math.floor(seconds % 3600 / 60), seconds % 60
    local parts = {}
    if hours > 0 then parts[#parts + 1] = hours .. "h" end
    if minutes > 0 then parts[#parts + 1] = minutes .. "m" end
    if rest > 0 or #parts == 0 then parts[#parts + 1] = rest .. "s" end
    return table.concat(parts, " ")
end

F.crafts = { seen = 0 }   -- for /dpp status

-- C_TradeSkillUI.CraftRecipe(recipeID, numCasts): prints the total time when more than one cast was asked for. "~" when the cast
-- time is only the 3 s assumed for a recipe nothing is known about.
function F.OnCraft(recipeID, numCasts)
    if not (F.Integer(recipeID, 1, 2147483647) and F.Integer(numCasts, 1, 1000000)) then return end
    F.crafts.seen = F.crafts.seen + 1
    F.crafts.last = { id = recipeID, casts = numCasts }
    if numCasts < 2 or not F.db then return end
    if F.skipTimeLine == recipeID then return end   -- the "+" button's own chat line has the time (Craft.lua)
    local each, source = F.CraftSeconds(recipeID)
    -- one line per recipe per 10 s, however often Create All is pressed
    if not F.Throttle("time" .. recipeID, 10) then return end
    if F.db.printCraftTime ~= false then F.Print("Craft time: " .. ((source == "default" or source == "scaled") and "~" or "") .. F.DurationText(numCasts * each)) end
end

local craftsHooked = false
function F.HookCrafts()
    if craftsHooked then return true end
    local api = _G.C_TradeSkillUI
    if not (F.Has(api, "CraftRecipe") and type(hooksecurefunc) == "function") then return false end
    hooksecurefunc(api, "CraftRecipe", function(recipeID, numCasts) F.OnCraft(recipeID, numCasts) end)
    craftsHooked = true
    F.crafts.hooked = true
    return true
end

---------------------------------------------------------------------------
-- Rows
---------------------------------------------------------------------------

---------------------------------------------------------------------------
-- Materials the player can make themselves. A material that one of this character's saved recipes (either profession) makes is
-- costed at the cheaper of buying it (Auctionator or a vendor, F.UnitCost) and making it from its own materials,
-- worked out the same way down the chain; one nobody here can make (a bar: no smelting) is buy-only. A recipe whose
-- cheapest route makes something is FLATTENED before it is evaluated: that material's line is replaced by the
-- materials of the recipe that makes it, so every later step (profit, price limits, the [A] list, the vendor +
-- button) sees only what must really be bought. Making it is only chosen when strictly cheaper than buying.
---------------------------------------------------------------------------

local CRAFT_DEPTH = 4   -- how many recipes deep a chain is followed (stone -> powder -> dynamite is two)

-- The per-refresh state: which saved recipe makes each item, and memos of prices and routes.
function F.CraftContext()
    local ctx = { producers = {}, market = {}, routes = {} }
    local char = F.Char()
    if not char then return ctx end
    for _, key in ipairs(F.TABS) do
        for id, recipe in pairs(char[F.PROFESSIONS[key].store]) do
            if type(recipe) == "table" and F.Integer(recipe.out, 1, 2147483647) and type(recipe.r) == "table" and #recipe.r > 0
                and not (F.Cooldowns and F.Cooldowns.Gated(id, recipe)) then   -- (a craft on a days-long cooldown is no route: its result is bought)
                local qMin = tonumber(recipe.qMin) or 1
                local qMax = tonumber(recipe.qMax) or qMin
                local yield = (qMin + qMax) / 2
                if yield >= 1 then   -- (every recipe that makes the item is a route: Route takes the cheapest)
                    local list = ctx.producers[recipe.out]
                    if not list then list = {}; ctx.producers[recipe.out] = list end
                    list[#list + 1] = { id = id, recipe = recipe, yield = yield }
                end
            end
        end
    end
    for _, list in pairs(ctx.producers) do table.sort(list, function(a, b) return a.id < b.id end) end
    return ctx
end

-- A reagent slot's quantity: 1 when the slot gives none, the number when it is a positive finite one, nil for anything else (a malformed saved slot is not priced).
local function QtyOf(reagent)
    if type(reagent) ~= "table" then return nil end
    if reagent.qty == nil then return 1 end
    local qty = tonumber(reagent.qty)
    if qty and qty == qty and qty > 0 and qty < math.huge then return qty end
    return nil
end

F.QtyOf = QtyOf

-- { cost = copper per unit by the cheapest route, market = the price to buy it (or nil), craft = the producer used when
-- making it is cheaper }; cost is nil when it cannot be priced. `path` holds the items being worked out (a cycle guard).
local function Route(ctx, id, depth, path)
    if not F.Integer(id, 1, 2147483647) then return {} end
    local known = ctx.routes[id]
    if known then return known end
    local market = ctx.market[id]
    if market == nil then
        market = F.UnitCost(id) or false
        ctx.market[id] = market
    end
    market = market or nil
    local result = { cost = market, market = market }
    local producers = ctx.producers[id]
    if producers and depth < CRAFT_DEPTH and not path[id] then
        path[id] = true
        local ownedFree = F.db ~= nil and F.db.ownedFree == true
        local bestEach, bestProducer
        for _, producer in ipairs(producers) do
            local total, priced = 0, true
            for _, reagent in ipairs(producer.recipe.r) do
                local qty = QtyOf(reagent)
                local cheapest
                for _, option in ipairs(qty and type(reagent.ids) == "table" and reagent.ids or {}) do
                    local sub = Route(ctx, option, depth + 1, path)
                    local cost = sub.cost
                    if ownedFree and F.Owned(option) >= qty then cost = 0 end   -- (held and counted as free, priced or not: the route that uses it is the cheaper one)
                    if cost and (not cheapest or cost < cheapest) then cheapest = cost end
                end
                if not cheapest then priced = false; break end
                total = total + cheapest * qty
            end
            if priced then
                local each = total / producer.yield
                if not bestEach or each < bestEach then bestEach, bestProducer = each, producer end
            end
        end
        path[id] = nil
        if bestEach and (not market or bestEach < market) then result.cost, result.craft = bestEach, bestProducer end
    end
    if not producers or next(path) == nil then ctx.routes[id] = result end   -- (a result worked out inside a cycle guard is not kept)
    return result
end

-- Returns the recipe's materials with every craft-it-cheaper material replaced by its own materials, { reagent ... }
-- with fractional quantities where a recipe makes several; via = { { id, units, crafts, per, market, recipeID } ... }
-- for the items made by the player (empty when nothing is); and the extra casting time in seconds those crafts take.
function F.Flatten(recipe, ctx)
    local lines, order, via, viaOrder, seconds = {}, {}, {}, {}, 0
    local db = F.db
    local function addRaw(ids, qty)
        local key = table.concat(ids, ",")
        local line = lines[key]
        if line then line.qty = line.qty + qty
        else
            line = { qty = qty, ids = ids }
            lines[key] = line
            order[#order + 1] = line
        end
    end
    local function expand(reagent, qty, depth, path)
        if type(reagent) ~= "table" then return end
        local ids = {}
        for _, id in ipairs(type(reagent.ids) == "table" and reagent.ids or {}) do
            if F.Integer(id, 1, 2147483647) then ids[#ids + 1] = id end   -- (an alternative that is no item id is left out: a saved slot can be malformed)
        end
        local bestID, best
        for _, id in ipairs(ids) do
            local route = Route(ctx, id, depth, path)
            if route.cost and (not best or route.cost < best.cost) then bestID, best = id, route end
        end
        local held = bestID and db and db.ownedFree == true and F.Owned(bestID) >= qty
        if best and best.craft and not held and not path[bestID] then
            local producer = best.craft
            local crafts = qty / producer.yield
            local entry = via[bestID]
            if not entry then
                entry = { id = bestID, units = 0, crafts = 0, per = best.cost, market = best.market, recipeID = producer.id }
                via[bestID] = entry
                viaOrder[#viaOrder + 1] = entry
            end
            entry.units, entry.crafts = entry.units + qty, entry.crafts + crafts
            seconds = seconds + crafts * (F.CraftSeconds(producer.id))
            path[bestID] = true
            for _, sub in ipairs(producer.recipe.r) do
                expand(sub, crafts * (QtyOf(sub) or 1), depth + 1, path)
            end
            path[bestID] = nil
        else
            addRaw(ids, qty)
        end
    end
    for _, reagent in ipairs(recipe.r or {}) do expand(reagent, QtyOf(reagent) or 1, 0, {}) end
    return order, viaOrder, seconds
end

-- A quantity for display: 2, or 1.5 when a recipe's yield made it fractional.
function F.QtyText(qty)
    if not F.Number(qty) then return "?" end
    if math.abs(qty - math.floor(qty + 0.5)) < 1e-9 then return string.format("%d", math.floor(qty + 0.5)) end
    return (string.format("%.2f", qty):gsub("0+$", ""):gsub("%.$", ""))
end

-- One row per saved recipe of a profession (default: the tab in use) for the current character, each with its
-- Calc.Evaluate result at the current rank (a profession without an extra-result chance is always rank 0, source
-- "none"). Returns rows, info where info = { prof, proc, rank, source, seen, count, missing (rows with an
-- unknown material price), oldest (oldest Auctionator price age in days that a row used) }.
local function BuildRowsOf(prof, keep)
    local db = F.db
    local rows = {}
    prof = F.PROFESSIONS[prof] and prof or F.Tab()
    if F.PROFESSIONS[prof].disenchant then return F.Disenchant.Rows() end
    local proc = F.PROFESSIONS[prof].proc
    local rank, source, seen = 0, "none", nil
    if proc then rank, source, seen = F.CurrentRank() end
    local info = { prof = prof, proc = proc, rank = rank, source = source, seen = seen, count = 0, missing = 0, loading = 0 }
    F.Prices.fallbacks = {}   -- (the TSM sources other than the chosen one that priced something in this build: Prices.lua)
    local char = F.Char()
    if not (db and char) then return rows, info end
    local recipes = F.RecipesOf(char, prof)

    local costMemo, ownedMemo = {}, {}
    local env = {
        unitCost = function(id)
            local memo = costMemo[id]
            if memo == nil then
                local cost, from, _, _, estimated = F.UnitCost(id)
                memo = { cost, from, estimated }
                costMemo[id] = memo
            end
            return memo[1]
        end,
        owned = function(id)
            local count = ownedMemo[id]
            if count == nil then count = F.Owned(id); ownedMemo[id] = count end
            return count
        end,
        sell = F.SellPrice,
    }
    local opts = { ownedFree = db.ownedFree == true }
    -- "Compare" (db.compare): each row also gets the other basis's Evaluate (row.evV vendor, row.evA auction house), from the same materials. Not for a
    -- filtered build (the "+" buttons need none of it) and not while the Disenchant basis is on.
    local compare = db.compare == true and not keep and not F.SellDE()
    local craftCtx   -- (made when the first row needs it: a build that keeps no recipe prices nothing)

    local oldest
    -- One row for a recipe: a learned one (the character's saved recipes), or with `unknown` one of the profession's catalog
    -- (Catalog.lua) that the character has not learned, listed when "Known recipes" is unticked.
    local function Add(id, recipe, unknown)
        if keep and not keep(id, recipe) then return end   -- (a caller that needs some of the recipes only: they are the only ones priced)
        local blueprint = type(recipe) == "table" and (recipe.blueprint == true or (F.CATALOG and F.CATALOG[prof] and F.CATALOG[prof][id] and F.CATALOG[prof][id].blueprint == true))
        if type(recipe) == "table" and F.Integer(recipe.out, 1, 2147483647) and type(recipe.r) == "table"
            and (proc or blueprint or F.PROFESSIONS[prof].listUnsellable == true or F.ItemMeta(recipe.out).sell ~= 0 or ((db.sellAH == true or compare) and F.AuctionPrice(recipe.out))
                or (F.SellDE() and (F.Disenchant.ValueOf(recipe.out) or 1) > 0)) then
            -- (a result nobody buys is only ever a material; a Blueprint's result is a station: always listed. Leatherworking lists every recipe whether or not a
            -- vendor buys the result, learned or not: the armor kits are not vendor-sellable and their auction house price is shown)
            local item = F.ItemMeta(recipe.out)
            if unknown and F.Integer(recipe.item, 1, 2147483647) then F.ItemMeta(recipe.item) end   -- (the recipe item's data is asked for now, so its bind type is there at the hover and kept for the next session)
            -- (an unlearned recipe waits for the item data; Cooking's catalog also keeps food only, the others' lists every result a vendor or the AH buys, as for a learned one)
            if unknown and (item.class == nil or (prof == "cooking" and not F.IsFood(item) and not blueprint)) then return end
            local seconds, secondsFrom = F.CraftSeconds(id)
            -- Materials the player makes cheaper than they can buy them: costed by their own materials, and their
            -- casting time added to this recipe's.
            craftCtx = craftCtx or F.CraftContext()
            local flat, via, extra = F.Flatten(recipe, craftCtx)
            local evRecipe = recipe
            if #via > 0 then
                evRecipe = { out = recipe.out, qMin = recipe.qMin, qMax = recipe.qMax, r = flat }
                seconds = seconds + extra
            end
            -- A craft on a days-long cooldown has no per-hour figure: it cannot be repeated back to back.
            local waits = F.Cooldowns ~= nil and F.Cooldowns.Gated(id, recipe)
            env.seconds = function() if not waits then return seconds end end
            local ev = F.Calc.Evaluate(evRecipe, rank, env, opts)
            ev.secondsFrom = secondsFrom
            info.count = info.count + 1
            if secondsFrom == "default" and not waits then info.assumedTime = (info.assumedTime or 0) + 1 end
            if ev.status == "noprice" then info.missing = info.missing + 1 end
            if ev.status == "loading" then info.loading = info.loading + 1 end
            for _, line in ipairs(ev.reagents) do
                if line.unit and not line.free and line.id then
                    env.unitCost(line.id)   -- (memoised: this only makes sure the source is noted)
                    local memo = costMemo[line.id]
                    if memo and memo[3] and not ev.estimated then   -- (a vendor price still the vendors' listed average: no vendor visited for it yet)
                        ev.estimated = true
                        info.estimated = (info.estimated or 0) + 1
                    end
                    if memo and memo[2] == "ah" then
                        local age = F.AuctionAge(line.id)
                        if age and (not oldest or age > oldest) then oldest = age end
                    end
                end
            end
            -- Compare: the same recipe on the other basis, the materials already priced above
            local evV, evA
            if compare then
                local other = F.Calc.Evaluate(evRecipe, rank, { unitCost = env.unitCost, owned = env.owned, seconds = env.seconds,
                    sell = db.sellAH == true and F.VendorSellPrice or F.AHSellPrice }, opts)
                other.secondsFrom, other.estimated = secondsFrom, ev.estimated
                if db.sellAH == true then evA, evV = ev, other else evV, evA = ev, other end
            end
            local sold, rate   -- (the TSM view: how well the result sells, for the Sold/day and Sale % columns; the "+" buttons' builds need none of it)
            if not keep and F.Prices.Addon() == "tsm" then sold, rate = F.Prices.TSMDemand(recipe.out) end
            -- the optional AH comparison: what the finished food would fetch on the auction house
            local ah = F.AuctionPrice(recipe.out)
            if ah and (db.sellAH == true or compare) then   -- (the finished item's price is the sale value in this mode: its age counts like a material's)
                local age = F.AuctionAge(recipe.out)
                if age and (not oldest or age > oldest) then oldest = age end
            end
            local vendor = item.sell   -- vendorValue is the other side of the comparison column in "Sell at AH" mode
            rows[#rows + 1] = { id = id, recipe = recipe, ev = ev, evV = evV, evA = evA, sold = sold, rate = rate, item = item, via = via, unknown = unknown or nil, blueprint = blueprint or nil,
                ahValue = ah and ah * ev.yield or nil,
                vendorValue = (vendor and vendor > 0) and vendor * ev.yield or nil,
                name = recipe.name or item.name or ("Recipe " .. id) }
        end
    end
    for id, recipe in pairs(recipes) do Add(id, recipe, false) end
    if db.showUnlearned == true and F.CATALOG and F.CATALOG[prof] and not keep then   -- (a filtered build is of the learned recipes)
        local live = type(db.catalogLive) == "table" and db.catalogLive[prof] or nil   -- (what the game gave for it last: Data.lua ReadCatalogLive)
        for id, recipe in pairs(F.CATALOG[prof]) do
            if not recipes[id] then
                local now = type(live) == "table" and live[id] or nil
                if type(now) == "table" and type(now.r) == "table" then
                    local merged = {}
                    for key, value in pairs(recipe) do merged[key] = value end
                    merged.qMin, merged.qMax, merged.r = now.qMin or recipe.qMin, now.qMax or recipe.qMax, now.r
                    recipe = merged
                end
                Add(id, recipe, true)
            end
        end
    end
    info.oldest = oldest
    return rows, info
end

-- How long the row builds take, for /dpp status (a freeze at the profession window or a vendor is a row build until shown otherwise): count, total and
-- longest in milliseconds. Only where the client has debugprofilestop.
F.perf = { builds = 0, ms = 0, max = 0 }

-- `keep` (optional): function(id, recipe) -> true for the learned recipes wanted; the others are not priced (the "+" buttons need the recipes the bags
-- can make, not every saved one). Without it every recipe is built, the unlearned catalog ones too when they are shown.
function F.BuildRows(prof, keep)
    prof = F.PROFESSIONS[prof] and prof or F.Tab()
    local before = buildingTab
    buildingTab = prof
    local clock = type(_G.debugprofilestop) == "function" and _G.debugprofilestop or nil
    local started = clock and clock() or nil
    local ok, rows, info = pcall(BuildRowsOf, prof, keep)
    buildingTab = before
    if started then
        local spent = clock() - started
        if F.Number(spent) and spent >= 0 then
            F.perf.builds, F.perf.ms = F.perf.builds + 1, F.perf.ms + spent
            if spent > F.perf.max then F.perf.max = spent end
        end
    end
    if not ok then error(rows, 0) end
    return rows, info
end
