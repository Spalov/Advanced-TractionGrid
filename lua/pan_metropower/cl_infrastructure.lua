if not CLIENT then return end
local P = PanMetroPower
local I, UI = P.Infrastructure, P.ZoneUI
local C = UI.colors
local manager, diagnostic, picking, pending
local state, selected, draft
local sequence, lastSent = 0, -math.huge
local diagnosticID, nextDiagnostic
local statusColors = {C.green, C.amber, C.red}

local function note(message, ok)
    notification.AddLegacy(message, ok and NOTIFY_GENERIC or NOTIFY_ERROR, 5)
end

local function send(data)
    if RealTime() - lastSent < .3 then return end
    sequence = sequence % 16777215 + 1
    data.request = sequence
    local raw = util.TableToJSON(data)
    if not raw or #raw > 760 then return end
    lastSent = RealTime()
    net.Start("atgis_request")
    net.WriteString(raw)
    net.SendToServer()
    return sequence
end

local function request(data)
    if pending then return end
    if data.op ~= "list" then
        if not state then return end
        data.revision, data.topology = state.revision, state.topology
    end
    local id = send(data)
    if id then pending = {id = id, op = data.op, role = data.role, expires = RealTime() + 5} end
    return id
end

local function frame(title, width, height)
    local window = vgui.Create("DFrame")
    window:SetSize(math.min(width, ScrW() - 24), math.min(height, ScrH() - 24))
    window:Center()
    window:SetTitle("")
    window:DockPadding(14, 51, 14, 12)
    window.Paint = function(_, w, h)
        draw.RoundedBox(8, 0, 0, w, h, C.bg)
        surface.SetDrawColor(C.line)
        surface.DrawOutlinedRect(0, 0, w, h)
        surface.DrawRect(14, 44, w - 28, 1)
        draw.SimpleText(title, "ATG.Zone.Heading", 15, 26, C.text, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
    end
    window:MakePopup()
    return window
end

local function caption(parent, value, height, color)
    local label = UI.label(parent, value, "Text", color or C.muted)
    label:Dock(TOP)
    label:SetTall(height or 26)
    label:SetWrap(true)
    return label
end

local function row(parent, height)
    local panel = vgui.Create("DPanel", parent)
    panel:Dock(TOP)
    panel:SetTall(height or 34)
    panel.Paint = nil
    return panel
end

local function layoutColumns(panel, children)
    panel.PerformLayout = function(_, w, h)
        local width = (w + 6) / #children
        for index, item in ipairs(children) do
            item:SetPos(math.floor(width * (index - 1)), 0)
            item:SetSize(math.floor(width - 6), h)
        end
    end
end

local function format(value, suffix, digits)
    if not I.Number(value, -1e15, 1e15) then return "—" end
    return string.format("%." .. (digits or 0) .. "f", value) .. (suffix or "")
end

local function showDiagnostic(data)
    if not IsValid(diagnostic) then
        diagnostic = frame("Диагностика шкафа", 568, 457)
        diagnostic.OnRemove = function() diagnosticID, diagnostic = nil, nil end
        P.InfrastructureDiagnostics = diagnostic
        local body = vgui.Create("DScrollPanel", diagnostic)
        body:Dock(FILL)
        UI.styleScroll(body)
        local content = body:GetCanvas()
        diagnostic.Heading = caption(content, "", 45, C.text)
        diagnostic.Status = caption(content, "", 30, C.green)
        local values = UI.box(content)
        values:Dock(TOP)
        values:DockPadding(12, 4, 12, 8)
        values:SetTall(224)
        diagnostic.Fields = {}
        for _, name in ipairs({"Ввод / секция", "Источник", "Напряжение", "Ток", "Мощность на вводе", "Энергия секции", "Защита"}) do
            local field = row(values, 30)
            local label = UI.label(field, name, "Text", C.muted)
            label:Dock(LEFT)
            label:SetWide(135)
            local value = UI.label(field, "")
            value:Dock(FILL)
            value:SetWrap(true)
            diagnostic.Fields[#diagnostic.Fields + 1] = value
        end
        diagnostic.Cable = caption(content, "", 26, C.muted)
        diagnostic.Protection = caption(content, "", 39, C.muted)
    end
    if data.night and not IsValid(diagnostic.Service) then
        diagnostic.Service = UI.button(diagnostic, "Ночная смена  ·  Открыть заявку", function() P.OpenNight() end, C.amber)
        diagnostic.Service:Dock(BOTTOM)
        diagnostic:SetTall(math.min(ScrH()-24,505))
    end
    if IsValid(diagnostic.Service) then diagnostic.Service:SetVisible(data.night == true) end
    diagnosticID, nextDiagnostic = data.id, RealTime() + 1
    diagnostic.Data = data
    UI.text(diagnostic.Heading, data.tag .. " · " .. data.label .. "\nНоминал таблички " .. data.nominal .. " В ⎓")
    UI.text(diagnostic.Status, I.StatusNames[data.status] or I.StatusNames.unavailable)
    diagnostic.Status:SetTextColor(statusColors[I.Lamps[data.status]] or C.muted)
    local route = ({primary = "Основной", reserve = "Резерв", off = "Отключён"})[data.route]
    local identifier = data.id
    if data.path then identifier = identifier .. " · путь " .. data.path .. " / " .. format(data.metres, " м", 1) end
    local energy = I.Number(data.kwh, 0, 1e15) and (format(data.kwh, " кВт·ч", 3) ..
        " · возврат " .. format(data.returned, " кВт·ч", 3)) or "—"
    local protection = data.protection == true and "Включена" or data.protection == false and "Выключена" or "—"
    local values = {identifier, data.source and (tostring(data.source) .. (route and " · " .. route or "")) or route or "—",
        format(data.voltage, " В", 1), format(data.current, " А", 1), format(data.kw, " кВт", 2), energy, protection}
    for index, value in ipairs(values) do UI.text(diagnostic.Fields[index], value) end
    local detail = data.heat and ("Нагрев защиты секции " .. format(data.heat * 100, "%")) or ""
    if data.resetIn then detail = detail .. "   ·   До повторного включения " .. format(data.resetIn, " с", 1) end
    UI.text(diagnostic.Cable, I.CableLabels[data.cable] or "")
    UI.text(diagnostic.Protection, detail)
end

local function cancelPick()
    if not picking then return end
    picking = nil
    if not IsValid(manager) then return end
    if IsValid(manager.Owner) and manager.RestoreOwner then manager.Owner:SetVisible(true) end
    manager:SetVisible(true)
    manager:MakePopup()
end

local function beginPick(role)
    if pending or not draft then return end
    local ply = LocalPlayer()
    if not IsValid(ply) or not ply:Alive() or ply:InVehicle() then
        note("Для выбора места выйдите из кабины.", false)
        return
    end
    picking = role
    if IsValid(manager.Owner) then
        manager.RestoreOwner = manager.Owner:IsVisible()
        manager.Owner:SetVisible(false)
    end
    manager:SetVisible(false)
end

hook.Add("HUDPaint", "ATGIS.Pick", function()
    if not picking then return end
    local text = picking == "pos" and "Наведитесь на центр основания шкафа"
        or "Наведитесь на точку подключения кабеля"
    local x, y = ScrW() / 2, ScrH() * .67
    draw.RoundedBox(7, x - 217, y - 26, 434, 62, C.bg)
    draw.SimpleText(text, "ATG.Zone.Heading", x, y - 10, C.text, TEXT_ALIGN_CENTER)
    draw.SimpleText("ЛКМ · выбрать      ПКМ · отменить", "ATG.Zone.Text", x, y + 13, C.muted, TEXT_ALIGN_CENTER)
    surface.SetDrawColor(C.blue)
    surface.DrawOutlinedRect(math.floor(x - 5), math.floor(ScrH() / 2 - 5), 11, 11)
end)

hook.Add("PlayerBindPress", "ATGIS.Pick", function(_, bind, pressed)
    if not picking then return end
    if bind == "+attack2" or bind == "cancelselect" then
        if pressed then cancelPick() end
        return true
    end
    if bind == "+attack" then
        if pressed then request({op = "pick", role = picking, id = selected}) end
        return true
    end
end)

local function checkbox(parent, title)
    local control = vgui.Create("DCheckBoxLabel", parent)
    control:SetText(title)
    control:SetFont("ATG.Zone.Text")
    control:SetTextColor(C.text)
    return control
end

local function combo(parent, choices)
    local control = vgui.Create("DComboBox", parent)
    control:SetFont("ATG.Zone.Text")
    control:SetSortItems(false)
    control.UpdateColours = function(self)
        return self:SetTextStyleColor(self:IsEnabled() and C.text or C.muted)
    end
    control.Paint = function(self, w, h)
        draw.RoundedBox(4, 0, 0, w, h, self:IsHovered() and C.line or C.raised)
    end
    control.DropButton.Paint = function(_, w, h)
        local x, y = math.floor(w / 2), math.floor(h / 2)
        surface.SetDrawColor(C.blue)
        surface.DrawLine(x - 4, y - 2, x, y + 2)
        surface.DrawLine(x, y + 2, x + 4, y - 2)
    end
    for _, option in ipairs(choices) do control:AddChoice(option[1], option[2]) end
    control.OnSelect = function(self, _, _, value) self.ValueID = value end
    return control
end

local function numeric(parent, prompt)
    local control = vgui.Create("DTextEntry", parent)
    control:SetNumeric(true)
    control:SetPlaceholderText(prompt)
    control:SetUpdateOnType(true)
    UI.styleEntry(control)
    return control
end

local function showCoordinates()
    if not IsValid(manager) or not draft then return end
    local function xyz(pos)
        return string.format("%.0f  %.0f  %.0f", pos.x, pos.y, pos.z)
    end
    UI.text(manager.Place, draft.pos and "Место шкафа  " .. xyz(draft.pos) or "Место шкафа  ·  автоматически")
    UI.text(manager.Terminal, draft.terminal and "Конец кабеля  " .. xyz(draft.terminal) or "Конец кабеля  ·  по геометрии ввода")
    UI.enabled(manager.Yaw, draft.pos ~= nil and not state.read_only)
end

local function placementStatus(entry)
    if entry.stale then return "Привязка устарела. Сохраните новые данные или сбросьте её." end
    return entry.issue or I.CableLabels[entry.cable] or (entry.placed and "Шкаф установлен." or "Шкаф ещё не установлен.")
end

local function choose(entry)
    selected = entry and entry.id
    manager.Details:SetVisible(entry ~= nil)
    if not entry then draft = nil; return end
    draft = table.Copy(entry.override or {})
    UI.text(manager.Title, entry.label)
    UI.text(manager.ID, entry.id .. (entry.number and " · " .. I.Tag(entry.number) or ""))
    UI.text(manager.DetailStatus, placementStatus(entry))
    manager.Kind:ChooseOptionID(draft.kind == "feed" and 2 or draft.kind == "switch" and 3 or 1)
    manager.Number:SetText(draft.number and tostring(draft.number) or "")
    manager.Nominal:SetText(tostring(draft.nominal or I.Nominal))
    manager.Yaw:SetText(tostring(math.Round(draft.yaw or 0, 1)))
    manager.Hidden:SetValue(draft.hidden == true and 1 or 0)
    manager.Edit:SetVisible(not entry.removed)
    for _, item in ipairs(manager.WriteControls) do UI.enabled(item, not state.read_only) end
    UI.enabled(manager.Reset, not state.read_only and (entry.override ~= nil or entry.stale))
    UI.enabled(manager.Board, state.settings.night and entry.placed)
    UI.enabled(manager.Inspect, entry.placed)
    showCoordinates()
end

local function updateRows()
    if not IsValid(manager) then return end
    local canvas = manager.Rows:GetCanvas()
    canvas:Clear()
    if not state then return end
    local keyword = P.PowerSignalSearch(manager.Filter:GetValue())
    local count = 0
    for _, entry in ipairs(state.rows) do
        local tag = entry.number and I.Tag(entry.number) or ""
        if P.PowerSignalSearch(entry.label .. " " .. entry.id .. " " .. tag):find(keyword, 1, true) then
            local item = vgui.Create("DButton", canvas)
            item:Dock(TOP)
            item:DockMargin(0, 0, 4, 4)
            item:SetTall(54)
            item:SetText("")
            item.Paint = function(self, w, h)
                draw.RoundedBox(5, 0, 0, w, h, (selected == entry.id or self:IsHovered()) and C.line or C.raised)
                draw.RoundedBox(3, 8, 10, 5, 33, entry.stale and C.amber or entry.placed and C.green or C.muted)
            end
            local name = caption(item, entry.label, 29, C.text)
            name:DockMargin(22, 2, 5, 0)
            local status = caption(item, tag .. (tag ~= "" and "  ·  " or "") ..
                (entry.stale and "Привязка устарела" or entry.placed and "Установлен" or "Без шкафа"), 18)
            status:DockMargin(22, 0, 5, 0)
            item.DoClick = function() choose(entry) end
            count = count + 1
        end
    end
    UI.text(manager.Count, count .. " / " .. #state.rows .. " вводов" .. (state.building and "  ·  размещение…" or ""))
end

local function apply(snapshot, op, success)
    if not IsValid(manager) then return end
    local stable = state and snapshot.revision == state.revision and snapshot.topology == state.topology
    state = snapshot
    if not stable then
        manager.Night:SetValue(state.settings.night and 1 or 0)
        manager.Random:SetValue(state.settings.random and 1 or 0)
        manager.Power:SetValue(state.settings.enabled and 1 or 0)
        manager.Cables:SetValue(state.settings.cables and 1 or 0)
        manager.Lamps:SetValue(state.settings.lamps and 1 or 0)
        manager.Decorations:SetValue(state.settings.decorations and 1 or 0)
        manager.Mode:ChooseOptionID(state.settings.mode == "manual" and 2 or 1)
    end
    UI.enabled(manager.Board, false)
    UI.enabled(manager.SaveSettings, not state.read_only)
    UI.enabled(manager.Rebuild, true)
    UI.text(manager.Message, state.read_only and "Файлы настроек повреждены. Доступен просмотр."
        or (state.building and "Размещение оборудования…" or state.map .. "  ·  ревизия " .. state.revision
            .. "  ·  Декоративных шкафов " .. (state.decoration_count or 0)))
    manager.Poll = state.building and RealTime() + .6 or nil
    updateRows()
    for _, entry in ipairs(state.rows) do
        if entry.id == selected then
            if not stable or success and op == "cabinet" then choose(entry)
            else
                UI.enabled(manager.Board, state.settings.night and entry.placed)
                UI.enabled(manager.Inspect, entry.placed)
                UI.text(manager.DetailStatus, placementStatus(entry))
            end
            return
        end
    end
    for _, entry in ipairs(state.rows) do
        if entry.placed then choose(entry); return end
    end
    choose(state.rows[1])
end

function P.OpenInfrastructure(parent)
    if IsValid(manager) then manager:MakePopup(); return manager end
    state, selected, draft, pending = nil, nil, nil, nil
    manager = frame("ATG · Инфраструктура тяговой сети", 1010, 666)
    P.InfrastructureFrame = manager
    manager.Owner = parent
    manager.OnRemove = function()
        cancelPick()
        manager, pending = nil, nil
    end
    local settings = UI.box(manager)
    settings:Dock(TOP)
    settings:DockPadding(10, 5, 10, 5)
    settings:SetTall(147)
    local toggles = row(settings, 32)
    manager.Power = checkbox(toggles, "Инфраструктура")
    manager.Cables = checkbox(toggles, "Питающие кабели")
    manager.Lamps = checkbox(toggles, "Индикация")
    manager.Decorations = checkbox(toggles, "Шкафы в тоннелях")
    manager.Decorations:SetTooltip("Декоративные шкафы в автоматическом режиме размещения.")
    local rp = row(settings, 34)
    manager.Night = checkbox(rp, "Ночная смена · RP")
    manager.Night:SetTooltip("Включает заявки для рабочих шкафов на этой карте. При отключении активное задание завершится.")
    manager.Random = checkbox(rp, "Случайные заявки")
    manager.Random:SetTooltip("Раз в 20–40 минут при наличии электромеханика. Без случайных отключений.")
    manager.Board = UI.button(rp, "Заявка на выбранный ввод", function() P.OpenNight(selected) end, C.amber)
    layoutColumns(rp, {manager.Night, manager.Random, manager.Board})
    manager.Board:SetTooltip("Сохраните режим RP и выберите ввод с установленным шкафом.")
    UI.enabled(manager.Board, false)
    rp.Think = function()
        local allow = manager.Power:GetChecked()
        UI.enabled(manager.Night,allow)
        UI.enabled(manager.Random,allow and manager.Night:GetChecked())
    end
    local options = row(settings, 32)
    manager.Mode = combo(options, {{"Автоматически", "auto"}, {"Только вручную", "manual"}})
    layoutColumns(toggles, {manager.Power, manager.Cables, manager.Lamps, manager.Decorations})
    manager.SaveSettings = UI.button(options, "Сохранить", function()
        request({op = "settings", settings = {enabled = manager.Power:GetChecked(), cables = manager.Cables:GetChecked(),
            lamps = manager.Lamps:GetChecked(), mode = manager.Mode.ValueID, decorations = manager.Decorations:GetChecked(),
            night = manager.Night:GetChecked(), random = manager.Random:GetChecked()}})
    end, C.green)
    manager.Rebuild = UI.button(options, "Пересоздать", function() request({op = "rebuild"}) end, C.blue)
    manager.Load = UI.button(options, "Обновить", function() request({op = "list"}) end)
    layoutColumns(options, {manager.Mode, manager.SaveSettings, manager.Rebuild, manager.Load})
    manager.Message = caption(settings, "Читаем размещение с сервера…", 30)
    UI.enabled(manager.SaveSettings, false)
    UI.enabled(manager.Rebuild, false)

    local main = vgui.Create("DPanel", manager)
    main:Dock(FILL)
    main:DockMargin(0, 10, 0, 0)
    main.Paint = nil
    local list = UI.box(main)
    list:DockPadding(10, 8, 8, 8)
    local detail = vgui.Create("DScrollPanel", main)
    UI.styleScroll(detail)
    main.PerformLayout = function(_, w, h)
        local left = math.floor(w * .49)
        list:SetSize(left, h)
        detail:SetPos(left + 10, 0)
        detail:SetSize(w - left - 10, h)
    end
    manager.Filter = vgui.Create("DTextEntry", list)
    manager.Filter:Dock(TOP)
    manager.Filter:SetTall(30)
    manager.Filter:SetPlaceholderText("Поиск по вводу или номеру шкафа")
    manager.Filter:SetUpdateOnType(true)
    manager.Filter.OnValueChange = updateRows
    UI.styleEntry(manager.Filter)
    manager.Count = caption(list, "Вводы", 28)
    manager.Rows = vgui.Create("DScrollPanel", list)
    manager.Rows:Dock(FILL)
    UI.styleScroll(manager.Rows)
    manager.Details = UI.box(detail:GetCanvas())
    manager.Details:Dock(TOP)
    manager.Details:DockPadding(10, 5, 9, 10)
    manager.Details:SetTall(378)
    manager.Details:SetVisible(false)
    manager.Title = caption(manager.Details, "", 31, C.text)
    manager.ID = caption(manager.Details, "", 20, C.blue)
    manager.DetailStatus = caption(manager.Details, "", 42)
    manager.Edit = row(manager.Details, 235)
    manager.Kind = combo(manager.Edit, {{"Тип по схеме питания", "auto"}, {"Шкаф ввода", "feed"}, {"Шкаф коммутации", "switch"}})
    manager.Kind:Dock(TOP)
    manager.Kind:SetTall(29)
    caption(manager.Edit, "Номер  ·  Номинал, В  ·  Угол поворота", 25)
    local fields = row(manager.Edit, 30)
    manager.Number, manager.Nominal, manager.Yaw = numeric(fields, "Авто"), numeric(fields, "825"), numeric(fields, "0°")
    layoutColumns(fields, {manager.Number, manager.Nominal, manager.Yaw})
    manager.Place = caption(manager.Edit, "", 25)
    local choosePlace = row(manager.Edit, 31)
    local setPlace = UI.button(choosePlace, "Выбрать место", function() beginPick("pos") end)
    local autoPlace = UI.button(choosePlace, "Сбросить место", function() draft.pos = nil; showCoordinates() end)
    layoutColumns(choosePlace, {setPlace, autoPlace})
    manager.Terminal = caption(manager.Edit, "", 25)
    local chooseCable = row(manager.Edit, 31)
    local setCable = UI.button(chooseCable, "Выбрать клемму", function() beginPick("terminal") end)
    local autoCable = UI.button(chooseCable, "Сбросить клемму", function() draft.terminal = nil; showCoordinates() end)
    layoutColumns(chooseCable, {setCable, autoCable})
    manager.Hidden = checkbox(manager.Edit, "Скрыть этот шкаф")
    manager.Hidden:Dock(TOP)
    manager.Hidden:SetTall(26)
    local controls = row(manager.Details, 32)
    local save = UI.button(controls, "Сохранить", function()
        if not draft then return end
        local number = manager.Number:GetValue()
        draft.number, draft.nominal = tonumber(number), tonumber(manager.Nominal:GetValue())
        draft.yaw = draft.pos and tonumber(manager.Yaw:GetValue()) or nil
        if number ~= "" and not I.Integer(draft.number, 1, 99999) or
            not I.Integer(draft.nominal, 300, 1500) or draft.pos and not I.Number(draft.yaw, -360, 360) then
            note("Номер 1–99999, номинал 300–1500 В, угол от −360 до 360°.", false)
            return
        end
        draft.hidden = manager.Hidden:GetChecked() == true
        draft.kind = I.Models[manager.Kind.ValueID] and manager.Kind.ValueID or nil
        request({op = "cabinet", id = selected, record = draft})
    end, C.green)
    manager.Reset = UI.button(controls, "Сбросить", function() request({op = "reset", id = selected}) end, C.amber)
    manager.Inspect = UI.button(controls, "Диагностика", function()
        diagnosticID = selected
        if not pending then send({op = "diagnostic", id = selected}) end
    end)
    layoutColumns(controls, {save, manager.Reset, manager.Inspect})
    manager.WriteControls = {save, manager.Kind, manager.Number, manager.Nominal, manager.Hidden,
        setPlace, autoPlace, setCable, autoCable}
    if not request({op = "list"}) and not pending then manager.Poll = RealTime() + .35 end
    return manager
end

concommand.Add("atg_infrastructure", function() P.OpenInfrastructure() end)

net.Receive("atgis_update", function()
    local kind = net.ReadString()
    local length = net.ReadUInt(16)
    if length < 1 or length > I.MaxData then return end
    local ok, raw = pcall(util.Decompress, net.ReadData(length), I.MaxData)
    if not ok or type(raw) ~= "string" then return end
    local data = util.JSONToTable(raw, false, true)
    if type(data) ~= "table" then return end
    if kind == "open" or kind == "diagnostic" and data.id == diagnosticID then showDiagnostic(data); return end
    if kind == "closed" and data.id == diagnosticID then
        if IsValid(diagnostic) then diagnostic:Remove() else diagnosticID = nil end
        note("Шкаф вне доступа или пересоздаётся.", false)
        return
    end
    if kind ~= "reply" or not pending or data.request ~= pending.id or not IsValid(manager) then return end
    local sent = pending
    pending = nil
    if sent.op == "pick" then
        if data.ok and picking == sent.role and draft then
            draft[picking] = data.pick.point
            if picking == "pos" then manager.Yaw:SetText(tostring(math.Round(data.pick.yaw, 1))) end
            showCoordinates()
            cancelPick()
        end
    elseif data.state then
        apply(data.state, sent.op, data.ok)
    elseif data.message then UI.text(manager.Message, data.message) end
    if data.message then note(data.message, data.ok) end
end)

timer.Create("ATGIS.Interface", .25, 0, function()
    local time = RealTime()
    if pending and time > pending.expires then
        pending = nil
        note("Сервер ATGIS не ответил. Обновите окно и повторите действие.", false)
    end
    if IsValid(manager) and manager.Poll and time >= manager.Poll and not pending and not picking then
        manager.Poll = time + .45
        request({op = "list"})
    elseif diagnosticID and time >= (nextDiagnostic or 0) and not pending then
        nextDiagnostic = time + 1
        send({op = "diagnostic", id = diagnosticID})
    end
end)

-- One task card, shared by the operator and field worker. Poll only while
-- the card is open or a worker has a waypoint. No idle HUD rendering.
local board, waypoint, lastRequest, nextPoll, queued
local descriptions = {
    indicator = "Погаснет только лампа выбранного шкафа. Питание останется штатным.",
    contact = "Сопротивление фидера секции увеличится на 0,012 Ом. Под нагрузкой возможна просадка.",
    heat = "Предел тока секции снизится до 55 %. При перегрузке может сработать защита.",
    breaker = "Секция отключится. Дистанционное включение будет заблокировано до ремонта.",
    cable = "Секция останется без питания до устранения обрыва.",
    last = "Основной ввод отключится. Переведите секцию на резерв и проведите по ней поезд."
}
local function nightRequest(data)
    local now = RealTime()
    if lastRequest and now-lastRequest < .32 then
        if not queued and (data.op ~= "view" or data.open) then
            queued = true
            timer.Simple(.34,function() queued = nil; nightRequest(data) end)
        end
        return
    end
    lastRequest, nextPoll = now, now+1.5
    net.Start("atg_night")
    net.WriteString(util.TableToJSON(data))
    net.SendToServer()
end

local function drawMarker()
    if not waypoint or RealTime()>waypoint.untilTime then
        hook.Remove("HUDPaint","ATG.Night")
        waypoint = nil
        return
    end
    local point = waypoint.pos:ToScreen()
    if not point.visible then return end
    local distance = EyePos():Distance(waypoint.pos)
    local title = waypoint.tag .. (distance < I.UseRange and "  ·  E" or string.format("  ·  %.0f м",distance*.01905))
    draw.SimpleTextOutlined(title, "ATG.Zone.Text", math.Clamp(point.x,95,ScrW()-95),
        math.Clamp(point.y,24,ScrH()-24), C.amber, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER, 1, C.bg)
end

local function setNightData(data)
    if data.message then note(data.message,false) end
    if data.target and data.mine then
        local pos = data.target
        waypoint = {pos=Vector(pos.x,pos.y,pos.z+82),tag=data.tag,untilTime=RealTime()+7}
        hook.Add("HUDPaint","ATG.Night",drawMarker)
    else
        waypoint = nil
        hook.Remove("HUDPaint","ATG.Night")
    end
    if not data.enabled or data.service == nil then
        if IsValid(board) then board:Remove() end
        if data.open then note(data.enabled and "Нет доступа к смене." or "Ночная смена отключена.",false) end
        return
    end
    if not IsValid(board) then return end
    board.Info, board.Received = data, RealTime()
    local active = data.token ~= nil
    local site = board.Site
    local last = data.kind == "last"
    local canStart = not active and data.lead and site and site.placed
    local title, step, action, op
    if active then
        title = string.format("%s  ·  %s  ·  %d:%02d",data.tag,I.NightNames[data.kind],math.floor(data.left/60),data.left%60)
        if last then
            step = data.reserve and data.voltage <= 0 and "Резерв выбран. Дождитесь подачи напряжения и проверьте защиту секции."
                or data.reserve and "Резерв подключён. Проведите поезд по секции. После рейса проверьте положение ввода."
                or "Основной ввод отключён. Примите смену и переключите секцию на резерв через схему питания."
        elseif data.mine then
            if data.action then
                step = string.format("%s · %.0f с. Оставайтесь у шкафа.", data.checked and "Ремонт" or "Диагностика", math.ceil(data.remaining))
            elseif data.near then
                step = data.checked and "Неисправность подтверждена. Выполните игровой ремонт." or "Вы у нужного шкафа. Начните диагностику."
                action, op = data.checked and "Устранить · 7 с" or "Проверить · 3 с", data.checked and "repair" or "inspect"
            else step = "Следуйте к метке шкафа. Нажмите E у ввода и откройте заявку." end
        elseif data.worker then step = "Электромеханик · "..data.worker
        else
            step = "Ожидается электромеханик. После принятия заявки появится метка шкафа."
            if data.service then action,op = "Взять заявку","take" end
        end
    elseif canStart then
        title = I.Tag(site.number).."  ·  Новая заявка"
        step = descriptions[board.Kind.ValueID]
        action,op = "Запустить","start"
    else
        title = "Активных заявок нет"
        step = data.lead and "Выберите установленный ввод в разделе «Инфраструктура» и нажмите «Заявка на выбранный ввод»."
            or "При поступлении заявки вы получите сообщение в чате."
    end
    UI.text(board.Title,title)
    UI.text(board.Place,active and (data.voltage.." В  ·  "..data.label) or canStart and site.label or "Ночная смена · "..game.GetMap())
    UI.text(board.Step,step)
    UI.text(board.Report,data.report or (last and "После перевода на резерв положение ввода сохраняется." or "Заявка действует 10 минут. Завершённая заявка появится здесь."))
    board.Kind:SetVisible(canStart and true or false)
    board.Progress:SetVisible(active)
    board.Progress.Steps = last and {"Основной ввод","Резерв","Проезд"} or {"Заявка","Диагностика","Ремонт"}
    board.Progress.Index = last and (data.reserve and 3 or 2) or (data.checked and 3 or data.worker and 2 or 1)
    board.Progress:GetParent():InvalidateLayout()
    board.Op = op
    UI.text(board.Action,action or "Обновить")
    board.Leave:SetVisible(data.mine == true)
    board.Cancel:SetVisible(active and data.lead)
    board.Dispatch:SetVisible(last and data.dispatch == true)
    board.Pick:SetVisible(not active and data.lead and not canStart)
    board.Bar:InvalidateLayout(true)
end

function P.OpenNight(id, fromServer)
    if IsValid(board) then board:MakePopup() else
        board = frame("ATG  /  Ночная смена",548,366)
        P.NightFrame = board
        local body = vgui.Create("DScrollPanel",board)
        body:Dock(FILL)
        UI.styleScroll(body)
        local panel = body:GetCanvas()
        board.Title = caption(panel,"Получаем данные сервера…",34,C.amber)
        board.Place = caption(panel,"",37,C.text)
        local choices = {}
        for _, k in ipairs({"indicator","contact","heat","breaker","cable","last"}) do
            choices[#choices+1]={I.NightNames[k],k}
        end
        board.Kind = combo(panel,choices)
        board.Kind:Dock(TOP)
        board.Kind:SetTall(32)
        board.Kind:ChooseOptionID(1)
        board.Kind:SetVisible(false)
        board.Progress = row(panel,32)
        board.Progress:SetVisible(false)
        board.Progress.Paint = function(self,w,h)
            local info = board.Info
            for i,title in ipairs(self.Steps) do
                local x, wide = math.floor((i-1)*w/3), math.floor(w/3)-5
                local color = i < self.Index and C.green or i == self.Index and C.blue or C.muted
                draw.RoundedBox(3,x,0,wide,h,C.panel)
                draw.SimpleText(title, "ATG.Zone.Text", x+wide/2, h/2-1, color, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
                if i==self.Index and info.action then
                    local length = info.checked and 7 or 3
                    local fraction = 1 - math.max(0,info.remaining - RealTime() + board.Received)/length
                    wide = wide * math.Clamp(fraction,0,1)
                end
                surface.SetDrawColor(color)
                surface.DrawRect(x,h-3,wide,3)
            end
        end
        board.Step = caption(panel,"",66,C.text)
        board.Kind.OnSelect = function(self,_,_,value)
            self.ValueID = value
            UI.text(board.Step,descriptions[value])
        end
        board.Bar = row(panel,36)
        board.Action = UI.button(board.Bar,"Обновить",function()
            local info,op = board.Info,board.Op
            if not info then return end
            if op == "start" then
                local kind = board.Kind.ValueID
                local requestData = {op=op,kind=kind,id=board.Site.id,serial=info.serial,revision=board.Revision,topology=board.Topology}
                Derma_Query(board.Site.label.."\n"..descriptions[kind],"Запустить сценарий?",
                    "Запустить",function() nightRequest(requestData) end,"Назад")
            else nightRequest({op=op or "view",token=info.token}) end
        end,C.green,true)
        board.Leave = UI.button(board.Bar,"Передать",function() nightRequest({op="leave",token=board.Info.token}) end,C.amber)
        board.Cancel = UI.button(board.Bar,"Отменить",function()
            local token=board.Info.token
            Derma_Query("Завершить заявку? Положение переключателей сохранится.","Ночная смена",
                "Завершить",function() nightRequest({op="cancel",token=token}) end,"Назад")
        end,C.red)
        board.Dispatch = UI.button(board.Bar,"Схема питания",function() P.OpenDispatch() end,C.blue)
        board.Pick = UI.button(board.Bar,"Выбрать ввод",function() board:Remove(); P.OpenInfrastructure() end,C.blue)
        local buttons={board.Action,board.Leave,board.Cancel,board.Dispatch,board.Pick}
        for i=2,#buttons do buttons[i]:SetVisible(false) end
        board.Bar.PerformLayout=function(_,w,h)
            local count,x=0,0
            for _,btn in ipairs(buttons) do if btn:IsVisible() then count=count+1 end end
            local width=math.floor((w+6)/math.max(1,count))
            for _,btn in ipairs(buttons) do
                if btn:IsVisible() then btn:SetPos(x,0);btn:SetSize(width-6,h);x=x+width end
            end
        end
        board.Report = caption(panel,"",66)
    end
    if id and state then
        board.Site = nil
        for _, entry in ipairs(state.rows) do if entry.id == id then board.Site=entry;break end end
        board.Revision,board.Topology=state.revision,state.topology
    end
    nextPoll = RealTime()+.4
    if not fromServer then nightRequest({op="view",open=true}) end
end

concommand.Add("atg_night",function() P.OpenNight() end)
net.Receive("atg_night",function()
    local data=util.JSONToTable(net.ReadString(),false,true)
    if type(data)~="table" then return end
    if data.open and data.enabled and data.service~=nil and not IsValid(board) then
        P.OpenNight(nil,true)
    end
    setNightData(data)
    if IsValid(board) or waypoint then
        nextPoll=RealTime()+1.5
        if timer.Exists("ATG.Night.Poll") then return end
        timer.Create("ATG.Night.Poll",.4,0,function()
            if not IsValid(board) and not waypoint then timer.Remove("ATG.Night.Poll");return end
            if RealTime() >= nextPoll then nightRequest({op="view"}) end
        end)
    end
end)
