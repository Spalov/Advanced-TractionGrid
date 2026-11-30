-- gSLPE integration with ATG's section controller and collector bridge.
local P, E = PanMetroPower, PanMetroPower.Physics

function E.VoltageAt(state, branch, metres)
    local profile = state.railProfile
    if not branch or not profile or state.voltage ~= profile.bus
        or profile.geometry ~= P.PowerTrackGeometryRevision
        or profile.zones ~= P.ZoneRevision or profile.config ~= state.zoneConfig then
        return state.voltage
    end
    return E.BranchVoltage(profile, branch, metres)
end

-- Picks up only validated geometry. Box zones and native map feeders use
-- the section bus; a depot cable feeds at the section bus as well.
function E.AddLoad(loads, state, draw, regen, branch, metres, row, share)
    local load = loads[state.id]
    if not load then
        load = {draw = 0, regen = 0}
        loads[state.id] = load
    end
    load.draw, load.regen = load.draw + draw, load.regen + regen
    if not row and draw == 0 and regen == 0 then return end
    local node = {draw = draw, regen = regen, row = row, share = share, metres = metres}
    if row then
        local wagons = load.wagons
        if not wagons then wagons = {}; load.wagons = wagons end
        wagons[#wagons + 1] = node
    end
    if branch and state.zoneConfig and state.zoneConfig.rail_ohm_km > 0 then
        local branches = load.branches
        if not branches then branches = {}; load.branches = branches end
        local nodes = branches[branch]
        if not nodes then nodes = {}; branches[branch] = nodes end
        nodes[#nodes + 1] = node
    end
end

function E.Deliver(state, config, load, dt, sourceVoltage)
    state.railProfile = nil
    state.railLoss, state.feederLoss, state.railLimited = 0, 0, false
    state.drawWatts, state.regenWatts, state.offeredWatts, state.inputWatts = 0, 0, 0, 0
    if not load or state.voltage <= 0 then return end

    local bus = state.voltage
    local fraction = load.regen > 0 and state.regen_current / load.regen or 0
    local drawWatts, regenWatts, offeredWatts = state.draw_current * bus, state.regen_current * bus, load.regen * bus
    if load.branches then
        local floor = math.min(config.floor_voltage, bus)
        local ceiling = math.max(bus, config.source_max)
        for _, nodes in pairs(load.branches) do
            local loss, limited = E.SolveBranch(nodes, config.rail_ohm_km, bus, floor, ceiling, fraction)
            state.railLoss = state.railLoss + loss
            state.railLimited = state.railLimited or limited
            for _, node in ipairs(nodes) do
                local delta = node.voltage - bus
                drawWatts = drawWatts + delta * node.draw
                regenWatts = regenWatts + delta * node.regen * fraction
                offeredWatts = offeredWatts + delta * node.regen
            end
        end
        state.railProfile = {bus = bus, floor = floor, ceiling = ceiling, branches = load.branches,
            geometry = P.PowerTrackGeometryRevision, zones = P.ZoneRevision, config = state.zoneConfig}
    end
    if load.wagons then
        for _, node in ipairs(load.wagons) do
            local voltage = node.voltage or bus
            local row = node.row
            local regen = node.regen * fraction
            row.share = row.share + node.share
            row.regen = row.regen + regen
            row.current = row.current + node.draw - regen
            row.line_kw = row.line_kw + (node.draw - regen) * voltage / 1000
            row.line_voltage = math.max(row.line_voltage, voltage)
            node.row = nil -- the branch cache should retain only measurements
        end
    end

    local deliveredDrop = sourceVoltage - bus
    local idealDrop = state.current * config.resistance
    if deliveredDrop * idealDrop > 0 then
        local effective = math.min(math.abs(deliveredDrop), math.abs(idealDrop))
        state.feederLoss = math.abs(state.current) * effective
    end
    state.drawWatts, state.regenWatts, state.offeredWatts = drawWatts, regenWatts, offeredWatts
    state.inputWatts = drawWatts - regenWatts + state.railLoss + state.feederLoss
    state.kwh_draw = state.kwh_draw + E.EnergyKWh(drawWatts, dt)
    state.kwh_regen = state.kwh_regen + E.EnergyKWh(regenWatts, dt)
end
