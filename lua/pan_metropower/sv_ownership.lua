if not SERVER then return end
local P = PanMetroPower
local POWER_HOOK = "Metrostroi_ElectricConsumptionThink"
local function source(fn)
    local info = type(fn) == "function" and debug.getinfo(fn, "S")
    return (info and tostring(info.source):gsub("\\", "/"):gsub("^@", "") or "отсутствует"):sub(-256)
end
local function entityTable(ent)
    if type(ent.GetTable) == "function" then return ent:GetTable() end
    if type(ent) == "table" then return ent end
end
local function validNumber(value, low, high)
    return type(value) == "number" and value == value and value >= low and value <= high
end
local function changed(epoch)
    epoch.reclaims = epoch.reclaims + 1
    P.SnapshotCache = nil
end

-- A wrapper keeps its original fallback for its lifetime. A later addon may
-- close over this function: after release that closure still reaches the
-- pre-ATG implementation, rather than calling itself through a mutable slot.
local function bogeyWrapper(epoch, fallback)
    return function(self, ...)
        if epoch.active and P.Active then return P.CheckBogeyVoltage(self, ...) end
        if type(fallback) == "function" then return fallback(self, ...) end
    end
end

function P.OwnBogey(ent)
    local epoch = P.Ownership
    if not epoch or not epoch.active or not IsValid(ent) then return end
    local own = entityTable(ent)
    if not own then return end
    local current = rawget(own, "CheckVoltage")
    local record = epoch.instances[ent]
    if not record then
        -- Keep nil as nil: restoring an inherited method by copying the old
        -- prototype into the entity would hide later compatible backports.
        record = {table = own, previous = current ~= epoch.bogey and current or nil}
        record.wrapper = bogeyWrapper(epoch, current or epoch.initialBogey)
        epoch.instances[ent] = record
    elseif current ~= record.wrapper then
        record.previous = current
        changed(epoch)
    end
    own.CheckVoltage = record.wrapper
end

function P.IsOwnedBogey(ent)
    local epoch = P.Ownership
    if not epoch or not epoch.active then return false end
    local record = epoch.instances[ent]
    return record and ent.CheckVoltage == record.wrapper or ent.CheckVoltage == epoch.bogey
end

local bridgeFields = {"CurrentLimits", "VoltagesLimits", "VoltageRestoreTimers"}
local function bridgeTables(epoch)
    if not Metrostroi then error("Metrostroi выгружен во время управления сетью") end
    epoch.bridge = type(Metrostroi.Feeder) == "table"
    if not epoch.bridge then return end
    for _, name in ipairs({"Voltages", "Currents", "FeedersOn", "CurrentLimits", "VoltagesLimits", "VoltageRestoreTimers"}) do
        if type(Metrostroi[name]) ~= "table" then Metrostroi[name] = {} end
    end
    if epoch.bridgeRefs.CurrentLimits ~= Metrostroi.CurrentLimits or
        epoch.bridgeRefs.VoltagesLimits ~= Metrostroi.VoltagesLimits then
        -- MetroPack.Load/Initialize replaces its tables. Import its topology,
        -- then apply the current ATG profile to the new initialization.
        if epoch.bridgeRefs.CurrentLimits then
            local topology, occupied = {}, {}
            for _, name in ipairs({"FeedersOn", "Voltages", "CurrentLimits", "VoltagesLimits"}) do
                for feeder in pairs(Metrostroi[name]) do topology[feeder] = true end
            end
            for bogey in pairs(P.Bogeys) do
                if IsValid(bogey) and bogey.Feeder ~= nil then occupied[bogey.Feeder] = true end
            end
            for feeder in pairs(P.MapFeeders) do
                if not topology[feeder] then
                    P.MapFeeders[feeder] = nil
                    local id = P.SectionID(feeder)
                    local state = P.Sections[id]
                    if state then
                        state.mapOwned = false
                        if occupied[feeder] then
                            state.lastUsed, P.CreatedFeeders[feeder] = CurTime(), true
                        else
                            for _, key in ipairs({"kwh_draw", "kwh_regen", "trips"}) do
                                P.RetiredTotals[key] = P.RetiredTotals[key] + P.Finite(state[key])
                            end
                            P.Sections[id], P.CreatedFeeders[feeder] = nil, nil
                        end
                    end
                end
            end
        end
        epoch.bridgeRefs.CurrentLimits = Metrostroi.CurrentLimits
        epoch.bridgeRefs.VoltagesLimits = Metrostroi.VoltagesLimits
        epoch.bridgeRecords = {}
        epoch.bridgeCreated = {}
    end
end

function P.SyncFeederBridge()
    local epoch = P.Ownership
    if not epoch or not epoch.active then return end
    bridgeTables(epoch)
    if not epoch.bridge then return end
    for feeder in pairs(Metrostroi.FeedersOn) do
        local state = P.EnsureSection(feeder)
        if not P.CreatedFeeders[feeder] and not epoch.bridgeCreated[feeder] then
            P.MapFeeders[feeder], state.mapOwned = true, true
        end
    end
    for _, state in pairs(P.Sections) do
        local feeder = state.feeder
        if feeder ~= nil then
            local record = epoch.bridgeRecords[feeder]
            if not record then
                record = {original = {}, written = {}}
                for _, name in ipairs(bridgeFields) do record.original[name] = Metrostroi[name][feeder] end
                local deadline = record.original.VoltageRestoreTimers
                record.externalUntil = validNumber(deadline, CurTime(), CurTime() + 86400) and deadline or nil
                epoch.bridgeRecords[feeder] = record
            else
                local current, voltage = Metrostroi.CurrentLimits[feeder], Metrostroi.VoltagesLimits[feeder]
                if current ~= record.written.CurrentLimits and validNumber(current, 0, 50000) then
                    record.current, record.original.CurrentLimits = current, current
                end
                if voltage ~= record.written.VoltagesLimits and validNumber(voltage, 0, 1000) then
                    record.voltage, record.original.VoltagesLimits = voltage, voltage
                end
                local deadline = Metrostroi.VoltageRestoreTimers[feeder]
                if deadline ~= record.written.VoltageRestoreTimers then
                    record.externalUntil = validNumber(deadline, CurTime(), CurTime() + 86400) and deadline or nil
                    record.original.VoltageRestoreTimers = deadline
                end
            end
            if Metrostroi.FeedersOn[feeder] == nil then
                Metrostroi.FeedersOn[feeder] = true
                if not state.mapOwned then epoch.bridgeCreated[feeder] = true end
            end
            local current = record.current or P.Config.current_limit
            local voltage = record.voltage or P.Config.source_max
            Metrostroi.CurrentLimits[feeder], record.written.CurrentLimits = current, current
            Metrostroi.VoltagesLimits[feeder], record.written.VoltagesLimits = voltage, voltage
            if record.configBase ~= P.Config or record.configCurrent ~= current or record.configVoltage ~= record.voltage then
                local config = {}
                for key, value in pairs(P.Config) do config[key] = value end
                config.current_limit = math.max(1, current)
                if record.voltage ~= nil then
                    config.source_min, config.source_max = voltage, voltage
                    config.floor_voltage = math.min(config.floor_voltage, voltage)
                end
                record.config, record.configBase = config, P.Config
                record.configCurrent, record.configVoltage = current, record.voltage
            end
            state.bridgeConfig, state.bridgeOff = record.config, Metrostroi.FeedersOn[feeder] == false or voltage == 0 or current == 0
            state.bridgeRestoreUntil = record.externalUntil or 0
        end
    end
end

function P.ForgetFeederState(state)
    local epoch = P.Ownership
    local feeder = state.feeder
    if not epoch or not epoch.bridgeCreated[feeder] or not Metrostroi then return end
    local record = epoch.bridgeRecords[feeder]
    if record then
        for _, name in ipairs(bridgeFields) do
            local values = Metrostroi[name]
            if type(values) == "table" and values[feeder] == record.written[name] then values[feeder] = nil end
        end
    end
    if Metrostroi.FeedersOn and Metrostroi.FeedersOn[feeder] == true then Metrostroi.FeedersOn[feeder] = nil end
    epoch.bridgeRecords[feeder], epoch.bridgeCreated[feeder] = nil, nil
end

function P.FeederIsOff(feeder)
    if feeder == nil or not Metrostroi or type(Metrostroi.Feeder) ~= "table" then return false end
    local state = P.Sections and P.Sections[P.SectionID(feeder)]
    return Metrostroi.FeedersOn and Metrostroi.FeedersOn[feeder] == false or state and state.bridgeOff or false
end

-- Pickups read ATG's state, rather than shared values that another addon may
-- have overwritten between model ticks. Real isolators still act immediately.
function P.SupplyVoltage(feeder,ent,cable)
    if not P.Active or not Metrostroi or not P.Sections then return 0 end
    local master = GetConVar("metrostroi_voltage")
    if P.ManualOff or P.DispatchHold or master and master:GetFloat() <= 0 then return 0 end
    local now = CurTime()
    if P.DispatchIsolationIssue and P.DispatchIsolationIssue(now) then return 0 end
    local state,branch,metres
    if P.ResolvePowerSection then state,branch,metres = P.ResolvePowerSection(ent,feeder)
    else state = P.EnsureSection(feeder) end
    return P.SectionSupplyVoltage(state,feeder,not cable and branch or nil,metres,now)
end

function P.SectionSupplyVoltage(state,feeder,branch,metres,now)
    if state.zoneOff or not state.zone and P.FeederIsOff(feeder) then return 0 end
    if state.zone and P.DispatchSupplyUnavailable and P.DispatchSupplyUnavailable(state.zone, now) then return 0 end
    if state.event and state.event.kind == "blackout" and state.event.untilTime > now then return 0 end
    if P.Config.protection and state.tripped_until > now then return 0 end
    if state.zone then
        local voltage=P.Physics and P.Physics.VoltageAt(state,branch,metres) or state.voltage
        return math.max(0,math.min(P.Finite(voltage),state.zoneConfig.source_max))
    end
    local deadline = feeder == nil and Metrostroi.VoltageRestoreTimer or
        Metrostroi.VoltageRestoreTimers and Metrostroi.VoltageRestoreTimers[feeder]
    if validNumber(deadline, now + 0.000001, now + 86400) then return 0 end
    if feeder == nil and (P.ExternalRestoreUntil or 0) > now or (state.bridgeRestoreUntil or 0) > now then return 0 end
    return math.max(0, P.Finite(state.voltage))
end

function P.ExportFeederState(state, now)
    local epoch = P.Ownership
    if not epoch or not epoch.bridge or state.feeder == nil then return end
    local record = epoch.bridgeRecords[state.feeder]
    if not record then return end
    local deadline = P.Config.protection and state.tripped_until > now and state.tripped_until or nil
    if record.externalUntil and record.externalUntil > now then deadline = math.max(deadline or 0, record.externalUntil) end
    Metrostroi.VoltageRestoreTimers[state.feeder] = deadline
    record.written.VoltageRestoreTimers = deadline
end

function P.BeginOwnership(bogeyTable)
    if P.Ownership and P.Ownership.active then P.EndOwnership() end
    local initialHook = (hook.GetTable().Think or {})[POWER_HOOK]
    local epoch = {active = true, initialHook = initialHook, previousHook = initialHook,
        initialBogey = bogeyTable.CheckVoltage, previousBogey = bogeyTable.CheckVoltage,
        prototype = bogeyTable, instances = setmetatable({}, {__mode = "k"}),
        add = hook.Add, remove = hook.Remove, reclaims = 0,
        bridge = false, bridgeRefs = {}, bridgeRecords = {}, bridgeCreated = {}}
    P.Ownership = epoch
    P.OriginalHook, P.OriginalBogeyCheck, P.BogeyTable = initialHook, epoch.initialBogey, bogeyTable
    epoch.controller = function(...)
        if epoch.active and P.Active then return P.GridController(...) end
        if type(epoch.initialHook) == "function" then return epoch.initialHook(...) end
    end
    P.Controller = epoch.controller
    epoch.bogey = bogeyWrapper(epoch, epoch.initialBogey)
    P.BogeyWrapper, bogeyTable.CheckVoltage = epoch.bogey, epoch.bogey
    epoch.addWrapper = function(event, name, fn, ...)
        if epoch.active and event == "Think" and name == POWER_HOOK and fn ~= epoch.controller and type(fn) == "function" then
            epoch.previousHook = fn
            changed(epoch)
            return epoch.add(event, name, epoch.controller, ...)
        end
        return epoch.add(event, name, fn, ...)
    end
    hook.Add = epoch.addWrapper
    -- Removing this one hook while ATG owns it is treated as another requested
    -- replacement. All unrelated events and names retain the original API.
    if type(epoch.remove) == "function" then
        epoch.removeWrapper = function(event, name, ...)
            if epoch.active and event == "Think" and name == POWER_HOOK then
                epoch.previousHook = nil
                changed(epoch)
                return
            end
            return epoch.remove(event, name, ...)
        end
        hook.Remove = epoch.removeWrapper
    end
    epoch.add("Think", POWER_HOOK, epoch.controller)
end

function P.MaintainOwnership()
    local epoch = P.Ownership
    if not epoch or not epoch.active then error("ATG потерял состояние владельца сети") end
    if not Metrostroi then error("Metrostroi выгружен во время управления сетью") end
    local current = (hook.GetTable().Think or {})[POWER_HOOK]
    if current ~= epoch.controller then
        epoch.previousHook = current
        changed(epoch)
        epoch.add("Think", POWER_HOOK, epoch.controller)
    end
    local stored = scripted_ents.GetStored("gmod_train_bogey")
    local prototype = stored and stored.t
    if prototype ~= epoch.prototype then
        if epoch.prototype.CheckVoltage == epoch.bogey then epoch.prototype.CheckVoltage = epoch.previousBogey end
        if not prototype then error("Таблица тележек Metrostroi выгружена") end
        epoch.prototype, epoch.previousBogey = prototype, prototype.CheckVoltage
        P.BogeyTable = prototype
        changed(epoch)
    elseif prototype.CheckVoltage ~= epoch.bogey then
        epoch.previousBogey = prototype.CheckVoltage
        changed(epoch)
    end
    prototype.CheckVoltage = epoch.bogey
    for ent in pairs(P.Bogeys) do if IsValid(ent) then P.OwnBogey(ent) end end
    P.SyncFeederBridge()
end

function P.EndOwnership(skipCatchUp)
    local epoch = P.Ownership
    if not epoch or not epoch.active then return end
    epoch.active = false
    if hook.Add == epoch.addWrapper then hook.Add = epoch.add end
    if epoch.removeWrapper and hook.Remove == epoch.removeWrapper then hook.Remove = epoch.remove end
    local current = (hook.GetTable().Think or {})[POWER_HOOK]
    if current == epoch.controller then
        if type(epoch.previousHook) == "function" then epoch.add("Think", POWER_HOOK, epoch.previousHook)
        elseif type(epoch.remove) == "function" then epoch.remove("Think", POWER_HOOK)
        else (hook.GetTable().Think or {})[POWER_HOOK] = nil end
    end
    if epoch.prototype.CheckVoltage == epoch.bogey then epoch.prototype.CheckVoltage = epoch.previousBogey end
    for ent, record in pairs(epoch.instances) do
        if IsValid(ent) and rawget(record.table, "CheckVoltage") == record.wrapper then
            record.table.CheckVoltage = record.previous
        end
    end
    if Metrostroi then
        for feeder, record in pairs(epoch.bridgeRecords) do
            for _, name in ipairs(bridgeFields) do
                local values = Metrostroi[name]
                if type(values) == "table" and values[feeder] == record.written[name] then
                    values[feeder] = record.original[name]
                end
            end
            if epoch.bridgeCreated[feeder] and Metrostroi.FeedersOn and Metrostroi.FeedersOn[feeder] == true then
                Metrostroi.FeedersOn[feeder] = nil
            end
        end
        -- Advance the restored controller's time accumulator once, preserving
        -- energy so the inactive period cannot be charged as one enormous tick.
        local restored = (hook.GetTable().Think or {})[POWER_HOOK]
        if not skipCatchUp and type(restored) == "function" and restored == epoch.previousHook then
            local energy = Metrostroi.TotalkWh
            local ok, err = pcall(restored)
            Metrostroi.TotalkWh = energy
            if not ok then epoch.lastError = tostring(err):sub(1, 256) end
        end
    end
end

function P.GetOwnershipStatus()
    local epoch = P.Ownership
    if not epoch then return {mode = "waiting", displaced = 0, reclaim_count = 0, feeder_bridge = false} end
    local displaced = type(epoch.previousHook) == "function" and 1 or 0
    if type(epoch.previousBogey) == "function" then displaced = displaced + 1 end
    for _, record in pairs(epoch.instances) do if type(record.previous) == "function" then displaced = displaced + 1 end end
    return {mode = epoch.active and P.Active and "authoritative" or "released",
        displaced = displaced, reclaim_count = epoch.reclaims, feeder_bridge = epoch.bridge,
        bogey_source = source(epoch.previousBogey), hook_source = source(epoch.previousHook),
        last_error = epoch.lastError or ""}
end
