-- Deffar Profession Profit: the "+" button at a vendor. With a vendor window open, the
-- button buys the cooking materials the vendor sells (Soothing Spices, Hot Spices, Ice Cold Milk...) until you
-- hold enough for the crafts the materials you ALREADY hold can make, instead of shift-clicking 20 at a time.
--
-- How much is enough: for every saved recipe of this character, the crafts its auction-house materials allow
-- (those no vendor sells: bag count / quantity per craft, the smallest across them), times the quantity of the
-- vendor's material per craft. Materials a vendor sells (this one or one whose price was saved) are supplies to
-- top up, not limits. Recipes limited by the same material (two recipes both using Tender Wolf Meat) count once,
-- the larger need; recipes limited by different materials add up. What is bought is the shortfall, rounded up to
-- the vendor's bundle size, within the stock, the gold held and the bag room (partial stacks, then free slots,
-- always leaving /dpp bags free slots, default 2). A plain click is for every saved recipe of every profession (2026-12-01: not the tab the window was
-- left on; it follows what the bags hold); Ctrl-click is for the recipe selected in the
-- open profession window alone.
--
-- Buying follows the pattern of the installed ExtendedVendorForever (Restock.lua:216-310): one BuyMerchantItem
-- (item index, number of ITEMS, a multiple of the bundle up to GetMerchantItemMaxStack) per batch, then wait for
-- the bag count to confirm it before the next, re-reading the vendor each time; a failure or an unconfirmed
-- purchase stops the run and says so, never retries; combat or closing the vendor stops it. The click that
-- starts it authorises one finite plan, shown in the button's tooltip first. FOR-0183: the semantics are taken
-- from that addon's source, not probed on this client.
local _, F = ...
local V = {}
F.Vendor = V

V.open = false          -- a vendor window is open (MERCHANT_SHOW / MERCHANT_CLOSED)
V.run = nil             -- the purchase in progress
local CONFIRM_SECONDS, STEP = 5, 0.1

---------------------------------------------------------------------------
-- What the vendor sells
---------------------------------------------------------------------------

-- { [itemID] = { index, bundle = items per purchase, price = copper per bundle, stock = items left or nil } }
-- for the rows paid for in gold only. nil when the merchant API is missing.
function V.Offers()
    if type(GetMerchantNumItems) ~= "function" or type(GetMerchantItemID) ~= "function" or not F.Has(C_MerchantFrame, "GetItemInfo") then
        return nil
    end
    local count = GetMerchantNumItems()
    if not F.Integer(count, 0, 1000) then return nil end
    local offers = {}
    for index = 1, count do
        local id = GetMerchantItemID(index)
        local info = C_MerchantFrame.GetItemInfo(index)
        if F.Integer(id, 1, 2147483647) and F.Table(info) and F.Integer(info.price, 1, 2147483647) and info.hasExtendedCost ~= true then
            local bundle = F.Integer(info.stackCount, 1, 100000) and info.stackCount or 1
            offers[id] = { index = index, bundle = bundle, price = info.price,
                stock = F.Integer(info.numAvailable, 0, 2147483647) and info.numAvailable or nil }
        end
    end
    return offers
end

-- The offers the "+" may size a plan by and buy: the black market's items are left out (F.BLACK_MARKET; V.Offers keeps them, so a hand purchase
-- of one is still recorded as bought).
local function Supplies()
    local offers = V.Offers()
    if offers then
        for id in pairs(F.BLACK_MARKET) do offers[id] = nil end
    end
    return offers
end

---------------------------------------------------------------------------
-- The plan
---------------------------------------------------------------------------

local function Held(ids)
    local total = 0
    for _, id in ipairs(ids) do total = total + F.Owned(id) end
    return total
end

-- Free slots in the ordinary bags (family 0), or nil when the bag API cannot be read. The reagent bag and other
-- special bags are not counted, so the room is never overestimated. C_Container.GetContainerNumFreeSlots returns
-- (free, family) on Forever 1.60.1: the installed ExtendedVendorForever uses it (BagSort.lua:491-492, Compat.lua:16-20).
local function FreeSlots()
    local container = _G.C_Container
    if not (F.Has(container, "GetContainerNumFreeSlots") and F.Has(container, "GetContainerNumSlots")
        and F.Has(container, "GetContainerItemID") and F.Has(container, "GetContainerItemInfo")) then return nil end
    local last = F.Integer(_G.NUM_BAG_SLOTS, 0, 20) and _G.NUM_BAG_SLOTS or 4
    local free = 0
    for bag = 0, last do
        local n, family = container.GetContainerNumFreeSlots(bag)
        if F.Integer(n, 0, 1000) and (family == nil or family == 0) then free = free + n end
    end
    return free
end

-- How many more of an item fit into stacks the character already has (partial stacks in the ordinary bags).
local function PartialRoom(itemID, stackSize)
    local container = _G.C_Container
    local last = F.Integer(_G.NUM_BAG_SLOTS, 0, 20) and _G.NUM_BAG_SLOTS or 4
    local room = 0
    for bag = 0, last do
        local slots = container.GetContainerNumSlots(bag)
        if F.Integer(slots, 0, 1000) then
            for slot = 1, slots do
                if container.GetContainerItemID(bag, slot) == itemID then
                    local info = container.GetContainerItemInfo(bag, slot)
                    local count = F.Table(info) and info.stackCount or nil
                    if F.Integer(count, 1, 100000) and count < stackSize then room = room + (stackSize - count) end
                end
            end
        end
    end
    return room
end

local function BagReserve()
    return F.Integer(F.db and F.db.bagReserve, 0, 20) and F.db.bagReserve or 2
end

-- Every saved recipe of the character, whatever the profession (holding Tender Crab Meat and Murloc Eyes at a vendor, the click
-- said "Barbaric Belt needs Heavy Leather": it had planned for the tab the Profession Profit window was last left on, not for what is held).
-- The plan follows the bags, so every profession's recipes are planned together; a material held for none of them buys nothing.
local function AllRecipes(char)
    local pool = {}
    for _, key in ipairs(F.TABS) do
        for id, recipe in pairs(F.RecipesOf(char, key) or {}) do pool[id] = recipe end
    end
    return pool
end

-- The rows (prices worked out) of every profession the character has saved recipes for, each recipe once. Working the prices out of every saved recipe is the
-- expensive part of a plan, and a hover or a click plans several times (the tooltip, the shared-material chooser and a plan for each recipe in it, each asking
-- for the rows more than once): inside one such action (Memoised) they are worked out once. Never kept between actions: prices and bags change.
local rowsMemo
local function AllRows(char)
    if rowsMemo and rowsMemo.char == char then return rowsMemo.rows end
    local rows, seen = {}, {}
    for _, key in ipairs(F.TABS) do
        local saved = F.RecipesOf(char, key)
        if type(saved) == "table" and next(saved) ~= nil then
            for _, row in ipairs(F.BuildRows(key) or {}) do
                if not seen[row.id] then seen[row.id] = true; rows[#rows + 1] = row end
            end
        end
    end
    if rowsMemo then rowsMemo.char, rowsMemo.rows = char, rows end
    return rows
end

-- Runs fn(...) with AllRows worked out once; nested calls share the outer one's. An error still clears the memo.
local function Memoised(fn, ...)
    if rowsMemo then return fn(...) end
    rowsMemo = {}
    local ok, a, b, c = pcall(fn, ...)
    rowsMemo = nil
    if not ok then error(a, 0) end
    return a, b, c
end

-- A material is a SUPPLY (something to top up to match the rest) when this vendor sells it or any vendor does (a vendor price has been saved
-- for it); the others (auction house materials such as the clams or the meat) set how many crafts there are to buy supplies for. Otherwise Hot
-- Spices bought at another vendor would block buying milk here just because none are held yet.
local function SupplyTest(offers)
    return function(ids)
        for _, id in ipairs(ids or {}) do
            if offers[id] or (type(F.db.vendorBuy) == "table" and type(F.db.vendorBuy[id]) == "table") then return true end
        end
        return false
    end
end

-- The crafts the bags allow of a recipe and the held material that limits them (the first id of the one that allows the fewest): vendor supplies are not
-- limits, they are what is topped up. nil when every material is a supply.
local function LimitOf(recipe, IsSupply, ctx)
    local flat, via = F.Flatten(recipe, ctx)
    local crafts, limiting
    for _, reagent in ipairs(#via > 0 and flat or recipe.r) do
        if not IsSupply(reagent.ids) then
            local made = math.floor(Held(reagent.ids or {}) / (tonumber(reagent.qty) or 1))
            if not crafts or made < crafts then crafts, limiting = made, (reagent.ids or {})[1] end
        end
    end
    return crafts, limiting
end

-- What a craft earns per craft: sold to a vendor (nil when no vendor buys the result), and sold at the auction house after its cut (nil without a price).
-- Both less what the materials cost now, whatever the panel's "Sell at AH" box says.
local function VendorProfit(row)
    local ev = row.ev
    local each = F.Number(row.item and row.item.sell) and row.item.sell or 0
    if each <= 0 then return nil end
    local yield = F.Number(ev.yield) and ev.yield > 0 and ev.yield or 1
    local chance = F.Number(ev.chance) and ev.chance or 0
    return each * yield + each * chance - ev.cost   -- (not floored: a craft that earns half a copper on average still earns)
end

local function AHProfit(row)
    local ev = row.ev
    if not F.Number(row.ahValue) then return nil end
    local yield = F.Number(ev.yield) and ev.yield > 0 and ev.yield or 1
    local chance = F.Number(ev.chance) and ev.chance or 0
    return (row.ahValue + row.ahValue / yield * chance) * (1 - F.AH_CUT) - ev.cost
end

-- Recipes that compete for the same held material and want something this vendor sells (Lean Venison against Savory Stag
-- Sliders, both made from the Stag Meat held, one wants Mild Spices and the other Hot Spice, and the plan always bought the one that earns most):
-- a recipe is a candidate when it uses something sold here, the bags allow a craft of it, every material is priced and it earns something in at least
-- one view (to a vendor, or at the auction house). Candidates limited by the same material compete. Returns the group with the most to earn,
-- { entries = { { id, name, out, crafts, recipe, vendorProfit, ahProfit, total } most total first, at most 8 }, material = the shared item id }, or nil
-- when nothing competes or choosing would buy nothing. The entries are shaped for the Create All chooser (Craft.lua ToggleChooser).
function V.Conflict()
    local offers = Supplies()
    local char = F.Char()
    if not (offers and char) then return nil end
    local IsSupply = SupplyTest(offers)
    local ctx = F.CraftContext()
    local groups = {}
    for _, row in ipairs(AllRows(char)) do
        local recipe, ev = row.recipe, row.ev
        if not row.unknown and F.Table(recipe) and F.Table(recipe.r) and F.Table(ev) and ev.complete == true and F.Number(ev.cost) then
            local uses = false
            local flat, via = F.Flatten(recipe, ctx)
            for _, reagent in ipairs(#via > 0 and flat or recipe.r) do
                for _, id in ipairs(reagent.ids or {}) do if offers[id] then uses = true end end
            end
            local crafts, limiting = LimitOf(recipe, IsSupply, ctx)
            if uses and crafts and crafts > 0 and limiting then
                local vendor, auction = VendorProfit(row), AHProfit(row)
                local top = math.max(vendor or -math.huge, auction or -math.huge)
                if top > 0 then
                    local group = groups[limiting]
                    if not group then group = { entries = {}, material = limiting }; groups[limiting] = group end
                    group.entries[#group.entries + 1] = { id = row.id, name = row.name or "?", out = recipe.out, crafts = crafts, recipe = recipe,
                        vendorProfit = vendor, ahProfit = auction, total = top * crafts }
                end
            end
        end
    end
    local best
    for _, group in pairs(groups) do
        if #group.entries >= 2 then
            table.sort(group.entries, function(a, b)
                if a.total ~= b.total then return a.total > b.total end
                return a.id < b.id
            end)
            while #group.entries > 8 do table.remove(group.entries) end
            -- choosing a recipe must buy something: one whose supplies are all held already is no choice
            local useful = {}
            for _, entry in ipairs(group.entries) do
                local plan = V.Plan(false, false, entry.id)
                if plan and #plan.rows > 0 then useful[#useful + 1] = entry end
            end
            group.entries = useful
            if #useful >= 2 and (not best or useful[1].total > best.entries[1].total) then best = group end
        end
    end
    return best
end

-- Shift-click: the "AH" plan. The normal plan (what the held materials allow), but only for the crafts that earn
-- something when their result is sold at the auction house, and only ONE recipe per held material they compete for: Lean Venison takes 1 Stag Meat
-- and 4 Mild Spices, Savory Stag Sliders 2 Stag Meat and 3 Hot Spice, so the same meat cannot be both and the one that earns most from the meat
-- held is the one whose spice is bought. Recipes limited by different materials do not compete: each gets its spice.
-- A craft counts when it is a learned recipe, uses something this vendor sells, the held materials allow at least one craft of it, and it earns
-- above 0 per craft (the AH price less the auction house's cut, minus what the materials cost now). Among those limited by the same material the
-- winner has the most total profit (crafts the held material allows x profit per craft; a tie: the higher profit per craft).
-- Returns { [recipe id] = recipe }, how many there are and the best profit per craft among them. `notes`, when given, collects one line per recipe
-- that uses this vendor saying why it is in or out (/dpp vendorah).
-- A food nobody buys from a vendor has the evaluation status "nosell" in the default (vendor price) mode although its materials are all priced
-- (Calc.Evaluate): it is kept here, because this plan values the result at the auction house whatever the Sell at AH box says (Savory Stag Sliders were left out by an "ok"-only test).
local function AHRecipes(offers, isSupply, notes)
    local byLimit = {}   -- limiting material id -> the best candidate so far: { id, recipe, profit, total, crafts }
    local ctx = F.CraftContext()
    local function Note(text) if notes then notes[#notes + 1] = text end end
    for _, row in ipairs(AllRows(F.Char())) do
        local ev = row.ev
        if not row.unknown and F.Table(ev) and F.Table(row.recipe) then
            local flat, via = F.Flatten(row.recipe, ctx)
            local reagents = #via > 0 and flat or row.recipe.r or {}
            local uses, crafts, limiting = false, nil, nil
            for _, reagent in ipairs(reagents) do
                for _, id in ipairs(reagent.ids or {}) do if offers[id] then uses = true end end
                if not isSupply(reagent.ids) then
                    local made = math.floor(Held(reagent.ids or {}) / (tonumber(reagent.qty) or 1))
                    if not crafts or made < crafts then crafts, limiting = made, (reagent.ids or {})[1] end   -- (the same limiting material V.Plan groups by)
                end
            end
            if uses then
                local name = row.name or "?"
                if ev.complete ~= true or not F.Number(ev.cost) then
                    Note(name .. ": a material has no price.")
                elseif not F.Number(row.ahValue) then
                    Note(name .. ": no AH price for the result.")
                else
                    -- what a craft sells for at the auction house: the yield, plus the chance of one more item (Master Chef), less the auction house's cut
                    local yield = F.Number(ev.yield) and ev.yield > 0 and ev.yield or 1
                    local chance = F.Number(ev.chance) and ev.chance or 0
                    local profit = (row.ahValue + row.ahValue / yield * chance) * (1 - F.AH_CUT) - ev.cost
                    if profit <= 0 then
                        Note(name .. ": earns " .. F.Money(profit) .. " per craft at the AH.")
                    elseif not (crafts and crafts > 0 and limiting) then
                        Note(name .. ": none of its materials in your bags.")
                    else
                        local total = crafts * profit
                        local current = byLimit[limiting]
                        if not current or total > current.total or (total == current.total and profit > current.profit) then
                            if current then Note(current.name .. ": gives way to " .. name .. " for the same " .. (F.ItemMeta(limiting).name or "material") .. ".") end
                            byLimit[limiting] = { id = row.id, recipe = row.recipe, profit = profit, total = total, crafts = crafts, name = name }
                        else
                            Note(name .. ": gives way to " .. current.name .. " for the same " .. (F.ItemMeta(limiting).name or "material") .. ".")
                        end
                    end
                end
            end
        end
    end
    local pool, count, top = {}, 0, nil
    for _, winner in pairs(byLimit) do
        pool[winner.id] = winner.recipe
        count = count + 1
        if not top or winner.profit > top then top = winner.profit end
        Note(winner.name .. ": bought for - " .. F.Money(winner.profit) .. " per craft, " .. winner.crafts .. " crafts.")
    end
    return pool, count, top
end

-- /dpp vendorah: why each recipe that uses this vendor's materials is in or out of the Shift plan.
function V.AHReport()
    local offers = Supplies()
    if not offers then return nil, "no vendor window or merchant API" end
    local notes = {}
    AHRecipes(offers, SupplyTest(offers), notes)
    return notes
end

-- The shortfalls this vendor can fill: { rows = { { id, name, index, bundle, price, have, target, buy, cost,
-- for = { recipe names } } }, cost = total copper, short = true when the gold held cut something }, or nil
-- and why ("api", "nochar").
function V.Plan(ahMode, selectedOnly, prefer)
    if prefer then ahMode, selectedOnly = false, false end   -- (a recipe chosen from the chooser: the plan is for it, whatever the modifier keys)
    local offers = Supplies()
    if not offers then return nil, "api" end
    local char = F.Char()
    if not char then return nil, "nochar" end

    -- For all the recipes of the tab in use (Cooking unless the window's Engineering tab is showing). With `selectedOnly` (Ctrl-click) and a saved
    -- recipe (cooking or engineering) selected in the open profession window, for that recipe alone; with none selected there is nothing to plan
    -- (`needSelection`).
    local selected = selectedOnly and F.SelectedRecipeID and F.SelectedRecipeID() or nil
    local pool = AllRecipes(char)   -- (every profession's saved recipes: the plan follows the bags, not the window's tab; Enchanting has none)
    local needSelection = false
    if selected then
        local chosen = F.FindRecipe(selected)
        if chosen then pool = { [selected] = chosen } else selected = nil end
    end
    if selectedOnly and not selected and not ahMode then pool, needSelection = {}, true end
    local IsSupply = SupplyTest(offers)
    local best   -- (the AH plan) { count, profit }: how many crafts earn at the auction house, and the best of them per craft
    if ahMode then
        selected = nil
        local count, top
        pool, count, top = AHRecipes(offers, IsSupply)
        best = count > 0 and { count = count, profit = top } or nil
    end

    -- need[vendorItemID][limitingMaterialID] = { need = items, recipe = name }: the larger need per limiting material
    local need = {}
    local blocked = {}   -- recipes that use something sold here but have none of a limiting material: { recipe, material }
    local covered = {}   -- recipes that use something sold here and have materials for { crafts } crafts
    local unsized = {}   -- recipes that use something sold here but whose materials are all vendor items
    local unheld = 0     -- recipes that use something sold here with none of their materials in the bags (not listed)
    local craftCtx = F.CraftContext()
    -- Only a recipe that uses something this vendor sells takes part in the contest for the held materials: one that needs nothing from here can neither
    -- take a material from, nor beat, a recipe this vendor can supply (a Sungrass elixir that uses nothing sold here would otherwise leave a Sungrass tea
    -- with nothing to buy and no word why).
    local function UsesHere(recipe)
        local flat, via = F.Flatten(recipe, craftCtx)
        for _, reagent in ipairs(#via > 0 and flat or recipe.r) do
            for _, id in ipairs(reagent.ids or {}) do if offers[id] then return true end end
        end
        return false
    end
    local left = {}   -- the recipes that use this vendor but gave way to a better one: { recipe = name }
    -- A chosen recipe (the chooser, V.Conflict) takes its held material to itself: every other recipe limited by the same material leaves the plan, the
    -- recipes limited by other materials are planned as usual.
    local chosen = prefer and F.FindRecipe(prefer) or nil
    if chosen then
        local _, chosenLimit = LimitOf(chosen, IsSupply, craftCtx)
        if chosenLimit then
            for id, recipe in pairs(pool) do
                if type(recipe) == "table" and type(recipe.r) == "table" then
                    local _, limit = LimitOf(recipe, IsSupply, craftCtx)
                    if limit == chosenLimit then pool[id] = nil end
                end
            end
            pool[prefer] = chosen
        end
    end
    -- Recipes that use the same held material (two dishes from Raptor Eggs) compete for it: the egg is made into one of them. With the whole tab
    -- planned, supplies are bought only for the one that earns most from the material held (crafts x profit per craft, as the panel shows it);
    -- the others give way, so a vendor is never emptied for a dish that loses money while a better one uses the same egg (observed
    -- 2026-11-30: Tasty Raptor Bites, -93%, was bought for instead of Curiously Tasty Omelet). A recipe with no profit worked out is kept.
    local beaten = {}   -- [recipe id] = true: leaves the plan for a better recipe of the same material
    if not selected and not ahMode then
        local best, entries = {}, {}   -- best[limiting material] = the highest total; entries = { id, limiting, total }
        for _, row in ipairs(AllRows(char)) do
            local recipe = pool[row.id]
            -- the gold a craft sells for to a VENDOR less what its materials cost, whatever the panel's "Sell at AH" box says (the AH plan
            -- below it ranks by the auction house price instead; the two are never mixed): 10c and 1.5s results of the same egg stay apart
            local ev, profit = row.ev, nil
            if F.Table(ev) and ev.complete == true and F.Number(ev.cost) then
                local yield = F.Number(ev.yield) and ev.yield > 0 and ev.yield or 1
                local chance = F.Number(ev.chance) and ev.chance or 0
                local each = F.Number(row.item and row.item.sell) and row.item.sell or 0   -- (a result no vendor buys earns 0)
                profit = each * yield + each * chance - ev.cost
            end
            if not row.unknown and type(recipe) == "table" and type(recipe.r) == "table" and F.Number(profit) and UsesHere(recipe) then
                local flat, via = F.Flatten(recipe, craftCtx)
                local crafts, limiting
                for _, reagent in ipairs(#via > 0 and flat or recipe.r) do
                    if not IsSupply(reagent.ids) then
                        local made = math.floor(Held(reagent.ids or {}) / (tonumber(reagent.qty) or 1))
                        if not crafts or made < crafts then crafts, limiting = made, (reagent.ids or {})[1] end
                    end
                end
                if crafts and crafts > 0 and limiting then
                    local total = crafts * profit
                    entries[#entries + 1] = { id = row.id, limiting = limiting, total = total }
                    if best[limiting] == nil or total > best[limiting] then best[limiting] = total end
                end
            end
        end
        for _, entry in ipairs(entries) do
            if entry.total < best[entry.limiting] then beaten[entry.id] = true end
        end
    end
    -- A held material is used ONCE: two recipes that share two held materials (2 X + 1 Y and 1 X + 2 Y, with 10 of each held) are not both planned for 5
    -- crafts, which would need 15 of each (Codex audit 2026-12-04). The recipes are planned best first (the chosen one first; then the most to earn
    -- from what is held, in the mode of the plan), and each takes the held materials it needs before the next is sized: what is left is what the
    -- next one can use. A recipe whose materials were taken by a better one is left out quietly (it is not "missing" anything). Recipes limited by the
    -- SAME material are alternatives, as before (the larger need counts once): they share a group, a group's use of an item is the largest of its recipes',
    -- and only the OTHER groups' use is taken off what a recipe may count on.
    local rowOf = {}
    for _, row in ipairs(AllRows(char)) do rowOf[row.id] = row end
    local function Worth(recipeID)
        local row = rowOf[recipeID]
        if not (row and F.Table(row.ev) and row.ev.complete == true and F.Number(row.ev.cost)) then return nil end
        if ahMode then return AHProfit(row) end
        return VendorProfit(row)
    end
    local order, priority = {}, {}
    local groupOf = {}   -- recipe id -> the material that limits it from the bags as they are (its group)
    for recipeID, recipe in pairs(pool) do
        if type(recipe) == "table" and type(recipe.r) == "table" and UsesHere(recipe) then
            local flatNow, viaNow = F.Flatten(recipe, craftCtx)
            local free
            for _, reagent in ipairs(#viaNow > 0 and flatNow or recipe.r) do
                if not IsSupply(reagent.ids) then
                    local made = math.floor(Held(reagent.ids or {}) / (tonumber(reagent.qty) or 1))
                    if not free or made < free then free, groupOf[recipeID] = made, (reagent.ids or {})[1] end
                end
            end
            local worth = Worth(recipeID)
            priority[recipeID] = recipeID == prefer and math.huge or (worth and (free or 0) * worth or -math.huge)
            order[#order + 1] = recipeID
        end
    end
    table.sort(order, function(a, b)
        if priority[a] ~= priority[b] then return priority[a] > priority[b] end
        return a < b
    end)
    local groupUse = {}   -- group -> { item id -> the most units a recipe of the group takes of it }
    local function Others(id, group)   -- units of an item the other groups have taken
        local sum = 0
        for key, use in pairs(groupUse) do if key ~= group then sum = sum + (use[id] or 0) end end
        return sum
    end
    local function HeldLeft(ids, group)
        local total = 0
        for _, id in ipairs(ids) do total = total + math.max(0, F.Owned(id) - Others(id, group)) end
        return total
    end
    local function Reserve(ids, units, group)
        local use = groupUse[group]
        if not use then use = {}; groupUse[group] = use end
        for _, id in ipairs(ids) do
            if units <= 0 then return end
            local n = math.min(math.max(0, F.Owned(id) - Others(id, group)), units)
            use[id] = math.max(use[id] or 0, n)
            units = units - n
        end
    end
    for _, recipeID in ipairs(order) do
        local recipe = pool[recipeID]
        if beaten[recipeID] and type(recipe) == "table" and (not selected or recipeID == selected) then left[#left + 1] = { recipe = recipe.name } end
        if type(recipe) == "table" and type(recipe.r) == "table" and (not selected or recipeID == selected) and not beaten[recipeID] then
            -- what must really be bought: a material the player makes cheaper than buying it is replaced by its own materials
            local flat, via = F.Flatten(recipe, craftCtx)
            local reagents = #via > 0 and flat or recipe.r
            local crafts, limiting, heldAny, freeCrafts
            for _, reagent in ipairs(reagents) do
                if not IsSupply(reagent.ids) then
                    local held = Held(reagent.ids or {})
                    if held > 0 then heldAny = true end
                    local qty = tonumber(reagent.qty) or 1
                    local made = math.floor(HeldLeft(reagent.ids or {}, groupOf[recipeID]) / qty)
                    if not crafts or made < crafts then crafts, limiting = made, (reagent.ids or {})[1] end
                    local madeFree = math.floor(held / qty)
                    if not freeCrafts or madeFree < freeCrafts then freeCrafts = madeFree end
                end
            end
            local taken = crafts == 0 and (freeCrafts or 0) > 0   -- (the materials went to a recipe planned before)
            local usesHere = false
            for _, reagent in ipairs(reagents) do
                for _, id in ipairs(reagent.ids or {}) do if offers[id] then usesHere = true end end
            end
            if usesHere and taken then left[#left + 1] = { recipe = recipe.name } end
            if usesHere and not taken then
                if crafts == 0 and limiting then
                    -- only a recipe the bags hold part of is named as missing a material (leather in the bank or the mail is not in
                    -- the bags, and a list of every recipe it would make is noise): one with none of its materials in the bags is left out
                    if heldAny then blocked[#blocked + 1] = { recipe = recipe.name, material = F.ItemMeta(limiting).name or ("item " .. limiting) }
                    else unheld = unheld + 1 end
                elseif crafts and crafts > 0 then
                    covered[#covered + 1] = { recipe = recipe.name, crafts = crafts }
                elseif not crafts then
                    unsized[#unsized + 1] = { recipe = recipe.name }   -- every material is a vendor item: nothing held to size it by
                end
            end
            if crafts and crafts > 0 and limiting then
                for _, reagent in ipairs(reagents) do
                    if not IsSupply(reagent.ids) then Reserve(reagent.ids or {}, crafts * (tonumber(reagent.qty) or 1), groupOf[recipeID]) end
                end
                for _, reagent in ipairs(reagents) do
                    for _, id in ipairs(reagent.ids or {}) do
                        if offers[id] then
                            local byLimit = need[id] or {}
                            need[id] = byLimit
                            local items = crafts * (tonumber(reagent.qty) or 1)
                            if not byLimit[limiting] or items > byLimit[limiting].need then
                                byLimit[limiting] = { need = items, recipe = recipe.name, crafts = crafts, out = recipe.out, per = tonumber(reagent.qty) or 1 }
                            end
                            break
                        end
                    end
                end
            end
        end
    end

    local gold = F.Bought and F.Bought.Money() or nil
    table.sort(blocked, function(a, b) return a.recipe < b.recipe end)
    table.sort(covered, function(a, b) return a.recipe < b.recipe end)
    table.sort(unsized, function(a, b) return a.recipe < b.recipe end)
    local plan = { rows = {}, cost = 0, selected = selected and pool[selected].name or nil, reserve = BagReserve(),
        blocked = blocked, covered = covered, unsized = unsized, unheld = unheld, left = left, groups = {}, ah = best, ahNone = ahMode and not best or nil, needSelection = needSelection or nil }
    local slotsLeft = FreeSlots()          -- shared by every row: each new stack takes one
    if not slotsLeft then plan.bagUnknown = true end
    local ids = {}
    for id in pairs(need) do ids[#ids + 1] = id end
    table.sort(ids)

    -- The supplies the vendor sells, with what the bags can take of each (partial stacks first, then free slots).
    local cands, byId = {}, {}
    for _, id in ipairs(ids) do
        local offer = offers[id]
        local cand = { id = id, offer = offer, target = 0, have = F.Owned(id), left = F.Owned(id), recipes = {}, bought = 0 }
        local stack = F.ItemMeta(id).stack
        if not slotsLeft or not stack then
            plan.bagUnknown = true   -- (the bag space or the stack size cannot be read: nothing of it is bought, fail closed)
            plan.unreadable = plan.unreadable or F.ItemMeta(id).name or ("Item " .. id)
        else
            cand.stack, cand.room = stack, PartialRoom(id, stack)
            cands[#cands + 1] = cand
            byId[id] = cand
        end
        for _, entry in pairs(need[id]) do cand.target = cand.target + entry.need end
    end

    -- GROUPS: the recipes limited by the same material share one group (their need of a supply is the larger one, counted once). The
    -- group with the FEWEST crafts is served first and in full (all its supplies, in step) before the next one gets any: with meat for
    -- 74 Buzzard Wing and 287 Tiger Meat crafts, the Buzzard Wing supplies come first. Gold and bag room are what is left over.
    local groups, groupOf = {}, {}
    for _, id in ipairs(ids) do
        for limiting, entry in pairs(need[id]) do
            local group = groupOf[limiting]
            if not group then
                group = { limiting = limiting, crafts = entry.crafts, items = {}, recipes = {}, info = {}, dishes = {} }
                groupOf[limiting] = group
                groups[#groups + 1] = group
            end
            group.crafts = math.min(group.crafts, entry.crafts)
            group.items[id] = (group.items[id] or 0) + entry.need
            group.recipes[#group.recipes + 1] = entry.recipe
            local info = group.info[entry.recipe]   -- the dish: what it is, how many crafts the held material allows, what it takes of each supply
            if not info then
                info = { name = entry.recipe, out = entry.out, crafts = entry.crafts, per = {} }
                group.info[entry.recipe] = info
                group.dishes[#group.dishes + 1] = info
            end
            info.per[id] = entry.per
        end
    end
    table.sort(groups, function(a, b)
        if a.crafts ~= b.crafts then return a.crafts < b.crafts end
        return a.limiting < b.limiting
    end)

    local usable = slotsLeft and math.max(0, slotsLeft - plan.reserve) or 0
    local function Slots(cand, amount) return amount > 0 and math.ceil(math.max(0, amount - cand.room) / cand.stack) or 0 end
    local function TakenBy(adds)   -- the slots every supply would take with `adds` on top of what is bought already
        local slots = 0
        for _, cand in ipairs(cands) do slots = slots + Slots(cand, cand.bought + (adds[cand.id] or 0)) end
        return slots
    end
    local function Fits(adds, spent)
        local cost = spent
        for id, amount in pairs(adds) do cost = cost + amount / byId[id].offer.bundle * byId[id].offer.price end
        return TakenBy(adds) <= usable and (not gold or cost <= gold), cost
    end
    local spent = 0
    for _, group in ipairs(groups) do
        -- what this group still lacks of each supply, in whole bundles, within what the vendor has left
        local short, heldUsed = {}, {}
        for id, wanted in pairs(group.items) do
            local cand = byId[id]
            if cand then
                local held = math.min(cand.left, wanted)
                heldUsed[id] = held
                cand.left = cand.left - held
                local lack = math.ceil((wanted - held) / cand.offer.bundle) * cand.offer.bundle
                if cand.offer.stock then lack = math.min(lack, math.floor((cand.offer.stock - cand.bought) / cand.offer.bundle) * cand.offer.bundle) end
                if lack > 0 then short[id] = lack end
            end
        end
        if next(short) then
            local function Share(fraction)
                local adds = {}
                for id, lack in pairs(short) do adds[id] = math.floor(lack * fraction / byId[id].offer.bundle) * byId[id].offer.bundle end
                return adds
            end
            local fits, cost = Fits(Share(1), spent)
            local share = 1
            if not fits then
                if gold and cost > gold then plan.short = true end
                if TakenBy(Share(1)) > usable then plan.bagShort = true end
                local low, high = 0, 1
                for _ = 1, 40 do
                    local mid = (low + high) / 2
                    if (Fits(Share(mid), spent)) then low = mid else high = mid end
                end
                share = low
            end
            local adds = Share(share)
            -- a bundle that did not fit at the even share goes to whichever supply it still fits, one bundle at a time
            if share < 1 then
                local grew = true
                while grew do
                    grew = false
                    for _, id in ipairs(ids) do
                        local lack = short[id]
                        local cand = byId[id]
                        if lack and (adds[id] or 0) + cand.offer.bundle <= lack then
                            adds[id] = (adds[id] or 0) + cand.offer.bundle
                            if (Fits(adds, spent)) then grew = true else adds[id] = adds[id] - cand.offer.bundle end
                        end
                    end
                end
            end
            -- units bought beyond what this group needed (a whole bundle) are left for the next group: they are not bought again
            for id, wanted in pairs(group.items) do
                local cand = byId[id]
                if cand then
                    local got = (adds[id] or 0) + (heldUsed[id] or 0)
                    if got > wanted then cand.left = cand.left + (got - wanted) end
                end
            end
            local _, now = Fits(adds, spent)
            spent = now
            local named = false
            for id, amount in pairs(adds) do
                if amount > 0 then byId[id].bought = byId[id].bought + amount; named = true end
            end
            if named then
                for id, amount in pairs(adds) do
                    if amount > 0 then
                        for _, name in ipairs(group.recipes) do byId[id].recipes[#byId[id].recipes + 1] = name end
                    end
                end
                -- what this group's purchase is for, as the tooltip shows it: the dishes it makes possible and the supplies bought for them
                local record = { dishes = {}, rows = {}, cost = 0 }
                for _, id in ipairs(ids) do
                    local amount = adds[id]
                    if amount and amount > 0 then
                        local cand = byId[id]
                        local cost = amount / cand.offer.bundle * cand.offer.price
                        record.cost = record.cost + cost
                        record.rows[#record.rows + 1] = { id = id, name = F.ItemMeta(id).name or ("Item " .. id), buy = amount, cost = cost }
                    end
                end
                for _, info in ipairs(group.dishes) do
                    local covered = info.crafts
                    for id, per in pairs(info.per) do
                        covered = math.min(covered, math.floor(((heldUsed[id] or 0) + (adds[id] or 0)) / per))
                    end
                    if covered > 0 then record.dishes[#record.dishes + 1] = { name = info.name, out = info.out, crafts = covered } end
                end
                table.sort(record.dishes, function(a, b) return a.name < b.name end)
                plan.groups[#plan.groups + 1] = record
            end
        end
    end
    for _, cand in ipairs(cands) do
        if cand.bought > 0 then
            local cost = cand.bought / cand.offer.bundle * cand.offer.price
            plan.cost = plan.cost + cost
            table.sort(cand.recipes)
            local names, seen = {}, {}
            for _, name in ipairs(cand.recipes) do
                if not seen[name] then seen[name] = true; names[#names + 1] = name end
            end
            plan.rows[#plan.rows + 1] = { id = cand.id, name = F.ItemMeta(cand.id).name or ("Item " .. cand.id), index = cand.offer.index,
                bundle = cand.offer.bundle, price = cand.offer.price, have = cand.have, target = cand.target, buy = cand.bought, cost = cost,
                ["for"] = names }
        end
    end
    return plan
end

-- Why there is nothing to buy, in at most three short pieces (what is covered, what is missing). nil when the plan
-- has nothing to say (this vendor sells nothing the recipes use).
function V.WhyEmpty(plan)
    local parts = {}
    for _, c in ipairs(plan.covered or {}) do
        parts[#parts + 1] = string.format("%s: you already hold enough for its %d crafts", c.recipe, c.crafts)
    end
    -- the recipes with none of their held material, one piece per MATERIAL (56 recipes all needing Heavy Leather said it 56 times):
    -- "no Heavy Leather in your bags (56 recipes)", or the recipe's own name when only one needs it
    local byMaterial, order = {}, {}
    for _, b in ipairs(plan.blocked or {}) do
        local entry = byMaterial[b.material]
        if not entry then entry = { material = b.material, recipes = {} }; byMaterial[b.material] = entry; order[#order + 1] = entry end
        entry.recipes[#entry.recipes + 1] = b.recipe
    end
    table.sort(order, function(a, b)
        if #a.recipes ~= #b.recipes then return #a.recipes > #b.recipes end
        return a.material < b.material
    end)
    for _, entry in ipairs(order) do
        parts[#parts + 1] = #entry.recipes == 1 and string.format("%s needs %s and your bags hold none", entry.recipes[1], entry.material)
            or string.format("no %s in your bags (%d recipes need it)", entry.material, #entry.recipes)
    end
    for _, u in ipairs(plan.unsized or {}) do
        parts[#parts + 1] = string.format("%s has only vendor materials, so there is no held material to size the purchase by", u.recipe)
    end
    for _, l in ipairs(plan.left or {}) do
        parts[#parts + 1] = string.format("%s: a recipe that earns more takes the materials you hold for it", l.recipe)
    end
    if #parts == 0 then return nil end
    local shown = {}
    for index = 1, math.min(3, #parts) do shown[index] = parts[index] end
    return table.concat(shown, "; ") .. (#parts > 3 and (" (+" .. (#parts - 3) .. " more)") or "")
end

---------------------------------------------------------------------------
-- Buying
---------------------------------------------------------------------------

-- The batch sent and not yet confirmed: what the bags show of it is recorded (paid for, never lost), whatever stopped the run.
-- With `late` (a run stopped before the batch's deadline) what arrives AFTER the stop is recorded too, until the deadline: the purchase was sent and paid for.
local lateWatch = {}   -- item ID -> true while a stopped run's batch of it is still watched: a hand buy of it is not recorded on its own then (its units are the batch's to record)

local function WatchLate(pending, remaining)
    local base = F.Owned(pending.id)
    lateWatch[pending.id] = true
    local function Look()
        local gain = F.Owned(pending.id) - base
        if gain > 0 then
            local n = math.min(gain, remaining)
            base, remaining = base + n, remaining - n
            if F.Bought and F.Bought.RecordVendor then F.Bought.RecordVendor(pending.id, n, n / pending.row.bundle * pending.row.price) end
            -- more than the batch still owed arrived: the rest is a hand buy made meanwhile (V.OnBuy leaves it to this watcher), at the price the vendor asks now
            local excess = gain - n
            if excess > 0 then
                base = base + excess
                local offer = V.Offers and V.Offers() and V.Offers()[pending.id]
                if offer and F.Bought and F.Bought.RecordVendor then F.Bought.RecordVendor(pending.id, excess, excess * offer.price / offer.bundle) end
            end
        end
        if remaining > 0 and GetTime() < pending.deadline then C_Timer.After(STEP, Look) else lateWatch[pending.id] = nil end
    end
    C_Timer.After(STEP, Look)
end

local function SettleWaiting(run, late)
    local pending = run.waiting
    if not pending then return end
    run.waiting = nil
    local got = math.max(0, math.min(pending.amount, F.Owned(pending.id) - (pending.expected - pending.amount)))
    if got > 0 then
        local copper = got / pending.row.bundle * pending.row.price
        pending.row.done = (pending.row.done or 0) + got
        run.spent = (run.spent or 0) + copper
        if F.Bought and F.Bought.RecordVendor then F.Bought.RecordVendor(pending.id, got, copper) end
    end
    if late and got < pending.amount and GetTime() < pending.deadline then WatchLate(pending, pending.amount - got) end
end

local function Finish(run, reason)
    if V.run ~= run then return end
    SettleWaiting(run, true)
    V.run = nil
    local bits = {}
    for _, row in ipairs(run.rows) do
        if (row.done or 0) > 0 then bits[#bits + 1] = row.done .. " " .. row.name end
    end
    local bought = #bits > 0 and ("bought " .. table.concat(bits, ", ")) or "nothing bought"
    F.Print(reason and (bought .. ". Stopped: " .. reason) or ("vendor: " .. bought .. " (" .. F.Money(run.spent or 0) .. ")."))
    V.Refresh()
end

function V.Cancel(reason)
    if V.run then Finish(V.run, reason or "cancelled.") end
end

local handBuys = {}   -- item ID -> { before = the bag count when the first of these buys was seen, unit = copper each, tries } (hand purchases, below)

local function Continue(run)
    if V.run ~= run then return end
    if not V.open then Finish(run, "the vendor window closed."); return end
    if type(InCombatLockdown) == "function" and InCombatLockdown() then Finish(run, "you are in combat."); return end
    if run.waiting then
        local pending = run.waiting
        if F.Owned(pending.id) >= pending.expected then
            pending.row.done = (pending.row.done or 0) + pending.amount
            run.spent = (run.spent or 0) + pending.amount / pending.row.bundle * pending.row.price
            -- the batch is a purchase in the ledger, at the price the merchant asked for it (Bought.lua lots)
            if F.Bought and F.Bought.RecordVendor then F.Bought.RecordVendor(pending.id, pending.amount, pending.amount / pending.row.bundle * pending.row.price) end
            run.waiting = nil
        elseif GetTime() >= pending.deadline then
            -- the bags may hold part of the batch: those units were paid for and are recorded (never a paid batch lost)
            SettleWaiting(run)
            Finish(run, "a purchase was not confirmed (bag space, a stock limit or a game prompt?).")
            return
        else
            C_Timer.After(STEP, function() Continue(run) end)
            return
        end
    end
    while run.position <= #run.rows do
        local row = run.rows[run.position]
        local remaining = row.buy - (row.sent or 0)
        if remaining <= 0 then
            run.position = run.position + 1
        else
            local offers = V.Offers()
            local offer = offers and offers[row.id]
            if not offer or offer.bundle ~= row.bundle or offer.price ~= row.price then
                Finish(run, "the vendor's offer changed.")
                return
            end
            local maximum = type(GetMerchantItemMaxStack) == "function" and GetMerchantItemMaxStack(offer.index) or row.bundle
            local amount = math.min(remaining, math.floor(maximum / row.bundle) * row.bundle)
            if amount <= 0 then Finish(run, "this vendor cannot sell that bundle."); return end
            -- the bags as they are NOW: another purchase or an incoming item may have taken the room the plan counted on
            local free, stack = FreeSlots(), F.ItemMeta(row.id).stack
            if not (free and stack) then Finish(run, "your bag space cannot be read."); return end
            local reserve = BagReserve()
            if math.ceil(math.max(0, amount - PartialRoom(row.id, stack)) / stack) > math.max(0, free - reserve) then
                Finish(run, "your bags would have fewer than " .. reserve .. " free slots left.")
                return
            end
            row.sent = (row.sent or 0) + amount
            run.waiting = { id = row.id, row = row, amount = amount, expected = F.Owned(row.id) + amount, deadline = GetTime() + CONFIRM_SECONDS }
            local ok = pcall(BuyMerchantItem, offer.index, amount)
            if not ok then Finish(run, "the purchase could not be sent."); return end
            C_Timer.After(STEP, function() Continue(run) end)
            return
        end
    end
    Finish(run)
end

-- A purchase the player makes by hand (a right-click, a Shift-click and its stack dialog, a Ctrl-click): every one goes through the game's BuyMerchantItem, which
-- is watched (a hook after the call, nothing is changed or blocked). Only a material of a saved recipe is kept, and not while the "+" run is buying (it records its
-- own batches). What arrived is the bag's gain (a purchase is confirmed by the bags, as the run does: the quantity argument's meaning is not relied on) at the price
-- the merchant asks for one unit, recorded as a purchase (Bought.lua lots), so the crafts count it as bought and not as owned.
local HAND_STEP, HAND_TRIES = 0.6, 4

local function SettleHand(id)
    local watch = handBuys[id]
    if not watch then return end
    local gain = F.Owned(id) - watch.before
    if gain > 0 then
        handBuys[id] = nil
        if F.Bought and F.Bought.RecordVendor then F.Bought.RecordVendor(id, gain, gain * watch.unit) end
    elseif watch.tries < HAND_TRIES then
        watch.tries = watch.tries + 1
        C_Timer.After(HAND_STEP, function() SettleHand(id) end)   -- (the bags may not have updated yet)
    else
        handBuys[id] = nil
    end
end

-- Hand buys still waiting when the "+" starts are settled now: what the bags show of them is recorded and the watch ends, so the run's own batches are never
-- mixed into a hand buy's gain (a hand buy the bags have not shown yet is not guessed: it counts as owned material).
local function SettleHands()
    for id, watch in pairs(handBuys) do
        handBuys[id] = nil
        local gain = F.Owned(id) - watch.before
        if gain > 0 and F.Bought and F.Bought.RecordVendor then F.Bought.RecordVendor(id, gain, gain * watch.unit) end
    end
end

function V.OnBuy(index)
    if V.run or not (F.Bought and F.Bought.Resolve) or type(GetMerchantItemID) ~= "function" then return end
    local id = GetMerchantItemID(index)
    if not F.Integer(id, 1, 2147483647) or not F.Bought.Resolve(id) then return end
    if lateWatch[id] then return end   -- (a stopped run's batch of this item is still being watched: its units are recorded there, once)
    local offers = V.Offers()
    local offer = offers and offers[id]
    if not offer then return end
    if handBuys[id] then return end   -- (several buys in a row: one watch, the first bag count, the gain of all of them)
    handBuys[id] = { before = F.Owned(id), unit = offer.price / offer.bundle, tries = 0 }
    C_Timer.After(HAND_STEP, function() SettleHand(id) end)
end

local buysHooked = false
function V.HookBuys()
    if buysHooked then return true end
    if type(BuyMerchantItem) ~= "function" or type(hooksecurefunc) ~= "function" then return false end
    hooksecurefunc(_G, "BuyMerchantItem", function(index) V.OnBuy(index) end)
    buysHooked = true
    return true
end

-- The "+" click: buys the whole plan shown in the tooltip. Returns true when a purchase was started.
function V.Buy(ahMode, selectedOnly, prefer)
    if V.run then return false, "already buying" end
    if not V.open then return false, "no vendor window" end
    if type(InCombatLockdown) == "function" and InCombatLockdown() then
        F.Print("cannot buy in combat.")
        return false, "combat"
    end
    if type(BuyMerchantItem) ~= "function" then
        F.Print("this client has no BuyMerchantItem: the + button cannot buy.")
        return false, "api"
    end
    local plan, why = V.Plan(ahMode, selectedOnly, prefer)
    if not plan then F.Print("cannot read the vendor (" .. tostring(why) .. ").") return false, why end
    if plan.needSelection then
        F.Print("select a recipe in the profession window first: Ctrl-click buys for the selected recipe only.")
        return false, "noselection"
    end
    if plan.bagUnknown then
        F.Print("cannot read your bag space or a stack size, so nothing is bought (the + button keeps " .. plan.reserve .. " bag slots free).")
        return false, "bags"
    end
    if #plan.rows == 0 then
        local why = V.WhyEmpty(plan)
        F.Print(plan.ahNone and "nothing to buy here: no craft you hold materials for earns a profit sold at the auction house and uses this vendor's materials."
            or plan.bagShort and ("no room: your bags would have fewer than " .. plan.reserve .. " free slots left.")
            or (plan.short and "nothing to buy: you cannot afford any of it.")
            or (why and ("nothing to buy here: " .. why .. "."))
            or (plan.unheld > 0 and "nothing to buy here: none of the materials these recipes need are in your bags.")
            or "nothing to buy here: this vendor sells none of the materials your recipes use.")
        return false, "empty"
    end
    SettleHands()
    V.run = { rows = plan.rows, position = 1, spent = 0 }
    V.Refresh()   -- greyed out while it buys
    Continue(V.run)
    return true
end

-- (the plan and the shared-material search are the expensive calls: each works the rows out once, however many plans it makes inside)
do
    local PlanImpl, ConflictImpl = V.Plan, V.Conflict
    function V.Plan(...) return Memoised(PlanImpl, ...) end
    function V.Conflict(...) return Memoised(ConflictImpl, ...) end
end

---------------------------------------------------------------------------
-- The button
---------------------------------------------------------------------------

-- Why a greyed-out button buys nothing, as short lines in the tooltip grey (Style.lua): { lines of text }. The chat line a click prints
-- (V.WhyEmpty) is the longer one.
local function IdleLines(plan)
    if not plan then return { "Cannot read this vendor." } end
    if plan.needSelection then return { "Select a recipe first." } end
    if plan.ahNone then return { "No profitable AH craft here for what you hold." } end
    if plan.bagUnknown then return { "Cannot read your bag space." } end
    if plan.bagShort then return { "No bag space." } end
    if plan.short then return { "Cannot afford it." } end
    -- (no list of the recipes that are covered or missing materials: the tooltip is only about what would be bought)
    return { "Nothing to buy." }
end

local function DrawTip(button)
    if type(GameTooltip) ~= "table" then return end
    local S = F.Style   -- the palette every Profession Profit tooltip uses (Style.lua), not colours of its own
    local ahMode = type(IsShiftKeyDown) == "function" and IsShiftKeyDown() == true   -- Shift held: the AH plan (BestAH)
    local selectedOnly = not ahMode and type(IsControlKeyDown) == "function" and IsControlKeyDown() == true   -- Ctrl held: the selected recipe alone
    local plan = V.Plan(ahMode, selectedOnly)
    local group = (not V.run and not selectedOnly) and V.Conflict() or nil   -- (recipes that share a held material: a click opens the chooser)
    if not F.TipOwner(button, "ANCHOR_CURSOR_RIGHT") then return end
    GameTooltip:ClearLines()
    S.StartRules()
    S.Title(GameTooltip, ahMode and "Buy materials (AH)" or (selectedOnly and "Buy materials (selected)" or "Buy materials"))
    if ahMode and plan and plan.ah then S.Line(GameTooltip, "AH crafts", tostring(plan.ah.count)) end
    if V.run then
        S.Reason(GameTooltip, "Buying...")
    elseif group then
        S.Reason(GameTooltip, (F.ItemMeta(group.material).name or "A material") .. " is shared: click to choose a recipe.")
    elseif not plan or #plan.rows == 0 then
        if plan and plan.selected then S.Reason(GameTooltip, "For " .. plan.selected) end
        local lines = IdleLines(plan)
        for _, line in ipairs(lines) do S.Reason(GameTooltip, line) end
    else
        --   ____________        a line under the title, then for each dish:
        --   Craft: [icon] Dish xN   the dish the held material is for, and how many crafts the purchase covers
        --   Buy: [icon] Supply xY   each supply bought for it
        --   Cost: 24s42c            what that costs
        --   ____________            a line before the next dish; the total follows the last one directly
        S.Rule(GameTooltip)
        local shown = 0
        for index, group in ipairs(plan.groups) do
            if shown >= 8 then GameTooltip:AddLine("...", S.DIM[1], S.DIM[2], S.DIM[3]); break end
            if index > 1 then S.Rule(GameTooltip) end
            for _, dish in ipairs(group.dishes) do
                GameTooltip:AddLine(S.Paint(S.GOLDCODE, "Craft: ") .. S.ItemQty(dish.out, dish.name, dish.crafts, S.SAND), 1, 1, 1)
            end
            for _, row in ipairs(group.rows) do
                shown = shown + 1
                GameTooltip:AddLine(S.Paint(S.GREEN, "Buy: ") .. S.ItemQty(row.id, row.name, row.buy, S.SAGE), 1, 1, 1)
            end
            GameTooltip:AddLine(S.Grey("Cost: ") .. F.Money(group.cost), 1, 1, 1)
        end
        GameTooltip:AddLine(" ")   -- (an empty line above the total)
        S.Line(GameTooltip, "Total", F.Money(plan.cost))
        if plan.short then S.Reason(GameTooltip, "Limited by your gold.") end
        if plan.bagShort then S.Reason(GameTooltip, "Limited by bag space.") end
        if plan.bagUnknown then S.Reason(GameTooltip, "Cannot read bag space or stack size" .. (plan.unreadable and (": " .. plan.unreadable) or "") .. ".") end
    end
    if not V.run and not ahMode then   -- (the hints are under a blank line, as the other hints are)
        GameTooltip:AddLine(" ")
        if not selectedOnly then S.Hint(GameTooltip, "Ctrl-click: Buy materials (selected)") end
        S.Hint(GameTooltip, "Shift-click: Buy materials (AH)")
    end
    GameTooltip:Show()
    S.FitRules(GameTooltip)   -- (the lines are as wide as the tooltip the other lines made)
end

local function Tip(button) Memoised(DrawTip, button) end   -- (the plan and the shared-material search below share one working out of the rows)

-- The chooser beside the "+" (the Create All one, Craft.lua): a click on a recipe buys the supplies for it (the modifier held at that click picks the AH plan
-- for the recipes limited by other materials: none here, the chosen recipe is planned as it is).
function V.ToggleChooser(group)
    if not (V.button and F.Craft and F.Craft.ToggleChooser) then return false end
    F.Craft.ToggleChooser(group, V.button, function(entry) V.Buy(false, false, entry.id) end, V)
    return true
end

function V.HideChooser()
    if F.Craft and F.Craft.HideChooser and V.flyout then F.Craft.HideChooser(V.flyout) end
end

-- Creates the button on the merchant window the first time it is needed. The merchant frame's name is the
-- usual one (MerchantFrame); if it does not exist there is no button and /dpp status says so.
function V.EnsureButton()
    if V.button then return V.button end
    local parent = _G.MerchantFrame
    if type(parent) ~= "table" or not F.Has(parent, "GetFrameLevel") or not F.UI or not F.UI.W then
        V.noFrame = true
        return nil
    end
    local button = F.UI.W.MakeButton(parent, "+", 35, 29)   --
    if F.Has(button.label, "SetFontObject") then button.label:SetFontObject("GameFontNormalLarge") end
    button:SetPoint("BOTTOMLEFT", parent, "BOTTOMRIGHT", 4, 30)   -- outside the merchant window's right edge, near its bottom (the Create All "+" sits at the profession window's bottom right too)
    button.accent = F.UI.W.GOLD
    button.label:SetTextColor(F.UI.W.GOLD[1], F.UI.W.GOLD[2], F.UI.W.GOLD[3])
    -- (one working out of the rows for the whole click: the shared-material search, the chooser and the plan to buy share it, Memoised above)
    button:SetScript("OnClick", function() Memoised(function()
        local shift = type(IsShiftKeyDown) == "function" and IsShiftKeyDown() == true
        local ctrl = not shift and type(IsControlKeyDown) == "function" and IsControlKeyDown() == true
        if not V.run and not ctrl then   -- recipes that share a held material: the player chooses (a second click closes the chooser)
            if V.flyout and V.flyout:IsShown() then V.HideChooser(); return end
            local group = V.Conflict()
            if group and V.ToggleChooser(group) then return end
        end
        V.Buy(shift, ctrl)   -- Shift: the AH plan; Ctrl: the selected recipe
    end) end)
    button:HookScript("OnEnter", Tip)
    -- Shift or Ctrl pressed or released over the button: its tooltip is redrawn (the AH plan shows while Shift is held, the selected recipe's while Ctrl is)
    if F.Has(button, "RegisterEvent") then
        button:RegisterEvent("MODIFIER_STATE_CHANGED")
        button:SetScript("OnEvent", function(self)
            if self:IsShown() and type(GameTooltip) == "table" and F.Has(GameTooltip, "IsOwned") and GameTooltip:IsOwned(self) then Tip(self) end
        end)
    end
    button:HookScript("OnLeave", function() if type(GameTooltip) == "table" then GameTooltip:Hide() end end)
    button:Hide()
    V.button = button
    return button
end

-- True when this vendor sells a material of one of the character's saved recipes. The button is shown for
-- such a vendor whatever is held (the tooltip then says whether there is anything to buy), so selecting a
-- recipe in the Cooking window needs no refresh of the button.
function V.Relevant()
    local offers = Supplies()
    if not offers then return false end
    for id in pairs(F.Bought and F.Bought.Reagents() or {}) do
        if offers[id] then return true end
    end
    return false
end

function V.Refresh()
    if not V.open then
        if V.button then V.button:Hide() end
        return
    end
    local button = V.EnsureButton()
    if not button then return end
    -- always there while a vendor is open: a golden border when it sells a material of your recipes, greyed out when it does not
    -- and while a purchase is running (it stays, it is not hidden)
    button:Show()
    F.UI.W.SetReady(button, not V.run and V.Relevant())
end

function V.OnMerchantShow()
    V.open = true
    V.HookBuys()
    if F.MatVendors then F.MatVendors.Learn() end
    V.Refresh()
end

function V.OnMerchantClosed()
    V.open = false
    V.HideChooser()
    V.Cancel("the vendor window closed.")
    V.Refresh()
end
