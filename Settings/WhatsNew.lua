-- Deffar Profession Profit: the "what's new" popup, shown once after an update (modelled on the one MrGanksBattleText shows when it is updated).
-- A short list for the average player of what changed in this version, with a Close button and a "Never show again" box; the settings window's Display >
-- Messages > "What's new after an update" switch turns it back on, and /dpp new reads the newest notes at any time.
-- The notes are written by hand for each release (N.NOTES, newest first): an update with no entry for its version shows nothing. The popup comes up a few
-- seconds after login, never in combat, and counts as seen the moment it is shown (db.whatsNewSeen is the version), so it does not come back after a reload.
local _, F = ...
local N = {}
F.WhatsNew = N

-- { version = "x.y.z", { name = "New", { "Lead", "a few words", "Category" }, ... }, { name = "Changed", ... }, { name = "Removed" } }: the changelog's New / Changed /
-- Removed groups; inside a group the lines are grouped by their category in a fixed order (N.CATEGORY_ORDER: General, Auctionator, TSM, Options, Misc; a category not
-- in it comes after, in the order it first appears; "General" when a line names none), a few words a line, plain words, only what a player sees (plans/release-process.md). A group with no lines is not shown.
N.NOTES = {
    { version = "0.52.4",
        { name = "New" },
        { name = "Changed",
            { "Limited vendors", "a few in stock no longer set a material's cost", "General" },
        },
        { name = "Removed" },
    },
    { version = "0.52.3",
        { name = "New" },
        { name = "Changed",
            { "Black market", "items cost the AH price, not a vendor price", "General" },
            { "Cookie's Stirring Rod", "also speeds up recipes you have not learned", "General" },
            { "Rod cast time", "2.25 s a cast, so 33% more gold per hour", "General" },
        },
        { name = "Removed" },
    },
    { version = "0.52.2",
        { name = "New" },
        { name = "Changed",
            { "Cooldown materials", "Mooncloth and transmutes are bought, not self-made", "General" },
            { "Profit/hr", "none for Mooncloth and transmutes, they wait days", "General" },
            { "Transmute button", "also for Iron, Mithril and Legionite", "General" },
        },
        { name = "Removed" },
    },
    { version = "0.52.1",
        { name = "New" },
        { name = "Changed",
            { "Cooldown times", "no more extra 49 days after long PC uptime", "General" },
        },
        { name = "Removed" },
    },
    { version = "0.52.0",
        { name = "New",
            { "Recipe hotfixes", "unlearned recipes follow the game's new costs", "General" },
        },
        { name = "Changed",
            { "Alchemy", "26 recipes changed, most cost less", "General" },
            { "Tailoring", "101 recipes changed, most cost less", "General" },
            { "Engineering", "7 recipes changed", "General" },
            { "Cooking", "2 recipes changed", "General" },
            { "Leatherworking", "2 recipes changed", "General" },
            { "Tier sort", "Shift-click a second heading to sort inside each tier", "General" },
            { "Vendor +", "no more false nothing to buy", "General" },
        },
        { name = "Removed" },
    },
    { version = "0.51.0",
        { name = "New",
            { "Compare", "vendor and AH profit side by side", "General" },
            { "Two-column sort", "Shift-click a second heading", "General" },
            { "Hide same buffs", "Pricey Cooking duplicates", "General" },
            { "Sold/day, Sale %", "demand columns", "TSM" },
            { "Row hover", "sale rate, region average, alts", "TSM" },
            { "TSM page", "filters and price source", "Options" },
            { "More options", "camp crafts, bag slots, price addon, minimap, messages", "Options" },
        },
        { name = "Changed",
            { "TSM colours", "teal windows with TSM prices", "TSM" },
            { "Leatherworking", "lists every recipe, no more lag", "General" },
            { "Luck window", "steady column widths", "General" },
            { "Salt Shaker", "reads the bank", "Misc" },
        },
        { name = "Removed" },
    },
}

-- The order of the categories inside a group, the same in New, Changed and Removed.
N.CATEGORY_ORDER = { "General", "Auctionator", "TSM", "Options", "Misc" }

-- The notes of a version, or nil.
function N.For(version)
    for _, entry in ipairs(N.NOTES) do
        if entry.version == version then return entry end
    end
    return nil
end

-- Whether the popup comes up after an update (on unless "Never show again" turned it off).
function N.Enabled()
    return F.db ~= nil and F.db.showWhatsNew ~= false
end

local win

local function Build()
    local W = F.UI and F.UI.W
    if not W or type(CreateFrame) ~= "function" then return nil end
    win = CreateFrame("Frame", "DeffarProfessionProfitWhatsNew", UIParent)
    win:Hide()
    win:SetSize(460, 300)
    win:SetPoint("CENTER", UIParent, "CENTER", 0, 60)
    win:SetFrameStrata("FULLSCREEN_DIALOG")
    win:SetToplevel(true)
    win:SetMovable(true)
    win:SetClampedToScreen(true)
    win:EnableMouse(true)
    win.bg = W.Box(win, F.Style.Background().window, { 0.20, 0.20, 0.20 })
    if type(UISpecialFrames) == "table" then UISpecialFrames[#UISpecialFrames + 1] = "DeffarProfessionProfitWhatsNew" end
    local handle = CreateFrame("Frame", nil, win)
    handle:SetPoint("TOPLEFT", 0, 0)
    handle:SetPoint("TOPRIGHT", -34, 0)
    handle:SetHeight(30)
    handle:EnableMouse(true)
    handle:RegisterForDrag("LeftButton")
    handle:SetScript("OnDragStart", function() win:StartMoving() end)
    handle:SetScript("OnDragStop", function() win:StopMovingOrSizing() end)
    win.title = W.Text(win, "GameFontNormalLarge", W.GOLD)
    win.title:SetPoint("TOPLEFT", win, "TOPLEFT", 16, -14)
    win.lines = {}
    win.close = W.MakeButton(win, "X", 22, 18)
    W.CloseStyle(win.close)
    win.close:SetPoint("TOPRIGHT", -8, -6)
    win.close:SetScript("OnClick", function() win:Hide() end)
    win.okay = W.MakeButton(win, "Close", 90, 22)
    win.okay:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", -14, 14)
    win.okay:SetScript("OnClick", function() win:Hide() end)
    -- the hover says where it is turned back on (a spec of the toolbar hovers: a title, then grey-label lines)
    local tip = { "Never show again", { "Ticked", "no popup after updates" }, { "Back on", "Settings, Display, Messages" }, { "Read it", "/dpp new" } }
    win.never = W.MakeCheck(win, "Never show again", tip, 14, -250, function() N.SetNever(not (F.db and F.db.showWhatsNew == false)) end)
    win.never:ClearAllPoints()
    win.never:SetPoint("BOTTOMLEFT", win, "BOTTOMLEFT", 14, 17)
    return win
end

-- The "Never show again" box: ticked, the popup stays away after later updates too; unticked, it comes back. The window stays open (Close closes it); the settings
-- window's switch shows the same setting, and /dpp new reads the notes whatever it says.
function N.SetNever(never)
    if not F.db then return end
    F.db.showWhatsNew = not never
    if win then win.never.mark:SetShown(never == true) end
    if F.Settings and F.Settings.Refresh then F.Settings.Refresh() end
    if never then F.Print("update notes are off. Turn them back on in the settings (Display > Messages), or type /dpp new to read the latest.") end
end

-- Shows the notes of `entry` (the newest when none is given). Returns the window, or nil.
function N.Show(entry)
    entry = entry or N.NOTES[1]
    if not entry then return nil end
    if not win and not Build() then return nil end
    local St = F.Style
    win.bg:SetColorTexture(St.Background().window[1], St.Background().window[2], St.Background().window[3], St.Background().window[4] or 1)
    win.title:SetText("Profession Profit " .. entry.version)
    win.never.mark:SetShown(F.db ~= nil and F.db.showWhatsNew == false)   -- (the box shows the saved setting)
    -- the rows: a heading for each group that has lines, then for each category in it (in the order they first appear) a sub-heading and its lines
    local rows = {}
    for _, group in ipairs(entry) do
        if #group > 0 then
            local colour = ({ New = St.GREEN, Changed = St.TEAL, Removed = St.RED })[group.name] or St.TEAL   -- (green, teal, red: never the gold of the lead words)
            rows[#rows + 1] = { kind = "head", text = colour .. group.name .. "|r", x = 16 }
            local order, byCategory = {}, {}
            for _, line in ipairs(group) do
                local category = line[3] or "General"
                if not byCategory[category] then byCategory[category] = {}; order[#order + 1] = category end
                byCategory[category][#byCategory[category] + 1] = line
            end
            local rank = {}
            for position, category in ipairs(N.CATEGORY_ORDER) do rank[category] = position end
            for position, category in ipairs(order) do rank[category] = rank[category] or (#N.CATEGORY_ORDER + position) end
            table.sort(order, function(a, b) return rank[a] < rank[b] end)
            for _, category in ipairs(order) do
                rows[#rows + 1] = { kind = "sub", text = St.SAND .. category .. "|r", x = 26 }
                for _, line in ipairs(byCategory[category]) do rows[#rows + 1] = { kind = "line", text = "- " .. St.GOLDCODE .. line[1] .. "|r: " .. line[2]:sub(1, 1):upper() .. line[2]:sub(2), x = 36 } end   -- (the sentence after the lead word starts with a capital)
            end
        end
    end
    local width = 400
    local y = 46
    for index, row in ipairs(rows) do
        local text = win.lines[index]
        if not text then
            text = win:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
            text:SetJustifyH("LEFT")
            text:SetWordWrap(true)
            win.lines[index] = text
        end
        if text.SetFontObject then text:SetFontObject(row.kind == "head" and "GameFontNormal" or "GameFontHighlight") end
        text:SetTextColor(1, 1, 1)
        if row.kind == "head" and index > 1 then y = y + 8 end   -- (air above a group's heading)
        text:SetWidth(width - row.x - 16)
        text:SetText(row.text)
        text:ClearAllPoints()
        text:SetPoint("TOPLEFT", win, "TOPLEFT", row.x, -y)
        text:Show()
        local height = text:GetStringHeight()
        y = y + math.max(14, F.Number(height) and height or 14) + (row.kind == "line" and 3 or 4)
    end
    for index = #rows + 1, #win.lines do win.lines[index]:Hide() end
    win:SetWidth(width)
    win:SetHeight(y + 52)
    win:Show()
    if win.Raise then win:Raise() end
    return win
end

function N.IsShown() return win ~= nil and win:IsShown() end
function N.Frame() return win end   -- (tests)

-- After an update: shows the notes of this version once (when there are some, the popup is on, and the player is not in combat). Returns true when shown.
function N.MaybeShow()
    if not (F.db and N.Enabled()) then return false end
    if F.db.whatsNewSeen == F.VERSION then return false end
    local entry = N.For(F.VERSION)
    if not entry then return false end                                  -- (an update with nothing worth telling: nothing shown, nothing marked)
    if type(InCombatLockdown) == "function" and InCombatLockdown() then return false end
    F.db.whatsNewSeen = F.VERSION
    return N.Show(entry) ~= nil
end

-- A few seconds after login (the game is still loading the first moments).
function N.Schedule()
    if type(C_Timer) == "table" and type(C_Timer.After) == "function" then
        C_Timer.After(6, N.MaybeShow)
    end
end
