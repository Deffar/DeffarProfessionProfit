-- Deffar Profession Profit: the map pin. A click on a recipe the character has not learned (Catalog.lua) that a vendor sells pins the
-- vendor on the world map: the game's own user waypoint (the pin a right-click on the map puts down), super-tracked so the arrow points to it,
-- and the world map opened on it. A second click on the same recipe takes the pin away. The calls are the ones the installed Dungeon Master
-- addon (2.0.3, Forever interface 16001) uses for its quest-giver pins; whether Forever answers them is a HYPOTHESIS here until seen
-- (plans/api-facts.md FOR-0203), so each is capability-checked and a missing one says so instead of doing nothing.
local addonName, F = ...
local W = {}
F.Waypoint = W

-- The name of a map ("Stormwind City"), nil when the client does not say.
function W.MapName(map)
    if not F.Has(_G.C_Map, "GetMapInfo") then return nil end
    local info = _G.C_Map.GetMapInfo(map)
    return F.Table(info) and F.String(info.name) and info.name or nil
end

-- Whether the user waypoint is this point already. point = { map = uiMapID, x = 0-100, y = 0-100 }.
function W.Pinned(point)
    if not F.Has(_G.C_Map, "GetUserWaypoint") then return false end
    local wp = _G.C_Map.GetUserWaypoint()
    return F.Table(wp) and wp.uiMapID == point.map and F.Table(wp.position)
        and math.abs(wp.position.x - point.x / 100) < 0.0005 and math.abs(wp.position.y - point.y / 100) < 0.0005
end

-- A gold ring closes in on the pin a few times, so the player sees where it is on a big map. One frame is made once, on the world map's canvas
-- (so it moves and zooms with the map), and reused. Returns true when it started; false when the client lacks what it needs (no ring then, the pin
-- itself is unaffected).
function W.Pulse(point)
    local map = _G.WorldMapFrame
    if not (F.Table(map) and F.Has(map, "GetCanvas") and type(_G.CreateFrame) == "function") then return false end
    local canvas = map:GetCanvas()
    if not (F.Table(canvas) and F.Has(canvas, "GetWidth")) then return false end
    local style = F.Style.PULSE
    local ring = W.ring
    if not ring then
        ring = _G.CreateFrame("Frame", nil, canvas)
        if not (F.Has(ring, "CreateAnimationGroup") and F.Has(ring, "CreateTexture")) then return false end
        ring:SetFrameStrata("HIGH")
        -- the triangles are drawn first, on a lower layer, so the ring is over them; they keep their own brown (normal blending)
        local triangles = ring:CreateTexture(nil, "ARTWORK")
        triangles:SetAllPoints()
        triangles:SetTexture(style.TRIANGLES)
        local texture = ring:CreateTexture(nil, "OVERLAY")
        texture:SetAllPoints()
        texture:SetTexture(style.TEXTURE)
        texture:SetBlendMode("ADD")
        local group = ring:CreateAnimationGroup()
        group:SetLooping("REPEAT")
        local grow = group:CreateAnimation("Scale")
        grow:SetScaleFrom(style.FROM, style.FROM)
        grow:SetScaleTo(style.TO, style.TO)
        grow:SetDuration(style.CLOSE)
        grow:SetOrder(1)
        local show = group:CreateAnimation("Alpha")
        show:SetFromAlpha(0)
        show:SetToAlpha(1)
        show:SetDuration(style.FADE_IN)
        show:SetOrder(1)
        local fade = group:CreateAnimation("Alpha")
        fade:SetFromAlpha(1)
        fade:SetToAlpha(0)
        fade:SetDuration(style.FADE_OUT)
        fade:SetOrder(2)
        -- the triangles turn clockwise a quarter of a circle in each pulse: split over the two orders so it is steady through the pulse (the
        -- picture looks the same after a quarter turn, so the restart of the next pulse is not seen). A Rotation turns a texture, so the
        -- animation is pointed at it; a client without SetTarget keeps the ring and the triangles stand still.
        local turnFirst = group:CreateAnimation("Rotation")
        local turnLast = group:CreateAnimation("Rotation")
        if F.Has(turnFirst, "SetTarget") and F.Has(turnLast, "SetTarget") then
            local share = style.CLOSE / (style.CLOSE + style.FADE_OUT)
            turnFirst:SetTarget(triangles)
            turnFirst:SetDegrees(-style.DEGREES * share)
            turnFirst:SetDuration(style.CLOSE)
            turnFirst:SetOrder(1)
            turnLast:SetTarget(triangles)
            turnLast:SetDegrees(-style.DEGREES * (1 - share))
            turnLast:SetDuration(style.FADE_OUT)
            turnLast:SetOrder(2)
        end
        group:SetScript("OnLoop", function()
            ring.loops = ring.loops + 1
            if ring.loops >= style.LOOPS then group:Stop(); ring:Hide() end
        end)
        ring.group = group
        W.ring = ring
    end
    local width, height = canvas:GetWidth(), canvas:GetHeight()
    local size = math.max(width, height) * style.SIZE
    ring:SetSize(size, size)
    ring:ClearAllPoints()
    ring:SetPoint("CENTER", canvas, "TOPLEFT", width * point.x / 100, -height * point.y / 100)
    ring.loops = 0
    ring:Show()
    ring.group:Stop()
    ring.group:Play()
    return true
end

-- Brings the pin into view on the open world map. PanAndZoomTo zooms in a step at EVERY call, so a player who pressed the Ctrl-click again and again
-- ended with the pin outside the zoomed map (observed 2026-11-29): the first call on a map zooms and pans, later ones on the same map (until the
-- map is closed) only pan. The zoom is not read back from the map, so a map the player zoomed by hand is panned to the pin and left at that zoom.
function W.Show(frame, point)
    local x, y = point.x / 100, point.y / 100
    if W.zoomedMap == point.map then
        if F.Has(frame, "PanTo") then
            frame:PanTo(x, y)
        elseif F.Table(frame.ScrollContainer) and F.Has(frame.ScrollContainer, "SetPanTarget") then
            frame.ScrollContainer:SetPanTarget(x, y)
        end
        return
    end
    if F.Has(frame, "PanAndZoomTo") then
        frame:PanAndZoomTo(x, y)
        W.zoomedMap = point.map
        if not W.hooked and F.Has(frame, "HookScript") then   -- a closed map starts at its own zoom again
            W.hooked = true
            frame:HookScript("OnHide", function() W.zoomedMap = nil end)
        end
    end
end

-- The pin takes itself away when the player arrives: once a second, while a pin of ours is up, the distance to it is
-- read on the continent grid (MaterialVendors.lua WorldPos / Player, the same yards as the nearest-vendor line). A pin put down while the player stands
-- within CLEAR_YARDS stays until the player has been farther away and comes back (pinning a vendor to see where it is must not wipe it a second
-- later). Only the pin this addon set is watched and only while it is still the user waypoint: a pin the player moved or replaced is left alone, and
-- with no position (an instance, a map the client gives none for) nothing is ever removed. The pin watched is saved (F.db.pinWatch) so a /reload keeps watching.
W.CLEAR_YARDS = 20
W.CHECK_SECONDS = 1

local function DistanceTo(point)
    local vendors = F.MatVendors
    if not (vendors and vendors.Player and vendors.WorldPos) then return nil end
    local _, mine = vendors.Player()
    local continent, x, y = vendors.WorldPos(point.map, point.x / 100, point.y / 100)
    if not (mine and continent and mine[1] == continent) then return nil end
    return math.sqrt((x - mine[2]) ^ 2 + (y - mine[3]) ^ 2)
end

function W.Unwatch()
    if W.ticker and F.Has(W.ticker, "Cancel") then W.ticker:Cancel() end
    W.ticker, W.watching = nil, nil
    if F.Table(F.db) then F.db.pinWatch = nil end
end

-- One look: returns true when the pin was taken away.
function W.Check()
    local point = W.watching
    if not point then return false end
    if not W.Pinned(point) then W.Unwatch(); return false end
    local distance = DistanceTo(point)
    if not distance then return false end
    if distance > W.CLEAR_YARDS then point.armed = true; return false end
    if not point.armed then return false end
    if F.Has(_G.C_Map, "ClearUserWaypoint") then _G.C_Map.ClearUserWaypoint() end
    W.Unwatch()
    return true
end

function W.Watch(point)
    W.Unwatch()
    if not (F.Number(point.map) and F.Number(point.x) and F.Number(point.y)) then return end
    W.watching = { map = point.map, x = point.x, y = point.y }
    if F.Table(F.db) then F.db.pinWatch = { map = point.map, x = point.x, y = point.y } end
    if F.Has(_G.C_Timer, "NewTicker") then W.ticker = _G.C_Timer.NewTicker(W.CHECK_SECONDS, W.Check) end
end

-- After a /reload: the pin saved as ours is watched again when it is still the user waypoint (it counts as armed only once the player is away).
function W.Resume()
    local saved = F.Table(F.db) and F.db.pinWatch
    if not (F.Table(saved) and F.Number(saved.map) and F.Number(saved.x) and F.Number(saved.y)) then return end
    if W.Pinned({ map = saved.map, x = saved.x, y = saved.y }) then W.Watch(saved) else F.db.pinWatch = nil end
end

-- Pins the point, or takes the pin away when it is already there. Returns "set" or "cleared", or nil and why ("api": the client lacks a call,
-- "map": that map takes no pin).
function W.Toggle(point)
    local map = _G.C_Map
    local ui = _G.UiMapPoint
    if not (F.Has(map, "SetUserWaypoint") and F.Has(map, "CanSetUserWaypointOnMap") and F.Table(ui) and F.Has(ui, "CreateFromCoordinates")) then
        return nil, "api"
    end
    if W.Pinned(point) and F.Has(map, "ClearUserWaypoint") then
        map.ClearUserWaypoint()
        W.Unwatch()
        return "cleared"
    end
    if not map.CanSetUserWaypointOnMap(point.map) then return nil, "map" end
    map.SetUserWaypoint(ui.CreateFromCoordinates(point.map, point.x / 100, point.y / 100))
    if F.Has(_G.C_SuperTrack, "SetSuperTrackedUserWaypoint") then _G.C_SuperTrack.SetSuperTrackedUserWaypoint(true) end
    -- the world map opens on it (a keyboard player; a gamepad player's own map opening is left alone)
    local pad = _G.InputUtil and F.Has(_G.InputUtil, "IsGamepadUIEnabled") and _G.InputUtil.IsGamepadUIEnabled()
    if type(_G.OpenWorldMap) == "function" and not pad then
        _G.OpenWorldMap(point.map)
        local frame = _G.WorldMapFrame
        if F.Table(frame) and F.Has(_G.C_Timer, "After") then
            _G.C_Timer.After(0.1, function()
                if frame:IsShown() and frame:GetMapID() == point.map then
                    W.Show(frame, point)
                    W.Pulse(point)
                end
            end)
        end
    end
    W.Watch(point)
    return "set"
end
