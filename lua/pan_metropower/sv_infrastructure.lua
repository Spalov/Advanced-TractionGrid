if not SERVER then return end
local P = PanMetroPower
local I = P.Infrastructure
if I.Clear then I.Clear() end
local path = "atg_infrastructure/" .. P.Map
local replyName = "atgis_update"
util.AddNetworkString("atgis_request")
util.AddNetworkString(replyName)

local function settings(value, previous)
    if type(value) ~= "table" or type(value.enabled) ~= "boolean" or type(value.cables) ~= "boolean"
        or type(value.lamps) ~= "boolean" or (value.mode ~= "auto" and value.mode ~= "manual")
        or value.decorations ~= nil and type(value.decorations) ~= "boolean" then return end
    if value.night ~= nil and type(value.night) ~= "boolean"
        or value.random ~= nil and type(value.random) ~= "boolean" then return end
    local night, random = value.night, value.random
    if night == nil then night = previous and previous.night end
    if random == nil then random = previous and previous.random end
    night = value.enabled and night == true
    local decorations = value.decorations
    if decorations == nil then decorations = not previous or previous.decorations ~= false end
    return {enabled = value.enabled, cables = value.cables, lamps = value.lamps, mode = value.mode, decorations = decorations,
        night = night, random = night and random == true}
end

local function record(value)
    if type(value) ~= "table" then return end
    local result = {}
    if value.kind ~= nil then
        if not I.Models[value.kind] then return end
        result.kind = value.kind
    end
    if value.number ~= nil then
        if not I.Integer(value.number, 1, 99999) then return end
        result.number = value.number
    end
    if value.nominal ~= nil then
        if not I.Integer(value.nominal, 300, 1500) then return end
        result.nominal = value.nominal
    end
    if value.hidden ~= nil then
        if type(value.hidden) ~= "boolean" then return end
        result.hidden = value.hidden
    end
    if value.pos ~= nil then
        result.pos = P.ZonePoint(value.pos)
        if not result.pos or not I.Number(value.yaw, -360, 360) then return end
        result.yaw = math.NormalizeAngle(value.yaw)
    end
    if value.terminal ~= nil then
        result.terminal = P.ZonePoint(value.terminal)
        if not result.terminal then return end
    end
    return result
end

local function json(raw, limit)
    if type(raw) ~= "string" or #raw > limit then return end
    local ok, data = pcall(util.JSONToTable, raw, false, true)
    if ok and type(data) == "table" then return data end
end

local function decode(raw)
    local data = json(raw, I.MaxData)
    if not data or data.format ~= 1 or data.map ~= P.Map or not I.Integer(data.revision, 1, 2147483647)
        or type(data.records) ~= "table" then return end
    local config = settings(data.settings)
    if not config then return end
    local records, numbers, count = {}, {}, 0
    for id, value in pairs(data.records) do
        local entry = record(value)
        count = count + 1
        if count > I.MaxSites or not I.ValidID(id) or not entry
            or type(value.binding) ~= "string" or #value.binding ~= 64 or not value.binding:match("^[a-f0-9]+$")
            or entry.number and numbers[entry.number] then return end
        if entry.number then numbers[entry.number] = true end
        entry.binding = value.binding
        records[id] = entry
    end
    return {format = 1, map = P.Map, revision = data.revision, settings = config, records = records}
end

local function slotPath(slot)
    return path .. "." .. slot .. ".json"
end

local state, slot, readOnly
for index = 0, 1 do
    local filename = slotPath(index)
    if file.Exists(filename, "DATA") then
        readOnly = true
        local loaded = file.Size(filename, "DATA") <= I.MaxData and decode(file.Read(filename, "DATA"))
        if loaded and (not state or loaded.revision > state.revision) then state, slot = loaded, index end
    end
end
readOnly = readOnly and not state or false
state = state or {format = 1, map = P.Map, revision = 1, records = {},
    settings = {enabled = true, cables = true, lamps = true, mode = "auto", decorations = true, night = false, random = false}}
slot = slot or 1

local function save(config, records)
    if readOnly or state.revision >= 2147483647 then return false, "Запись настроек ATGIS заблокирована." end
    local nextState = {format = 1, map = P.Map, revision = state.revision + 1, settings = config, records = records}
    local raw = util.TableToJSON(nextState)
    if not decode(raw) then return false, "Недопустимые или повторяющиеся данные шкафов." end
    local nextSlot = 1 - slot
    local filename = slotPath(nextSlot)
    file.CreateDir("atg_infrastructure")
    file.Write(filename, raw)
    if file.Read(filename, "DATA") ~= raw then return false, "Сохранение не удалось. Действующая копия сохранена." end
    state, slot = nextState, nextSlot
    return true, "Настройки инфраструктуры сохранены."
end

local objects, sites, ordered, results, decorations = {}, {}, {}, {}, {}
local job, topology, topologyRevision = nil, nil, 0

function I.Clear()
    for _, ent in pairs(objects) do
        if IsValid(ent) then ent:Remove() end
    end
    for _, ent in ipairs(decorations) do
        if IsValid(ent) then ent:Remove() end
    end
    objects, results, decorations, job = {}, {}, {}, nil
end

local function legacy()
    local list = {}
    for feeder in pairs(P.MapFeeders or {}) do
        local id = P.SectionID(feeder)
        if id ~= "global" and I.ValidID(id) then list[#list + 1] = id end
    end
    table.sort(list)
    while #list > 24 do list[#list] = nil end
    return list
end

local function collect(feeders, layout)
    local switches = {}
    if layout.enabled then
        for _, link in ipairs(layout.links) do switches[link.zone] = link.reserve ~= nil end
    end
    local list, lookup = {}, {}
    local function add(site, sign)
        site.binding = util.SHA256(sign or site.id)
        list[#list + 1], lookup[site.id] = site, site
    end
    for _, zone in ipairs(P.PowerZones or {}) do
        local section = "zone:" .. zone.id
        local kind = switches[zone.id] and "switch" or "feed"
        if zone.track then
            local usable, issue = P.TrackZoneUsable(zone)
            local atEnd = zone.settings.rail_feed_end == 1
            for index = 1, P.TrackPartCount(zone) do
                local part = P.TrackPart(zone, index)
                local point, direction, feedMetres
                if usable then point, direction, feedMetres = I.FeedPoint(part, atEnd) end
                add({id = section .. ":" .. index, section = section, zone = zone, part = part, index = index,
                    label = zone.name .. " · путь " .. part.path .. " / ввод " .. index,
                    point = point, direction = direction, feedMetres = feedMetres, kind = kind,
                    preferred = (zone.id - 1) * 4 + index,
                    issue = not point and (issue or "У ввода не удалось определить направление пути.")},
                    table.concat({part.path, part.path_hash, atEnd and part.to or part.from}, ":"))
            end
        else
            local lo, hi = zone.min, zone.max
            add({id = section .. ":0", section = section, label = zone.name, zone = zone, kind = kind,
                preferred = (zone.id - 1) * 4 + 1}, table.concat({lo.x, lo.y, lo.z, hi.x, hi.y, hi.z}, ":"))
        end
    end
    for _, id in ipairs(feeders) do
        local section = P.Sections and P.Sections[id]
        add({id = id, section = id, label = section and section.label or "Фидер " .. id:match("^f:%a+:(.+)$"), kind = "feed"})
    end
    add({id = "global", section = "global", label = "Общая сеть / деповские кабели", kind = "feed"})
    return list, lookup
end

local function override(site)
    local value = state.records[site.id]
    if value and value.binding == site.binding then return value end
end

local function diagnostics(site)
    local section = P.Active and P.Sections and P.Sections[site.section]
    local target, source
    if site.zone then target, source = P.DispatchSupplyStatus(site.zone.id) end
    local now = CurTime()
    local config = section and (section.zoneConfig or section.bridgeConfig or P.Config)
    local status = section and section.status or "unavailable"
    local untilTime = section and section.tripped_until
    local sourceTrip = section and source and P.DispatchSupplyTripUntil(source)
    if sourceTrip and sourceTrip > now then status, untilTime = "source_trip", sourceTrip end
    if not I.StatusNames[status] then status = "unavailable" end
    if (status == "normal" or status == "recovering") and section.voltage <= 0 then status = "blackout" end
    return section, status, source, target, config and config.protection, untilTime
end

function I.ReadCabinet(id)
    local site, result = sites[id], results[id]
    local ent = objects[id]
    if not site or not result or not IsValid(ent) then return end
    local section, status, source, target, protection, untilTime = diagnostics(site)
    return {id = id, night = state.settings.night, label = site.label, tag = I.Tag(result.number), nominal = ent:GetNominalVoltage(),
        section = site.section, path = site.part and site.part.path, metres = site.part and
            (site.zone.settings.rail_feed_end == 1 and site.part.to or site.part.from),
        source = source, route = target, status = status, cable = result.placement.cableMode,
        voltage = section and section.voltage, current = section and section.current,
        kw = section and section.inputWatts and section.inputWatts / 1000,
        kwh = section and section.kwh_draw, returned = section and section.kwh_regen,
        heat = section and section.heat, protection = protection,
        resetIn = untilTime and untilTime > CurTime() and untilTime - CurTime() or nil}
end

local function lamp(site)
    if not state.settings.lamps then return 0 end
    local _, status = diagnostics(site)
    local value = I.Lamps[status] or 0
    if state.settings.night and P.Night then return P.Night.Lamp(site.id, value) end
    return value
end

local function decorate()
    return state.settings.enabled and state.settings.mode == "auto" and state.settings.decorations
end

local function rebuild()
    I.Clear()
    if not state.settings.enabled then return end
    local numbers, assigned, first, later = {}, {}, {}, {}
    for _, saved in pairs(state.records) do if saved.number then numbers[saved.number] = true end end
    for _, site in ipairs(ordered) do
        local saved = override(site)
        if saved and saved.number then
            assigned[site.id] = saved.number
        elseif site.preferred and site.preferred <= 99999 and not numbers[site.preferred] then
            numbers[site.preferred], assigned[site.id] = true, site.preferred
        end
        local queue = saved and saved.pos and first or later
        queue[#queue + 1] = site
    end
    for _, site in ipairs(later) do first[#first + 1] = site end
    local nextNumber = 1
    for _, site in ipairs(first) do
        if not assigned[site.id] then
            while numbers[nextNumber] do nextNumber = nextNumber + 1 end
            numbers[nextNumber], assigned[site.id] = true, nextNumber
        end
    end
    job = {list = first, numbers = assigned, index = 1, occupied = {}, feeds = {},
        decorationIndex = 1, decorationCandidates = decorate() and I.TunnelCandidates() or {}}
end

local function refresh(force)
    local feeders = legacy()
    local layout, revision = P.DispatchSupplyLayout()
    local function signature()
        local paths = Metrostroi and Metrostroi.Paths
        local hasPaths = type(paths) == "table" and next(paths) ~= nil
        return table.concat({P.ZoneRevision, P.PowerTrackGeometryRevision, revision,
            hasPaths and 1 or 0, unpack(feeders)}, "\n")
    end
    local nextTopology = signature()
    if force or topology ~= nextTopology then
        ordered, sites = collect(feeders, layout)
        topology = signature()
        topologyRevision = topologyRevision + 1
        rebuild()
    end
end

function I.Regenerate()
    refresh(true)
end

local function spawn(site)
    local saved = override(site)
    local kind = saved and saved.kind or site.kind
    local number = job.numbers[site.id]
    local result = {number = number, kind = kind}
    results[site.id] = result
    if saved and saved.hidden then result.issue = "Скрыт администратором."; return end
    if state.settings.mode == "manual" and not (saved and saved.pos) then
        result.issue = "Место вручную не задано."
        return
    end
    if site.point and not (saved and saved.pos) then
        for _, placed in ipairs(job.feeds) do
            if site.point:DistToSqr(placed) < 12 ^ 2 then result.issue = "Этот ввод уже обозначен."; return end
        end
    end
    local placement, issue = I.Place(site, I.Models[kind], saved, job.occupied, state.settings.cables)
    if not placement then result.issue = issue; return end
    local ent = ents.Create(I.Class)
    if not IsValid(ent) then result.issue = "Не удалось создать объект шкафа."; return end
    ent:SetCabinetKind(kind)
    ent:SetCabinetNumber(number)
    ent:SetNominalVoltage(saved and saved.nominal or I.Nominal)
    ent:SetLamp(lamp(site))
    ent:SetPos(placement.pos)
    ent:SetAngles(placement.angle)
    if placement.terminal then
        ent:SetCableTerminal(placement.terminal)
        ent:SetHasCable(true)
        ent:SetHasTerminalSupports(placement.cableMode == "support")
    end
    ent:Spawn()
    if not IsValid(ent) then result.issue = "Не удалось создать объект шкафа."; return end
    objects[site.id], result.placement = ent, placement
    result.issue = placement.cableIssue
    job.occupied[#job.occupied + 1] = placement
    if site.point then job.feeds[#job.feeds + 1] = site.point end
end

local function spawnDecoration(candidate)
    local placement = I.TunnelPlacement(candidate, job.occupied, decorations, job.feeds)
    if not placement then return end
    local ent = ents.Create(I.Class)
    if not IsValid(ent) then return end
    ent:SetCabinetKind(candidate.kind)
    ent:SetPos(placement.pos)
    ent:SetAngles(placement.angle)
    ent:Spawn()
    if not IsValid(ent) then return end
    ent:SetModelScale(I.DecorationScale, 0)
    decorations[#decorations + 1] = ent
end

timer.Create("ATGIS.Placement", .05, 0, function()
    if not job then return end
    local deadline = SysTime() + .002
    for _ = 1, 4 do
        local site = job.list[job.index]
        if site then
            spawn(site)
            job.index = job.index + 1
        else
            local candidate = job.decorationCandidates[job.decorationIndex]
            if not candidate or #decorations >= I.DecorationLimit then job = nil; return end
            job.decorationIndex = job.decorationIndex + 1
            spawnDecoration(candidate)
        end
        if SysTime() >= deadline then return end
    end
end)

timer.Create("ATGIS.Refresh", 1, 0, function()
    if state.settings.enabled and Metrostroi and Metrostroi.Paths then
        if decorate() then P.PowerTrackIndexStatus()
        else
            for _, zone in ipairs(P.PowerZones) do
                if zone.track then P.PowerTrackIndexStatus(); break end
            end
        end
    end
    refresh(false)
    if state.settings.night and P.Night then
        local ok, issue = pcall(P.Night.Tick)
        if not ok then
            P.Night.Cancel("Ошибка сценария")
            ErrorNoHalt("[ATG] Night shift: "..tostring(issue).."\n")
        end
    end
    for id, ent in pairs(objects) do
        if IsValid(ent) then
            local mode = lamp(sites[id])
            if ent:GetLamp() ~= mode then
                if state.settings.night and (mode == 4 or ent:GetLamp() == 4 or (mode == 0) ~= (ent:GetLamp() == 0)) then
                    ent:EmitSound("buttons/lightswitch2.wav", 58, 95, .45)
                end
                ent:SetLamp(mode)
            end
            local sound = state.settings.night and mode > 0 and mode < 3
            if ent:GetNightSound() ~= sound then ent:SetNightSound(sound) end
        end
    end
end)
hook.Add("InitPostEntity", "ATGIS.OnMap", I.Regenerate)
hook.Add("PostCleanupMap", "ATGIS.OnMap", I.Regenerate)

function I.Snapshot()
    local rows = {}
    for _, site in ipairs(ordered) do
        local result = results[site.id]
        rows[#rows + 1] = {id = site.id, label = site.label, kind = result and result.kind or site.kind,
            number = result and result.number, placed = IsValid(objects[site.id]), track = site.part ~= nil,
            override = override(site), stale = state.records[site.id] ~= nil and not override(site),
            issue = result and result.issue or site.issue, cable = result and result.placement and result.placement.cableMode}
    end
    -- Old manual overrides are removable even if their source zone has been deleted.
    local removed = {}
    for id in pairs(state.records) do if not sites[id] then removed[#removed + 1] = id end end
    table.sort(removed)
    for _, id in ipairs(removed) do rows[#rows + 1] = {id = id, label = id, stale = true, removed = true} end
    local decorationCount = 0
    for _, ent in ipairs(decorations) do
        if IsValid(ent) then decorationCount = decorationCount + 1 end
    end
    return {map = P.Map, revision = state.revision, topology = topologyRevision, read_only = readOnly,
        settings = state.settings, rows = rows, building = job ~= nil, decoration_count = decorationCount}
end

local function send(ply, kind, payload)
    local raw = util.TableToJSON(payload)
    if not raw or #raw > I.MaxData then return end
    local wire = util.Compress(raw)
    if not wire or #wire > I.MaxData then return end
    net.Start(replyName)
    net.WriteString(kind)
    net.WriteUInt(#wire, 16)
    net.WriteData(wire, #wire)
    net.Send(ply)
end

local function admin(ply)
    return P.IsOperator(ply) and P.DispatchCan(ply, "configure")
end

local function occupiedExcept(id)
    local occupied = {}
    for key, result in pairs(results) do
        if key ~= id and result.placement and IsValid(objects[key]) then occupied[#occupied + 1] = result.placement end
    end
    return occupied
end

local function saveCabinet(data)
    if data.op == "reset" then
        if not state.records[data.id] then return false, "Индивидуальной настройки нет." end
        local records = table.Copy(state.records)
        records[data.id] = nil
        return save(state.settings, records)
    end
    local site, entry = sites[data.id], record(data.record)
    if not site or not entry then return false, "Некорректные настройки шкафа." end
    if not entry.hidden and (entry.pos or entry.terminal) then
        if state.settings.mode == "manual" and not entry.pos then return false, "Сначала выберите место шкафа." end
        local placement, issue = I.Place(site, I.Models[entry.kind or site.kind], entry, occupiedExcept(site.id), entry.terminal ~= nil)
        if not placement then return false, issue end
        if entry.terminal and not placement.terminal then return false, placement.cableIssue end
    end
    local records = table.Copy(state.records)
    entry.binding = site.binding
    records[site.id] = entry
    return save(state.settings, records)
end

local function visible(ply, ent)
    local pos = ent:GetPos() + Vector(0, 0, 36)
    local start = ply:GetShootPos()
    return start:DistToSqr(pos) <= (I.UseRange + 20) ^ 2
        and not util.TraceLine({start = start, endpos = pos, filter = ply, mask = MASK_SOLID}).Hit
end

function I.AimedCabinet(ply)
    local start = ply:GetShootPos()
    local delta = ply:GetAimVector() * I.UseRange
    local trace = util.TraceLine({start = start, endpos = start + delta, mask = MASK_SOLID, filter = ply})
    local best, fraction = nil, trace.Fraction
    for id, ent in pairs(objects) do
        if IsValid(ent) and start:DistToSqr(ent:GetPos()) <= (I.UseRange + 82) ^ 2 then
            local mins, maxs = I.Bounds(I.Models[ent:GetCabinetKind()])
            local hit, _, at = util.IntersectRayWithOBB(start, delta, ent:GetPos(), ent:GetAngles(), mins, maxs)
            if hit and at <= fraction then best, fraction = id, at end
        end
    end
    return best
end

function I.NightSettings() return state.settings end

function I.NightSite(id)
    local result = results[id]
    return sites[id], objects[id], result and result.number and I.Tag(result.number), job ~= nil
end

function I.SameNightSite(id, revision, topologyID)
    return sites[id] ~= nil and state.revision == revision and topologyRevision == topologyID
end

function I.RandomNightSite()
    local count, choice = 0, nil
    for id, ent in pairs(objects) do
        if IsValid(ent) and sites[id] and sites[id].zone then
            count = count + 1
            if math.random(count) == 1 then choice = id end
        end
    end
    return choice
end

function I.NightNear(ply, id, binding)
    return sites[id] and sites[id].binding == binding and IsValid(objects[id]) and visible(ply,objects[id])
end

local function pick(ply, role)
    local start = ply:GetShootPos()
    local trace = util.TraceLine({start = start, endpos = start + ply:GetAimVector() * 680, mask = MASK_SOLID_BRUSHONLY})
    if not trace.Hit or trace.StartSolid or trace.HitSky then return nil, "Наведитесь на поверхность карты." end
    if role == "pos" and trace.HitNormal.z < .9 then return nil, "Для шкафа выберите ровный пол." end
    local point = role == "terminal" and trace.HitPos + trace.HitNormal * 3.1 or trace.HitPos
    return {point = {x = point.x, y = point.y, z = point.z}, yaw = math.NormalizeAngle(ply:EyeAngles().y + 180)}
end

local requests = setmetatable({}, {__mode = "k"})
local uses = setmetatable({}, {__mode = "k"})
hook.Add("KeyPress", "ATGIS.Use", function(ply, key)
    if key ~= IN_USE or ply:InVehicle() or not ply:Alive() or (uses[ply] or 0) > CurTime() then return end
    if not next(objects) then return end
    uses[ply] = CurTime() + .4
    local id = I.AimedCabinet(ply)
    local data = id and I.ReadCabinet(id)
    if data then send(ply, "open", data) end
end)

net.Receive("atgis_request", function(bits, ply)
    if bits > 6144 or not IsValid(ply) or (requests[ply] or 0) > CurTime() then return end
    requests[ply] = CurTime() + .25
    local data = json(net.ReadString(), 760)
    if not data or not I.Integer(data.request, 1, 16777215) then return end
    local op = data.op
    if op == "diagnostic" then
        local ent = I.ValidID(data.id) and objects[data.id]
        if IsValid(ent) and (admin(ply) or ply:Alive() and not ply:InVehicle() and visible(ply, ent)) then
            send(ply, "diagnostic", I.ReadCabinet(data.id))
        else send(ply, "closed", {id = data.id}) end
        return
    end
    local function reply(ok, message, picked)
        send(ply, "reply", {ok = ok, message = message, pick = picked, request = data.request,
            state = admin(ply) and op ~= "pick" and I.Snapshot() or nil})
    end
    if not admin(ply) then reply(false, "Требуется право администратора atg.configure."); return end
    refresh(false)
    if op == "list" then reply(true); return end
    if state.revision ~= data.revision or topologyRevision ~= data.topology then
        reply(false, "Инфраструктура изменилась. Выберите ввод заново.")
        return
    end
    if op == "rebuild" then I.Regenerate(); reply(true, "Инфраструктура пересоздаётся."); return end
    if readOnly then reply(false, "Файлы настроек ATGIS повреждены. Редактирование заблокировано."); return end
    if op == "pick" and I.ValidID(data.id) and sites[data.id] and (data.role == "pos" or data.role == "terminal")
        and ply:Alive() and not ply:InVehicle() then
        local value, issue = pick(ply, data.role)
        reply(value ~= nil, issue, value)
        return
    end
    local ok, message
    local before = state.settings
    if op == "settings" then
        local value = settings(data.settings, state.settings)
        if value and (value.night and not before.night or value.random and not before.random)
            and not P.DispatchCan(ply, "training") then
            reply(false, "Для включения RP нужно право atg.training.")
            return
        end
        if value then ok, message = save(value, state.records) end
    elseif (op == "cabinet" or op == "reset") and I.ValidID(data.id) then
        ok, message = saveCabinet(data)
    end
    if ok and P.Night then
        if not state.settings.night then P.Night.Cancel("Режим отключён") end
        P.SnapshotCache = nil
    end
    if ok and (op ~= "settings" or before.enabled ~= state.settings.enabled
        or before.mode ~= state.settings.mode or before.cables ~= state.settings.cables
        or before.decorations ~= state.settings.decorations) then rebuild() end
    reply(ok == true, message or "Неверный запрос ATGIS.")
end)
