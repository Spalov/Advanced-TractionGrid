if not SERVER then return end
local P = PanMetroPower
local folder = "pan_metropower"
local path = folder .. "/supply_" .. P.Map
local maxBytes = 49152
local maxRevision = 2147483647
local links, routes, sources, breakUntil = {}, {}, {}, {}
local orders = {}
local isolationCheckAt,isolationIssue,isolationRevision,isolationGeometry=0,nil,nil,nil
local sourceStates, latestLoads = {}, {}
local configuration
local layoutBackup
local revision = 1
local readOnly = false
local layout = P.SupplyDefaultLayout()

local function integer(n, max)
    return type(n) == "number" and n >= 1 and n <= max and n == math.floor(n)
end

local function slotPath(slot)
    return path .. "_" .. slot .. ".json"
end

local function indexLinks(value)
    local result = {}
    for _, link in ipairs(value.links) do result[link.zone] = link end
    return result
end

function P.DispatchOrderNote(note)
    if note==nil or note=="" then return "" end
    if type(note)~="string" or #note>160 or note:find("[%z\1-\31\127]") then
        return nil,"Причина отключения: до 160 байт, одной строкой."
    end
    return (note:gsub("^%s+",""):gsub("%s+$",""))
end

local function decode(raw)
    if type(raw) ~= "string" or #raw > maxBytes then return end
    local ok,data=pcall(util.JSONToTable,raw,false,true)
    if not ok or type(data) ~= "table" or data.format ~= 1 or data.map ~= P.Map or not integer(data.revision, maxRevision) then return end
    local value = P.ValidateSupplyLayout(data.layout)
    if not value or type(data.routes) ~= "table" then return end
    local known, states, openOrders, count = indexLinks(value), {}, {}, 0
    for index, row in pairs(data.routes) do
        if not integer(index, #value.links) or type(row) ~= "table" or not integer(row.zone, maxRevision)
            or not known[row.zone] or states[row.zone] or (row.target ~= "off" and row.target ~= "reserve")
            or (row.target == "reserve" and not known[row.zone].reserve) then return end
        states[row.zone], count = row.target, count + 1
        if row.order~=nil then
            local order=row.order
            if row.target~="off" or type(order)~="table" or not P.DispatchOrderNote(order.note)
                or order.note==nil or not integer(order.time, 4102444800)
                or type(order.operator)~="string" or #order.operator>96 or order.operator:find("[%z\1-\31\127]") then return end
            openOrders[row.zone]={note=order.note,time=order.time,operator=order.operator}
        end
    end
    if count ~= #data.routes or (not value.enabled and count > 0) then return end
    for index = 1, count do if not data.routes[index] then return end end
    local previous
    if data.backup ~= nil then
        previous = P.ValidateSupplyLayout(data.backup)
        if not previous then return end
    end
    return {layout = value, states = states, orders = openOrders, revision = data.revision, backup = previous}
end

local function install(value, states, nextRevision, openOrders)
    local previousSources = sources
    layout, routes, revision, links = value, states, nextRevision, indexLinks(value)
    orders = openOrders or {}
    isolationCheckAt = 0
    sources = {}
    for _, source in ipairs(layout.sources) do
        sources[source.id] = source
        if not previousSources[source.id] or previousSources[source.id].capacity ~= source.capacity then
            sourceStates[source.id] = nil
        end
    end
    for id in pairs(sourceStates) do if not sources[id] then sourceStates[id] = nil end end
    for zone in pairs(breakUntil) do if not links[zone] then breakUntil[zone] = nil end end
    for zone in pairs(latestLoads) do if not links[zone] then latestLoads[zone] = nil end end
    configuration = nil
    P.NextStep, P.SnapshotCache = 0, nil
end

local damaged = false
local newest
for slot = 1, 2 do
    local filename = slotPath(slot)
    if file.Exists(filename, "DATA") then
        local size = file.Size(filename, "DATA")
        local raw = size >= 0 and size <= maxBytes and file.Read(filename, "DATA") or nil
        local record = decode(raw)
        if record then
            record.slot = slot
            if not newest or record.revision > newest.revision then newest = record end
        else
            damaged = true
        end
    end
end
if newest then
    layoutBackup = newest.backup
    install(newest.layout, newest.states, newest.revision, newest.orders)
end
readOnly = damaged
if readOnly then P.Log("Схема питания: повреждён файл сохранения. Схема доступна только для просмотра.") end

local function persist(value, states, backup, openOrders)
    if readOnly then return false, "Сохранение схемы заблокировано: проверьте файлы схемы." end
    if revision >= maxRevision then return false, "Исчерпан счётчик ревизий схемы." end
    local rows = {}
    for _, link in ipairs(value.links) do
        if states[link.zone] then
            rows[#rows+1]={zone=link.zone,target=states[link.zone],order=openOrders[link.zone]}
        end
    end
    local nextRevision = revision + 1
    local raw = util.TableToJSON({format = 1, map = P.Map, revision = nextRevision, layout = value, routes = rows, backup = backup})
    if not raw or #raw > maxBytes then return false, "Файл схемы слишком велик." end
    local slot = newest and 3 - newest.slot or 1
    local filename = slotPath(slot)
    file.CreateDir(folder)
    local previous = file.Read(filename, "DATA")
    file.Write(filename, raw)
    if file.Read(filename, "DATA") ~= raw then
        if previous then file.Write(filename, previous) else file.Delete(filename) end
        if file.Read(filename, "DATA") ~= previous then readOnly = true end
        return false, "Запись схемы не удалась. Действующая схема сохранена."
    end
    newest = {slot = slot}
    layoutBackup = backup
    install(value, states, nextRevision, openOrders)
    return true
end

function P.DispatchSupplyLayout()
    return layout, revision, readOnly, layoutBackup ~= nil
end

local function zoneInfo(id)
    for _, zone in ipairs(P.PowerZones) do if zone.id == id then return zone end end
end

function P.DispatchSupplyOrder(id)
    return orders[id]
end

function P.DispatchPortableSupply()
    local value={enabled=false,links={},sources={}}
    local used={}
    for _,link in ipairs(layout.links) do
        if zoneInfo(link.zone) then
            value.links[#value.links+1]={zone=link.zone,primary=link.primary,reserve=link.reserve}
            used[link.primary]=true
            if link.reserve then used[link.reserve]=true end
        end
    end
    if #value.links==0 then return end
    for _,source in ipairs(layout.sources) do
        if used[source.id] then
            value.sources[#value.sources+1]={id=source.id,name=source.name,capacity=source.capacity}
        end
    end
    return value
end

function P.DispatchIsolationIssue(now)
    if readOnly and not newest then return "Файлы схемы повреждены. Состояние изоляции неизвестно." end
    if now<isolationCheckAt and P.ZoneRevision==isolationRevision and P.PowerTrackGeometryRevision==isolationGeometry then
        return isolationIssue
    end
    isolationCheckAt=now+0.25
    isolationRevision=P.ZoneRevision
    isolationIssue=nil
    for id,target in pairs(routes) do
        if target=="off" then
            local zone=zoneInfo(id)
            if not zone or zone.track and not P.TrackZoneUsable(zone) then
                isolationIssue="Утрачена привязка изолированной секции №"..id..". Восстановите границы в редакторе зон."
                break
            end
        end
    end
    isolationGeometry=P.PowerTrackGeometryRevision
    return isolationIssue
end

function P.CheckSupplyZoneEdit(proposed)
    if not layout.enabled then return true end
    local byID = {}
    for _, zone in ipairs(proposed) do byID[zone.id] = zone end
    for _, link in ipairs(layout.links) do
        local current, nextZone = zoneInfo(link.zone), byID[link.zone]
        if current and (not nextZone or not P.SamePowerZoneGeometry(current, nextZone)) then
            local repair=routes[link.zone]=="off" and current.track and nextZone and nextZone.track
                and not P.TrackZoneUsable(current) and P.TrackZoneUsable(nextZone,true)
            if not repair then
                return false, "Секция «" .. current.name .. "» связана со схемой питания. Сначала снимите связь в диспетчерской."
            end
        end
    end
    return true
end

function P.DispatchSaveSupplyLayout(input, expected, expectedZones)
    if expected ~= revision or expectedZones ~= P.ZoneRevision then return false, "Схема или зоны изменились. Обновите черновик." end
    local value, message = P.ValidateSupplyLayout(input)
    if not value then return false, message end
    local nextLinks = indexLinks(value)
    for _, link in ipairs(value.links) do
        local zone = zoneInfo(link.zone)
        if not zone then return false, "Секция " .. link.zone .. " отсутствует на карте." end
        if value.enabled and zone.track and not P.TrackZoneUsable(zone) then
            return false, "Привязка пути для секции " .. link.zone .. " устарела."
        end
    end
    for zone, target in pairs(routes) do
        local nextLink, oldLink = nextLinks[zone], links[zone]
        if not value.enabled or not nextLink or nextLink.primary ~= oldLink.primary or nextLink.reserve ~= oldLink.reserve then
            return false, "Секция " .. zone .. " переключена (" .. target .. "). Сначала восстановите основное питание."
        end
    end
    return persist(value, routes, layout, orders)
end

function P.DispatchRestoreSupplyLayout(expected, expectedZones)
    if not layoutBackup then return false, "Предыдущая сохранённая версия схемы отсутствует." end
    return P.DispatchSaveSupplyLayout(layoutBackup, expected, expectedZones)
end

local function trackUsable(zone)
    return not zone.track or P.TrackZoneUsable(zone)
end

function P.DispatchZoneDelegated(zone)
    return layout.enabled and links[zone] ~= nil and links[zone].dispatch
end

function P.DispatchSupplyStatus(zone)
    local link = layout.enabled and links[zone]
    if not link then return "primary", nil end
    local target = routes[zone] or "primary"
    return target, P.SupplySourceForLink(link, target)
end

function P.DispatchSupplyTripUntil(source)
    local state = sourceStates[source]
    return state and state.tripped_until
end

function P.DispatchSupplyUnavailable(zone, now)
    if not layout.enabled or not links[zone] then return false end
    local target, source = P.DispatchSupplyStatus(zone)
    if target == "off" or readOnly or (breakUntil[zone] or 0) > now then return true end
    local state = sourceStates[source]
    return state ~= nil and (state.tripped_until > now or state.voltage <= 0)
end

function P.DispatchPlanSupplySwitch(zone, target)
    if readOnly then return nil, "Схема доступна только для просмотра." end
    if not P.Active or (target ~= "off" and (P.ManualOff or P.ExternalOff or P.DispatchIsolationIssue(CurTime()))) then
        return nil, "Управление питанием недоступно."
    end
    if (breakUntil[zone] or 0) > CurTime() then return nil, "Переключение ещё выполняется." end
    local info = integer(zone, maxRevision) and zoneInfo(zone)
    if info and P.Night then
        local issue = P.Night.SwitchIssue(zone, target)
        if issue then return nil, issue end
    end
    if not info or not trackUsable(info) then return nil, "Секция отсутствует или привязка пути устарела." end
    if not info.powered and target ~= "off" then return nil, "Секция отключена в редакторе зон." end
    if not layout.enabled or not links[zone] then return nil, "Сначала подключите секцию к схеме." end
    if (routes[zone] or "primary") == target then return nil, "Секция уже в выбранном положении." end
    local loads = {}
    for id, amps in pairs(latestLoads) do loads[id] = amps end
    local plan, message = P.PlanSupplySwitch(layout, routes, loads, zone, target)
    if not plan then return nil, message end
    local state = plan.source and sourceStates[plan.source]
    if state and state.tripped_until > CurTime() then return nil, "Выбранный источник отключён защитой." end
    local section = P.Sections["zone:" .. zone]
    if target ~= "off" and section and section.tripped_until > CurTime() then return nil, "Секция отключена защитой." end
    return plan
end

function P.DispatchApplySupplySwitch(zone, target, note, operator)
    local plan, message = P.DispatchPlanSupplySwitch(zone, target)
    if not plan then return false, message end
    local reason, reasonError=P.DispatchOrderNote(note)
    if not reason then return false,reasonError end
    local states, openOrders = {}, {}
    for id, mode in pairs(routes) do states[id] = mode end
    for id, order in pairs(orders) do openOrders[id] = order end
    if target == "primary" then states[zone] = nil else states[zone] = target end
    if target=="off" then
        local author=type(operator)=="string" and #operator<=96 and not operator:find("[%z\1-\31\127]") and operator or ""
        openOrders[zone]={note=reason~="" and reason or "Оперативное отключение",time=os.time(),operator=author}
    else openOrders[zone]=nil end
    local ok, err = persist(layout, states, layoutBackup, openOrders)
    if not ok then return false, err end
    local state = P.Sections["zone:" .. zone]
    if state then state.voltage, state.current, state.draw_current, state.regen_current = 0, 0, 0, 0 end
    breakUntil[zone] = CurTime() + 0.5
    if P.Night then P.Night.Switched(zone, target) end
    return true, "Переключение выполнено."
end

-- A section whose fuse opens cannot supply or absorb current for another
-- section in this sample. Keep the predicted fuse current so Step can commit
-- the trip and emit its event. Each pass can exclude at least one member.
local function balanceSource(members, dt, now)
    for _ = 1, #members + 1 do
        local draw, offered = 0, 0
        for _, member in ipairs(members) do
            if not member.tripping and not member.localOnly then
                draw = draw + member.draw
                offered = offered + member.regen
            end
        end
        local accepted = P.AcceptSupplyRegen(draw, offered, 1)
        local fraction = offered > 0 and accepted / offered or 0
        local sourceCurrent, excluded = 0, false
        for _, member in ipairs(members) do
            if not member.tripping then
                local regen = member.localOnly and math.min(member.draw, member.regen) or member.regen * fraction
                local current = member.draw - regen
                member.mode.regen = regen
                if P.WillTripSection(member.section, member.section.nightConfig or member.section.zoneConfig, current, dt, now) then
                    member.tripping, excluded = true, true
                else sourceCurrent = sourceCurrent + current end
            end
        end
        if not excluded then return math.max(0, sourceCurrent) end
    end
end

-- Shared-source loads are sampled once per controller step. Each zone keeps
-- its own feeder resistance and protection settings.
function P.DispatchStepSupply(loads, dt, now, connected)
    if not layout.enabled then return nil end
    local result, groups = {}, {}
    if configuration ~= P.Config then
        for _, state in pairs(sourceStates) do state.config = nil end
        configuration = P.Config
    end
    for _, link in ipairs(layout.links) do
        local zone = link.zone
        local id = "zone:" .. zone
        local section = P.Sections[id]
        if connected and not connected[id] then latestLoads[zone]=nil end
        local target, source = P.DispatchSupplyStatus(zone)
        local input = loads[id]
        local mode = {off = true, regen = 0}
        result[id] = mode
        local event = section and section.event
        local blocked = not section or section.nightOff or section.zoneOff or P.ManualOff or P.ExternalOff or readOnly
            or P.DispatchHold or target == "off" or (breakUntil[zone] or 0) > now
            or section.tripped_until > now
            or (event and event.kind == "blackout" and event.untilTime > now)
        if not blocked and sources[source] then
            local group = groups[source]
            if not group then group = {}; groups[source] = group end
            local draw = input and input.draw or 0
            local regen = input and input.regen * section.zoneConfig.regen_efficiency or 0
            mode.offered = regen
            group[#group + 1] = {mode = mode, draw = draw, regen = regen, section = section,
                localOnly = event and event.kind == "dip" and event.untilTime > now}
            local sourceState = sourceStates[source]
            if section.voltage > 0 and (not sourceState or sourceState.voltage > 0) then latestLoads[zone] = draw end
        end
    end
    for _, source in ipairs(layout.sources) do
        local group = groups[source.id]
        local state = sourceStates[source.id]
        if group or state then
            if not state then state = P.NewState(P.Config, now); sourceStates[source.id] = state end
            if not state.config then
                local config = {}
                for key, value in pairs(P.Config) do config[key] = value end
                config.current_limit, config.resistance, config.floor_voltage = source.capacity, 0, 0
                state.config = config
            end
            local sourceCurrent = group and balanceSource(group, dt, now) or 0
            local _, transition = P.Step(state, state.config, dt, now, sourceCurrent, math.random)
            if transition and P.DispatchRecordEvent then
                P.DispatchRecordEvent(nil, source.name .. (transition == "trip" and ": защита отключила источник" or ": источник восстановлен"))
            end
            if group then
                for _, member in ipairs(group) do
                    member.mode.off = state.voltage <= 0
                    member.mode.voltage, member.mode.source = state.voltage, source.id
                end
            end
        end
    end
    return result
end
