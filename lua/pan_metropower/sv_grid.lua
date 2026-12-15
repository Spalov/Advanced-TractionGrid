if not SERVER then return end
local P = PanMetroPower
local E = P.Physics
if not P.TrainLoad then include("pan_metropower/sv_trains.lua") end
if P.Active and P.Release and P.Release("Перезагрузка аддона") == false then return end
local HOOK = "Metrostroi_ElectricConsumptionThink"
P.Active = false
P.Sections = {}
P.Trains = setmetatable({}, {__mode = "k"})
P.Bogeys = setmetatable({}, {__mode = "k"})
P.TrainCache=setmetatable({}, {__mode="k"})
P.RowsByTrain=setmetatable({}, {__mode="k"})
P.BogeySupply=setmetatable({}, {__mode="k"})
-- Preserve provenance across controller restarts. Entries created by us must
-- not become permanent map topology merely because we exported their voltage.
P.CreatedFeeders=P.CreatedFeeders or {}
P.Generation=(P.Generation or 0)+1
local generation=P.Generation
P.Events = P.Events or {}
P.ManualOff = false
P.Reason = "Ожидание Metrostroi"
P.Map = string.lower(game.GetMap()):gsub("[^a-z0-9_%-]", "_")
P.ConfigPath = "pan_metropower/" .. P.Map .. ".json"
file.CreateDir("pan_metropower")

local function finite(value, fallback)
    if type(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then return fallback or 0 end
    return value
end
P.Finite = finite
local function clamp(value, low, high) return math.max(low, math.min(high, finite(value))) end

function P.IsOperator(ply)
    return not IsValid(ply) or (ply:IsPlayer() and (ply:IsAdmin() or ply:IsSuperAdmin()))
end

function P.Log(message, ply)
    P.EventRevision=(P.EventRevision or 0)+1
    P.SnapshotCache=nil
    local actor = IsValid(ply) and (ply:Nick() .. " [" .. ply:SteamID() .. "]") or "SERVER"
    local text = (actor .. ": " .. tostring(message)):gsub("[\r\n]", " "):sub(1, 700)
    local time = os.date("%Y-%m-%d %H:%M:%S")
    table.insert(P.Events, 1, {time = time, text = text})
    while #P.Events > 40 do table.remove(P.Events) end
    local path = "pan_metropower/events.txt"
    if (file.Size(path, "DATA") or 0) > 262144 then
        file.Write("pan_metropower/events.previous.txt", file.Read(path, "DATA") or "")
        file.Write(path, "")
    end
    file.Append(path, time .. " " .. text .. "\n")
    print("[ATG] " .. text)
end

-- Only the untouched, complete factory file may opt into safer startup values.
-- A saved administrator action increments revision; even an identical edited
-- profile must remain under that administrator's control.
local legacyFactory = {
    enabled=true, source_min=740, source_max=825, fluctuation_min=3, fluctuation_max=8,
    slew_rate=22, ripple=2, resistance=0.018, floor_voltage=480, current_limit=12000,
    trip_delay=3, reclose_delay=10, recovery_rate=120, regen_efficiency=0.65,
    auxiliary_current=8, protection=true, compressor_enabled=true, generic_enabled=true,
    simulation_interval=0.1, telemetry_interval=1
}
local function isUntouchedFactory(saved)
    if saved.revision ~= 1 or type(saved.config.train_overrides) ~= "table"
        or next(saved.config.train_overrides) ~= nil then return false end
    for key, value in pairs(legacyFactory) do
        if saved.config[key] ~= value then return false end
    end
    return true
end

local function decodeConfig(raw)
    if type(raw) ~= "string" or #raw > 32768 then return nil end
    -- Train adapter IDs ("717", "540", etc.) are strings, even when numeric-looking.
    local ok,saved=pcall(util.JSONToTable,raw,false,true)
    if not ok or type(saved) ~= "table" or saved.format ~= 1 or type(saved.config) ~= "table" then return nil end
    local envelope = saved.gslpe
    if type(envelope)=="table" and finite(envelope.format) > P.EngineSettingsFormat then return nil,nil,nil,"future" end
    local settings = P.LegacyEngineSettings
    if envelope ~= nil then
        if type(envelope)~="table" or envelope.format~=P.EngineSettingsFormat then return nil end
        settings = P.ValidateEngineSettings(envelope.settings)
        if not settings then return nil end
    end
    local config = P.ValidateConfig(saved.config, envelope and P.Defaults or P.Profiles.arcade)
    -- Partial legacy files can rely on the old 480 V default floor.
    if not config and not envelope then config = P.ValidateConfig(saved.config, legacyFactory) end
    if not config then return nil end
    config.gslpe = assert(P.ValidateEngineSettings(settings))
    return config, math.floor(clamp(saved.revision or 1, 1, P.ConfigRevisionLimit)), isUntouchedFactory(saved)
end

function P.SaveConfig(config, revision)
    if P.ConfigReadOnly then return false,"Настройки доступны для чтения. Проверьте файлы и перезапустите карту." end
    local persisted = {}
    for key,value in pairs(config) do
        if key~="rail_ohm_km" and key~="rail_feed_end" and key~="gslpe" then persisted[key]=value end
    end
    local raw = util.TableToJSON({format = 1, revision = revision, config = persisted,
        gslpe = {format = P.EngineSettingsFormat, settings = config.gslpe or P.EngineDefaults}}, true)
    if not raw or #raw>32768 then return false,"Настройки превышают допустимый размер" end
    local old = file.Read(P.ConfigPath, "DATA")
    local valid,_,_,loadError=decodeConfig(old)
    if loadError=="future" then return false,"Файл создан более новой версией gSLPE." end
    if old and not valid then
        local archive=P.ConfigPath..".invalid.txt"
        file.Write(archive,old)
        if file.Read(archive,"DATA")~=old then return false,"Не удалось сохранить повреждённый файл отдельно" end
    end
    file.Write(P.ConfigPath .. ".tmp.json", raw)
    if file.Read(P.ConfigPath .. ".tmp.json", "DATA") ~= raw then return false, "Ошибка записи временного файла" end
    if valid then
        file.Write(P.ConfigPath .. ".backup.json", old)
        if file.Read(P.ConfigPath .. ".backup.json", "DATA") ~= old then
            return false, "Не удалось записать резервную копию; настройки не изменены"
        end
    end
    file.Write(P.ConfigPath, raw)
    if file.Read(P.ConfigPath, "DATA") ~= raw then
        if old then file.Write(P.ConfigPath,old) else file.Delete(P.ConfigPath) end
        if file.Read(P.ConfigPath,"DATA")~=old then
            P.ConfigReadOnly=true
            return false,"Исходные настройки не восстановились. Запись заблокирована до перезапуска карты."
        end
        return false,"Не удалось записать настройки"
    end
    file.Delete(P.ConfigPath .. ".tmp.json")
    return true
end

do
    local raw = file.Read(P.ConfigPath, "DATA")
    local config, revision, upgradeFactory, loadError = decodeConfig(raw)
    P.ConfigReadOnly=loadError=="future"
    local repairPrimary = raw ~= nil and config == nil
    if not config then
        local backupError
        config, revision, upgradeFactory, backupError = decodeConfig(file.Read(P.ConfigPath .. ".backup.json", "DATA"))
        P.ConfigReadOnly=P.ConfigReadOnly or backupError=="future"
        if P.ConfigReadOnly then
            P.Log("Настройки созданы более новой версией gSLPE. Запись заблокирована.")
        elseif config or raw then
            P.Log(config and "Восстановлена резервная копия настроек" or "Файл настроек повреждён; загружены стандартные значения")
        end
    end
    local migrationSaved = false
    if upgradeFactory and not P.ConfigReadOnly then
        local recommended = P.ValidateConfig(P.Profiles.arcade)
        local ok, err = P.SaveConfig(recommended, revision + 1)
        if ok then
            config, revision, migrationSaved = recommended, revision + 1, true
            P.Log("Применён стабильный стартовый профиль 1.3.1; прежний заводской профиль сохранён в резервной копии")
        else
            P.Log("Не удалось обновить стартовый профиль; прежние настройки сохранены: " .. tostring(err))
        end
    end
    P.Config = config or P.ValidateConfig({}, P.Defaults)
    P.Revision = revision or 1
    if not P.ConfigReadOnly and not migrationSaved and (not raw or not config or repairPrimary) then
        local ok, err = P.SaveConfig(P.Config, P.Revision)
        if not ok then P.Log(err) end
    end
end

function P.SectionID(feeder)
    if feeder == nil or feeder == false then return "global" end
    if type(feeder) ~= "number" and type(feeder) ~= "string" then return "global" end
    if type(feeder)=="number" and (feeder~=feeder or math.abs(feeder)==math.huge) then return "global" end
    if type(feeder)=="string" and (#feeder>64 or feeder=="") then return "global" end
    return "f:" .. type(feeder) .. ":" .. tostring(feeder)
end

function P.EnsureSection(feeder)
    local id = P.SectionID(feeder)
    if not P.Sections[id] then
        local state = P.NewState(P.Config, CurTime())
        state.id, state.feeder = id, id ~= "global" and feeder or nil
        state.label = id == "global" and "Общая сеть / деповские кабели" or ("Фидер " .. tostring(feeder))
        state.lastUsed = CurTime()
        state.mapOwned = id == "global" or (P.MapFeeders and P.MapFeeders[feeder]) or false
        if P.AllEvent and P.AllEvent.untilTime > CurTime() then state.event = P.AllEvent end
        P.Sections[id] = state
    end
    return P.Sections[id]
end

local function register(ent)
    if not IsValid(ent) then return end
    local class = ent:GetClass()
    if class == "gmod_train_bogey" then
        P.Bogeys[ent] = true
        if P.Active then P.OwnBogey(ent) end
    end
    if string.sub(class, 1, 12) == "gmod_subway_" and not class:find("^gmod_subway_rearsection") then
        P.Trains[ent] = true
    end
end
hook.Add("OnEntityCreated", "PMP_EntityCache", function(ent) timer.Simple(0, function() if P.Generation==generation then register(ent) end end) end)
hook.Add("EntityRemoved", "PMP_EntityRemoved", function(ent)
    P.Trains[ent], P.Bogeys[ent], P.TrainCache[ent], P.RowsByTrain[ent], P.BogeySupply[ent] = nil, nil, nil, nil, nil
end)

-- Include only electrically connected pickups. Cable connectors draw from the
-- global supply in the installed Metrostroi implementation.
function P.PickupSections(train)
    local ids, seen, pickups = {}, {}, {}
    local requireRail = P.RequireRail
    if requireRail==nil then
        local cv=GetConVar("metrostroi_train_requirethirdrail")
        requireRail=not cv or cv:GetBool()
    end
    local observable=false
    local front,rear
    local function add(feeder,ent,cable)
        local state,branch,metres
        if P.ResolvePowerSection then state,branch,metres = P.ResolvePowerSection(ent,feeder)
        else state = P.EnsureSection(feeder) end
        if not seen[state.id] then ids[#ids + 1], seen[state.id] = state.id, true end
        pickups[#pickups + 1] = {id = state.id, bogey = ent, feeder = feeder,
            branch = not cable and branch or nil, metres = metres, cable = cable}
        return state.id
    end
    for index, key in ipairs(P.TrainPickupKeys(train)) do
        local bogey = train[key]
        if IsValid(bogey) then
            observable=observable or type(bogey.ContactStates)=="table" or type(bogey.Connectors)=="table"
            local rail, cableSection
            for i = 1, 2 do
                local contact=type(bogey.ContactStates)=="table" and bogey.ContactStates[i]
                local disabled=bogey.DisableContacts or bogey.DisableContactsManual
                    or type(bogey.ContactDisables)=="table" and bogey.ContactDisables[i]
                if not disabled and (contact==true or finite(contact)>0) then
                    if not rail then rail=add(bogey.Feeder,bogey) end
                elseif not cableSection and type(bogey.Connectors)=="table" and IsValid(bogey.Connectors[i]) then
                    local cable = bogey.Connectors[i]
                    if cable.Power and cable.Coupled == bogey then cableSection=add(nil,bogey,true) end
                end
            end
            if index==1 then front=rail or cableSection else rear=rail or cableSection end
        end
    end
    -- Unknown pickups can still influence the grid. Explicit contact gaps or
    -- an explicitly zero collector voltage ALWAYS suppress this estimate.
    local collector=type(train.TR)=="table" and train.TR.Main750V or nil
    local estimated=false
    if #ids==0 and not observable and P.Config.generic_enabled and (not requireRail or finite(collector)>0) then
        add(nil); estimated=true
    end
    return ids,estimated,front,rear,pickups
end

local function retireUnusedSections(now, releasing)
    local occupied={}
    if releasing then
        for bogey in pairs(P.Bogeys or {}) do
            if IsValid(bogey) then occupied[P.SectionID(bogey.Feeder)]=true end
        end
    end
    for id,state in pairs(P.Sections) do
        local activeEvent=state.event and finite(state.event.untilTime)>now
        local dormant=now-finite(state.lastUsed)>=60 and not activeEvent
            and finite(state.tripped_until)<=now and finite(state.heat)<=0.001
        if state.feeder~=nil and not state.mapOwned and not occupied[id] and (releasing or dormant) then
            -- Only remove values still owned by our last export. Foreign
            -- writers retain their entries even if our local section expires.
            if Metrostroi and Metrostroi.Voltages and Metrostroi.Voltages[state.feeder]==state.exportedVoltage then
                Metrostroi.Voltages[state.feeder]=nil
            end
            if Metrostroi and Metrostroi.Currents and Metrostroi.Currents[state.feeder]==state.exportedCurrent then
                Metrostroi.Currents[state.feeder]=nil
            end
            P.CreatedFeeders[state.feeder]=nil
            if P.ForgetFeederState then P.ForgetFeederState(state) end
            if P.RetiredTotals then
                for _,key in ipairs({"kwh_draw","kwh_regen","trips"}) do
                    P.RetiredTotals[key]=P.RetiredTotals[key]+finite(state[key])
                end
            end
            P.Sections[id]=nil
        end
    end
end

function P.Release(reason)
    if E.StopSalix then
        local released, issue = E.StopSalix()
        if not released then
            -- Keep the previous Think hook suspended until the lease is closed.
            P.PendingRelease, P.Reason, P.SnapshotCache = reason or "Отключено", issue, nil
            return false
        end
    end
    P.PendingRelease = nil
    if P.Active then
        retireUnusedSections(CurTime(),true)
        if Metrostroi and Metrostroi.VoltageRestoreTimer == P.ManagedRestoreTimer then
            Metrostroi.VoltageRestoreTimer = P.OriginalRestoreTimer or 0
        end
        if P.EndOwnership then P.EndOwnership(E.GslpeNative and E.GslpeNative.status == "blocked") end
    end
    P.Active = false
    P.BogeySupply=setmetatable({}, {__mode="k"})
    P.Totals=nil
    P.SnapshotCache=nil
    P.Reason = reason or "Отключено"
    return true
end

-- Contacts describe the physical connection. Only live sources share demand;
-- a dead section must not absorb half a wagon's load at a section boundary.
function P.AvailableSections(ids, now)
    local available = {}
    for _, id in ipairs(ids) do
        local state = P.Sections[id]
        local event = state and state.event
        local blackout = event and event.kind == "blackout" and event.untilTime > now
        local tripped = state and P.Config.protection and state.tripped_until > now
        -- A deep dip (or the first recovery sample) can also leave a source at
        -- zero without a blackout/trip flag. It cannot share a wagon's demand.
        -- P.Step still runs for unloaded sections, so recovery never deadlocks.
        local externalTrip = state and ((state.feeder == nil and not state.zone and finite(P.ExternalRestoreUntil)>now)
            or finite(state.bridgeRestoreUntil)>now)
        local dispatchOff = state and state.zone and P.DispatchSupplyUnavailable and P.DispatchSupplyUnavailable(state.zone, now)
        if state and finite(state.voltage)>0 and not state.bridgeOff and not state.zoneOff and not dispatchOff and not externalTrip and not blackout and not tripped then available[#available + 1] = id end
    end
    return available
end

local function affectedWagons(zone)
    local section = "zone:" .. zone
    local rows = {}
    for train, row in pairs(P.RowsByTrain) do
        if IsValid(train) then
            for _, id in ipairs(row.contacts or {}) do
                if id==section then rows[#rows+1]={train=train,row=row};break end
            end
        end
    end
    table.sort(rows,function(a,b) return a.row.id<b.row.id end)
    return rows
end

function P.DispatchAffectedWagons(zone)
    local rows=affectedWagons(zone)
    local ids={}
    for i,entry in ipairs(rows) do ids[i]=entry.row.id end
    return #rows,table.concat(ids,",")
end

function P.DispatchWagonDetails(zone)
    local rows=affectedWagons(zone)
    local result={}
    local function label(id)
        local section=P.Sections[id]
        return section and section.label or nil
    end
    for i=1,math.min(24,#rows) do
        local row=rows[i].row
        result[i]={id=row.id,class=row.class,front=label(row.pickupFront),rear=label(row.pickupRear)}
    end
    return result,#rows
end

local driverAlerts=CreateConVar("atg_dispatch_driver_alerts","0",FCVAR_ARCHIVE,
    "Notify drivers of dispatch switching in their power section.",0,1)
function P.DispatchNotifyDrivers(zone,message)
    if not driverAlerts:GetBool() then return end
    local sent={}
    for _,entry in ipairs(affectedWagons(zone)) do
        local seat=entry.train.DriverSeat
        local driver=IsValid(seat) and seat.GetDriver and seat:GetDriver()
        if IsValid(driver) and driver:IsPlayer() and not sent[driver] then
            sent[driver]=true
            driver:ChatPrint("[ATG] "..message)
        end
    end
end

local function updateGrid()
    if not P.Active then return end
    local now = CurTime()
    if now < (P.NextStep or 0) then return end
    if P.PendingRelease then
        P.NextStep = now + 1
        P.Release(P.PendingRelease)
        return
    end
    if E.PrepareSalix then
        local ready, issue = E.PrepareSalix()
        if not ready then
            P.Release(issue)
            return
        end
    end
    -- Reconcile only electrical ownership at the simulation cadence. Named
    -- hook registration is intercepted immediately; prototype/instance writes
    -- are bounded to this scan without invoking any displaced calculator.
    P.MaintainOwnership()
    if P.SyncZoneSections then P.SyncZoneSections() end
    local dt = math.min(0.25, math.max(0, now - (P.LastStep or now)))
    P.LastStep, P.NextStep = now, now + P.Config.simulation_interval
    if Metrostroi.VoltageRestoreTimer ~= P.ManagedRestoreTimer then
        local deadline = finite(Metrostroi.VoltageRestoreTimer)
        P.ExternalRestoreUntil = deadline > now and math.min(deadline,now+86400) or nil
        P.OriginalRestoreTimer = deadline
    end
    local master = GetConVar("metrostroi_voltage")
    P.ExternalOff = master and master:GetFloat() <= 0 or false
    P.DispatchHold = P.DispatchIsolationIssue and P.DispatchIsolationIssue(now) or nil
    local railCvar=GetConVar("metrostroi_train_requirethirdrail")
    P.RequireRail=not railCvar or railCvar:GetBool()
    local loads,connected={},{}
    local engine=P.Config.gslpe or P.EngineDefaults
    P.EnsureSection(nil)
    -- Discovery runs only once per second; pickups register changed feeders
    -- immediately, so this cache never delays a crossing between sections.
    if now>=(P.NextFeederScan or 0) then
        P.NextFeederScan=now+1
        for feeder in pairs(Metrostroi.Voltages or {}) do
            -- Newly introduced external feeder keys are real topology; our
            -- own exports are only an output and must never rediscover us.
            if not P.CreatedFeeders[feeder] then
                P.MapFeeders[feeder]=true
                P.EnsureSection(feeder).mapOwned=true
            end
        end
    end
    for bogey in pairs(P.Bogeys) do
        if IsValid(bogey) then
            local state,branch,metres
            if P.ResolvePowerSection then state,branch,metres=P.ResolvePowerSection(bogey,bogey.Feeder)
            else state=P.EnsureSection(bogey.Feeder) end
            state.lastUsed=now
            local touch=clamp(bogey.DropByPeople,0,100000)
            if touch>0 then E.AddLoad(loads,state,touch,0,branch,metres) end
        else P.Bogeys[bogey]=nil end
    end
    local trainCount,estimatedCount=0,0
    for train in pairs(P.Trains) do
        if not IsValid(train) then P.Trains[train],P.RowsByTrain[train],P.TrainCache[train]=nil,nil,nil
        elseif train.Electric or train.TR or IsValid(train.FrontBogey) or IsValid(train.RearBogey)
            or IsValid(train.MiddleBogey) then
            trainCount=trainCount+1
            -- Isolate malformed third-party entities from the grid controller.
            local ok,err=pcall(function()
                local contacts,estimatedContact,front,rear,pickups=P.PickupSections(train)
                for _,id in ipairs(contacts) do connected[id]=true end
                local live,buses={},{}
                local highest=0
                if not (P.ManualOff or P.ExternalOff or P.DispatchHold) then
                    for _,pickup in ipairs(pickups) do
                        local id=pickup.id
                        if pickup.branch or not buses[id] then
                            pickup.voltage=P.SectionSupplyVoltage(P.Sections[id],pickup.feeder,pickup.branch,pickup.metres,now)
                            if pickup.voltage>0 then
                                live[#live+1]=pickup
                                if not pickup.branch then buses[id]=true end
                                highest=math.max(highest,pickup.voltage)
                            end
                        end
                    end
                end
                local voltage=highest
                local collector=type(train.TR)=="table" and train.TR.Main750V
                if type(collector)=="number" then voltage=math.min(voltage,clamp(collector,0,2000)) end
                local balance=P.TrainLoad(train,voltage,now)
                if balance.quality~="native_total" then estimatedCount=estimatedCount+1 end
                local row={id=train:EntIndex(),class=train:GetClass(),voltage=voltage,
                    current=0,traction=balance.traction,aux=balance.aux,compressor=balance.compressor,
                    regen=0,regen_offered=balance.regen,line_kw=0,line_voltage=0,share=0,feeders=table.concat(contacts,", "),
                    compatible=balance.model=="native",model=balance.model,adapter=balance.adapter,
                    mode=balance.mode,mk=balance.mk,estimated_contact=estimatedContact,
                    quality=balance.quality,adapter_status=balance.adapter_status,contacts=contacts,pickupFront=front,pickupRear=rear}
                local cache=P.TrainCache[train]
                E.Distribute(live,highest,engine,cache and cache.pickups,dt)
                if cache then cache.pickups=live end
                for _,pickup in ipairs(live) do
                    if pickup.weight>0 then
                        local state=P.Sections[pickup.id]
                        state.lastUsed=now
                        E.AddLoad(loads,state,balance.draw*pickup.weight,balance.regen*pickup.weight,
                            pickup.branch,pickup.metres,row,pickup.weight)
                    end
                end
                P.RowsByTrain[train]=row
            end)
            if not ok then
                local previous=P.RowsByTrain[train]
                local report=not previous or now>=(previous.errorUntil or 0)
                P.RowsByTrain[train]={id=train:EntIndex(),class=train:GetClass(),current=0,model="error",
                    errorUntil=report and now+30 or previous.errorUntil}
                if report then P.Log("Не удалось прочитать вагон: "..tostring(err)) end
            end
        else P.RowsByTrain[train]=nil end
    end
    P.TrainCount,P.EstimatedCount=trainCount,estimatedCount
    retireUnusedSections(now,false)
    local watts, totalCurrent = 0, 0
    local retired=P.RetiredTotals
    local totals={voltage=0,source=0,current=0,draw=0,regen=0,sections=0,active_sections=0,
        trips=retired.trips,kwh_draw=retired.kwh_draw,kwh_regen=retired.kwh_regen,overloaded=0,
        kw_draw=0,kw_regen=0,kw_unaccepted=0,kw_loss=0,rail_limited=0}
    Metrostroi.Voltages, Metrostroi.Currents = Metrostroi.Voltages or {}, Metrostroi.Currents or {}
    local dispatchSupply = P.DispatchStepSupply and P.DispatchStepSupply(loads, dt, now, connected)
    local sourceWatts = dispatchSupply and {}
    for _, state in pairs(P.Sections) do
        local savedEvent = state.event
        local externallyTripped = state.feeder == nil and not state.zone and finite(P.ExternalRestoreUntil)>now or finite(state.bridgeRestoreUntil)>now
        local managed = dispatchSupply and dispatchSupply[state.id]
        local off = P.ManualOff or P.ExternalOff or P.DispatchHold or state.bridgeOff or state.zoneOff or externallyTripped or managed and managed.off
        if off then state.event = {kind = "blackout", untilTime = now + 1} end
        local config = state.zoneConfig or state.bridgeConfig or P.Config
        local load = loads[state.id]
        local supply = managed or {regen = load and E.AcceptRegen(load.draw,load.regen,config.regen_efficiency) or 0}
        supply.distributed = true
        local _, transition = P.Step(state, config, dt, now, load or 0, math.random, supply)
        if off then state.event = savedEvent end
        E.Deliver(state,config,load,dt,state.source)
        totals.kw_draw=totals.kw_draw+state.drawWatts/1000
        totals.kw_regen=totals.kw_regen+state.regenWatts/1000
        totals.kw_unaccepted=totals.kw_unaccepted+math.max(0,state.offeredWatts-state.regenWatts)/1000
        totals.kw_loss=totals.kw_loss+(state.railLoss+state.feederLoss)/1000
        if state.railLimited then totals.rail_limited=totals.rail_limited+1 end
        state.dispatchOffered = managed and managed.offered or nil
        if transition then
            local message = state.label .. ": " .. (transition == "trip" and "защита отключила питание" or "автоматическое повторное включение")
            P.Log(message)
            if state.zone and P.DispatchRecordEvent then P.DispatchRecordEvent(state.zone, message) end
        end
        if state.feeder ~= nil then
            if not state.mapOwned then P.CreatedFeeders[state.feeder]=true end
            Metrostroi.Voltages[state.feeder] = state.voltage
            Metrostroi.Currents[state.feeder] = state.current
            state.exportedVoltage,state.exportedCurrent=state.voltage,state.current
            P.ExportFeederState(state,now)
        elseif not state.zone then
            Metrostroi.Voltage = state.voltage
            Metrostroi.VoltageRestoreTimer = math.max(state.tripped_until or 0,finite(P.ExternalRestoreUntil)>now and P.ExternalRestoreUntil or 0)
            P.ManagedRestoreTimer = Metrostroi.VoltageRestoreTimer
        end
        totals.sections=totals.sections+1
        if state.voltage>0 then totals.active_sections=totals.active_sections+1 end
        totals.voltage=totals.voltage+state.voltage
        totals.source=totals.source+state.source
        totals.trips=totals.trips+state.trips
        totals.draw=totals.draw+(state.draw_current or 0)
        totals.regen=totals.regen+(state.regen_current or 0)
        totals.kwh_draw=totals.kwh_draw+state.kwh_draw
        totals.kwh_regen=totals.kwh_regen+state.kwh_regen
        if state.status=="overload" or state.status=="tripped" then totals.overloaded=totals.overloaded+1 end
        totalCurrent = totalCurrent + state.current
        if managed and managed.source then
            local source = managed.source
            sourceWatts[source] = (sourceWatts[source] or 0) + state.inputWatts
        else
            watts = watts + math.max(0, state.inputWatts)
        end
    end
    if sourceWatts then
        for _, value in pairs(sourceWatts) do watts = watts + math.max(0, value) end
    end
    for _,row in pairs(P.RowsByTrain) do
        if row.share then
            row.traction,row.aux,row.compressor=row.traction*row.share,row.aux*row.share,row.compressor*row.share
            row.regen_offered=row.regen_offered*row.share
            if row.share==0 then row.voltage,row.mode,row.mk=0,"off","off" end
            row.share=nil
        end
    end
    totals.kw_input=watts/1000
    totals.current=totalCurrent
    totals.voltage=totals.voltage/math.max(1,totals.sections)
    totals.source=totals.source/math.max(1,totals.sections)
    totals.trains=trainCount
    P.Totals=totals
    P.SampleTime=now
    if P.DispatchSample then P.DispatchSample(now) end
    Metrostroi.Current = totalCurrent
    Metrostroi.TotalRateWatts = watts
    Metrostroi.TotalkWh = math.max(0, finite(Metrostroi.TotalkWh)) + E.EnergyKWh(watts,dt)
    P.Reason = P.DispatchHold or P.ExternalOff and "Внешний рубильник: metrostroi_voltage = 0" or
        (P.ManualOff and "Отключено рубильником ATG" or "Управление питанием активно")
end

P.GridController = function()
    local ok, err = xpcall(updateGrid, debug.traceback)
    if not ok then
        if E.GslpeNative and E.GslpeNative.status == "blocked" then
            P.Release(E.GslpeNative.last_error)
            return
        end
        P.Fault = true
        P.Release("Ошибка контроллера; возвращено предыдущее управление питанием")
        pcall(P.Log,"Контроллер остановлен: " .. tostring(err))
    end
end

function P.Acquire()
    if P.PendingRelease then return false end
    if P.Active then return true end
    if not P.Config.enabled then P.Reason = "Отключено в настройках" return false end
    if P.Fault then return false end
    if not Metrostroi or not Metrostroi.TrainClasses then P.Reason = "Metrostroi ещё не загружен" return false end
    if Metrostroi.Version ~= 1537278077 then
        P.Reason = "Эта версия Metrostroi не проверена; работает штатная сеть" return false
    end
    local stored = scripted_ents.GetStored("gmod_train_bogey")
    local bogeyTable = stored and stored.t
    if not bogeyTable or type(bogeyTable.CheckVoltage) ~= "function" then
        P.Reason = "Ожидание тележек Metrostroi" return false
    end
    if type(P.CheckBogeyVoltage) ~= "function" or type(P.BeginOwnership) ~= "function" then
        P.Reason = "Модули управления питанием ATG не загружены" return false
    end
    P.OriginalRestoreTimer = Metrostroi.VoltageRestoreTimer
    P.ManagedRestoreTimer = Metrostroi.VoltageRestoreTimer
    P.ExternalRestoreUntil = finite(Metrostroi.VoltageRestoreTimer)>CurTime() and Metrostroi.VoltageRestoreTimer or nil
    P.Sections = {}
    P.MapFeeders={}
    P.RetiredTotals={kwh_draw=0,kwh_regen=0,trips=0}
    P.BogeySupply=setmetatable({}, {__mode="k"})
    for feeder in pairs(Metrostroi.Voltages or {}) do
        if not P.CreatedFeeders[feeder] then P.MapFeeders[feeder]=true end
    end
    P.NextFeederScan=0
    P.TrainCache=setmetatable({}, {__mode="k"})
    P.AllEvent = nil
    P.EnsureSection(nil)
    if P.SyncZoneSections then P.SyncZoneSections() end
    P.LastStep, P.NextStep = CurTime(), 0
    P.DispatchHold=P.DispatchIsolationIssue and P.DispatchIsolationIssue(CurTime()) or nil
    if E.PrepareSalix then
        local ready, issue = E.PrepareSalix()
        if not ready then
            P.Reason = issue
            return false
        end
    end
    P.Active = true
    P.Reason = P.DispatchHold or "Управление питанием активно"
    local ok, err = pcall(function()
        P.BeginOwnership(bogeyTable)
        for _, ent in ipairs(ents.GetAll()) do register(ent) end
        P.MaintainOwnership()
    end)
    if not ok then
        P.Fault = true
        P.Release("Не удалось включить управление сетью ATG")
        P.Log(P.Reason .. ": " .. tostring(err))
        return false
    end
    P.Log("Контроллер включён на " .. P.Map)
    return true
end

timer.Create("PMP_Start", 3, 1, function() P.Acquire() end)
timer.Create("PMP_Health", 2, 0, function()
    if P.Active then
        local ok, err = pcall(P.MaintainOwnership)
        if not ok then
            P.Fault = true
            P.Release("Проверка управления сетью завершилась ошибкой")
            P.Log(P.Reason .. ": " .. tostring(err))
        end
    else P.Acquire() end
end)
hook.Add("ShutDown", "PMP_Restore", function() P.Release("Завершение работы") end)

-- The installed native power cabinet has no permission check. Intercept Use
-- while we own the grid, preserving all normal interactions with other entities.
hook.Add("PlayerUse", "PMP_CabinetAccess", function(ply, ent)
    if not P.Active or not IsValid(ent) or ent:GetClass() ~= "gmod_track_powermeter" then return end
    if P.IsOperator(ply) and (not P.DispatchCan or P.DispatchCan(ply, "global")) and CurTime() >= (P.NextCabinetUse or 0) then
        P.NextCabinetUse = CurTime() + 1
        P.ManualOff = not P.ManualOff
        P.Log(P.ManualOff and "Общий рубильник отключён" or "Общий рубильник включён", ply)
        ent:EmitSound("buttons/lever8.wav", 70, 100)
    end
    return false
end)

hook.Add("PreCleanupMap","GTPM_Cleanup",function() P.Release("Очистка карты") end)
hook.Add("PostCleanupMap","GTPM_Cleanup",function()
    P.Trains=setmetatable({}, {__mode="k"})
    P.Bogeys=setmetatable({}, {__mode="k"})
    P.TrainCache=setmetatable({}, {__mode="k"})
    P.RowsByTrain=setmetatable({}, {__mode="k"})
    P.ManualOff=false
    P.Acquire()
end)
