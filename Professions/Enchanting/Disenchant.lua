-- Deffar Profession Profit: the Enchanting tab. Not recipes but a buy list: every weapon and armour piece in Auctionator's last
-- scan, ranked by what disenchanting it is worth against what it costs at the auction house.
--
-- The odds are Auctionator's own: it ships a Forever disenchant table (Source_Classic\Enchant, loaded for game type
-- camelot, Auctionator.toc 44) and its public API turns an item ID into the average value of its disenchant at today's
-- dust and essence prices, `Auctionator.API.v1.GetDisenchantPriceByItemID` (Source\API\v1\GetDisenchantPrice.lua).
-- Both were read from the installed addon, not run (FOR-0191). The items come from its price database,
-- `Auctionator.Database.db`: keys are the item ID, or "gr:<itemID>:<suffix>" for a random-suffix item, and `.m` is the
-- last seen lowest price (Source\Database\Mixin.lua, Source\Utilities\DBKeyFromLink.lua). That table is an internal, not
-- the stable API, so everything here is checked and the tab says so when a piece is missing.
--
-- value = Auctionator's disenchant value x (1 - the auction house cut): the dust is sold at the auction house. profit =
-- value - the item's price; the return is profit / price. The item must be learned-skill-eligible to disenchant: the
-- skill needed rises with item level and is not checked here.
local _, F = ...
local D = {}
F.Disenchant = D

-- Every item that pays is kept; of the ones that lose money only the best, up to this many rows in all. (Cutting by absolute profit
-- first hid the cheap items with a high return behind expensive ones with a tiny one.)
-- Items that cannot be disenchanted although they are weapons or armour of the right quality. Built in by name (lower case, the item's own name), and the
-- player can add more: `db.noDisenchant[itemID] = name`, with a Ctrl-click on a row or /dpp nodisenchant.
D.NEVER = { ["lesser magic wand"] = true, ["greater magic wand"] = true, ["lesser mystic wand"] = true, ["greater mystic wand"] = true }   -- the enchanter-made wands

function D.Blocked(itemID, name)
    if F.String(name) and D.NEVER[name:lower()] then return true end
    local saved = F.db and F.db.noDisenchant
    return type(saved) == "table" and saved[itemID] ~= nil
end

local MAX_ROWS = 2000
local GEAR = { [2] = true, [4] = true }   -- weapon and armour item classes (what Auctionator disenchants)
local GOOD, EPIC = 2, 4              -- item qualities that disenchant: uncommon, rare, epic

local function API()
    local auctionator = _G.Auctionator
    local api = type(auctionator) == "table" and type(auctionator.API) == "table" and auctionator.API.v1 or nil
    if type(api) == "table" and type(api.GetDisenchantPriceByItemID) == "function" then return api end
    return nil
end

local function PriceDatabase()
    local auctionator = _G.Auctionator
    local database = type(auctionator) == "table" and auctionator.Database or nil
    if type(database) == "table" and type(database.db) == "table" then return database end
    return nil
end

function D.Available()
    return API() ~= nil and PriceDatabase() ~= nil
end

-- The gear keys of the price database, and each item's disenchant value: both kept until a price changes
-- (F.OnAuctionPrice), since a window redraw happens often and the database holds thousands of keys.
local candidates
local values = {}

-- The finished list is kept too: turning a
-- page repaints the window, which used to rebuild every row from the database each time.
--
-- And it holds still while the player works: a search makes Auctionator save new prices, and rebuilding and re-sorting the list on each
-- of those moved and removed the rows under the pointer. Now a price change only updates the NUMBERS of the rows already in
-- the list, in place (D.revision counts these), at most every 2 s; the rows themselves, their order and which are shown change
-- only on a full rebuild (D.version counts those): the first time, when the Refresh button is pressed, or, while items were still
-- loading, until they have (Finish). Browsing, searching or scanning the auction house never rebuilds it; a price that makes a row lose money
-- takes it out at once (a losing item is never shown), and a price for an item that is not listed is counted for the "Refresh lists them" note.
local cache, dirty, stale = nil, false, false
local job = nil   -- the build in progress: { co, sliceStart, progress, discard } (declared here, above D.Invalidate that cancels it: a later `local` left Invalidate reading a global)
local builtAt, updatedAt = 0, -math.huge
D.version = 0                        -- counts full rebuilds: the window re-filters and re-sorts when it changes
D.revision = 0                       -- counts in-place updates of the numbers: the window redraws the cells
D.burst = 0                          -- price changes since the last quiet moment (a scan is thousands of them)
local MAX_LOAD_REBUILDS = 8

local function Clock()
    return type(GetTime) == "function" and GetTime() or 0
end

-- Which rows a price change touches: the price of a gear piece changes that row alone (its disenchant value does not depend on it); the price of an
-- Enchanting material (dust, essence, shard) changes what every row disenchants for, so it touches them all.
local changedKeys, changedAll = {}, false
local pendingRows, pendingAll = {}, false   -- what the window has not drawn yet: the rows changed, or everything

local function IsMaterial(id)
    if not F.Has(C_Item, "GetItemInfoInstant") then return false end
    local _, _, _, _, _, class, subclass = C_Item.GetItemInfoInstant(id)
    return class == 7 and subclass == 12
end

-- Items searched at the auction house and not found. Auctionator only writes a price when a search FINDS the item, so a sold one keeps its last price
-- forever; the search's own result is the one thing that says it is gone. `D.gone[dbKey]` keeps it out of the list until
-- Auctionator writes a price for that key again (a scan or a search that finds it).
-- It is saved (`db.gone[key] = { p = the price it had, t = when }`) so a reload does not bring it back, and it is let back only when
-- Auctionator writes a DIFFERENT price for the key (a new listing), not when the same old price is saved again. Entries older than a week are forgotten.
local GONE_DAYS = 1
local function Gone()
    local db = F.db
    if not db then return {} end
    if type(db.gone) ~= "table" then db.gone = {} end
    return db.gone
end
function D.IsGone(key)
    local entry = Gone()[key]
    if type(entry) ~= "table" then return false end
    if F.Now() - (F.Number(entry.t) and entry.t or 0) > GONE_DAYS * 86400 then Gone()[key] = nil; return false end
    return true
end
local goneRows = {}                      -- removed since the window last looked: it takes them out of its shown list

function D.TakeGone()
    local rows = goneRows
    goneRows = {}
    return rows
end

-- A full rebuild on the next redraw.
function D.Invalidate()
    if job then job.discard = true end
    candidates, values, cache, dirty, stale = nil, {}, nil, false, false
    changedKeys, changedAll, pendingRows, pendingAll = {}, false, {}, false
end

-- Auctionator saved the price of `key` (its price database key): the numbers of the rows it touches are refreshed on the next
-- redraw, the list itself is left alone.
function D.PricesChanged(key)
    stale = true
    D.burst = D.burst + 1
    local gone = type(key) == "string" and Gone()[key] or nil
    if type(gone) == "table" then
        -- a price Auctionator writes for a removed item means it has been seen again: it is listed again. The writes of the first seconds after the
        -- removal are the search that removed it finishing, not a new sighting (a DIFFERENT price always counts). Before this the same price
        -- never cleared it, so an item that came back at its old price stayed hidden for a week (Codex review, 2026-11-26).
        local database = PriceDatabase()
        local entry = database and database.db[key]
        local now = type(entry) == "table" and entry.m or nil
        if now ~= gone.p or F.Now() - (F.Number(gone.t) and gone.t or 0) >= 5 then Gone()[key] = nil end
    end
    local id = type(key) == "string" and tonumber(key:match("^(%d+)$")) or nil
    if type(key) ~= "string" then
        changedAll, values = true, {}                    -- (no key given: assume everything)
    elseif id and IsMaterial(id) then
        changedAll, values = true, {}
    else
        changedKeys[key] = true
        if cache and not cache.byKey[key] then D.unlisted = (D.unlisted or 0) + 1 end   -- (not in the list: only a Refresh can add it)
    end
end

-- What changed since the window last asked: { all = true } or { rows = { row, ... } }, then forgotten.
function D.TakeChange()
    local change = { all = pendingAll, rows = pendingRows }
    pendingRows, pendingAll = {}, false
    return change
end

function D.ItemsArrived()
    if cache and cache.info.loading > 0 and (cache.loads < MAX_LOAD_REBUILDS or cache.progressed) then dirty = true end
end

-- Auctionator keeps a price until a newer one replaces it, so an item sold or expired long ago stays in its database with its old
-- price (observed 2026-11-25: items last seen 11 days before came back after every reload). A price last seen more than
-- MAX_AGE scan days ago, or with no day on record (the age cannot be told), is never used. The age is Auctionator's own GetPriceAge:
-- whole scan days, so 1 is "seen yesterday or today".
D.MAX_AGE = 1
function D.MaxAge()   -- the Max age setting, never above the day a price is trusted for
    return math.min(F.Integer(F.db and F.db.maxAge, 0, 99) and F.db.maxAge or 1, D.MAX_AGE)
end

-- The age of a price in scan days (Auctionator's GetPriceAge: today's scan day less the newest day of the item's history `h`), worked out
-- here without the table and the sort GetPriceAge builds for every call (50 000 calls were most of the time the list took to build).
-- `known` is false when the pieces it needs are not there (then GetPriceAge is asked). Auctionator.Constants.SCAN_DAY_0 is the day its own
-- GetScanDay counts from (Source\Database\Mixin.lua, read from the installed addon, FOR-0191).
local function FastAge(database, key)
    local entry = database.db[key]
    local history = type(entry) == "table" and entry.h or nil
    local constants = _G.Auctionator and _G.Auctionator.Constants
    local zero = type(constants) == "table" and constants.SCAN_DAY_0 or nil
    if type(history) ~= "table" or not F.Number(zero) or type(time) ~= "function" then return nil, false end
    local newest
    for day in pairs(history) do
        local number = tonumber(day)
        if number and (not newest or number > newest) then newest = number end
    end
    if not newest then return nil, true end   -- (no day on record)
    return math.floor((time() - zero) / 86400) - newest, true
end

-- Days since the price of `key` was last seen, nil when the database cannot say.
function D.Age(database, key)
    local age, known = FastAge(database, key)
    if known then return age end
    if F.Has(database, "GetPriceAge") then return database:GetPriceAge(key) end
    return nil
end

function D.TooOld(database, key)
    local age, known = FastAge(database, key)
    if not known then
        if not F.Has(database, "GetPriceAge") then return false end   -- (no way to tell: the list says so, FOR-0191)
        age = database:GetPriceAge(key)
    end
    return not F.Number(age) or age > D.MAX_AGE
end

-- The list is built in slices of a few milliseconds, one a frame, so opening the tab never freezes the game: the build is a coroutine
-- that hands control back when its share of the frame is spent (Tick). Without the game's clock or timers (the tests) it runs at once.
local SLICE_MS = 8
local function Tick(done, total, base, span)
    if not (job and job.sliced and coroutine.running() == job.co) then return end   -- (only inside the build's own coroutine)
    job.progress = base + span * (done / math.max(1, total))
    if debugprofilestop() - job.sliceStart >= SLICE_MS then coroutine.yield() end
end
local function Sliced()
    return type(debugprofilestop) == "function" and type(C_Timer) == "table" and type(C_Timer.After) == "function"
        and type(coroutine) == "table" and type(coroutine.create) == "function"
end

function D.Pending()
    return dirty or stale
end

-- The text of a random-suffix key's last part. Auctionator's Forever price database keeps a NUMBER there, an index into
-- `Auctionator.Utilities.SuffixLabels` ("of the Bear"; Data_Forever\Suffixes.lua, and Source\Variables\Main.lua converts the old
-- text keys to the index). Read from the installed addon, not run. An older database that still keeps the text, or a missing list,
-- gives the part unchanged.
function D.SuffixLabel(suffix)
    local index = tonumber(suffix)
    local utilities = _G.Auctionator and _G.Auctionator.Utilities
    local labels = type(utilities) == "table" and utilities.SuffixLabels or nil
    if index and type(labels) == "table" and type(labels[index]) == "string" then return labels[index] end
    return suffix
end

local function Candidates(database)
    if candidates then return candidates end
    local list = {}
    local instant = F.Has(C_Item, "GetItemInfoInstant")
    local classOf = {}   -- (the same item comes with several suffixes: asked once)
    local count, seen = 0, 0
    -- Auctionator on Forever files a random-suffix item under TWO keys, "gr:<id>:<suffix>" and the plain "<id>" (Source\Utilities\
    -- DBKeyFromLink.lua: callback({"gr:..", basicKey})). The plain one is only the last suffix seen, and no plain version of such an item
    -- exists ("Superior Gloves" has only suffixes): an id that has any suffix key is listed by those, never by the bare name.
    local suffixed = {}
    for key in pairs(database.db) do
        count = count + 1
        if type(key) == "string" then
            local text = key:match("^gr:(%d+):")
            if text then suffixed[tonumber(text)] = true end
        end
    end
    for key in pairs(database.db) do
        seen = seen + 1
        if seen % 512 == 0 then Tick(seen, count, 0, 0.4) end
        if type(key) == "string" then
            local id, suffix = tonumber(key), nil
            if not id then
                local text
                text, suffix = key:match("^gr:(%d+):(.+)$")
                id = tonumber(text)
            elseif suffixed[id] then
                id = nil   -- (the plain key of an item that has suffix keys)
            end
            if id then
                local class = classOf[id]
                if class == nil then
                    if instant then class = select(6, C_Item.GetItemInfoInstant(id)) end
                    classOf[id] = class == nil and false or class
                    if class == nil then class = false end
                end
                if class == false or GEAR[class] then list[#list + 1] = { key = key, id = id, suffix = suffix } end
            end
        end
    end
    candidates = list
    return list
end

-- The price of one result item for the odds: essences Auctionator combines count at its rate, as its own disenchant value does.
local function MakeUnit()
    local constants = _G.Auctionator and _G.Auctionator.Constants
    local mapping = type(constants) == "table" and constants.DisenchantingMatMapping or nil
    local memo = {}
    return function(id)
        local price = memo[id]
        if price == nil then
            price = F.AuctionPrice(id)
            local greater = type(mapping) == "table" and mapping[id] or nil
            if greater then
                local upper = F.AuctionPrice(greater)
                if price and upper and price * 3 > upper then price = math.floor(upper / 3) end
            end
            memo[id] = price or false
            price = memo[id]
        end
        return price or nil
    end
end

-- Sets a row's figures from today's price and disenchant value (a new row, or an update in place).
local function Apply(row, price, gross)
    local net = math.floor(gross * (1 - F.AH_CUT))
    local profit = net - price
    local ev, de = row.ev, row.de
    ev.cost, ev.value, ev.expected, ev.baseProfit, ev.profit, ev.sellEach = price, net, net, profit, profit, net
    ev.margin = price > 0 and profit / price or nil
    de.price, de.gross, de.net = price, gross, net
end

-- The average value of ONE disenchant of an item, in copper after the auction house's cut: the figure a recipe tab uses when it values
-- a crafted piece by disenchanting it. nil while the
-- item's data has not loaded (a status of its own, "loading"), 0 when it cannot be disenchanted (not weapon or armour of uncommon to
-- epic quality, blacklisted, or no bracket) or its results have no price.
function D.ValueOf(itemID)
    local meta = F.ItemMeta(itemID)
    if meta.class == nil or meta.quality == nil then return nil end
    if not (GEAR[meta.class] and meta.quality >= GOOD and meta.quality <= EPIC) or D.Blocked(itemID, meta.name) then return 0 end
    if F.Prices.TSMLoaded() and not F.Prices.AuctionatorLoaded() then   -- no Auctionator: TSM's own disenchant value (its "Destroy" price source), before the auction house cut
        local gross = F.Prices.DestroyValue(itemID)
        return gross and math.floor(gross * (1 - F.AH_CUT)) or 0
    end
    local bracket = D.Bracket(itemID)
    if not bracket then return nil end   -- (the link's item level may not be known yet)
    return math.floor(D.Gross(bracket, MakeUnit()) * (1 - F.AH_CUT))
end

-- Returns rows, info in the shape F.BuildRows gives for a recipe tab: each row has `ev` (the fields the columns read:
-- cost = the item's price, value = the disenchant value after the cut) and `de` (the figures behind it).
-- When a full scan of the auction house last STARTED (seconds since 1970), nil when nothing says. Two sources, the newer wins:
--  * Auctionator's own stamp in its account-wide saved variables (Auctionator.SavedState = AUCTIONATOR_SAVEDVARS, so every character
--    reads the same one): TimeOfLastReplicateScan / TimeOfLastGetAllScan (Source_ModernAH / Source_LegacyAH FullScan\Mixins\Frame.lua)
--    and TimeOfLastBrowseScan (IncrementalScan\Mixins\Frame.lua), set when the scan begins, not when it ends;
--  * this addon's own record, F.db.lastScan (DeffarProfessionProfitDB is account-wide too), written when Auctionator's scan-start
--    events are heard (D.ListenScans) and whenever the stamp above is newer. It is a clock time, so it keeps counting while no
--    character is logged in, and a scan made on one character is the same scan on every other (observed 2026-11-25: "Full scan
--    ready" an instant after a scan).
local function LastScan()
    local auctionator = _G.Auctionator
    local state = type(auctionator) == "table" and auctionator.SavedState or nil
    local newest = F.db and F.Number(F.db.lastScan) and F.db.lastScan > 0 and F.db.lastScan or nil
    if type(state) == "table" then
        for _, at in ipairs({ state.TimeOfLastReplicateScan or 0, state.TimeOfLastGetAllScan or 0, state.TimeOfLastBrowseScan or 0 }) do
            if F.Number(at) and at > 0 and (not newest or at > newest) then newest = at end
        end
    end
    if newest and F.db and F.db.lastScan ~= newest then F.db.lastScan = newest end
    return newest
end
D.LastScan = LastScan

-- Listens for the start of Auctionator's scans (the full scan and the incremental one) so the time is kept even when its own stamp
-- is not written. The event names are read from its tables, nothing is guessed; the tables are Auctionator.FullScan.Events and
-- Auctionator.IncrementalScan.Events (read from the installed addon, FOR-0191).
local scanListener = {}
function scanListener:ReceiveEvent()
    if F.db then F.db.lastScan = F.Now() end
    if F.UI and F.UI.IsShown() then F.UI.UpdateScanText() end
end
D.scanListener = scanListener   -- (tests)
local listeningScans = false
function D.ListenScans()
    if listeningScans then return true end
    local auctionator = _G.Auctionator
    local bus = type(auctionator) == "table" and auctionator.EventBus or nil
    if not (type(bus) == "table" and F.Has(bus, "Register")) then return false end
    local names = {}
    for _, group in ipairs({ "FullScan", "IncrementalScan" }) do
        local events = type(auctionator[group]) == "table" and auctionator[group].Events or nil
        if type(events) == "table" and F.String(events.ScanStart) then names[#names + 1] = events.ScanStart end
    end
    if #names == 0 then return false end
    bus:Register(scanListener, names)
    listeningScans = true
    return true
end

-- Seconds until Auctionator lets another full scan start: it needs 15 minutes since the last one began (modern client:
-- CanInitiate in Source_ModernAH\FullScan\Mixins\Frame.lua; the classic client's own GetAll limit is the same 15 minutes), 0 when
-- one can start now or no scan is on record.
local SCAN_WAIT = 15 * 60
function D.ScanCooldown()
    local at = LastScan()
    if not at then return 0 end
    return math.max(0, SCAN_WAIT - (F.Now() - at))
end

local function Build()
    local started = type(debugprofilestop) == "function" and debugprofilestop() or nil
    local info = { prof = "enchanting", proc = false, disenchant = true, rank = 0, source = "none", count = 0, missing = 0, loading = 0 }
    local api, database = API(), PriceDatabase()
    if not (api and database) then
        info.unavailable = true
        return {}, info
    end
    local rows = {}
    local unit = MakeUnit()
    local list = Candidates(database)
    local stats = { candidates = #list, noPrice = 0, notDisenchantable = 0, noValue = 0, positive = 0, losing = 0 }
    info.stats = stats
    local brackets, ranges = {}, {}   -- an item's bracket (once per item), and the brackets seen per quality (info.ranges)
    info.ranges = ranges
    for index, c in ipairs(list) do
        if index % 256 == 0 then Tick(index, #list, 0.4, 0.55) end
        local entry = database.db[c.key]
        local price = type(entry) == "table" and entry.m or nil
        if D.IsGone(c.key) then
            stats.gone = (stats.gone or 0) + 1
        elseif not (F.Number(price) and price > 0) then
            stats.noPrice = stats.noPrice + 1
        elseif D.TooOld(database, c.key) then
            stats.stale = (stats.stale or 0) + 1   -- (seen more than a day ago, or no day on record: never trusted)
        else
            local meta = F.ItemMeta(c.id)
            if meta.quality == nil or meta.class == nil or not meta.name then
                info.loading = info.loading + 1
            elseif not (GEAR[meta.class] and meta.quality >= GOOD and meta.quality <= EPIC) or D.Blocked(c.id, meta.name) then
                stats.notDisenchantable = stats.notDisenchantable + 1
            else
                -- the item level range it falls in, kept for the Level dropdown whatever its profit: the ranges of every item in the scan, not
                -- only of the ones that pay (the list holds only those)
                local bracket = brackets[c.id]
                if bracket == nil then bracket = D.Bracket(c.id) or false; brackets[c.id] = bracket end
                if bracket then
                    local byQuality = ranges[meta.quality]
                    if not byQuality then byQuality = {}; ranges[meta.quality] = byQuality end
                    byQuality[bracket[1] .. "-" .. bracket[2]] = bracket
                end
                local gross = values[c.id]
                if gross == nil then
                    if bracket then
                        gross = D.Gross(bracket, unit)
                    else   -- (no table of its own for it: Auctionator's own figure, when it has one)
                        local ok, value = pcall(api.GetDisenchantPriceByItemID, F.CALLER, c.id)
                        gross = (ok and F.Number(value)) and value or false
                    end
                    if gross == 0 then gross = false end
                    if gross then values[c.id] = gross end   -- (a missing value is not kept: the item data may only have been late, and it is looked up again next build)
                end
                if not (gross and gross > 0) then
                    stats.noValue = stats.noValue + 1
                else
                    local net = math.floor(gross * (1 - F.AH_CUT))
                    local profit = net - price
                    if profit <= 0 then
                        stats.losing = stats.losing + 1   -- (only counted: the list never shows an item that loses money, so it is not built)
                    else
                    stats.positive = stats.positive + 1
                    local name = c.suffix and (meta.name .. " " .. D.SuffixLabel(c.suffix)) or meta.name
                    local age = D.Age(database, c.key)   -- days since the price was last seen
                    rows[#rows + 1] = { id = c.key, itemID = c.id, name = name, item = meta, via = {},
                        vendorValue = (meta.sell and meta.sell > 0) and meta.sell or nil,
                        ev = { status = "ok", rank = 0, chance = 0, reagents = {}, missing = 0, complete = true, yield = 1,
                            cost = price, value = net, expected = net, baseProfit = profit, profit = profit,
                            margin = price > 0 and profit / price or nil, sellEach = net },
                        de = { key = c.key, price = price, gross = gross, net = net, searchName = name, age = age, level = D.Level(c.id) } }
                    end
                end
            end
        end
    end
    stats.listed = #rows + stats.losing   -- every item worked out, the ones that pay and the ones that do not
    table.sort(rows, function(a, b)
        if a.ev.profit ~= b.ev.profit then return a.ev.profit > b.ev.profit end
        return a.name < b.name
    end)
    info.count = #rows
    -- the odds of a single disenchant paying (only for the rows kept): essences the player can combine count at Auctionator's
    -- rate, as its own disenchant value does
    for index, row in ipairs(rows) do
        if index % 256 == 0 then Tick(index, #rows, 0.95, 0.05) end
        row.de.bracket = D.Bracket(row.itemID)   -- kept, so an update in place does not look it up again
        row.de.odds = row.de.bracket and D.ProfitChance(row.de.bracket, row.de.price, unit) or nil
    end
    -- how old the prices behind the list are (the oldest one shown)
    do
        local oldest
        for _, row in ipairs(rows) do
            local age = row.de.age
            if age and (not oldest or age > oldest) then oldest = age end
        end
        info.oldest = oldest
        -- and the freshest: 0 means some price was seen today (the scan did write prices)
        local newest
        for _, row in ipairs(rows) do
            local age = row.de.age
            if age and (not newest or age < newest) then newest = age end
        end
        info.newest = newest
    end
    info.keys, info.builtAt, info.scanAt = #list, F.Now(), LastScan()
    info.ms = started and (debugprofilestop() - started) or nil
    return rows, info
end

-- /dpp de: what the tab saw in Auctionator's data, to tell a bug from an auction house without bargains.
function D.Report()
    local lines = {}
    if not D.Available() then
        return { "Auctionator's price database or disenchant API is missing." }
    end
    D.Invalidate()   -- a fresh build, so the counts are today's
    local rows, info = D.BuildNow()
    local s = info.stats
    lines[#lines + 1] = string.format("price database: %d gear keys; %d without a price, %d not uncommon-or-better gear, %d with no disenchant value (dust prices unknown?), %d still loading; %d left out because their price is more than %d day(s) old.",
        s.candidates, s.noPrice, s.notDisenchantable, s.noValue, info.loading, s.stale or 0, D.MAX_AGE)
    lines[#lines + 1] = string.format("listed %d, of which %d with a profit above 0 (value after the %d%% cut minus the AH price).",
        s.listed, s.positive, math.floor(F.AH_CUT * 100 + 0.5))
    local function Show(title, list)
        for index = 1, math.min(3, #list) do
            local row = list[index]
            lines[#lines + 1] = string.format("%s %d: %s - price %s, disenchants for %s (%s after the cut), profit %s.", title, index,
                row.name, F.Money(row.de.price), F.Money(row.de.gross), F.Money(row.de.net), F.ProfitText(row.ev.profit))
        end
    end
    Show("best profit", rows)
    local byValue = {}
    for _, row in ipairs(rows) do byValue[#byValue + 1] = row end
    table.sort(byValue, function(a, b) return a.de.gross > b.de.gross end)
    Show("highest disenchant value", byValue)
    return lines
end

-- /dpp why <part of a name | item id>: for the items that match, every reason the Enchanting list does or does not hold them: the price and its
-- age, the "gone" mark, the item data, the rules of the list (gear, quality, blocked), what disenchanting is worth, and the screen's filters. Read-only:
-- it asks the game for nothing and changes nothing. Names are read from the item cache or the saved names, so an item whose data has never loaded
-- is found by its id only.
function D.Why(query)
    local lines = {}
    if not D.Available() then return { "Auctionator's price database or disenchant API is missing." } end
    query = type(query) == "string" and query:gsub("^%s+", ""):gsub("%s+$", "") or ""
    if query == "" then return { "usage: /dpp why <part of an item name or an item id>" } end
    local database = PriceDatabase()
    local wantedId = tonumber(query)
    local needle = query:lower()
    local function NameOf(id)
        local saved = F.db and type(F.db.items) == "table" and F.db.items[id]
        if type(saved) == "table" and F.String(saved.name) and saved.name ~= "" then return saved.name end
        local name = F.Has(C_Item, "GetItemInfo") and C_Item.GetItemInfo(id) or nil
        return F.String(name) and name or nil
    end
    local suffixed = {}
    for key in pairs(database.db) do
        if type(key) == "string" then
            local text = key:match("^gr:(%d+):")
            if text then suffixed[tonumber(text)] = true end
        end
    end
    local found = {}
    -- every gear key of the database, the bare key of a suffixed item too (the list's own candidates leave that one out)
    for key in pairs(database.db) do
        if type(key) == "string" then
            local id, suffix = tonumber(key), nil
            if not id then
                local text
                text, suffix = key:match("^gr:(%d+):(.+)$")
                id = tonumber(text)
            end
            if id and (not wantedId or id == wantedId) then
                local class = F.Has(C_Item, "GetItemInfoInstant") and select(6, C_Item.GetItemInfoInstant(id)) or nil
                if class == nil or GEAR[class] then
                    local base = NameOf(id)
                    local full = base and (suffix and (base .. " " .. D.SuffixLabel(suffix)) or base) or nil
                    if wantedId or (full and full:lower():find(needle, 1, true)) then
                        found[#found + 1] = { c = { key = key, id = id, suffix = suffix }, name = full or ("item " .. id) }
                    end
                end
            end
        end
    end
    table.sort(found, function(a, b) return a.name < b.name end)
    if #found == 0 then
        return { "no gear in Auctionator's price database matches \"" .. query .. "\" (a name is found only once the item's data has loaded: try its item id)." }
    end
    local api, unit = API(), MakeUnit()
    local db = F.db
    local need = (F.Integer(db.margin, 0, 999) and db.margin or 10) / 100
    local least = (F.Number(db.minProfitCopper) and db.minProfitCopper >= 0) and db.minProfitCopper or 100
    local minOdds = F.Integer(db.minOdds, 0, 100) and db.minOdds or 30
    for index, hit in ipairs(found) do
        if index > 6 then lines[#lines + 1] = "... and " .. (#found - 6) .. " more: name them more exactly."; break end
        local c = hit.c
        lines[#lines + 1] = hit.name .. " (" .. c.key .. ")"
        local function Say(text) lines[#lines + 1] = "  " .. text end
        local entry = database.db[c.key]
        local price = type(entry) == "table" and entry.m or nil
        local row = cache and cache.byKey[c.key] or nil
        Say(row and "in the list now." or "not in the list now.")
        if not c.suffix and suffixed[c.id] then
            Say("the bare key of an item that has suffix keys: never listed (it only holds the last suffix's price).")
        end
        if not (F.Number(price) and price > 0) then
            Say("no price.")
        else
            local age = D.Age(database, c.key)
            Say(string.format("price %s, %s%s.", F.Money(price), F.Number(age) and (age == 0 and "seen today" or (age .. " day(s) ago")) or "no day on record",
                D.TooOld(database, c.key) and ": TOO OLD, left out (older than " .. D.MAX_AGE .. " day)" or ""))
        end
        local gone = Gone()[c.key]
        if type(gone) == "table" then
            Say(string.format("marked GONE %s ago at price %s (a search of it found nothing at or under its cap); a new price clears it.",
                F.DurationText and F.DurationText(F.Now() - (gone.t or 0)) or "some time", gone.p and F.Money(gone.p) or "?"))
        end
        local meta = F.ItemMeta(c.id)
        if meta.quality == nil or meta.class == nil or not meta.name then
            Say("item data NOT loaded yet.")
        else
            local gear = GEAR[meta.class] and meta.quality >= GOOD and meta.quality <= EPIC
            Say(gear and "gear of uncommon to epic quality." or "not uncommon-to-epic weapon or armour: not listed.")
            if D.Blocked(c.id, meta.name) then Say("blocked: marked as not disenchantable.") end
        end
        local bracket = D.Bracket(c.id)
        local gross
        if bracket then gross = D.Gross(bracket, unit)
        else
            local ok, value = pcall(api.GetDisenchantPriceByItemID, F.CALLER, c.id)
            gross = (ok and F.Number(value)) and value or nil
        end
        if not (gross and gross > 0) then
            Say("no disenchant value" .. (bracket and "." or " (no bracket of the table for its item level, or the item's level is not known yet)."))
        elseif F.Number(price) and price > 0 then
            local net = math.floor(gross * (1 - F.AH_CUT))
            local profit = net - price
            local margin = profit / price
            Say(string.format("disenchants for %s (%s after the cut): profit %s (%d%%).", F.Money(gross), F.Money(net), F.ProfitText(profit), math.floor(margin * 100 + 0.5)))
            if profit <= 0 then
                Say("LOSES money: never listed.")
            else
                if margin < need then Say(string.format("hidden by Min return: %d%% < %d%%.", math.floor(margin * 100 + 0.5), math.floor(need * 100 + 0.5))) end
                if profit < least then Say("hidden by Min profit: " .. F.Money(profit) .. " < " .. F.Money(least) .. ".") end
                local odds = bracket and D.ProfitChance(bracket, price, unit) or nil
                if odds and odds < minOdds then Say(string.format("hidden by Min odds: %d%% < %d%%.", math.floor(odds + 0.5), minOdds)) end
            end
        end
    end
    return lines
end

-- Auctionator's own lines for what an item disenchants into ("  37.5% 1 Strange Dust"), nil when it has none to give.
function D.Breakdown(itemID)
    local auctionator = _G.Auctionator
    local enchant = type(auctionator) == "table" and auctionator.Enchant or nil
    if not (type(enchant) == "table" and type(enchant.GetDisenchantBreakdown) == "function" and F.Has(C_Item, "GetItemInfo")) then return nil end
    local data = { C_Item.GetItemInfo(itemID) }
    if not F.String(data[2]) then return nil end
    local ok, lines = pcall(enchant.GetDisenchantBreakdown, data[2], data)
    if ok and type(lines) == "table" and #lines > 0 then return lines end
    return nil
end

-- The numbers of the rows a price change touched, from today's prices (every row when a material's price changed); no row is
-- added, removed or moved. `byKey` is the cache's index of its rows by database key.
local function UpdateRows(rows, byKey)
    local api, database = API(), PriceDatabase()
    if not (api and database) then return end
    local unit = MakeUnit()
    local function Update(row, recompute)
        local entry = database.db[row.de.key]
        local price = type(entry) == "table" and entry.m or nil
        if F.Number(price) and price > 0 then
            local redo = recompute or row.de.stale == true   -- (a row whose price was gone is valued again from today's prices when it comes back, never from its old gross)
            row.de.stale = nil
            local gross = row.de.gross
            if redo then
                -- the value is worked out again from today's prices: when nothing has a price any more it is 0 (the row then reads as a loss), never the old figure
                local value
                if row.de.bracket then
                    value = D.Gross(row.de.bracket, unit)
                else
                    local ok, got = pcall(api.GetDisenchantPriceByItemID, F.CALLER, row.itemID)
                    value = (ok and F.Number(got)) and got or 0
                end
                gross = value > 0 and value or 0
            end
            Apply(row, price, gross)
            row.de.age = D.Age(database, row.de.key) or row.de.age
        else
            row.de.stale = true   -- (the item's price is gone: the row keeps its old figures on screen, and D.Search will not search on them)
        end
        row.de.odds = row.de.bracket and D.ProfitChance(row.de.bracket, row.de.price, unit) or nil
    end
    if changedAll then
        for _, row in ipairs(rows) do Update(row, true) end
        pendingAll = true
    else
        for key in pairs(changedKeys) do
            local row = byKey[key]
            if row then Update(row, false); pendingRows[#pendingRows + 1] = row end
        end
    end
    changedKeys, changedAll = {}, false
end

-- A finished build becomes the list the window shows.
local function Finish(rows, info)
    local loads = (cache and not D.requested) and (cache.loads + 1) or 0   -- rebuilds made because items were still loading (a Refresh starts again)
    D.requested = false
    -- Items that were still loading when the list was built are in it as nothing: while more of them arrive from one build to the next the
    -- rebuilds go on (the list fills in by itself), and with no progress they stop after MAX_LOAD_REBUILDS.
    local before = cache and cache.info and cache.info.loading or nil
    local progressed = before == nil or (info.loading or 0) < before
    local byKey = {}
    for _, row in ipairs(rows) do byKey[row.de.key] = row end
    cache = { rows = rows, info = info, loads = loads, byKey = byKey, progressed = progressed }
    changedKeys, changedAll, pendingRows, pendingAll = {}, false, {}, true   -- (a fresh list: the window draws all of it)
    -- (still loading items: another build follows by itself, see Step)
    dirty = (info.loading or 0) > 0 and (loads < MAX_LOAD_REBUILDS or progressed)
    stale, builtAt, updatedAt = false, Clock(), -math.huge   -- (the first update after a build is not made to wait)
    D.unlisted = 0
    D.version = D.version + 1
    D.revision = D.revision + 1
    local callback = D.afterBuild
    D.afterBuild = nil
    if callback then callback(info) end
end

local function Step()
    if not job then return end
    job.sliceStart = debugprofilestop()
    local ok, rows, info = coroutine.resume(job.co)
    if not ok then
        job = nil
        F.Print("could not build the Enchanting list: " .. tostring(rows))
        return
    end
    if coroutine.status(job.co) == "dead" then
        local done = job
        job = nil
        if done.discard or info.unavailable then   -- (a fresh list was asked for meanwhile, or Auctionator went away: not kept)
            if F.UI and F.UI.IsShown() then F.UI.Refresh() end
            return
        end
        Finish(rows, info)
        if F.UI and F.UI.IsShown() then F.UI.Refresh() end
        if dirty and type(C_Timer) == "table" then   -- items were still loading: the next build, once some have arrived
            C_Timer.After(2.2, function() if dirty and F.UI and F.UI.IsShown() then F.UI.Refresh() end end)
        end
    else
        if F.UI and F.UI.Progress then F.UI.Progress(job.progress) end
        C_Timer.After(0, Step)
    end
end

-- The list while it is being built: nothing to show yet, and how far the build is.
local function BuildingInfo()
    return { prof = "enchanting", proc = false, disenchant = true, rank = 0, source = "none", count = 0, missing = 0, loading = 0,
        building = true, progress = job and job.progress or 0 }
end

function D.Rows()
    D.ListenScans()   -- (Auctionator may have loaded since the last try)
    if cache and not (dirty and Clock() - builtAt >= 2) then
        if stale and Clock() - updatedAt >= 2 then
            UpdateRows(cache.rows, cache.byKey)
            stale, updatedAt = false, Clock()
            D.revision = D.revision + 1
        end
        return cache.rows, cache.info
    end
    if not Sliced() then   -- no clock or timers (the tests): built at once
        local rows, info = Build()
        if info.unavailable then return rows, info end   -- (not kept: Auctionator may load later)
        Finish(rows, info)
        return rows, info
    end
    if not (API() and PriceDatabase()) then return Build() end   -- (nothing to wait for: it says Auctionator is missing)
    if not job then
        job = { sliced = true, progress = 0 }
        job.co = coroutine.create(function() return Build() end)
        Step()
        if cache then return cache.rows, cache.info end   -- (a quick build finished in its first slice)
    end
    -- the list already shown stays until the new one is ready; with none yet, the window says how far the build is
    if cache then return cache.rows, cache.info end
    return {}, BuildingInfo()
end

-- Asks for a fresh list: the one shown stays until the new one is built (Refresh).
function D.Refresh(callback)
    D.afterBuild = callback   -- (run once when the new list is ready)
    D.requested = true        -- (the build count for items still loading starts again)
    if job then job.discard = true end
    candidates, values = nil, {}
    dirty, builtAt = true, -math.huge
    D.unlisted = 0
end

function D.Building() return job ~= nil end

-- A build made at once (/dpp de): the counts are wanted now, a few frames of waiting would not do.
function D.BuildNow()
    local rows, info = Build()
    if not info.unavailable then Finish(rows, info) end
    return rows, info
end

-- What an item disenchants into, from Auctionator's own table (Auctionator.Constants.DisenchantingProbability[class][quality],
-- a list of brackets { lowest item level, highest, then triples: percent, quantity, itemID }, the same lookup its
-- Atr_FindDEentry does; an internal, FOR-0191): { { id, chance (percent), average (items per disenchant) }, ... } with
-- every outcome of one item added together (low / high: the fewest and most items when it drops; average: items per
-- disenchant over all disenchants, so chance x quantity), the most valuable first. nil when the table, the item or its level is not
-- available.
-- Corrections to Auctionator's table, from Wowhead Forever (FOR-0193). Same shape as its brackets: { lowest item level, highest,
-- then triples of percent, quantity, itemID }, one triple per possible result of a single disenchant. Checked before its table.
--   Epic weapons and armour, item level 56 to 85: 80% one Nexus Crystal, 20% two to four Large Brilliant Shards (an equal third
--   each). Auctionator has 100% Nexus Crystal; Wowhead's recorded disenchants of "Lifestone" (item level 56, epic) are 22 of 28
--   Nexus Crystal and 6 of 28 Large Brilliant Shard (quantity 2-4 shown on its icon), and its Disenchant page has epics 56-83 giving
--   Large Brilliant Shard 21% and 56-85 Nexus Crystal 84%. Wowhead's pages say these counts are from Classic Era; the same rule is
--   assumed up to item level 85, which is UNVERIFIED above 56.
local NEXUS, LARGE_BRILLIANT = 20725, 14344
local EPIC_56_85 = { 56, 85, 80, 1, NEXUS, 20 / 3, 2, LARGE_BRILLIANT, 20 / 3, 3, LARGE_BRILLIANT, 20 / 3, 4, LARGE_BRILLIANT }
D.OVERRIDES = { [2] = { [4] = { EPIC_56_85 } }, [4] = { [4] = { EPIC_56_85 } } }   -- [item class][quality] = brackets

-- The bracket of Auctionator's table an item falls in (its class, quality and item level): { low, high, then triples of
-- percent, quantity, itemID }, nil when the table, the item or its level is not available. Each triple is one possible
-- result of a single disenchant and the triples add up to 100%.
-- The item level of an item (the one the table's brackets are looked up by), nil while its data has not loaded.
function D.Level(itemID)
    if not F.Has(C_Item, "GetItemInfo") then return nil end
    local link = select(2, C_Item.GetItemInfo(itemID))
    if not F.String(link) then return nil end
    local levelOf = C_Item.GetDetailedItemLevelInfo or _G.GetDetailedItemLevelInfo
    local level = type(levelOf) == "function" and levelOf(link) or nil
    return F.Number(level) and level or nil
end

function D.Bracket(itemID)
    local auctionator = _G.Auctionator
    local constants = type(auctionator) == "table" and auctionator.Constants or nil
    local table_ = type(constants) == "table" and constants.DisenchantingProbability or nil
    if not F.Has(C_Item, "GetItemInfo") then return nil end
    local data = { C_Item.GetItemInfo(itemID) }
    local link, quality, class = data[2], data[3], data[12]
    if not (F.String(link) and F.Integer(quality, 0, 10) and F.Integer(class, 0, 100)) then return nil end
    local levelOf = C_Item.GetDetailedItemLevelInfo or _G.GetDetailedItemLevelInfo
    local level = type(levelOf) == "function" and levelOf(link) or nil
    if not F.Number(level) then return nil end
    local keys = type(constants) == "table" and constants.DisenchantingProbabilityKeys or nil
    local low, high = keys and keys.LOW or 1, keys and keys.HIGH or 2
    local function Find(brackets)
        if type(brackets) ~= "table" then return nil end
        for _, entry in pairs(brackets) do
            if type(entry) == "table" and F.Number(entry[low]) and F.Number(entry[high]) and level >= entry[low] and level <= entry[high] then
                return entry
            end
        end
        return nil
    end
    local mine = D.OVERRIDES[class]
    local entry = Find(mine and mine[quality])
    if entry then return entry end
    if type(table_) ~= "table" then return nil end
    return type(table_[class]) == "table" and Find(table_[class][quality]) or nil
end

-- What one disenchant of a bracket is worth on average, in copper: the sum of chance x quantity x unit price over its results
-- (the same sum as Auctionator's own, `Atr_CalcDisenchantPrice`, but over the bracket above, so a correction applies).
-- `unit(itemID)` is the price of one result (nil: none, worth nothing).
function D.Gross(entry, unit)
    local total = 0
    for x = 3, #entry, 3 do
        local percent, quantity, id = entry[x], entry[x + 1], entry[x + 2]
        if F.Number(percent) and F.Number(quantity) and F.Integer(id, 1, 2147483647) then
            local each = unit(id)
            if each then total = total + percent * quantity * each end
        end
    end
    return math.floor(total / 100)
end

-- The chance, in percent, that ONE disenchant of an item bought at `price` brings in more than that after the auction
-- house's cut. Each triple of
-- the bracket is one outcome with its own value (quantity x the unit price x (1 - cut)); the chances of the outcomes that beat
-- the price are added. `unit(itemID)` is the unit price (nil: none, that outcome counts as worth nothing).
function D.ProfitChance(entry, price, unit)
    local chance = 0
    for x = 3, #entry, 3 do
        local percent, quantity, id = entry[x], entry[x + 1], entry[x + 2]
        if F.Number(percent) and F.Number(quantity) and F.Integer(id, 1, 2147483647) then
            local each = unit(id)
            if each and math.floor(quantity * each * (1 - F.AH_CUT)) > price then chance = chance + percent end
        end
    end
    return chance
end

function D.Outcomes(itemID)
    local entry = D.Bracket(itemID)
    if entry then
        do
            local byItem, list = {}, {}
            for x = 3, #entry, 3 do
                local percent, quantity, id = entry[x], entry[x + 1], entry[x + 2]
                if F.Number(percent) and F.Number(quantity) and F.Integer(id, 1, 2147483647) and percent > 0 then
                    local out = byItem[id]
                    if not out then out = { id = id, chance = 0, average = 0, low = quantity, high = quantity }; byItem[id] = out; list[#list + 1] = out end
                    out.chance = out.chance + percent
                    out.average = out.average + percent * quantity / 100   -- per disenchant, the misses counted: chance x quantity
                    if quantity < out.low then out.low = quantity end
                    if quantity > out.high then out.high = quantity end
                end
            end
            for _, out in ipairs(list) do out.price = F.AuctionPrice(out.id) end
            table.sort(list, function(a, b)
                local x, y = a.average * (a.price or 0), b.average * (b.price or 0)
                if x ~= y then return x > y end
                return a.id < b.id
            end)
            return list
        end
    end
    return nil
end

local function IconText(icon, size)
    if icon == nil then return "" end
    return "|T" .. tostring(icon) .. ":" .. size .. "|t "
end

-- The highest price worth paying for a row's item at the Margin set (what [A] searches with): its price after the cut over (1 + margin).
function D.Cap(de)
    local margin = F.Integer(F.db.margin, 0, 999) and F.db.margin or 10
    return math.floor(de.net / (1 + margin / 100)), margin
end

-- What an item disenchants into, one line per result in the shared look (Style.lua): "[icon] Name" and, on the right, the chance
-- and how many come when it does. With `worth` (the Profit tooltip) what that is worth when it drops follows: "= 1s - 2s (50c each)".
function D.TipOutcomes(tip, itemID, worth)
    local outcomes = D.Outcomes(itemID)
    if not outcomes then return end
    local St = F.Style
    local names = _G.Auctionator and _G.Auctionator.Constants and _G.Auctionator.Constants.DisenchantingItemName
    tip:AddLine(" ")
    tip:AddLine("Disenchants into", St.DIM[1], St.DIM[2], St.DIM[3])
    for _, out in ipairs(outcomes) do
        local meta = F.ItemMeta(out.id)
        local label
        if meta.name then
            label = St.ItemLabel(out.id)
        else
            label = IconText(meta.icon, 14) .. ((type(names) == "table" and names[out.id]) or ("Item " .. out.id))
        end
        local quantity = out.low == out.high and tostring(out.low) or (out.low .. "-" .. out.high)
        local right = St.Percent((string.format("%.1f", out.chance):gsub("%.0$", "")) .. "%") .. St.Grey(" x") .. St.Paint(St.SAGE, quantity)
        if worth then
            if out.price then
                local sum = F.Money(out.low * out.price)
                if out.high ~= out.low then sum = sum .. St.Grey(" - ") .. F.Money(out.high * out.price) end
                right = right .. St.Grey(" = ") .. sum .. St.Grey(" (") .. F.Money(out.price) .. St.Grey(" each)")
            else
                right = right .. St.Grey(" = no price")
            end
        end
        tip:AddDoubleLine(label, right, 1, 1, 1, 1, 1, 1)
    end
end

-- The row tooltip over the item name (tip is the collector UI.lua's NewTip returns): short facts, in the shared look.
function D.TipLines(tip, d)
    local St = F.Style
    local de = d.de
    tip:AddLine("Click: search it at the auction house.", 0.5, 0.8, 1)
    tip:AddLine("Shift-click: the highest price to pay.", 0.5, 0.8, 1)
    tip:AddLine("Ctrl-click: it cannot be disenchanted, hide it.", 0.5, 0.8, 1)
    local database = PriceDatabase()
    local age = database and F.Has(database, "GetPriceAge") and database:GetPriceAge(de.key) or nil
    St.Line(tip, "AH price", F.Money(de.price) .. ((age and age >= 1) and St.Grey(string.format(" (%d d old)", math.floor(age))) or ""))
    if d.vendorValue then St.Line(tip, "Vendor sell price", F.Money(d.vendorValue)) end
    D.TipOutcomes(tip, d.itemID, false)
end

-- The tooltip over the Profit / Return cell: how the profit is worked out.
function D.ProfitLines(tip, d)
    local St = F.Style
    local de, ev = d.de, d.ev
    St.Line(tip, "AH price (to buy)", F.Money(de.price))
    St.Line(tip, "Disenchants for (average)", F.Money(de.gross))
    St.Line(tip, string.format("After the %d%% AH cut", math.floor(F.AH_CUT * 100 + 0.5)), F.Money(de.net))
    St.Line(tip, "Profit", St.Signed(ev.profit))
    if ev.margin then St.Line(tip, "Return", St.Percent(string.format("%.0f%%", ev.margin * 100))) end
    if de.odds then St.Line(tip, "Chance one disenchant pays", St.Percent(math.floor(de.odds + 0.5) .. "%")) end
    local cap, margin = D.Cap(de)
    if cap >= 1 then St.Line(tip, St.Grey("Highest price to pay (") .. St.Percent(margin .. "%") .. St.Grey(")"), F.Money(cap)) end
    D.TipOutcomes(tip, d.itemID, true)
end

-- Makes the Auctionator list "Profession Profit - Disenchant" with this one item, at the highest price that still leaves the
-- margin on cost (/dpp margin, default 10%), and searches it when the auction house is open (as the [A] button does).
function D.Search(row)
    local api = F.ShoppingAPI and F.ShoppingAPI()
    if not api then
        F.Print("Auctionator is not loaded, or is too old to take shopping lists.")
        return nil
    end
    local de = row.de
    if de.stale then
        F.Print(row.name .. " has no price on record any more: refresh the list first.")
        return nil
    end
    local cap, margin = D.Cap(de)
    if cap < 1 then
        F.Print(row.name .. " is not worth buying at any price with a " .. margin .. "% margin.")
        return nil
    end
    local listName = "Profession Profit - Disenchant"
    local auto = F.db.autoSearch ~= false
    if auto then F.ShowShoppingTab() end
    D.Listen()
    D.searching = { key = de.key, itemID = row.itemID, name = de.searchName, time = Clock() }   -- what the search finds (or not) is read in `listener` above
    F.ClearOldLists(listName)   -- one list at a time, whichever tab made the earlier ones
    local ok, problem = pcall(api.CreateShoppingList, F.CALLER, listName, { F.SearchString(api, de.searchName, 1, cap) })
    if not ok then
        F.Print("Auctionator did not accept the list: " .. tostring(problem))
        return nil
    end
    if auto then F.SearchShoppingList(listName) end
    F.Print(string.format("%s: %s up to %s (disenchants for about %s after the AH cut; today's price %s).",
        listName, row.name, F.Money(cap), F.Money(de.net), F.Money(de.price)))
    return cap
end

-- Takes a row out of the list (it was searched for and is not there).
function D.Remove(key)
    local database = PriceDatabase()
    local entry = database and database.db[key]
    Gone()[key] = { p = type(entry) == "table" and entry.m or nil, t = F.Now() }
    if not cache then return end
    for index, row in ipairs(cache.rows) do
        if row.de.key == key then
            table.remove(cache.rows, index)
            cache.byKey[key] = nil
            cache.info.count = math.max(0, cache.info.count - 1)
            goneRows[#goneRows + 1] = row
            D.revision = D.revision + 1
            return
        end
    end
end

-- Auctionator's shopping search events (its event bus, an internal: FOR-0187; everything is checked). When the search this addon
-- just made for an item ends and its results do not hold the item, it is gone, or at least not at a price that still pays (the
-- search carries the highest price worth paying), so it leaves the list.
--
-- Only the end of OUR search counts. Starting a search first stops the one running (Source\Tabs\Shopping\Mixins\Main.lua DoSearch -> AbortSearch), which
-- announces ITS end, with whatever it had, just before ours starts: so the search is only watched from the start event that carries
-- our term, a later start of another search cancels the watch, and the results must be seen not to hold the item (a placeholder
-- entry for "no results", item 1217, does not count as holding it).
local listener = {}

local function SearchEvents()
    local auctionator = _G.Auctionator
    local tab = type(auctionator) == "table" and type(auctionator.Shopping) == "table" and auctionator.Shopping.Tab or nil
    local events = type(tab) == "table" and tab.Events or nil
    if type(events) == "table" and F.String(events.SearchStart) and F.String(events.SearchEnd) then return events end
    return nil
end

-- Whether a search's results hold anything real (true when they cannot be read). The search is for one exact item name, so ANY
-- entry that is not the placeholder Auctionator adds for "no results" (item 1217, `noneAvailable`, quantity 0) means the item is
-- there: judging by the item ID alone removed items still on the auction house.
local function HoldsItem(results, itemID)
    if type(results) ~= "table" then return true end
    for _, entry in ipairs(results) do
        if type(entry) == "table" and not entry.noneAvailable then
            local id = type(entry.itemKey) == "table" and entry.itemKey.itemID or nil
            local text = F.String(entry.itemString) and entry.itemString or nil
            local placeholder = id == 1217 or (text ~= nil and text:find("^item:1217[ :]") ~= nil)
            local empty = F.Number(entry.totalQuantity) and entry.totalQuantity <= 0
            if not placeholder and not empty then return true end
        end
    end
    return false
end
D.HoldsItem = HoldsItem   -- (tests)

local function TermsInclude(terms, name)
    if type(terms) ~= "table" or not F.String(name) then return false end
    for _, term in ipairs(terms) do
        if F.String(term) and term:find(name, 1, true) then return true end
    end
    return false
end

-- A search that is ABORTED announces its end too, with whatever it had loaded so far (Auctionator Source\Search\Mixins\MultiSearchMixin.lua
-- AbortSearch calls the completion callback), and with the default setting (no entry for terms without results) that is an empty list
-- exactly like a search that really found nothing. Auctionator aborts a search when the player leaves it: collapsing the list, opening
-- the buy screen for a result, switching tab or closing the house, pressing Search again (Source\Tabs\Shopping\Mixins\Main.lua StopSearch).
-- Leaving the page while it was still loading made items with dozens of listings disappear from the list (observed 2026-11-24).
-- So the abort is wrapped on the shopping tab's search provider (the global frame AuctionatorShoppingFrame, FOR-0187): an end that
-- arrives while an abort is running is not an answer. Without that frame the old behaviour stays and /dpp status says so.
local aborting = false
function D.GuardAborts()
    local frame = _G.AuctionatorShoppingFrame
    local provider = type(frame) == "table" and frame.SearchProvider or nil
    if type(provider) ~= "table" or type(provider.AbortSearch) ~= "function" then return D.abortGuard == true end
    if provider.dppGuarded then D.abortGuard = true; return true end
    local original = provider.AbortSearch
    provider.AbortSearch = function(self, ...)
        local was = aborting
        aborting = true
        local result = original(self, ...)   -- (the end event is fired from inside this call)
        aborting = was
        return result
    end
    provider.dppGuarded = true
    D.abortGuard = true
    return true
end

local removal   -- { key } of an item whose search ended with nothing real, waiting a moment to be sure the search was not stopped for a new one

function listener:ReceiveEvent(eventName, data)
    local events = SearchEvents()
    if not events then return end
    if aborting and eventName == events.SearchEnd then return end   -- the end of a search the player left: it says nothing about the item
    local search = D.searching
    if search and Clock() - search.time > 120 then D.searching = nil; search = nil end
    if eventName == events.SearchStart then
        -- a search starting after an "end" with nothing: that end was the old search being stopped for this one. Judge by this search instead.
        removal = nil
        if not search then return end
        if not search.started then
            if TermsInclude(data, search.name) then search.started = true end   -- ours has begun
        elseif not TermsInclude(data, search.name) then
            D.searching = nil   -- another search began while ours was running: ours was cut short
        end
        return
    end
    if not (search and search.started) then return end   -- the end of an earlier search, stopped by ours
    if HoldsItem(data, search.itemID) then
        D.searching, removal = nil, nil
        return
    end
    -- nothing real: wait a moment, and only if no new search starts meanwhile is the item gone
    local mine = { key = search.key }
    removal = mine
    local function Confirm()
        if removal ~= mine then return end   -- a search started since: it decides
        removal = nil
        if D.searching == search then D.searching = nil end
        D.Remove(mine.key)
        if F.UI and F.UI.IsShown() then F.UI.Refresh() end
    end
    if type(C_Timer) == "table" and type(C_Timer.After) == "function" then C_Timer.After(0.6, Confirm) else Confirm() end
end

local listening = false
function D.Listen()
    D.GuardAborts()
    if listening then return true end
    local auctionator = _G.Auctionator
    local bus = type(auctionator) == "table" and auctionator.EventBus or nil
    local events = SearchEvents()
    if not (type(bus) == "table" and F.Has(bus, "Register") and events) then return false end
    bus:Register(listener, { events.SearchStart, events.SearchEnd })
    listening = true
    return true
end
D.listener = listener   -- (tests)

-- Adds an item to the player's list of things that cannot be disenchanted, taking it (every price of it) out of the list at once.
function D.Block(itemID, name)
    if not (F.db and F.Integer(itemID, 1, 2147483647)) then return false end
    if type(F.db.noDisenchant) ~= "table" then F.db.noDisenchant = {} end
    F.db.noDisenchant[itemID] = F.String(name) and name or (F.ItemMeta(itemID).name or true)
    if cache then
        for index = #cache.rows, 1, -1 do
            local row = cache.rows[index]
            if row.itemID == itemID then
                table.remove(cache.rows, index)
                cache.byKey[row.de.key] = nil
                cache.info.count = math.max(0, cache.info.count - 1)
                goneRows[#goneRows + 1] = row
            end
        end
        D.revision = D.revision + 1
    end
    if F.UI and F.UI.IsShown() then F.UI.Refresh() end
    return true
end

function D.Unblock(itemID)
    if F.db and type(F.db.noDisenchant) == "table" and F.db.noDisenchant[itemID] ~= nil then
        F.db.noDisenchant[itemID] = nil
        D.Invalidate()   -- the item is back on the next draw
        return true
    end
    return false
end

