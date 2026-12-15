if not SERVER then return end
local P = PanMetroPower
local I = P.Infrastructure
local probeLimit = 192
local spacing = 1700
local electricalSpacing = 320

function I.TunnelCandidates()
    local paths = P.GetPowerTrackRoutes()
    if not paths then return {} end
    local routes, total = {}, 0
    for id, nodes in pairs(paths) do
        local start = nodes[1].x
        local length = nodes[#nodes].x - start
        if length >= 8 then
            routes[#routes + 1] = {id = id, nodes = nodes, start = start, length = length}
            total = total + length
        end
    end
    local step = math.max(24, total / probeLimit)
    local candidates = {}
    for _, route in ipairs(routes) do
        local count = math.max(1, math.floor(route.length / step + .5))
        local interval = route.length / count
        for index = 1, count do
            local seed = P.Map .. ":atgis:" .. route.id .. ":" .. index
            local offset = tonumber(util.CRC(seed)) / 4294967296
            local rank = tonumber(util.CRC(seed .. ":order"))
            candidates[#candidates + 1] = {path = route.id, nodes = route.nodes,
                metres = route.start + interval * (index - .84 + offset * .68),
                rank = rank, side = rank % 2 == 0 and 1 or -1, kind = rank % 7 == 0 and "switch" or "feed"}
        end
    end
    table.sort(candidates, function(a, b)
        if a.rank ~= b.rank then return a.rank < b.rank end
        if a.path ~= b.path then return a.path < b.path end
        return a.metres < b.metres
    end)
    for index = #candidates, probeLimit + 1, -1 do candidates[index] = nil end
    return candidates
end

function I.TunnelPlacement(candidate, reserved, decorations, feeds)
    local nodes = candidate.nodes
    local point, direction = I.TrackFrame(nodes, candidate.metres, nodes[1].x, nodes[#nodes].x)
    if not point then return end
    for _, feed in ipairs(feeds) do
        if feed:DistToSqr(point) < electricalSpacing ^ 2 then return end
    end
    for _, ent in ipairs(decorations) do
        if IsValid(ent) and ent:GetPos():DistToSqr(point) < spacing ^ 2 then return end
    end
    local placement = I.PlaceTunnel(point, direction, I.Models[candidate.kind], reserved, candidate.side)
    if not placement then return end
    for _, ent in ipairs(decorations) do
        if IsValid(ent) and ent:GetPos():DistToSqr(placement.pos) < spacing ^ 2 then return end
    end
    for _, other in ipairs(reserved) do
        if other.pos:DistToSqr(placement.pos) < electricalSpacing ^ 2 then return end
    end
    return placement
end
