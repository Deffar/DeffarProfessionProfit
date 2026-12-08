-- Deffar Profession Profit: what the cooking materials really cost at the auction house. When the game reports a
-- commodity purchase (AUCTION_HOUSE_SHOW_COMMODITY_WON_NOTIFICATION, with the item and the quantity: the
-- same moment it prints "You won an auction for Buzzard Wing (x100)") the gold that just left the
-- character's purse is charged to that item, so the luck window's Spent figure can use what was really paid
-- instead of an estimate. Cooking materials are commodities; gear is not covered.
--
-- How the gold is found: the purse is read when the auction house opens and on every PLAYER_MONEY; each
-- drop is remembered with its time. When a purchase notification arrives, the drops from the previous 2
-- seconds that no earlier purchase used are its cost (the money may leave a moment before or after).
-- Purchases that arrive together take one drop each, in order, when there are as many drops as purchases (each purchase is its own
-- drop); only when the counts differ do they share the drops in proportion to quantity x Auctionator price (an estimate, the only one
-- there is). Gold spent in those same seconds on something else (a repair, a mail's cash on delivery) would be charged by mistake.
--
-- Only items that are a material of a saved cooking recipe are kept; every other purchase is ignored.
-- Saved: F.db.bought[itemID] = { n = units bought, c = copper paid for them, p = last unit price, t = time }, and F.db.lots[itemID] = { { q = units left, p = unit price paid, t = time }, ... }
-- oldest first: every purchase is a lot, and each craft takes its materials from the oldest lots first (first in, first out), so a
-- craft's cost is what the units it used were really bought for. Units with no lot (looted, gathered, bought before lots were
-- kept) are priced at market by the caller. The lots are not matched to what is in the bags: a material sold or used another
-- way keeps its lot until crafts use it up. At most MAX_LOTS lots an item; past that the two neighbouring lots with the closest unit prices are merged at their weighted average (their units and their copper in all are kept).
-- Evidence (FOR-0180): the notification's payload was observed by a probe on the client; the chat
-- line itself reached no CHAT_MSG_* event. Not yet confirmed: that GetMoney() has dropped within the 2 seconds
-- (three retries at 0.6 s cover a later update) and that the first argument stays a plain name.
-- The exact price: a purchase is told by the game BEFORE it is confirmed: StartCommoditiesPurchase(itemID, quantity), then
-- COMMODITY_PRICE_UPDATED(unit, total), then ConfirmCommoditiesPurchase(itemID, quantity), then the notification (FOR-0180, trace
-- 2026-12-05: 2 units, total 352 = the gold that left the purse). When the notification has such a confirmed quote (same item, same
-- quantity) the purchase is charged the quote's total and the purse is not used for it (its drop is only marked as used, RunSettle); a batch
-- with a purchase that has no quote is charged from the purse drops above as a whole, so no gold is counted twice.
local _, F = ...
local B = {}
F.Bought = B

B.EVENT = "AUCTION_HOUSE_SHOW_COMMODITY_WON_NOTIFICATION"
B.seen = 0           -- purchase notifications seen
B.skipped = {}       -- reason -> count
B.drops, B.pending = {}, {}
B.owed = {}          -- { amount, time }: gold marked as not a purchase's before its drop was seen
local OWED_SECONDS = 10
local CONFIRM_SECONDS = 30   -- a confirmed quote waits this long for its notification
local QUOTE_SECONDS = 300    -- a quote stands this long until it is confirmed
B.confirmed = {}             -- { item = itemID, quantity, total, time }: confirmed purchases waiting for their notification
B.settle = {}                -- { sum, parts = { copper, ... }, whole, tries }: quoted gold whose purse drop is still to be marked used (RunSettle)
B.exactCount, B.estimatedCount = 0, 0   -- purchases charged from the game's quote / from the purse (/dpp status)
local MAX = 2147483647
local LOOKBACK, FLUSH_DELAY, MAX_RETRIES = 2, 0.6, 3   -- seconds, seconds, tries
local retries, scheduled = 0, false

local function Skip(reason)
    B.skipped[reason] = (B.skipped[reason] or 0) + 1
    return nil, reason
end

---------------------------------------------------------------------------
-- The purse
---------------------------------------------------------------------------

-- Copper the character holds, or nil when it cannot be read. (Over 214,000 gold does not fit
-- F.Integer's range, so this checks the number itself.)
function B.Money()
    if type(GetMoney) ~= "function" then return nil end
    local money = GetMoney()
    if F.Number(money) and money >= 0 then return money end
    return nil
end

-- The purse at this moment becomes the starting point (the auction house just opened, or the addon loaded).
function B.Snapshot()
    B.baseline = B.Money()
end

-- PLAYER_MONEY: a drop since the last reading is remembered with its time; a rise just moves the starting point.
function B.OnMoney()
    local now = B.Money()
    if not now then return end
    if B.baseline and now < B.baseline then
        local time = GetTime()
        local drop = { time = time, amount = B.baseline - now }
        B.drops[#B.drops + 1] = drop
        -- gold a vendor purchase or a deposit was recorded for before its drop was seen (IgnoreSpend): this drop is that gold
        for index = #B.owed, 1, -1 do
            local credit = B.owed[index]
            if time - credit.time > OWED_SECONDS then
                table.remove(B.owed, index)
            elseif not drop.used and drop.amount <= credit.amount then
                drop.used = true
                credit.amount = credit.amount - drop.amount
                if credit.amount <= 0 then table.remove(B.owed, index) end
                break
            end
        end
        while #B.drops > 0 and time - B.drops[1].time > 30 do table.remove(B.drops, 1) end
    end
    B.baseline = now
end

---------------------------------------------------------------------------
-- Which item
---------------------------------------------------------------------------

-- Every item that is a material of a saved recipe (cooking or engineering), on any character: { [itemID] = true }.
function B.Reagents()
    local set = {}
    for _, char in pairs(F.db and F.db.chars or {}) do
        for _, key in ipairs(F.TABS) do
            local store = type(char) == "table" and char[F.PROFESSIONS[key].store] or nil
            for _, recipe in pairs(type(store) == "table" and store or {}) do
                for _, reagent in ipairs(type(recipe) == "table" and type(recipe.r) == "table" and recipe.r or {}) do
                    for _, id in ipairs(type(reagent.ids) == "table" and reagent.ids or {}) do
                        if F.Integer(id, 1, MAX) then set[id] = true end
                    end
                end
            end
        end
    end
    return set
end

-- An item ID, a link or a plain name -> the itemID of a cooking material, or nil.
function B.Resolve(item)
    local reagents = B.Reagents()
    if type(item) == "number" then return reagents[item] and item or nil end
    if not F.String(item) then return nil end
    local id = tonumber(item:match("|Hitem:(%d+)"))
    if id then return reagents[id] and id or nil end
    local name = item:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("^%[", ""):gsub("%]$", ""):lower()
    for candidate in pairs(reagents) do
        local meta = F.ItemMeta(candidate)
        if meta.name and meta.name:lower() == name then return candidate end
    end
    return nil
end

---------------------------------------------------------------------------
-- Charging the gold
---------------------------------------------------------------------------

---------------------------------------------------------------------------
-- Lots
---------------------------------------------------------------------------

local MAX_LOTS = 1000

local function Lots(id, create)
    local db = F.db
    if not db then return nil end
    if type(db.lots) ~= "table" then
        if not create then return nil end
        db.lots = {}
    end
    local list = db.lots[id]
    if type(list) ~= "table" then
        if not create then return nil end
        list = {}
        db.lots[id] = list
    end
    return list
end

local function GoodLot(lot)
    return type(lot) == "table" and F.Number(lot.q) and lot.q > 0 and F.Number(lot.p) and lot.p >= 0
end

-- One purchase: `quantity` units at `unit` copper each, behind the lots already there (they are used oldest first).
function B.AddLot(id, quantity, unit)
    if not (F.Integer(quantity, 1, MAX) and F.Number(unit) and unit >= 0) then return end
    local list = Lots(id, true)
    if not list then return end
    local last = list[#list]
    if GoodLot(last) and last.p == unit then
        last.q = last.q + quantity   -- exactly the same price as the newest lot: one lot (a different price is a lot of its own: a ledger does not blend purchases)
    else
        list[#list + 1] = { q = quantity, p = unit, t = F.Now() }
    end
    while #list > MAX_LOTS do
        -- the two NEIGHBOURS whose unit prices are closest are merged at their weighted average (units and copper in all are kept), so the
        -- distortion of which unit cost what is as small as it can be; a bad lot is dropped
        local at, gap
        for index = 1, #list - 1 do
            local a, b = list[index], list[index + 1]
            if GoodLot(a) and GoodLot(b) then
                local difference = math.abs(a.p - b.p) / math.max(a.p, b.p, 1e-9)
                if not gap or difference < gap then at, gap = index, difference end
            else
                at, gap = nil, nil
                table.remove(list, GoodLot(a) and index + 1 or index)
                break
            end
        end
        if at then
            local a, b = list[at], list[at + 1]
            a.p = (a.p * a.q + b.p * b.q) / (a.q + b.q)
            a.q = a.q + b.q
            table.remove(list, at + 1)
        end
    end
end

-- The unit price of the oldest lot (what the next unit used costs), or nil when there is none.
function B.NextPrice(id)
    local list = Lots(id, false)
    if not list then return nil end
    for _, lot in ipairs(list) do
        if GoodLot(lot) then return lot.p end
    end
    return nil
end

-- How many units the lots hold.
function B.LotUnits(id)
    local list = Lots(id, false)
    local units = 0
    for _, lot in ipairs(list or {}) do
        if GoodLot(lot) then units = units + lot.q end
    end
    return units
end

-- Uses `quantity` units from the oldest lots. Returns the copper those units were bought for, how many came from lots, and how many
-- were not covered by any lot (the caller prices those at market).
function B.Take(id, quantity)
    local list = Lots(id, false)
    local copper, taken = 0, 0
    local left = quantity
    while list and left > 0 and #list > 0 do
        local lot = list[1]
        if not GoodLot(lot) then
            table.remove(list, 1)
        else
            local n = math.min(lot.q, left)
            copper, taken, left = copper + n * lot.p, taken + n, left - n
            lot.q = lot.q - n
            if lot.q <= 0 then table.remove(list, 1) end
        end
    end
    return copper, taken, left
end

function B.Record(id, quantity, copper)
    local db = F.db
    if not db then return end
    if type(db.bought) ~= "table" then db.bought = {} end
    local entry = db.bought[id]
    if type(entry) ~= "table" then entry = {}; db.bought[id] = entry end
    local n = F.Integer(entry.n, 0, MAX) and entry.n or 0
    local c = (F.Number(entry.c) and entry.c >= 0) and entry.c or 0
    entry.n, entry.c, entry.p, entry.t = n + quantity, c + copper, copper / quantity, F.Now()
    B.AddLot(id, quantity, copper / quantity)
    B.last = { id = id, quantity = quantity, copper = copper, time = GetTime() }
end

-- A purchase at a vendor (Vendor.lua, the "+" button): `units` bought for `copper` in all. It is a lot like any purchase, and the gold that left the purse
-- for it is marked used, so a purchase at the auction house made around the same time is not charged for it (Flush).
function B.RecordVendor(id, units, copper)
    if not (F.Integer(id, 1, MAX) and F.Integer(units, 1, MAX) and F.Number(copper) and copper >= 0) then return false end
    B.Record(id, units, copper)
    B.IgnoreSpend(copper)
    return true
end

-- The average unit price paid for an item and how many units that covers; nil when nothing was tracked.
function B.Average(id)
    local entry = F.db and type(F.db.bought) == "table" and F.db.bought[id]
    if type(entry) == "table" and F.Integer(entry.n, 1, MAX) and F.Number(entry.c) and entry.c >= 0 then
        return entry.c / entry.n, entry.n
    end
    return nil
end

local function Schedule(delay)
    if scheduled then return end
    scheduled = true
    C_Timer.After(delay, function()
        scheduled = false
        B.Flush()
    end)
end

-- Charges the pending purchases with the unused gold drops from just before the first of them.
function B.Flush()
    if #B.pending == 0 then return end
    -- purchases the game quoted (the oldest confirmed quote of the same item and quantity is each one's): charged exactly, their gold marked used
    local quoted = true
    for _, line in ipairs(B.pending) do
        line.exact = line.exact or B.ClaimQuote(line.id, line.quantity)
        if not line.exact then quoted = false end
    end
    if quoted then
        local sum = 0
        for _, line in ipairs(B.pending) do
            sum = sum + line.exact
            if not line.ignored then B.Record(line.id, line.quantity, line.exact) end
            B.exactCount = B.exactCount + 1
        end
        local parts = {}
        for _, line in ipairs(B.pending) do parts[#parts + 1] = line.exact end
        B.settle[#B.settle + 1] = { sum = sum, parts = parts, whole = true, tries = 0 }
        B.pending = {}
        B.RunSettle()
        return
    end
    -- a batch with a purchase that has no quote is charged from the purse as a whole: a quoted line's gold is a drop like the others.
    -- The gold of quoted purchases still waiting for their drop is marked first, so it is not charged again here.
    B.RunSettle(true)
    for _, line in ipairs(B.pending) do line.exact = nil end
    local from = B.pending[1].time - LOOKBACK
    local spend, used = 0, {}
    for _, drop in ipairs(B.drops) do
        if not drop.used and drop.time >= from then spend = spend + drop.amount; used[#used + 1] = drop end
    end
    local tracked = false   -- (a purchase of something that is not a material only takes its share of the gold: it is not kept)
    for _, line in ipairs(B.pending) do if not line.ignored then tracked = true end end
    if spend <= 0 then
        if tracked then
            retries = retries + 1
            if retries <= MAX_RETRIES then Schedule(FLUSH_DELAY) return end   -- the purse may not have updated yet
            retries = 0
            B.skipped.nomoney = (B.skipped.nomoney or 0) + #B.pending
        end
        B.pending = {}
        return
    end
    retries = 0
    for _, drop in ipairs(used) do drop.used = true end
    local paired = #used == #B.pending   -- one drop for each purchase, in order: each is charged its own drop, not a share by market price
    local weights, total = {}, 0
    for index, line in ipairs(B.pending) do
        weights[index] = line.quantity * ((line.id and F.AuctionPrice(line.id)) or 1)
        total = total + weights[index]
    end
    for index, line in ipairs(B.pending) do
        if not line.ignored then
            B.Record(line.id, line.quantity, paired and used[index].amount or spend * weights[index] / total)
            B.estimatedCount = B.estimatedCount + 1
        end
    end
    B.pending = {}
end

-- Gold that left the purse for something that is not a purchase (a vendor batch, an auction's deposit): the unused drops of exactly that amount are marked
-- used, so no purchase is charged for it. One drop of that amount, or the newest run of unused drops that adds up to it (two hand purchases recorded together).
-- When the drops are not seen yet (the purse may update after the bags) the amount is kept for a few seconds and the next drop takes it (B.OnMoney).
-- Marks the newest run of unused drops that adds up to exactly `amount` as used; true when there is one.
function B.MarkSpent(amount)
    if not (F.Number(amount) and amount > 0) then return false end
    local now = GetTime()
    for last = #B.drops, 1, -1 do
        local sum = 0
        for first = last, 1, -1 do
            local drop = B.drops[first]
            if drop.used or now - drop.time > 30 then break end
            sum = sum + drop.amount
            if sum == amount then
                for index = first, last do B.drops[index].used = true end
                return true
            end
            if sum > amount then break end
        end
    end
    return false
end

function B.IgnoreSpend(amount)
    if not (F.Number(amount) and amount > 0) then return false end
    if B.MarkSpent(amount) then return true end
    B.owed[#B.owed + 1] = { amount = amount, time = GetTime() }
    return false
end

-- The gold of quoted purchases: their drops are marked used so no later purchase is charged for them. The purse may update after the notification, so
-- this tries again a few times (no credit is kept: an unrelated drop is never taken for them). One drop for the whole batch, or one for each purchase.
local settling = false
function B.RunSettle(again)   -- again: a look made for another reason (it is not one of the item's tries)
    local keep = {}
    for _, item in ipairs(B.settle) do
        if not again then item.tries = item.tries + 1 end
        local done = item.whole and B.MarkSpent(item.sum)
        if not done then
            local left = {}
            for _, amount in ipairs(item.parts) do
                if B.MarkSpent(amount) then item.whole = false else left[#left + 1] = amount end
            end
            item.parts = left
            done = #left == 0
        end
        if not done and item.tries <= MAX_RETRIES then keep[#keep + 1] = item end
    end
    B.settle = keep
    if #keep > 0 and not settling then
        settling = true
        C_Timer.After(FLUSH_DELAY, function()
            settling = false
            B.RunSettle()
        end)
    end
end

---------------------------------------------------------------------------
-- The quote trace (/dpp quotetrace). The exact price of a commodity purchase may be told by COMMODITY_PRICE_UPDATED(unitPrice, totalPrice) between
-- C_AuctionHouse.StartCommoditiesPurchase(itemID, quantity) and ConfirmCommoditiesPurchase(itemID, quantity). Only FOR-0180 saw the event (payload "41 41",
-- meaning not confirmed), so NOTHING USES IT yet: this only prints, in order, what the client does, for the human to run one purchase of more than one
-- unit, a repeated one and a cancelled one (AGENTS.md API research gate; plans/api-facts.md FOR-0180).
---------------------------------------------------------------------------

B.quoteTrace = false
B.quoteSeen = { start = 0, confirm = 0, price = 0 }
B.quoteStart = nil   -- { item, quantity }: the purchase just started
B.quote = nil        -- { item, quantity, unit, total, time }: its quoted price, until it is confirmed
local quoteHooked = false

local function Trace(text)
    if B.quoteTrace then F.Print("quote: " .. text) end
end

-- COMMODITY_PRICE_UPDATED(unitPrice, totalPrice)
function B.OnQuote(unit, total)
    B.quoteSeen.price = B.quoteSeen.price + 1
    B.lastQuote = { unit = unit, total = total, time = GetTime() }
    -- the price of the purchase just started (a later update of the same purchase replaces it)
    local start = B.quoteStart
    if start and F.Number(total) and total > 0 and total == math.floor(total) then
        B.quote = { item = start.item, quantity = start.quantity, unit = unit, total = total, time = GetTime() }
    end
    Trace("COMMODITY_PRICE_UPDATED unit=" .. tostring(unit) .. " total=" .. tostring(total))
end

-- ConfirmCommoditiesPurchase(item, quantity): the quote of this purchase (same item, same quantity, not older than QUOTE_SECONDS) is what will be
-- charged. It waits for the notification (ClaimQuote). A confirm with no matching quote leaves nothing: that purchase is charged from the purse.
function B.OnConfirm(item, quantity)
    local quote, now = B.quote, GetTime()
    B.quote = nil
    for index = #B.confirmed, 1, -1 do
        if now - B.confirmed[index].time > CONFIRM_SECONDS then table.remove(B.confirmed, index) end
    end
    if not (quote and quote.item == item and quote.quantity == quantity and now - quote.time <= QUOTE_SECONDS) then return false end
    B.confirmed[#B.confirmed + 1] = { item = item, quantity = quantity, total = quote.total, time = now }
    while #B.confirmed > 20 do table.remove(B.confirmed, 1) end
    return true
end

-- The confirmed quote of a purchase the notification reported: its item (nil: not a material, then any confirmed item that is not one) and quantity
-- must match. The OLDEST match is used up (purchases are reported in the order they were confirmed; a confirm that never went through is dropped when
-- it is older than CONFIRM_SECONDS). Returns the copper total, or nil.
function B.ClaimQuote(id, quantity)
    local now, reagents = GetTime(), nil
    for index = #B.confirmed, 1, -1 do
        if now - B.confirmed[index].time > CONFIRM_SECONDS then table.remove(B.confirmed, index) end
    end
    for index, confirm in ipairs(B.confirmed) do
        local same = confirm.quantity == quantity
        if same then
            if id then
                same = confirm.item == id
            else
                reagents = reagents or B.Reagents()
                same = not reagents[confirm.item]
            end
        end
        if same then
            table.remove(B.confirmed, index)
            return confirm.total
        end
    end
    return nil
end

function B.HookQuote()
    if quoteHooked then return true end
    local api = _G.C_AuctionHouse
    if not (type(api) == "table" and type(hooksecurefunc) == "function") then return false end
    local hooked = 0
    if F.Has(api, "StartCommoditiesPurchase") then
        hooksecurefunc(api, "StartCommoditiesPurchase", function(item, quantity)
            B.quoteSeen.start = B.quoteSeen.start + 1
            B.quoteStart, B.quote = { item = item, quantity = quantity }, nil   -- a new purchase voids the old quote
            Trace("StartCommoditiesPurchase item=" .. tostring(item) .. " quantity=" .. tostring(quantity))
        end)
        hooked = hooked + 1
    end
    if F.Has(api, "ConfirmCommoditiesPurchase") then
        hooksecurefunc(api, "ConfirmCommoditiesPurchase", function(item, quantity)
            B.quoteSeen.confirm = B.quoteSeen.confirm + 1
            B.OnConfirm(item, quantity)
            Trace("ConfirmCommoditiesPurchase item=" .. tostring(item) .. " quantity=" .. tostring(quantity))
        end)
        hooked = hooked + 1
    end
    quoteHooked = hooked > 0
    return quoteHooked
end

function B.ToggleQuoteTrace()
    B.quoteTrace = not B.quoteTrace
    local hooked = B.HookQuote()
    F.Print("quote trace " .. (B.quoteTrace and "ON" or "off") .. ((B.quoteTrace and not hooked) and " (the purchase functions are not there yet: open the auction house)" or "")
        .. ". Seen so far: " .. B.quoteSeen.start .. " start, " .. B.quoteSeen.price .. " price, " .. B.quoteSeen.confirm .. " confirm.")
    return B.quoteTrace
end

-- AUCTION_HOUSE_SHOW_COMMODITY_WON_NOTIFICATION(item, quantity). When the item is a cooking material it is
-- queued and charged a moment later (Flush), once the purse has updated. Returns true when queued.
function B.OnPurchase(item, quantity)
    if not F.Integer(quantity, 1, MAX) then return nil end
    B.seen = B.seen + 1
    Trace("WON_NOTIFICATION item=" .. tostring(item) .. " quantity=" .. tostring(quantity))
    local id = B.Resolve(item)
    if not id then
        -- not a material: skipped, but it still shares the gold of purchases made together with it (its price from the link, when there is one)
        Skip("notamaterial")
        local other = type(item) == "number" and item or (F.String(item) and tonumber(item:match("|Hitem:(%d+)")) or nil)
        B.pending[#B.pending + 1] = { time = GetTime(), id = F.Integer(other, 1, MAX) and other or nil, quantity = quantity, ignored = true }
        Schedule(FLUSH_DELAY)
        return nil
    end
    B.pending[#B.pending + 1] = { time = GetTime(), id = id, quantity = quantity }
    Schedule(FLUSH_DELAY)
    -- a list's material that was just bought: its depth is looked at again (the bags lag, so the units bought count as gained, Shopping.lua)
    local active = F.activeCaps and F.activeCaps[id]
    if active then
        active.won = (active.won or 0) + quantity
        if F.OnCommoditySearch then F.OnCommoditySearch(id) end
    end
    return true
end

---------------------------------------------------------------------------
-- Gear. Gear is not a commodity: it
-- is bought one auction at a time with C_AuctionHouse.PlaceBid(auctionID, amount) (HasRestrictions: an addon cannot call it, but can
-- watch it with hooksecurefunc), and AUCTION_HOUSE_PURCHASE_COMPLETED(auctionID) says it went through (both declared in the client's
-- AuctionHouseDocumentation, FOR-0194; not yet seen on Forever). The item is read from C_AuctionHouse.GetAuctionInfoByID(auctionID)
-- (AuctionInfo.itemKey.itemID) when the bid is placed. What was paid is saved in the same F.db.bought as a material, so
-- B.Average(itemID) is what the character really paid per piece; the luck window's Enchanting tab uses it as what a disenchanted
-- piece cost.
---------------------------------------------------------------------------

B.bids = {}          -- [auctionID] = { id, amount }: bids placed, until the purchase is reported
B.gearSeen, B.gearRecorded = 0, 0   -- for /dpp status

function B.OnBid(auctionID, amount)
    if not (F.Integer(auctionID, 1, MAX) and F.Number(amount) and amount > 0) then return end
    B.gearSeen = B.gearSeen + 1
    local api = _G.C_AuctionHouse
    local info = F.Has(api, "GetAuctionInfoByID") and api.GetAuctionInfoByID(auctionID) or nil
    local id = F.Table(info) and F.Table(info.itemKey) and info.itemKey.itemID or nil
    if not F.Integer(id, 1, MAX) and F.Table(info) and F.String(info.itemLink) then id = tonumber(info.itemLink:match("|Hitem:(%d+)")) end
    if not F.Integer(id, 1, MAX) then return Skip("nobiditem") end
    B.bids[auctionID] = { id = id, amount = amount, time = GetTime() }
end

-- AUCTION_HOUSE_PURCHASE_COMPLETED(auctionID): the bid that was placed went through (a buyout): what was paid is the price of one.
function B.OnPurchaseCompleted(auctionID)
    local bid = B.bids[auctionID]
    if not bid then return nil end
    B.bids[auctionID] = nil
    B.Record(bid.id, 1, bid.amount)
    B.gearRecorded = B.gearRecorded + 1
    return bid.id
end

local bidsHooked = false
function B.HookBids()
    if bidsHooked then return true end
    local api = _G.C_AuctionHouse
    if not (F.Has(api, "PlaceBid") and type(hooksecurefunc) == "function") then return false end
    hooksecurefunc(api, "PlaceBid", function(auctionID, amount) B.OnBid(auctionID, amount) end)
    bidsHooked = true
    return true
end

-- /dpp paid [item link] 40s x3: adds purchases made before they were tracked (price of one, how many).
function B.Paid(link, copper, count)
    local id = F.String(link) and tonumber(link:match("|Hitem:(%d+)")) or nil
    if not (F.Integer(id, 1, MAX) and F.Number(copper) and copper > 0 and F.Integer(count, 1, 100000)) then return nil end
    B.Record(id, count, copper * count)
    return id
end

-- "40s", "1g 20s", "2g50s5c", "125" (silver by default is NOT assumed: a bare number is copper) -> copper, or nil.
function B.ParseMoney(text)
    if not F.String(text) then return nil end
    local total, found = 0, false
    for amount, unit in text:gmatch("(%d+)%s*([gsc])") do
        total = total + tonumber(amount) * (unit == "g" and 10000 or unit == "s" and 100 or 1)
        found = true
    end
    if found then return total end
    local bare = tonumber(text:match("^%s*(%d+)%s*$"))
    return bare
end

