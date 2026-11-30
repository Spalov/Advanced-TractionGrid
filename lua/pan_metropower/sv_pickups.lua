if not SERVER then return end
local P = PanMetroPower

-- ATG owns the collector calculation while its controller is active. Calling
-- another addon's CheckVoltage here would let it write a second, conflicting
-- supply after ATG has calculated the grid.
P.PickupErrors = setmetatable({}, {__mode = "k"})
local STATE_FIELDS = {"ContactStates", "ContactDisables", "NextStates", "PlayTime", "Connectors"}
local supportCache = {}

local function number(value, fallback)
    if type(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then
        return fallback or 0
    end
    return value
end
local function clamp(value, low, high) return math.max(low, math.min(high, value)) end
local function world(bogey, position) return bogey:LocalToWorld(position) end

local function play(path, position, level, pitch, volume)
    if sound and sound.Play then sound.Play(path, position, level, pitch, volume) end
end

local function spark(bogey, position, volume)
    if not EffectData or not util.Effect then return end
    local effect = EffectData()
    effect:SetOrigin(position)
    effect:SetNormal(Vector(0, 0, -1))
    util.Effect("stunstickimpact", effect, true, true)
    if ents and ents.Create then
        local light = ents.Create("light_dynamic")
        if IsValid(light) then
            light:SetPos(position)
            light:SetKeyValue("_light", "100 220 255")
            light:SetKeyValue("style", 0)
            light:SetKeyValue("distance", 256)
            light:SetKeyValue("brightness", 5)
            light:Spawn()
            light:Fire("TurnOn", "", "0")
            -- A single expiry callback avoids a Think hook for every arc.
            timer.Simple(0.1, function() if IsValid(light) then light:Remove() end end)
        end
    end
    play("subway_trains/bogey/spark.mp3", position, 75, math.random(100, 150), volume)
end

local function contact(bogey, position, direction, index, cablePosition)
    if not position or type(bogey.LocalToWorld) ~= "function" or not util.TraceHull then return false end
    local parent = type(bogey.GetNW2Entity) == "function" and bogey:GetNW2Entity("TrainEntity") or bogey.Train
    local filter = IsValid(parent) and {parent, bogey} or {bogey}
    local result = util.TraceHull({
        start = world(bogey, position), endpos = world(bogey, position + direction * 10),
        mask = -1, filter = filter,
        mins = Vector(-2, -2, -2), maxs = Vector(2, 2, 2)
    })
    if type(result) ~= "table" or not result.Hit then return false end
    if result.HitWorld then return true end
    local hit = result.Entity
    if not IsValid(hit) or type(hit.GetClass) ~= "function" then return false end
    local class = hit:GetClass()
    if class == "gmod_track_udochka" then
        local attached = bogey.Connectors[index]
        if attached == hit and hit.Coupled == nil then bogey.Connectors[index] = nil end
        if not IsValid(attached) and not IsValid(hit.Coupled) and not hit.Timer
            and hit.CoupledWith ~= bogey and cablePosition and constraint and constraint.Weld then
            hit:SetPos(world(bogey, cablePosition))
            hit:SetAngles(bogey:GetAngles())
            if IsValid(constraint.Weld(bogey, hit, 0, 0, 33000, true, false)) then
                hit:SetPos(world(bogey, cablePosition))
                hit:SetAngles(bogey:GetAngles())
                hit.Coupled = bogey
                bogey.Connectors[index] = hit
                play("udochka_connect.wav", hit:GetPos())
                timer.Simple(0, function()
                    if IsValid(hit) and type(hit.IsPlayerHolding) == "function" and hit:IsPlayerHolding() then
                        hit:ForcePlayerDrop()
                        if IsValid(hit.LastPickup) and hit.LastPickup:IsPlayer() then hit.LastPickup:DropObject() end
                    end
                end)
            end
        end
        return false
    end
    if class == "player" then
        local voltage = math.max(0, number(bogey.Voltage))
        if voltage >= 40 then
            local positionHit = hit:GetPos()
            bogey.VoltageDropByTouch = number(bogey.VoltageDropByTouch) + 1
            if util.BlastDamage then util.BlastDamage(hit, hit, positionHit, 64, 3 * voltage) end
            if EffectData and util.Effect then
                local effect = EffectData()
                effect:SetOrigin(positionHit + Vector(0, 0, -16 + math.random() * 40))
                util.Effect("cball_explode", effect, true, true)
            end
            play("ambient/energy/zap" .. math.random(1, 3) .. ".wav", positionHit, 75, math.random(100, 150), 1)
        end
        return false
    end
    return true
end

local function contactChanged(bogey, index, now, position)
    if not bogey.ContactStates[index] then return end
    bogey.VoltageDrop = -40 * (0.5 + 0.5 * math.random())
    local elapsed = now - number(bogey.PlayTime[index])
    bogey.PlayTime[index] = now
    local volume = elapsed < 1 and 0.43 or 0.53
    if not position or type(bogey.LocalToWorld) ~= "function" then return end
    position = world(bogey, position)
    play("subway_trains/bogey/tr_" .. math.random(1, 5) .. ".wav", position, 65, math.random(90, 120), volume)
    if math.random() > clamp(1 - number(bogey.MotorPower) / 2, 0, 1) then spark(bogey, position, volume) end
end

local function supply(feeder,bogey,cable)
    if P.Active then
        -- Shared Metrostroi exports are compatibility outputs. A foreign
        -- direct writer must not change collector voltage between grid ticks.
        if type(P.SupplyVoltage) ~= "function" then return 0 end
        return math.max(0, number(P.SupplyVoltage(feeder,bogey,cable)))
    end
    local M = Metrostroi or {}
    if P.FeederIsOff and P.FeederIsOff(feeder) then return 0 end
    local voltage
    if type(M.Voltages) == "table" and feeder ~= nil then voltage = M.Voltages[feeder] end
    if voltage == nil then voltage = M.Voltage end
    if voltage == nil then voltage = 750 end
    return math.max(0, number(voltage))
end

local function virtualSupply(requireRail, now)
    if not requireRail then return true end
    -- Current Metrostroi/MEL supplies maps without a complete third-rail
    -- layout virtually. A missing or broken map API does not bypass contacts.
    if Metrostroi and type(Metrostroi.MapHasFullSupport) == "function" then
        local fn = Metrostroi.MapHasFullSupport
        if supportCache.fn ~= fn or supportCache.generation ~= P.Generation
            or now >= (supportCache.nextCheck or 0) or now < (supportCache.checkedAt or 0) then
            local ok, supported = pcall(fn)
            supportCache = {fn = fn, generation = P.Generation, checkedAt = now,
                nextCheck = now + 1, virtual = ok and supported == false}
        end
        return supportCache.virtual
    end
    return false
end

function P.CheckBogeyVoltage(bogey, deltaTime)
    local now = CurTime()
    for _, field in ipairs(STATE_FIELDS) do
        if type(bogey[field]) ~= "table" then bogey[field] = {} end
    end
    -- MEL uses the same table for these fields in virtual mode. Separate them
    -- before comparisons so a later physical contact change remains visible.
    if bogey.ContactStates == bogey.NextStates then
        bogey.ContactStates = {bogey.NextStates[1] == true, bogey.NextStates[2] == true}
    end
    local requireRail = P.RequireRail
    if requireRail == nil then
        local cvar = GetConVar("metrostroi_train_requirethirdrail")
        requireRail = not cvar or cvar:GetBool()
    end
    local virtual = virtualSupply(requireRail, now)
    local previous = P.BogeySupply and P.BogeySupply[bogey]
    local feederVoltage = supply(bogey.Feeder,bogey)
    local availableVoltage = feederVoltage
    for index = 1, 2 do
        local cable = bogey.Connectors[index]
        if IsValid(cable) and cable.Coupled == bogey and cable.Power then
            availableVoltage = math.max(availableVoltage, supply(nil,bogey,true))
        end
    end
    -- A feeder shut down since the last entity tick must also stop electrical
    -- touch damage on this tick. Existing contact/cable supply bounds it.
    bogey.Voltage = math.max(0, math.min(number(bogey.Voltage), availableVoltage))
    local touchVoltage = bogey.Voltage
    bogey.VoltageDrop = number(bogey.VoltageDrop)
    bogey.VoltageDropByTouch = number(bogey.VoltageDropByTouch)
    local checkTime = number(bogey.CheckTimeout, now - 0.251)
    if virtual then
        bogey.CheckTimeout, bogey.VoltageDrop, bogey.VoltageDropByTouch = now, 0, 0
        for index = 1, 2 do
            local enabled = not bogey.DisableContacts and not bogey.DisableContactsManual and not bogey.ContactDisables[index]
            bogey.ContactStates[index], bogey.NextStates[index] = enabled, enabled
        end
    elseif now - checkTime > 0.25 or checkTime > now or (previous and previous.virtual) then
        bogey.CheckTimeout, bogey.VoltageDropByTouch = now, 0
        for index = 1, 2 do
            local state = false
            local position, cablePosition
            if not bogey.DisableContacts and not bogey.DisableContactsManual and not bogey.ContactDisables[index] then
                if index == 1 then
                    position, cablePosition = bogey.PantLPos, bogey.PantLCPos
                else
                    position, cablePosition = bogey.PantRPos, bogey.PantRCPos
                end
                local ok, result = pcall(contact, bogey, position, Vector(0, index == 1 and -1 or 1, 0), index, cablePosition)
                if ok then state = result == true
                else P.PickupErrors[bogey] = {time = now, side = index, message = tostring(result)} end
            end
            bogey.NextStates[index] = state
            if state ~= (bogey.ContactStates[index] == true) then
                bogey.ContactStates[index] = state
                local ok, err = pcall(contactChanged, bogey, index, now, position)
                if not ok then P.PickupErrors[bogey] = {time = now, side = index, message = tostring(err)} end
            end
        end
    end
    -- Explicit collector isolation takes effect immediately, without waiting
    -- for the next trace. Depot cables remain a separate source as in Metrostroi.
    for index = 1, 2 do
        if bogey.DisableContacts or bogey.DisableContactsManual or bogey.ContactDisables[index] then
            bogey.ContactStates[index], bogey.NextStates[index] = false, false
        end
    end
    local dt = clamp(number(deltaTime), 0, 0.1)
    bogey.VoltageDrop = clamp(bogey.VoltageDrop * (1 - 10 * dt), -30, 30)
    local voltage = 0
    for index = 1, 2 do
        if bogey.ContactStates[index] then
            voltage = math.max(voltage, feederVoltage)
        else
            local cable = bogey.Connectors[index]
            if IsValid(cable) and cable.Coupled == bogey then
                if cable.Power then voltage = math.max(voltage, supply(nil,bogey,true)) end
            else bogey.Connectors[index] = nil end
        end
    end
    -- A zero supply must stay zero. Contact bounce cannot energize a tripped
    -- section, and an unpowered cable cannot overwrite another live pickup.
    bogey.Voltage = voltage > 0 and math.max(0, voltage + bogey.VoltageDrop) or 0
    bogey.DropByPeople = touchVoltage * math.max(0, bogey.VoltageDropByTouch) / 0.613
    if P.BogeySupply then
        local observed = previous or {}
        observed.time, observed.requireRail, observed.feeder, observed.virtual = now, requireRail, bogey.Feeder, virtual
        P.BogeySupply[bogey] = observed
    end
    return bogey.Voltage
end
