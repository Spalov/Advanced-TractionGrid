if not SERVER then return end
local P = PanMetroPower
local requestName, replyName, openName = "atg_dispatch_request", "atg_dispatch_reply", "atg_dispatch_open"
util.AddNetworkString(requestName)
util.AddNetworkString(replyName)
local fragmentName = "atg_dispatch_reply_part"
util.AddNetworkString(openName)
util.AddNetworkString(fragmentName)

local maxPacket = 16384
local previews = setmetatable({}, {__mode = "k"})
local rates = setmetatable({}, {__mode = "k"})
local viewers = setmetatable({}, {__mode = "k"})
local events, history = {}, {}
local eventID, tokenID, nextSample, transferID = 0, 0, 0, 0
local eventLimit, historyLimit = 24, 121

local function trimText(text, limit)
    text = tostring(text or ""):gsub("[%z\1-\31\127]", " ")
    if #text <= limit then return text end
    local cut = limit
    while text:byte(cut + 1) and text:byte(cut + 1) >= 128 and text:byte(cut + 1) <= 191 do cut = cut - 1 end
    return text:sub(1, cut)
end

local function round(number)
    return math.floor(P.Finite(number) * 10 + 0.5) / 10
end

function P.DispatchRecordEvent(zone, text)
    eventID = eventID + 1
    table.insert(events, 1, {id = eventID, time = CurTime(), zone = zone, text = trimText(text, 256)})
    if #events > eventLimit then events[eventLimit + 1] = nil end
end

function P.DispatchSample(now)
    if now < nextSample then return end
    nextSample = now + 1
    local present = {}
    for _, zone in ipairs(P.PowerZones) do
        present[zone.id] = true
        local state = P.Sections["zone:" .. zone.id]
        if state then
            local ring = history[zone.id]
            if not ring then ring = {index = 0, rows = {}}; history[zone.id] = ring end
            ring.index = ring.index % historyLimit + 1
            ring.rows[ring.index] = {time = now, voltage = round(state.voltage), current = round(state.current)}
        end
    end
    for zone in pairs(history) do if not present[zone] then history[zone] = nil end end
end

local function getEvent(id)
    for _, event in ipairs(events) do if event.id == id then return event end end
end

local function getIncident(id)
    local event = getEvent(id)
    if not event then return end
    local samples = {}
    local ring = history[event.zone]
    if ring then
        for _, row in pairs(ring.rows) do
            if math.abs(row.time - event.time) <= 30 then samples[#samples + 1] = row end
        end
        table.sort(samples, function(a, b) return a.time < b.time end)
    end
    return {id = event.id, time = event.time, text = event.text, zone = event.zone, samples = samples}
end

local statusNames = {
    normal = "Под напряжением", disabled = "Выключено", recovering = "Восстановление",
    dip = "Просадка", overload = "Перегрузка", tripped = "Сработала защита", blackout = "Обесточено"
}

local function snapshot(ply, knownRevision)
    local layout, revision, readOnly, backup = P.DispatchSupplyLayout()
    local linkIndex = {}
    for _, link in ipairs(layout.links) do linkIndex[link.zone] = link end
    local rows, now = {}, CurTime()
    for _, zone in ipairs(P.PowerZones) do
        local section = P.Active and P.Sections["zone:" .. zone.id]
        local link = linkIndex[zone.id]
        local usable = not zone.track or P.TrackZoneUsable(zone)
        local target, source = P.DispatchSupplyStatus(zone.id)
        local off = not zone.powered or P.DispatchSupplyUnavailable(zone.id, now)
        local reason = not usable and "Привязка устарела" or not P.Active and "Штатное питание"
            or not zone.powered and "Отключено в редакторе"
            or target == "off" and "Изолирована диспетчером"
            or readOnly and link and "Запись заблокирована"
            or section and statusNames[section.status] or "Ожидание данных"
        rows[#rows + 1] = {
            id = zone.id, name = zone.name, target = target, source = source, off = off, reason = reason,
            voltage = usable and section and not off and round(section.voltage) or 0,
            current = usable and section and not off and round(section.current) or 0,
            draw = usable and section and not off and round(section.draw_current) or 0,
            regen = usable and section and not off and round(section.regen_current) or 0,
            offered = usable and section and not off and round(section.dispatchOffered) or 0,
            linked = link ~= nil and layout.enabled, delegated = link ~= nil and link.dispatch,
            usable = usable, measured = usable and not not section, order=P.DispatchSupplyOrder(zone.id)~=nil,
            tripped=section and section.tripped_until>now or false
        }
    end
    local shift = P.DispatchShiftStatus(ply)
    shift.name = trimText(shift.name, 96)
    return {revision = revision, zoneRevision = P.ZoneRevision, active = P.Active, reason = P.Reason,
        version=P.Version,release_kind=P.ReleaseKind,
        permissions = P.DispatchPermissions(ply), shift = shift, zones = rows, events = events, held=P.DispatchHold~=nil,
        layout = knownRevision ~= revision and layout or nil, readOnly = readOnly, backup = backup}
end

local function send(ply, data)
    local raw = util.TableToJSON(data)
    local fragmentSize = 8192
    if raw and #raw > fragmentSize * 4 and data.snapshot then
        local recent = {}
        for i = 1, math.min(12, #data.snapshot.events) do recent[i] = data.snapshot.events[i] end
        data.snapshot.events = recent
        raw = util.TableToJSON(data)
    end
    if raw and #raw > maxPacket and #raw <= fragmentSize * 4 then
        transferID = transferID % 4294967295 + 1
        local count = math.ceil(#raw / fragmentSize)
        for index = 1, count do
            local part = raw:sub((index - 1) * fragmentSize + 1, index * fragmentSize)
            net.Start(fragmentName)
            net.WriteUInt(transferID, 32)
            net.WriteUInt(index, 3)
            net.WriteUInt(count, 3)
            net.WriteUInt(#part, 14)
            net.WriteData(part, #part)
            net.Send(ply)
        end
        return
    end
    if not raw or #raw > maxPacket then
        raw = util.TableToJSON({id = data.id, op = data.op, ok = false, message = "Ответ ATG превышает допустимый размер."})
    end
    if not raw then return end
    net.Start(replyName)
    net.WriteString(raw)
    net.Send(ply)
end

function P.DispatchOpenFor(ply)
    if not P.DispatchCan(ply, "view") then return false end
    net.Start(openName)
    net.Send(ply)
    return true
end


local function canSwitch(ply, zone)
    return P.DispatchCanSwitch(ply) and (P.DispatchCan(ply, "configure") or P.DispatchZoneDelegated(zone))
end

local function handle(ply, data, result)
    local op = data.op
    if op == "snapshot" then return true end
    if op == "open" then return P.DispatchOpenFor(ply) end
    if op == "take_shift" then return P.DispatchTakeShift(ply) end
    if op == "leave_shift" then return P.DispatchLeaveShift(ply) end
    if op == "release_shift" then return P.DispatchReleaseShift(ply) end
    if op == "save" or op == "restore" then
        if not P.DispatchCan(ply, "configure") then return false, "Нет права на изменение схемы." end
        local ok, message
        if op == "save" then ok, message = P.DispatchSaveSupplyLayout(data.layout, data.revision, data.zoneRevision)
        else ok, message = P.DispatchRestoreSupplyLayout(data.revision, data.zoneRevision) end
        if ok then P.DispatchRecordEvent(nil, op == "save" and "Схема питания сохранена" or "Схема питания восстановлена") end
        return ok, message
    end
    if op == "preview" then
        previews[ply] = nil
        if type(data.zone) ~= "number" or not canSwitch(ply, data.zone) then
            return false, "Переключение доступно дежурному на назначенной секции."
        end
        local note,noteError=P.DispatchOrderNote(data.note)
        if not note then return false,noteError end
        local plan, message = P.DispatchPlanSupplySwitch(data.zone, data.target)
        if not plan then return false, message end
        local _, revision = P.DispatchSupplyLayout()
        tokenID = tokenID + 1
        plan.token, plan.revision = tostring(tokenID), revision
        local count, affectedKey=P.DispatchAffectedWagons(data.zone)
        plan.affected=count
        plan.note=plan.target=="off" and note~="" and note or nil
        previews[ply] = {plan = plan, affectedKey=affectedKey, zoneRevision = P.ZoneRevision, untilTime = CurTime() + 15}
        result.preview = plan
        return true
    end
    if op == "confirm" then
        local record = previews[ply]
        previews[ply] = nil
        local _, revision = P.DispatchSupplyLayout()
        if not record or record.plan.token ~= data.token or record.untilTime < CurTime()
            or record.plan.revision ~= revision or record.zoneRevision ~= P.ZoneRevision then
            return false, "Предпросмотр устарел. Запросите новый расчёт."
        end
        local plan = record.plan
        if not canSwitch(ply, plan.zone) then return false, "Право на переключение отозвано." end
        local latest, message = P.DispatchPlanSupplySwitch(plan.zone, plan.target)
        if not latest then return false, message end
        local affected, affectedKey = P.DispatchAffectedWagons(plan.zone)
        if latest.source ~= plan.source or affected ~= plan.affected or affectedKey~=record.affectedKey then
            return false, "Состав подключённых вагонов изменился. Запросите новый расчёт."
        end
        local ok
        ok, message = P.DispatchApplySupplySwitch(plan.zone, plan.target, plan.note, trimText(ply:Nick(),96))
        if ok then
            local labels = {off = "Изолирована секция", primary = "Основное питание секции", reserve = "Резервное питание секции"}
            local label=labels[plan.target].." №"..plan.zone
            if plan.note then label=label.." · "..plan.note end
            P.DispatchRecordEvent(plan.zone,label)
            P.Log(label,ply)
            if P.DispatchNotifyDrivers then P.DispatchNotifyDrivers(plan.zone,label) end
        end
        return ok, message
    end
    if op == "detail" then
        local chosen
        for _,zone in ipairs(P.PowerZones) do if zone.id==data.zone then chosen=zone;break end end
        if not chosen then return false,"Секция больше не существует." end
        local wagons,count={},0
        if P.DispatchWagonDetails then wagons,count=P.DispatchWagonDetails(chosen.id) end
        result.detail={zone=chosen.id,name=chosen.name,order=P.DispatchSupplyOrder(chosen.id),wagons=wagons,count=count}
        return true
    end
    if op == "reset" then
        if type(data.zone)~="number" or not P.DispatchCan(ply,"reset")
            or not P.DispatchShiftStatus(ply).mine
            or not (P.DispatchCan(ply,"configure") or P.DispatchZoneDelegated(data.zone)) then
            return false,"Сброс защиты требует отдельного права и дежурства на назначенной секции."
        end
        local section=P.Sections["zone:"..data.zone]
        if not P.Active or not section or section.tripped_until<=CurTime() then
            return false,"У секции нет действующего отключения защиты."
        end
        P.ResetState(section,section.zoneConfig or P.Config,CurTime())
        P.NextStep=0
        P.DispatchRecordEvent(data.zone,"Сброшена защита секции №"..data.zone)
        P.Log("Сброшена защита секции №"..data.zone,ply)
        return true,"Защита секции сброшена."
    end
    if op == "incident" then
        result.incident = getIncident(data.event)
        if not result.incident then return false, "Событие больше не хранится в журнале." end
        return true
    end
    if op == "ack" then
        if not P.DispatchShiftStatus(ply).mine then return false, "Тревоги подтверждает дежурный диспетчер." end
        local event = getEvent(data.event)
        if not event then return false, "Событие больше не хранится в журнале." end
        event.acknowledged = true
        return true, "Событие принято в работу."
    end
    return false, "Неизвестная команда."
end

local readOps = {snapshot = true, incident = true, detail = true}
net.Receive(requestName, function(length, ply)
    if not IsValid(ply) or not ply:IsPlayer() or length > maxPacket * 8 or length < 8 then return end
    local now = CurTime()
    local rate = rates[ply]
    if not rate then rate = {}; rates[ply] = rate end
    local budget = math.min(3, (rate.budget or 3) + (now - (rate.last or now)) * 12.5)
    rate.last, rate.budget = now, budget
    if budget < 1 then return end
    rate.budget = budget - 1
    local raw = net.ReadString()
    if #raw > maxPacket then return end
    local decoded,data=pcall(util.JSONToTable,raw,false,true)
    if not decoded or type(data) ~= "table" or type(data.op) ~= "string" or #data.op > 16
        or type(data.id) ~= "number" or data.id < 1 or data.id > 2147483647 or data.id % 1 ~= 0 then return end
    local result = {op = data.op, id = data.id}
    if not P.DispatchCan(ply, "view") then
        if data.op ~= "open" then
            send(ply,{op="access",ok=false,message="Доступ к диспетчерской ATG не выдан."})
        end
        return
    end
    local key = readOps[data.op] and "read" or "write"
    if (rate[key] or 0) > now then
        if data.op ~= "snapshot" then
            result.ok, result.message = false, "Подождите перед следующим запросом."
            send(ply, result)
        end
        return
    end
    rate[key] = now + (key == "read" and 0.5 or 0.25)
    if data.op == "snapshot" then viewers[ply] = now + 5 end
    result.ok, result.message = handle(ply, data, result)
    if data.op ~= "incident" and data.op ~= "detail" and data.op ~= "open" and data.op ~= "preview" then
        result.snapshot = snapshot(ply, data.op == "snapshot" and data.knownRevision or nil)
    end
    send(ply, result)
end)

hook.Add("ATG_DispatchAccessChanged", "ATG_DispatchRequests", function(changed)
    for ply in pairs(previews) do
        if not IsValid(ply) or (not changed or changed==ply) and not P.DispatchCanSwitch(ply) then
            previews[ply]=nil
        end
    end
    for ply, expiry in pairs(viewers) do
        if not IsValid(ply) or expiry < CurTime() then viewers[ply] = nil
        elseif not changed or changed == ply then
            if not P.DispatchCan(ply, "view") then
                previews[ply], viewers[ply] = nil, nil
                send(ply, {op = "access", ok = false, message = "Доступ к диспетчерской отозван."})
            end
        end
    end
end)

hook.Add("PlayerDisconnected", "ATG_DispatchRequests", function(ply)
    previews[ply], rates[ply], viewers[ply] = nil, nil, nil
end)
