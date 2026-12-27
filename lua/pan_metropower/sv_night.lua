-- One incident per map. Only the RP preference is persistent.
if not SERVER then return end
local P = PanMetroPower
local I = P.Infrastructure
if P.Night then P.Night.Cancel("Перезагрузка") end
local N = {}
P.Night = N
local current, report, nextRandom
local serial = P.NightSerial or 0
local channel = "atg_night"
local repairTimer = "ATG.Night.Work"
local limits, chatLimits = setmetatable({}, {__mode="k"}), setmetatable({}, {__mode="k"})
util.AddNetworkString(channel)

local function lead(ply)
    return IsValid(ply) and P.IsOperator(ply) and P.DispatchCan(ply,"configure") and P.DispatchCan(ply,"training")
end

local function mechanic(ply)
    return IsValid(ply) and P.DispatchCan(ply,"service")
end

function N.Enabled()
    local settings = I.NightSettings()
    return settings.enabled and settings.night == true
end

local function announce(text, ply, zone)
    P.Log("Ночная смена · "..text, ply)
    P.DispatchRecordEvent(zone or current and current.zone, text)
    for _, human in ipairs(player.GetHumans()) do
        if mechanic(human) or P.DispatchCan(human,"view") or lead(human) then
            human:ChatPrint("[ATG] "..text.."  ·  !night")
        end
    end
end

local function resetWork(job)
    timer.Remove(repairTimer)
    job.action, job.due = nil, nil
end

local function finish(outcome, ply)
    local job = current
    if not job then return end
    resetWork(job)
    local state = job.state
    state.nightOff, state.nightConfig = nil, nil
    report = string.format("%s · %s\n%d с · без питания %d с · переключений %d · %.2f кВт·ч",
        job.tag, outcome, math.floor(CurTime()-job.start), math.floor(job.blackout), job.switches,
        math.max(0, state.kwh_draw-job.energy))
    current, nextRandom = nil, nil
    P.SnapshotCache = nil
    announce(report:gsub("\n"," · "), ply, job.zone)
end

function N.Cancel(reason)
    finish(reason or "Отменено")
    nextRandom = nil
end

local function configFor(job)
    local s = job.state
    local base = s.zoneConfig or s.bridgeConfig or P.Config
    if job.base == base then return end
    job.base = base
    if job.kind == "heat" then
        s.nightConfig = setmetatable({current_limit=base.current_limit * .55}, {__index=base})
    elseif job.kind == "contact" then
        s.nightConfig = setmetatable({resistance=base.resistance + .012}, {__index=base})
    end
end

function N.SwitchIssue(zone, target)
    if current and current.zone == zone and current.kind == "breaker" and target ~= "off" then
        return "Отказ выключателя. Нужен электромеханик у "..current.tag
    end
end

function N.Switched(zone, target)
    if not current or current.zone ~= zone then return end
    current.switches = current.switches + 1
    if current.kind == "last" then
        current.state.nightOff = target ~= "reserve"
        current.wagon, current.origin = nil, nil
    end
end

local function start(id, kind, ply)
    if current then return "Сначала завершите текущую заявку." end
    local site, ent, tag = I.NightSite(id)
    local state = site and P.Sections[site.section]
    if not N.Enabled() or not I.NightNames[kind] or not IsValid(ent) or not state then
        return "Выберите установленный шкаф действующего ввода."
    end
    if not P.Active or P.ExternalOff or P.ManualOff or P.DispatchHold or state.voltage <= 0
        or state.zoneOff or state.bridgeOff or state.event then return "Дождитесь штатного питания секции." end
    local zone = state.zone
    if kind == "last" or kind == "breaker" then
        local route, source
        if zone then route, source = P.DispatchSupplyStatus(zone) end
        if not source then return "Подключите зону к схеме питания." end
        if kind == "last" then
            local plan = P.DispatchPlanSupplySwitch(zone,"reserve")
            if route ~= "primary" or not plan then return "Нужен основной ввод с доступным резервом." end
        end
    end
    if kind == "indicator" and not I.NightSettings().lamps then return "Сначала включите индикацию." end
    if kind == "heat" and not (state.zoneConfig or state.bridgeConfig or P.Config).protection then
        return "Для перегрева нужна включённая защита."
    end
    serial = serial + 1
    P.NightSerial = serial
    current = {token=serial, id=id, binding=site.binding, tag=tag, label=site.label, state=state,
        zone=zone, section=site.section, start=CurTime(), sample=CurTime(), blackout=0, energy=state.kwh_draw, switches=0, kind=kind}
    if kind == "cable" or kind == "breaker" or kind == "last" then state.nightOff = true end
    configFor(current)
    announce(tag.." · "..site.label.." · "..I.NightNames[kind], ply)
end

function N.Lamp(id, normal)
    if not current or id ~= current.id then return normal end
    if current.kind == "indicator" then return 0 end
    if current.kind == "last" and not current.state.nightOff then return normal end
    return 4
end

local function near(ply, job)
    return mechanic(ply) and ply:Alive() and not ply:InVehicle() and I.NightNear(ply, job.id, job.binding)
end

local function work(job, ply, op)
    if job.action or job.kind == "last" then return "Действие недоступно." end
    if job.worker ~= ply or not near(ply, job) then return "Подойдите к назначенному шкафу и нажмите E." end
    if (job.checked and "repair" or "inspect") ~= op then return "Этап уже изменился." end
    job.action, job.due = op, CurTime() + (job.checked and 7 or 3)
    timer.Create(repairTimer, .25, 0, function()
        if current ~= job or not N.Enabled() or job.worker ~= ply or not near(ply, job) then
            resetWork(job)
            return
        end
        if CurTime()-job.start >= 600 then return finish("Время вышло") end
        if CurTime() < job.due then return end
        resetWork(job)
        if op == "inspect" then
            job.checked = true
            ply:ChatPrint("[ATG] Диагностика завершена. "..I.NightNames[job.kind])
        else
            finish("Неисправность устранена", ply)
        end
    end)
end

local function drop(job)
    resetWork(job)
    job.worker, job.checked = nil, nil
    announce(job.tag.." · заявка снова свободна")
end
hook.Add("PlayerDisconnected","ATG.Night",function(ply)
    limits[ply], chatLimits[ply] = nil, nil
    if current and current.worker == ply then drop(current) end
end)

-- A real wagon must travel across the supplied section after switching.
-- Sample once per second, and only during this scenario.
local function lastRun(job)
    local route, source = P.DispatchSupplyStatus(job.zone)
    if not source and route ~= "off" then return finish("Схема питания изменена") end
    job.state.nightOff = route ~= "reserve"
    if job.state.nightOff or job.state.voltage <= 0 then
        job.origins = nil
        return
    end
    -- Track every powered wagon independently. Leaving the section breaks continuity.
    local previous, origins = job.origins or {}, {}
    for train, row in pairs(P.RowsByTrain) do
        if IsValid(train) and (row.line_voltage or 0) > 0 then
            for _, id in ipairs(row.contacts or {}) do
                if id == job.section then
                    local pos = train:GetPos()
                    local origin = previous[train]
                    if origin and pos:DistToSqr(origin) >= 400 ^ 2 then
                        return finish("Последний рейс завершён. Секция на резерве")
                    end
                    origins[train] = origin or pos
                    break
                end
            end
        end
    end
    job.origins = origins
end

function N.Tick()
    if not N.Enabled() or not P.Active then N.Cancel("Режим отключён"); return end
    local job, now = current, CurTime()
    if not job then
        if not I.NightSettings().random then nextRandom = nil; return end
        nextRandom = nextRandom or now + math.random(1200,2400)
        if now < nextRandom then return end
        nextRandom = nil
        for _, ply in ipairs(player.GetHumans()) do
            if mechanic(ply) then
                local id = I.RandomNightSite()
                if id then start(id, I.NightSettings().lamps and math.random(2)==1 and "indicator" or "contact") end
                break
            end
        end
        return
    end
    local site, ent, tag, building = I.NightSite(job.id)
    if not site or site.binding ~= job.binding or not IsValid(ent) and not building
        or P.Sections[job.section] ~= job.state then return finish("Ввод изменён") end
    if job.state.voltage <= 0 then job.blackout = job.blackout + now - job.sample end
    job.sample = now
    if now-job.start >= 600 then return finish("Время вышло") end
    if tag then job.tag = tag end
    if job.worker and not mechanic(job.worker) then drop(job) end
    configFor(job)
    if job.kind == "last" then lastRun(job) end
end

local function handle(ply, data)
    local job = current
    if data.op == "view" then return end
    if data.op == "start" then
        if not lead(ply) then return "Нет права на постановку задачи." end
        if not I.ValidID(data.id) or type(data.kind) ~= "string" or data.serial ~= serial
            or not I.SameNightSite(data.id,data.revision,data.topology) then return "Обновите список вводов." end
        return start(data.id,data.kind,ply)
    end
    if not job or data.token ~= job.token then return "Заявка уже изменилась." end
    if data.op == "cancel" and lead(ply) then finish("Отменено", ply); return end
    if job.kind ~= "last" and mechanic(ply) then
        if data.op == "take" and not job.worker then
            job.worker = ply
            announce(job.tag.." · выехал "..ply:Nick(), ply)
            return
        elseif data.op == "leave" and job.worker == ply then drop(job); return
        elseif data.op == "inspect" or data.op == "repair" then return work(job,ply,data.op) end
    end
    return "Действие недоступно."
end

local function reply(ply, message, open)
    local data = {open=open, enabled=N.Enabled(), message=message, serial=serial}
    local canLead, canWork = data.enabled and lead(ply), data.enabled and mechanic(ply)
    if data.enabled and (canLead or canWork or P.DispatchCan(ply,"view")) then
        data.lead, data.service, data.report = canLead, canWork, report
        data.dispatch = P.DispatchCan(ply,"view")
        local job = current
        if job then
            local _, ent = I.NightSite(job.id)
            data.token, data.tag, data.label, data.kind = job.token,job.tag,job.label,job.kind
            data.voltage = math.floor(job.state.voltage+.5)
            data.left = math.max(0,600-math.floor(CurTime()-job.start))
            data.worker, data.mine = IsValid(job.worker) and job.worker:Nick() or nil, job.worker == ply
            data.checked, data.action = job.checked, job.action
            data.remaining = job.due and math.max(0, job.due-CurTime())
            data.reserve = job.kind=="last" and not job.state.nightOff
            data.near = data.mine and near(ply,job)
            if data.mine and IsValid(ent) then
                local pos = ent:GetPos()
                data.target = {x=pos.x,y=pos.y,z=pos.z}
            end
        end
    end
    net.Start(channel)
    net.WriteString(util.TableToJSON(data))
    net.Send(ply)
end

local function ready(ply)
    if not IsValid(ply) or (limits[ply] or 0)>CurTime() then return false end
    limits[ply]=CurTime()+.25
    return true
end
net.Receive(channel,function(bits, ply)
    if bits>4096 or not ready(ply) then return end
    local ok, data=pcall(util.JSONToTable,net.ReadString(),false,true)
    if not ok or type(data)~="table" then return end
    local issue
    if N.Enabled() then issue=handle(ply,data) end
    reply(ply,issue,data.op=="view" and data.open==true)
end)
hook.Add("PlayerSay","ATG.Night",function(ply,text)
    if N.Enabled() and text:lower():match("^!night%s*$") then
        if (chatLimits[ply] or 0) <= CurTime() then
            chatLimits[ply] = CurTime() + .5
            reply(ply,nil,true)
        end
        return ""
    end
end)
