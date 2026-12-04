-- Deffar Profession Profit: which recipes are Transmutes (Alchemy), for the settings window's "Hide transmutes" (Settings\Settings.lua). Only the list is
-- filtered: Create All and the vendor "+" make their own choices from the saved recipes, as before.
-- A Transmute is a recipe whose name starts with the word the game puts before the colon of a known Transmute ("Transmute: Arcanite Bar", spell 17187, the
-- Transmute button's craft in Cooldowns.lua), read from the client so it follows its language; "Transmute" when the game does not give the name yet.
local _, F = ...
local T = {}
F.Transmutes = T

local KNOWN = 17187   -- Transmute: Arcanite Bar
local prefix

-- The word before the colon of a Transmute's name. The fallback is not remembered, so a name that was not loaded yet is read again.
function T.Prefix()
    if prefix then return prefix end
    local info = F.Has(_G.C_Spell, "GetSpellInfo") and _G.C_Spell.GetSpellInfo(KNOWN) or nil
    local name = type(info) == "table" and info.name or nil
    local head = F.String(name) and name:match("^(.-)%s*:") or nil
    if head and head ~= "" then
        prefix = head
        return prefix
    end
    return "Transmute"
end

-- True for a row (Data.BuildRows) or a saved recipe that is a Transmute.
function T.Is(row)
    local name = type(row) == "table" and (row.name or (type(row.recipe) == "table" and row.recipe.name)) or nil
    if not F.String(name) then return false end
    local word = T.Prefix()
    return name:sub(1, #word + 1) == word .. ":"
end
