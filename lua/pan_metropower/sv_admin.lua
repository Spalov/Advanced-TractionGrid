if not SERVER then return end
local P = PanMetroPower
local function addCommand(name, callback)
    concommand.Add("pmp_" .. name, callback)
    concommand.Add("gtp_" .. name, callback)
    concommand.Add("atg_" .. name, callback)
end
for _, name in ipairs({"pmp_request", "pmp_snapshot", "pmp_action", "pmp_reply", "pmp_open"}) do util.AddNetworkString(name) end
local requests, actions = setmetatable({}, {__mode = "k"}), setmetatable({}, {__mode = "k"})

local function requestID(data)
    local id=type(data)=="table" and data.request_id
    if type(id)=="number" and id==id and id>=1 and id<=2147483647 and id==math.floor(id) then return id end
end

local function reply(ply, ok, message, id)
    if IsValid(ply) then
        net.Start("pmp_reply")
        net.WriteString(util.TableToJSON({ok = ok, message = message, request_id = id, revision = P.Revision}))
        net.Send(ply)
    else print("[ATG] " .. tostring(message)) end
end

local views=setmetatable({}, {__mode="k"})
local lastSent=setmetatable({}, {__mode="k"})
local function canViewLegacy(ply)
    return IsValid(ply) and P.IsOperator(ply) and (not P.DispatchCan or P.DispatchCan(ply, "view"))
end
local function rounded(v, precision)
    return math.floor(P.Finite(v)*(precision or 10)+0.5)/(precision or 10)
end
function P.Snapshot()
    local now=CurTime()
    if P.SnapshotCache and now<P.SnapshotCache.untilTime then return P.SnapshotCache.data end
    local sections,trains={},{}
    for _,state in pairs(P.Active and P.Sections or {}) do
        sections[#sections+1]={id=state.id,label=state.label,voltage=rounded(state.voltage),
            current=rounded(state.current),source=rounded(state.source),heat=rounded(state.heat,1000),status=state.status,
            draw=rounded(state.draw_current),regen=rounded(state.regen_current),
            trips=state.trips,kwh_draw=rounded(state.kwh_draw,10000),kwh_regen=rounded(state.kwh_regen,10000),
            kw_loss=rounded((P.Finite(state.railLoss)+P.Finite(state.feederLoss))/1000),rail_limited=state.railLimited}
    end
    for _,row in pairs(P.Active and P.RowsByTrain or {}) do
        local copy={}
        for key,value in pairs(row) do if key~="errorUntil" and key~="contacts" and key~="pickupFront" and key~="pickupRear" then copy[key]=type(value)=="number" and rounded(value) or value end end
        trains[#trains+1]=copy
    end
    table.sort(sections,function(a,b) return a.id<b.id end)
    table.sort(trains,function(a,b) return a.id<b.id end)
    local data={protocol=1,config=P.Config,revision=P.Revision,version=P.Version,release_kind=P.ReleaseKind,map=P.Map,
        active=P.Active and not P.PendingRelease,reason=P.Reason,sections=sections,trains=trains,events=P.Events,event_revision=P.EventRevision,
        engine=P.Physics.Name,profile=P.MatchProfile(P.Config),
        salix=P.Physics.SalixStatus and P.Physics.SalixStatus(),
        ownership=P.GetOwnershipStatus and P.GetOwnershipStatus() or nil,
        train_types=P.TrainTypes,
        totals=P.Totals or {},sample_time=P.SampleTime,estimated=P.EstimatedCount or 0,
        diagnostics=table.Copy(P.TrainStats or {})}
    P.SnapshotCache={untilTime=now+P.Config.telemetry_interval,data=data,pages={}}
    return data
end

function P.SendSnapshot(ply)
    if not canViewLegacy(ply) then return end
    local snapshot=P.Snapshot()
    local view=views[ply] or {train_page=1,section_page=1}
    local tp=math.min(view.train_page,math.max(1,math.ceil(#snapshot.trains/40)))
    local sp=math.min(view.section_page,math.max(1,math.ceil(#snapshot.sections/24)))
    local key=tp..":"..sp
    local raw=P.SnapshotCache.pages[key]
    if not raw then
        local packet={}
        for k,v in pairs(snapshot) do packet[k]=v end
        packet.trains,packet.sections={},{}
        packet.events=table.Copy(snapshot.events)
        packet.event_count=#snapshot.events
        for i=(tp-1)*40+1,math.min(tp*40,#snapshot.trains) do packet.trains[#packet.trains+1]=snapshot.trains[i] end
        for i=(sp-1)*24+1,math.min(sp*24,#snapshot.sections) do packet.sections[#packet.sections+1]=snapshot.sections[i] end
        packet.train_page,packet.section_page=tp,sp
        packet.train_pages,packet.section_pages=math.max(1,math.ceil(#snapshot.trains/40)),math.max(1,math.ceil(#snapshot.sections/24))
        packet.train_count,packet.section_count=#snapshot.trains,#snapshot.sections
        raw=util.TableToJSON(packet)
        while raw and #raw>58000 and #packet.events>0 do
            table.remove(packet.events)
            raw=util.TableToJSON(packet)
        end
        if not raw or #raw>60000 then return end
        P.SnapshotCache.pages[key]=raw
    end
    -- Cache the expensive common snapshot independently of each operator's
    -- navigation generation. The small integer suffix cannot inject JSON.
    local viewID=view.view_id
    local previous=lastSent[ply]
    if previous and previous.raw==raw and previous.view_id==viewID and CurTime()-previous.time<4 then return end
    lastSent[ply]={raw=raw,view_id=viewID,time=CurTime()}
    local response=raw
    if viewID then response=raw:sub(1,-2)..',"view_id":'..string.format("%.0f",viewID)..'}' end
    net.Start("pmp_snapshot") net.WriteString(response) net.Send(ply)
end

function P.ApplyConfigPatch(patch, revision, ply)
    if revision ~= P.Revision then return false,"Настройки изменились. Загрузите сохранённые значения." end
    if P.Revision >= P.ConfigRevisionLimit then return false,"Исчерпан счётчик ревизий настроек." end
    local config, err = P.ValidateConfig(patch, P.Config)
    if not config then return false,err end
    local ok, saveError = P.SaveConfig(config, P.Revision + 1)
    if not ok then return false, saveError end
    P.Config, P.Revision = config, P.Revision + 1
    P.SnapshotCache=nil
    P.NextStep=0
    P.Fault = false
    if not config.enabled then
        P.Release("Отключено в настройках; работает штатная сеть")
    else
        P.Acquire()
    end
    P.SnapshotCache=nil
    P.Log("Настройки сохранены, версия " .. P.Revision, ply)
    return true, "Настройки сохранены. " .. P.Reason
end

function P.HandleAction(ply, data)
    if not P.IsOperator(ply) then return false, "Доступ только для admin и superadmin" end
    if type(data) ~= "table" or type(data.action) ~= "string" then return false, "Некорректная команда" end
    if IsValid(ply) and P.DispatchCan then
        local permission = ({configure="configure", profile="configure", event="training", reset="reset"})[data.action]
        if permission and not P.DispatchCan(ply, permission) then return false, "Право на эту операцию ATG не выдано." end
        if data.section == "all" and not P.DispatchCan(ply, "global") then return false, "Нет права на управление всей сетью." end
    end
    if data.action == "configure" or data.action == "profile" then
        local proposed
        if data.action == "profile" then
            if type(data.name) ~= "string" or not P.Profiles[data.name] then return false, "Неизвестный профиль" end
            proposed = P.Profiles[data.name]
        else
            proposed = data.config
            if type(proposed)=="table" and proposed.gslpe~=nil then
                return false,"Откройте редактор параметров командой !gslpe_edit."
            end
        end
        return P.ApplyConfigPatch(proposed, data.revision, ply)
    end
    if not P.Active then return false, "Сначала включите контроллер. " .. P.Reason end
    P.SnapshotCache=nil
    local selected = {}
    if data.section == "all" then
        for _, state in pairs(P.Sections) do selected[#selected + 1] = state end
    elseif type(data.section) == "string" and P.Sections[data.section] then
        selected[1] = P.Sections[data.section]
    else return false, "Секция не найдена; обновите список" end
    if data.action == "event" then
        if data.kind ~= "dip" and data.kind ~= "blackout" then return false, "Неизвестный сценарий" end
        if type(data.duration) ~= "number" or P.Finite(data.duration, -1) < 1 or data.duration > 120 then
            return false, "Длительность должна быть от 1 до 120 секунд"
        end
        local depth = data.depth or 100
        if type(depth) ~= "number" or P.Finite(depth, -1) < 0 or depth > 500 then return false, "Глубина просадки: 0–500 В" end
        for _, state in ipairs(selected) do
            state.event = {kind = data.kind, untilTime = CurTime() + data.duration, depth = depth}
        end
        if data.section == "all" then P.AllEvent = {kind = data.kind, untilTime = CurTime() + data.duration, depth = depth} end
        P.Log((data.kind == "dip" and "Просадка" or "Отключение") .. ", секция " .. data.section .. ", " .. data.duration .. " с", ply)
        return true, "Сценарий запущен"
    elseif data.action == "reset" then
        for _, state in ipairs(selected) do P.ResetState(state, state.zoneConfig or state.bridgeConfig or P.Config, CurTime()) end
        if data.section == "all" then P.ManualOff, P.AllEvent = false, nil end
        P.Log("Сброс защиты и сценария, секция " .. data.section, ply)
        return true, P.ExternalOff and "Защита сброшена, но metrostroi_voltage = 0. Включите внешний рубильник." or "Защита сброшена; питание восстанавливается плавно"
    end
    return false, "Неизвестное действие"
end

net.Receive("pmp_request", function(length, ply)
    if not canViewLegacy(ply) or length > 2048 then return end
    if CurTime() < (requests[ply] or 0) then return end
    requests[ply] = CurTime() + math.max(0.45,P.Config.telemetry_interval*0.8)
    if length>0 then
        local data=util.JSONToTable(net.ReadString(), false, true)
        if type(data)~="table" then return end
        local viewID=data.view_id
        if viewID~=nil and (type(viewID)~="number" or viewID~=viewID or viewID<1 or viewID>2147483647 or viewID~=math.floor(viewID)) then return end
        views[ply]={train_page=math.floor(math.max(1,math.min(10000,P.Finite(data.train_page,1)))),
            section_page=math.floor(math.max(1,math.min(10000,P.Finite(data.section_page,1)))),view_id=viewID}
    end
    P.SendSnapshot(ply)
end)
net.Receive("pmp_action", function(length, ply)
    -- Authenticate and bound input before parsing. Correlation is optional and
    -- affects replies only; it never grants permission or bypasses the limiter.
    if not canViewLegacy(ply) or length > 262144 then return end
    local raw = net.ReadString()
    if #raw > 32768 then return end
    -- Preserve string adapter IDs inside train_overrides across the wire.
    local data = util.JSONToTable(raw, false, true)
    local id = requestID(data)
    if CurTime() < (actions[ply] or 0) then reply(ply, false, "Подождите секунду перед следующим действием", id) return end
    actions[ply] = CurTime() + 0.6
    local ok, message = P.HandleAction(ply, data)
    reply(ply, ok, message, id)
    P.SendSnapshot(ply)
end)

local function open(ply)
    if not IsValid(ply) then print("[ATG] Консоль: atg_status, atg_set, atg_profile, atg_reset, atg_event") return end
    if not canViewLegacy(ply) then
        if P.DispatchOpenFor then P.DispatchOpenFor(ply) end
        return
    end
    net.Start("pmp_open") net.Send(ply)
    P.SendSnapshot(ply)
end
addCommand("open", open)
hook.Add("PlayerSay", "PMP_ChatMenu", function(ply, text)
    local command = string.Trim(string.lower(text))
    if command == "!power" or command == "/power" or command == "!электро" or command == "!atg" then open(ply) return "" end
end)
addCommand("diagnostics", function(ply)
    if not P.IsOperator(ply) then return end
    local function output(value)
        local text="[ATG] "..tostring(value):gsub("[\r\n]"," "):sub(1,900)
        if IsValid(ply) then ply:PrintMessage(HUD_PRINTCONSOLE,text) else print(text) end
    end
    local state=P.GetOwnershipStatus and P.GetOwnershipStatus() or {}
    output("Версия "..P.Version.." | "..P.Physics.Name.." | "..P.Map.." | "..P.Reason)
    if P.Physics.SalixStatus then
        local _, details = P.Physics.DescribeSalix(P.Physics.SalixStatus())
        for line in details:gmatch("[^\n]+") do output(line) end
    end
    output("Управление: "..tostring(state.mode or "нет данных").." | замен: "..tostring(state.displaced or 0)
        .." | возвратов управления: "..tostring(state.reclaim_count or 0))
    output("Предыдущая сеть: "..tostring(state.hook_source or "не определена"))
    output("Предыдущее питание тележек: "..tostring(state.bogey_source or "не определено"))
    output("Связь с фидерами карты: "..(state.feeder_bridge and "активна" or "не требуется"))
    local totals=P.Totals
    if totals then
        output(string.format("Баланс, кВт | Источники %.2f | Потребление %.2f | Принято %.2f | Не принято %.2f | Потери %.2f",
            totals.kw_input,totals.kw_draw,totals.kw_regen,totals.kw_unaccepted,totals.kw_loss))
    end
    if state.last_error and state.last_error~="" then output("Последняя ошибка: "..state.last_error) end
end)
addCommand("status", function(ply)
    if not P.IsOperator(ply) then return end
    local text = "ATG (Advanced TractionGrid) " .. tostring(P.Version) .. ": " .. P.Reason .. " | " .. P.Map .. " | ревизия " .. P.Revision
    if IsValid(ply) then ply:PrintMessage(HUD_PRINTCONSOLE,text) else print(text) end
    for _, row in ipairs(P.Snapshot().sections) do
        text = string.format("%s | %.1f V | %.1f A | %s", row.id, row.voltage, row.current, row.status)
        if IsValid(ply) then ply:PrintMessage(HUD_PRINTCONSOLE,text) else print(text) end
    end
end)
local function commandAction(ply, data)
    local ok, message = P.HandleAction(ply, data)
    reply(ply, ok, message)
end
addCommand("set", function(ply, _, args)
    if not P.IsOperator(ply) then return end
    local key, value = args[1], args[2]
    if not key or not value then reply(ply, false, "gtp_set <параметр> <число|true|false>") return end
    if value == "true" then value = true elseif value == "false" then value = false else value = tonumber(value) end
    if value == nil then reply(ply, false, "Значение должно быть числом либо true/false") return end
    commandAction(ply, {action = "configure", revision = P.Revision, config = {[key] = value}})
end)
addCommand("profile", function(ply, _, args)
    if not args[1] and P.IsOperator(ply) then
        reply(ply, true, "Профиль: "..P.ProfileLabels[P.MatchProfile(P.Config)].." · atg_profile balanced | arcade | realistic | stress")
        return
    end
    commandAction(ply, {action = "profile", revision = P.Revision, name = args[1]})
end)
addCommand("reset", function(ply, _, args)
    commandAction(ply, {action = "reset", section = args[1] or "all"})
end)
addCommand("event", function(ply, _, args)
    commandAction(ply, {action = "event", kind = args[1], duration = tonumber(args[2]), depth = tonumber(args[3]), section = args[4] or "all"})
end)
