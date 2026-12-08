-- Deffar Profession Profit: the camp tier of a recipe, for the settings window's "Show T1 / T2 / T3 recipes".
-- Forever's camp features come in three tiers per profession; a recipe that needs a work station placed at a camp is as high a tier as the
-- station (Wowhead's "Camping Overview in Forever" guide, 2026-11-26: Alchemy Laboratory, Master Forge, Arcane Forge, Anarchist's Workbench, ... are
-- Tier 3; Fermenter, Greenhouse, Tanning Rack, ... Tier 2). The Iron Oven is "Tier 4" in that guide's Cooking table (Cooking has the campfire kits
-- as its tiers 1-3) and is counted as T3 here, the highest. A recipe with no station, or a basic one (a cooking fire, an Anvil), is T1.
-- A station this table does not know stays T1 (the recipe is never hidden by a guess) and is remembered in db.stationsSeen for /dpp status.
-- The requirements are read from C_TradeSkillUI.GetRecipeRequirements (names, FOR-0198) for EVERY recipe the open profession window lists,
-- learned or not, and kept account-wide in db.recipeTier[recipeID] = 1, 2 or 3 (a recipe never seen is T1).
local _, F = ...
local S = {}
F.Stations = S

-- station name (lower case) -> tier. One line per station; a station that is wrong is a one-line change.
S.TIER = {
    ["cooking fire"] = 1, ["anvil"] = 1, ["forge"] = 1, ["campfire"] = 1,
    ["fermenter"] = 2, ["arcane salvager"] = 2, ["greenhouse"] = 2, ["tanning rack"] = 2, ["rock garden"] = 2,
    ["spinning wheel"] = 2, ["toxin study"] = 2, ["fishing rack"] = 2,
    ["alchemy lab"] = 3, ["alchemy laboratory"] = 3, ["master forge"] = 3, ["arcane forge"] = 3, ["anarchist's workbench"] = 3, ["seed hybridizer"] = 3,
    ["sewing machine"] = 3, ["plague doctor's lab"] = 3, ["molten foundry"] = 3, ["trapper's workbench"] = 3, ["loom"] = 3, ["plague doctor's laboratory"] = 3,
    ["fishing hut"] = 3, ["iron oven"] = 3,
}

-- The tier of one station name: the table's answer, else (a shortened or lengthened name) the highest tier of a table name that starts with it
-- or that it starts with (at least 4 letters), else nil.
local function TierOfName(name)
    local lower = name:lower()
    local exact = S.TIER[lower]
    if exact then return exact end
    if #lower < 4 then return nil end
    local best
    for key, tier in pairs(S.TIER) do
        if #key >= 4 and (key:sub(1, #lower) == lower or lower:sub(1, #key) == key) and (best == nil or tier > best) then best = tier end
    end
    return best
end
S.TierOfName = TierOfName

-- Whether a recipe is the craft of a camp station itself (a Campfire, a Journeyman Campfire, an Iron Oven, an Anvil: what the settings window's "Hide camp
-- crafts" leaves out). The catalog's blueprint recipes (the row's `blueprint`), and any recipe named like a station in S.TIER, or ending in one ("Journeyman
-- Campfire"; at least 5 letters, so a short word does not catch a food).
function S.IsCraft(row)
    if row.blueprint then return true end
    local name = tostring(row.name or (row.recipe and row.recipe.name) or ""):lower()
    if S.TIER[name] then return true end
    for station in pairs(S.TIER) do
        if #station >= 5 and #name > #station and name:sub(-#station - 1) == " " .. station then return true end
    end
    return false
end

-- The requirement names of a recipe now ({} when the client gives none).
local function Names(api, recipeID)
    local names = {}
    local requirements = api.GetRecipeRequirements(recipeID)
    for _, requirement in ipairs(type(requirements) == "table" and requirements or {}) do
        if type(requirement) == "table" and F.String(requirement.name) then names[#names + 1] = requirement.name end
    end
    return names
end

-- The tier (1, 2 or 3) a list of station names makes a recipe: the highest known one; a name the table lacks is noted and counts as T1.
local function TierOfNames(names)
    local tier = 1
    local seen = F.db and F.db.stationsSeen
    for _, name in ipairs(names) do
        local known = TierOfName(name)
        if known and known > tier then tier = known end
        if F.Table(seen) and seen[name] == nil then seen[name] = known or 0 end   -- 0: not in the table
    end
    return tier
end

-- Reads every recipe the open profession window lists (learned or not) and keeps its tier in db.recipeTier. A tier never goes down: a list
-- that left out a station on one visit (not verified, FOR-0198) cannot lower it. Returns how many recipes were read, how many of them are
-- learned, how many list a requirement, and the names found ({ name = { count, sample } } plus the names in order); nil when the client cannot say.
function S.Scan()
    local api = _G.C_TradeSkillUI
    if not (F.Has(api, "GetAllRecipeIDs") and F.Has(api, "GetRecipeInfo") and F.Has(api, "GetRecipeRequirements")) then return nil end
    local ids = api.GetAllRecipeIDs()
    local kept = F.db and F.db.recipeTier
    if not (F.Table(ids) and F.Table(kept)) then return nil end
    local result = { read = 0, learned = 0, listed = 0, byName = {}, order = {} }
    for _, id in ipairs(ids) do
        if F.Integer(id, 1, 2147483647) then
            local info = api.GetRecipeInfo(id)
            local names = Names(api, id)
            result.read = result.read + 1
            if F.Table(info) and info.learned == true then result.learned = result.learned + 1 end
            if #names > 0 then result.listed = result.listed + 1 end
            local label = F.Table(info) and F.String(info.name) and info.name or tostring(id)
            for _, name in ipairs(names) do
                local entry = result.byName[name]
                if not entry then entry = { count = 0, sample = label }; result.byName[name] = entry; result.order[#result.order + 1] = name end
                entry.count = entry.count + 1
            end
            local tier = TierOfNames(names)
            if not F.Number(kept[id]) or tier > kept[id] then kept[id] = tier end   -- (a saved tier that is not a number is replaced)
            -- what the recipe needs, as the game names it (the Tier column's tooltip); a reading that lists less than an earlier one does not replace it
            if #names > 0 and tier >= kept[id] and F.Table(F.db.recipeNeeds) then F.db.recipeNeeds[id] = table.concat(names, ", ") end
        end
    end
    table.sort(result.order)
    return result
end

-- The tier (1, 2 or 3) of a recipe as read so far; a recipe never read is T1.
function S.Of(recipeID, db)
    db = db or F.db
    local tier = type(db) == "table" and type(db.recipeTier) == "table" and db.recipeTier[recipeID] or 1
    return (tier == 2 or tier == 3) and tier or 1
end

-- What a recipe needs as the game names it ("Alchemy Lab", "Cooking Fire, Iron Oven"); nil when it was read and needs nothing, or not read yet.
function S.Needs(recipeID)
    local needs = F.db and F.db.recipeNeeds
    return F.Table(needs) and F.String(needs[recipeID]) and needs[recipeID] or nil
end

-- Whether a profession window has listed the recipe yet (its tier was read).
function S.Read(recipeID)
    return F.db ~= nil and F.Table(F.db.recipeTier) and F.db.recipeTier[recipeID] ~= nil
end

-- Whether the settings let a recipe through: its tier must be switched on. A switch that was never saved is on.
function S.Shown(recipeID, db)
    if type(db) ~= "table" then return true end
    return db["showTier" .. S.Of(recipeID, db)] ~= false
end

-- How many recipes have been read as each tier: "T1 120, T2 8, T3 14" ("" when none was read yet).
function S.Counts()
    local n, any = { 0, 0, 0 }, false
    for _, tier in pairs(F.db and F.db.recipeTier or {}) do
        if n[tier] then n[tier] = n[tier] + 1; any = true end
    end
    return any and ("T1 " .. n[1] .. ", T2 " .. n[2] .. ", T3 " .. n[3]) or ""
end

-- The lines /dpp tiers prints for a scan result.
function S.Report(result)
    if not result then return { "This client gives no recipe list or requirements here: open a profession window first." } end
    local lines = { result.read .. " recipe(s) read (" .. result.learned .. " known, " .. (result.read - result.learned) .. " not), "
        .. result.listed .. " list a requirement." }
    for _, name in ipairs(result.order) do
        local tier = TierOfName(name)
        lines[#lines + 1] = name .. " (" .. (tier and ("T" .. tier) or "not in the table, T1") .. "): " .. result.byName[name].count
            .. " recipe(s), e.g. " .. result.byName[name].sample
    end
    return lines
end

-- The station names seen that the table does not know, sorted ("" when there are none).
function S.Unknown()
    local names = {}
    for name, tier in pairs(F.db and F.db.stationsSeen or {}) do
        if tier == 0 then names[#names + 1] = name end
    end
    table.sort(names)
    return table.concat(names, ", ")
end
