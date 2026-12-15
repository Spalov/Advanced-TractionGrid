if not SERVER then return end
local P = PanMetroPower
local I = P.Infrastructure
local up = Vector(0, 0, 1)
local clearance, belowPath, abovePath = 96, 112, 144
local searchRadius = 335
local offsets = {145, 173, 206, 238}
local along = {0, 39, -39}
local contactOffsets = {68, 64, 72, 60, 76, 56, 80, 84, 88, 94, 100}
local probeHeights = {26, 8, -18, -42}
local supportOffsets = {104, 116, 128}
local supportAlong = {0, 16, -16}
local worldMask = MASK_SOLID_BRUSHONLY

local function vector(point)
    return Vector(point.x, point.y, point.z)
end

local function boxOverlaps(a, b)
    return a.min.x < b.max.x and a.max.x > b.min.x and a.min.y < b.max.y and a.max.y > b.min.y
        and a.min.z < b.max.z and a.max.z > b.min.z
end

function I.TrackFrame(nodes, x, low, high)
    local point = P.PowerTrackPoint(nodes, x)
    local first = P.PowerTrackPoint(nodes, math.max(low, x - .8))
    local last = P.PowerTrackPoint(nodes, math.min(high, x + .8))
    if not point or not first or not last then return end
    local direction = vector(last) - vector(first)
    direction.z = 0
    if direction:LengthSqr() < 1 then return end
    direction:Normalize()
    return vector(point), direction
end

function I.FeedPoint(part, atEnd)
    local record = P.GetPowerTrackPath(part.path)
    if not record or record.hash ~= part.path_hash then return end
    local x = atEnd and part.to or part.from
    local point, direction = I.TrackFrame(record.nodes, x, part.from, part.to)
    return point, direction, x
end

local function supported(pos, above, below)
    local hit = util.TraceLine({start = pos + up * above, endpos = pos - up * below, mask = worldMask})
    if hit.Hit and not hit.StartSolid and not hit.HitSky and hit.HitNormal.z >= .9 then
        return hit.HitPos.z
    end
end

local function clearOfTracks(pos, radius, height, requirePaths, feedPath, feedMetres, footprint)
    local segments = P.GetPowerTrackSegments(pos)
    if not segments then return not requirePaths end
    for _, segment in ipairs(segments) do
        local a = segment.a
        local vx, vy = segment.vx, segment.vy
        local length = vx * vx + vy * vy
        local dx, dy = pos.x - a.x, pos.y - a.y
        local t = length > 0 and math.Clamp((dx * vx + dy * vy) / length, 0, 1) or 0
        local rx, ry = dx - vx * t, dy - vy * t
        -- A low cable may reach the matching contact rail near the feed.
        -- Solid equipment and other tracks always use the vehicle envelope.
        local contact = feedPath and segment.path == feedPath
            and math.abs(segment.x + segment.span * t - feedMetres) <= 6
        local separation = radius + (contact and 42 or clearance)
        local distance2 = rx * rx + ry * ry
        local outside = distance2 >= separation * separation
        if not outside and footprint and distance2 > 0 then
            local distance = math.sqrt(distance2)
            local reach = math.abs(rx * footprint.front.x + ry * footprint.front.y) * footprint.depth
                + math.abs(rx * footprint.right.x + ry * footprint.right.y) * footprint.width
            outside = distance >= clearance + reach / distance
        end
        if not outside then
            local spread = length > 0 and separation / math.sqrt(length) or 1
            local z1 = a.z + segment.vz * math.max(0, t - spread)
            local z2 = a.z + segment.vz * math.min(1, t + spread)
            if pos.z < math.max(z1, z2) + abovePath and pos.z + height > math.min(z1, z2) - belowPath then
                return false
            end
        end
    end
    return true
end

local function cabinetFootprint(model, angle, scale)
    local mins, maxs = I.Bounds(model)
    mins, maxs = mins * scale, maxs * scale
    local depth = math.max(-mins.x, maxs.x)
    local width = maxs.y
    local front, right = angle:Forward(), angle:Right()
    local extentX = math.abs(front.x) * depth + math.abs(right.x) * width
    local extentY = math.abs(front.y) * depth + math.abs(right.y) * width
    return {front = front, right = right, depth = depth, width = width, height = maxs.z,
        mins = Vector(-extentX, -extentY, .9), maxs = Vector(extentX, extentY, maxs.z)}
end

local function checkCabinet(base, angle, shape, reserved, requirePaths, wallMounted)
    if not util.IsInWorld(base) or not util.IsInWorld(base + up * shape.height) then
        return nil, "Место за пределами карты."
    end
    local radius = math.sqrt(shape.depth ^ 2 + shape.width ^ 2)
    if not clearOfTracks(base, radius, shape.height, requirePaths, nil, nil, wallMounted and shape) then
        return nil, "Место попадает в габарит пути или схема пути недоступна."
    end

    local bounds = {min = base + shape.mins, max = base + shape.maxs}
    for _, other in ipairs(reserved) do
        if boxOverlaps(bounds, other.bounds) or base:DistToSqr(other.pos) < 48 ^ 2 then
            return nil, "Шкаф в этом месте уже есть."
        end
    end
    local hit = util.TraceHull({start = base, endpos = base, mins = shape.mins, maxs = shape.maxs, mask = MASK_SOLID})
    if hit.Hit or hit.StartSolid or hit.AllSolid then return nil, "Место занято стеной или объектом." end
    for _, ent in ipairs(ents.FindInBox(bounds.min, bounds.max)) do
        local class = ent:GetClass()
        if class:find("^gmod_subway_") or class:find("^gmod_train_bogey") then
            return nil, "Место занято подвижным составом."
        end
    end
    return {pos = base, angle = angle, bounds = bounds}
end

local function cabinet(pos, facing, model, reserved, requirePaths, manual)
    local bottom = supported(pos, manual and 12 or 42, manual and 15 or 112)
    if not bottom then return nil, "Нет ровного основания под шкафом." end
    local base = Vector(pos.x, pos.y, bottom + .25)
    local angle = Angle(0, facing, 0)
    local shape = cabinetFootprint(model, angle, 1)
    local placement, issue = checkCabinet(base, angle, shape, reserved, requirePaths)
    if not placement then return nil, issue end
    for _, x in ipairs({-1, 1}) do
        for _, y in ipairs({-1, 1}) do
            local foot = base + shape.front * ((model.depth / 2 - 2) * x) + shape.right * ((model.width / 2 - 3) * y)
            local floor = supported(foot, 3, 3)
            if not floor or math.abs(floor - bottom) > 1.8 then return nil, "Основание шкафа неровное." end
        end
    end
    return placement
end

local function besideWall(wall, model)
    local facing = wall.HitNormal:Angle().y
    local angle = Angle(0, facing, 0)
    local shape = cabinetFootprint(model, angle, 1)
    local gap = math.abs(wall.HitNormal.x) * shape.maxs.x + math.abs(wall.HitNormal.y) * shape.maxs.y + .75
    return wall.HitPos + wall.HitNormal * gap, facing
end

local function autoCabinet(site, model, reserved, sides)
    if not site.point then return nil, site.issue or "Для этого фидера выберите место вручную." end
    local tangent = site.direction
    local normal = Vector(-tangent.y, tangent.x, 0)
    for _, offset in ipairs(along) do
        local center = site.point + tangent * offset
        for _, side in ipairs(sides) do
            local lateral = normal * side
            local wall = util.TraceLine({start = center + lateral * 128 + up * 45,
                endpos = center + lateral * 260 + up * 45, mask = worldMask})
            if wall.Hit and not wall.StartSolid and not wall.HitSky and math.abs(wall.HitNormal.z) < .2
                and wall.HitNormal:Dot(-lateral) > .8 then
                local base, facing = besideWall(wall, model)
                local result = cabinet(base - up * 45, facing, model, reserved, true)
                if result then return result end
            end
        end
    end
    for _, distance in ipairs(offsets) do
        for _, offset in ipairs(along) do
            for _, side in ipairs(sides) do
                local lateral = normal * side
                local target = site.point + tangent * offset + lateral * distance
                local result = cabinet(target, (-lateral):Angle().y, model, reserved, true)
                if result then return result end
            end
        end
    end
    return nil, "У ввода нет свободного места вне габарита пути."
end

local function roof(point)
    local hit = util.TraceLine({start = point + up * 8, endpos = point + up * 240, mask = worldMask})
    return hit.HitWorld and not hit.StartSolid and not hit.HitSky and hit.HitNormal.z < -.6
        and hit.HitPos.z - point.z >= 30
end

local cabinetNames = {"cabinet", "shkaf", "schrank", "switchgear", "powerbox", "fusebox",
    "electricalbox", "electro_box", "tonnel_box", "щит"}
local function nearbyMapCabinet(placement)
    local margin = Vector(60, 60, 20)
    for _, ent in ipairs(ents.FindInBox(placement.bounds.min - margin, placement.bounds.max + margin)) do
        local model = ent:GetModel()
        local name = type(model) == "string" and model:lower():match("[^/]+$")
        if name then
            for _, token in ipairs(cabinetNames) do
                if name:find(token, 1, true) then return true end
            end
        end
    end
end

local function reachesWall(pos, shape)
    local back = pos - shape.front * shape.depth
    for _, side in ipairs({-1, 1}) do
        local bracket = back + shape.right * (side * shape.width * .6)
        for _, height in ipairs({.2, .8}) do
            local point = bracket + up * (shape.height * height)
            local hit = util.TraceLine({start = point, endpos = point - shape.front * 8, mask = worldMask})
            if hit.HitWorld and not hit.StartSolid and not hit.HitSky and hit.HitNormal:Dot(shape.front) > .65 then
                return true
            end
        end
    end
    return false
end

local function tunnelWall(point, lateral, model, reserved)
    local wall = util.TraceLine({start = point + lateral * 88, endpos = point + lateral * 275, mask = worldMask})
    if not wall.HitWorld or wall.StartSolid or wall.HitSky or wall.HitNormal:Dot(-lateral) < .8 then return end
    local angle = Angle(0, wall.HitNormal:Angle().y, 0)
    local shape = cabinetFootprint(model, angle, I.DecorationScale)
    shape.mins.z = 0
    -- Sweep the complete box to the wall at mounting height, including the
    -- inward slope of an arched tunnel above and below the point probe.
    local base = point - up * (shape.height * .5)
    local distance = (wall.HitPos - point):Dot(lateral)
    local hit = util.TraceHull({start = base + lateral * 65, endpos = base + lateral * distance,
        mins = shape.mins, maxs = shape.maxs, mask = worldMask})
    if not hit.HitWorld or hit.StartSolid or hit.HitSky or hit.HitNormal:Dot(-lateral) < .65
        or (wall.HitPos - hit.HitPos):Dot(lateral) > shape.depth + shape.width + 8 then return end
    local placement = checkCabinet(hit.HitPos - lateral * .75, angle, shape, reserved, true, true)
    if not placement then return end
    local top = placement.pos + up * shape.height
    local cover = util.TraceLine({start = top + up * .25, endpos = top + up * 240, mask = worldMask})
    if cover.HitWorld and not cover.StartSolid and not cover.HitSky and cover.HitNormal.z < -.1
        and reachesWall(placement.pos, shape) and not nearbyMapCabinet(placement) then return placement end
end

function I.PlaceTunnel(point, direction, model, reserved, firstSide)
    if not roof(point) or not roof(point - direction * 56) or not roof(point + direction * 56) then return end
    local normal = Vector(-direction.y, direction.x, 0)
    for _, side in ipairs({firstSide, -firstSide}) do
        local lateral = normal * side
        for _, height in ipairs({-25, 0, 34}) do
            local placement = tunnelWall(point + up * height, lateral, model, reserved)
            if placement then return placement end
        end
    end
end

local function nearZone(zone, pos)
    return pos.x >= zone.min.x - searchRadius and pos.x <= zone.max.x + searchRadius
        and pos.y >= zone.min.y - searchRadius and pos.y <= zone.max.y + searchRadius
        and pos.z >= zone.min.z - 96 and pos.z <= zone.max.z + 96
end

local function onFeedSide(site, position, terminal)
    local tangent = site.direction
    local normal = Vector(-tangent.y, tangent.x, 0)
    local at = terminal - site.point
    local side = (position - site.point):Dot(normal)
    local offset = at:Dot(normal)
    return math.abs(at:Dot(tangent)) <= 22 and math.abs(at.z) <= 88
        and math.abs(offset) >= 42 and math.abs(offset) <= 112 and side * offset > 0
end

local function contactSurface(trace, normal)
    local texture = tostring(trace.HitTexture):lower():match("[^/]+$")
    if texture and texture:find("rail", 1, true) and not texture:find("railbed", 1, true)
        and not texture:find("rail_bed", 1, true) then return true end
    if trace.MatType ~= MAT_METAL then return false end
    -- An unnamed rail has a narrow head. A flat metal platform does not.
    for _, side in ipairs({-1, 1}) do
        local edge = trace.HitPos + normal * (side * 10)
        local probe = util.TraceLine({start = edge + up * 4, endpos = edge - up * 2, mask = MASK_NPCWORLDSTATIC})
        if probe.Hit or probe.StartSolid then return false end
    end
    return true
end

local function automaticTerminal(site, normal)
    -- In some maps the path node is above the rail and a probe can start inside
    -- the tunnel ceiling. Probe from progressively lower points in that case.
    for _, offset in ipairs(contactOffsets) do
        local point = site.point + normal * offset
        for _, height in ipairs(probeHeights) do
            local trace = util.TraceLine({start = point + up * height, endpos = point - up * 84, mask = MASK_NPCWORLDSTATIC})
            if not trace.StartSolid then
                if trace.Hit and not trace.HitSky and trace.HitNormal.z >= .7
                    and contactSurface(trace, normal) then
                    return trace.HitPos + up * 3.1
                end
                break
            end
        end
    end
end

local cableMin, cableMax = Vector(-1.1, -1.1, -1.1), Vector(1.1, 1.1, 1.1)
local function cableClear(site, pos, angle, model, terminal, onFloor)
    local delta = terminal - pos
    local flat = Vector(delta.x, delta.y, 0)
    if flat:LengthSqr() < 36 ^ 2 or delta:LengthSqr() > I.CableRange ^ 2 or math.abs(delta.z) > 42
        or flat:GetNormalized():Dot(angle:Forward()) < .42 or not util.IsInWorld(terminal) then return false end
    local feed = not onFloor and site.part and site.feedMetres and P.GetPowerTrackPath(site.part.path)
    local feedPath = feed and feed.path
    for lane = -1, 1 do
        local curve = I.CableCurve(pos, angle, model, terminal, lane)
        local last = curve[1]
        for step = 1, I.CableSteps do
            local nextPoint = I.CurvePoint(curve, step / I.CableSteps)
            local hit = util.TraceHull({start = last, endpos = nextPoint,
                mins = cableMin, maxs = cableMax, mask = worldMask})
            if hit.Hit or hit.StartSolid then return false end
            if lane == 0 then
                local middle = (last + nextPoint) * .5
                -- Cover the chord, the outer cables and the end fittings.
                local radius = (nextPoint - last):Length() * .5 + 7
                if not clearOfTracks(middle - up * 5, radius, 10, site.part ~= nil, feedPath, site.feedMetres) then return false end
                if onFloor and step % 3 == 0 and not supported(nextPoint, 0, 12) then return false end
            end
            last = nextPoint
        end
    end
    return true
end

local function supportedTerminal(site, normal, placement, model)
    for _, offset in ipairs(supportOffsets) do
        for _, alongTrack in ipairs(supportAlong) do
            local point = site.point + normal * offset + site.direction * alongTrack
            point.z = placement.pos.z
            local z = supported(point, 8, 12)
            if z and math.abs(z - point.z) <= 5 and math.abs(z - site.point.z) <= 112 then
                point.z = z
                local terminal = point + up * I.TerminalHeight
                if clearOfTracks(point, 7, 96, true)
                    and cableClear(site, placement.pos, placement.angle, model, terminal, true) then
                    local supportedLanes = true
                    for _, lane in ipairs({-1, 1}) do
                        local endPoint = I.CableCurve(placement.pos, placement.angle, model, terminal, lane)[4]
                        local floor = supported(endPoint, 0, 5)
                        if not floor or math.abs(floor - z) > .65 then supportedLanes = false; break end
                    end
                    if supportedLanes then return terminal end
                end
            end
        end
    end
end

local function connectCable(site, model, placement, normal, terminals, manual)
    if manual then
        if site.point and not onFeedSide(site, placement.pos, manual) then
            placement.cableIssue = "Конец кабеля должен быть на стороне шкафа у этого ввода."
        elseif not cableClear(site, placement.pos, placement.angle, model, manual) then
            placement.cableIssue = "Трасса пересекает препятствие или габарит пути либо слишком длинная."
        else placement.terminal, placement.cableMode = manual, "manual" end
        return
    end
    if not normal then
        placement.cableIssue = "Для этого фидера выберите клемму вручную."
        return
    end
    local side = (placement.pos - site.point):Dot(normal) < 0 and -1 or 1
    local rail = terminals[side]
    if rail and onFeedSide(site, placement.pos, rail) and cableClear(site, placement.pos, placement.angle, model, rail) then
        placement.terminal, placement.cableMode = rail, "rail"
        return
    end
    local support = supportedTerminal(site, normal * side, placement, model)
    if support then placement.terminal, placement.cableMode = support, "support"
    else placement.cableIssue = "Свободный маршрут кабелей не найден. Можно выбрать клемму вручную." end
end

function I.Place(site, model, record, reserved, showCables)
    local manual = record and record.terminal and vector(record.terminal)
    local normal = site.point and Vector(-site.direction.y, site.direction.x, 0)
    local sides, terminals = {1, -1}, {}
    if showCables and normal then
        if manual then
            if (manual - site.point):Dot(normal) < 0 then sides = {-1, 1} end
        else
            terminals[1], terminals[-1] = automaticTerminal(site, normal), automaticTerminal(site, -normal)
            if terminals[-1] and not terminals[1] then sides = {-1, 1} end
        end
    end
    if record and record.pos then
        local pos = vector(record.pos)
        if site.point and pos:DistToSqr(site.point) > searchRadius ^ 2 or
            site.zone and not site.part and not nearZone(site.zone, pos) then
            return nil, "Ручное место слишком далеко от ввода или зоны."
        end
        if site.part and not site.point then return nil, site.issue end
        local placement, issue = cabinet(pos, record.yaw, model, reserved, site.part ~= nil, true)
        if placement and showCables then connectCable(site, model, placement, normal, terminals, manual) end
        return placement, issue
    end
    if not showCables or not normal then return autoCabinet(site, model, reserved, sides) end

    local fitted, fallback, issue
    for _, side in ipairs(sides) do
        local placement
        placement, issue = autoCabinet(site, model, reserved, {side})
        if placement then
            connectCable(site, model, placement, normal, terminals, manual)
            if placement.cableMode == "rail" or placement.cableMode == "manual" then return placement end
            if placement.cableMode == "support" then
                if not terminals[-side] then return placement end
                fitted = fitted or placement
            end
            fallback = fallback or placement
        end
    end
    local placement = fitted or fallback
    if placement then return placement end
    return nil, issue
end
