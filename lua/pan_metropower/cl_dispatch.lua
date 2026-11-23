if not CLIENT then return end
local P = PanMetroPower
local UI = P.ZoneUI
local C = UI.colors
local label, box, button, text, enabled = UI.label, UI.box, UI.button, UI.text, UI.enabled
local frame
local refresh, showPage, applyRows
local targets = {primary = "Основной", reserve = "Резерв", off = "Отключено"}
local permissions = {"view", "shift", "switch", "configure", "reset", "training", "global"}
local requestName = "atg_dispatch_request"
local lastOpen = -math.huge
local partSize, partCount, partHeader = 8192, 4, 52

if IsValid(P.DispatchFrame) then P.DispatchFrame:Remove() end

local function finite(n)
    return type(n) == "number" and n == n and math.abs(n) < 1e12
end

local function value(n, unit)
    return finite(n) and (string.format("%.0f", n) .. (unit and " " .. unit or "")) or "—"
end

local function boundedString(s, limit)
    return type(s) == "string" and #s <= limit
end

local function textValue(s, limit, fallback)
    if boundedString(s, limit) and s ~= "" then return s end
    return fallback or "—"
end

local function notice(owner, message, ok)
    owner.message, owner.messageOK = textValue(message, 640, "Не удалось выполнить действие."), ok
    text(owner.notice, owner.message)
    owner.notice:SetTextColor(ok and C.muted or C.amber)
end

local function nextID()
    P.DispatchRequestSerial = (P.DispatchRequestSerial or 0) % 2147483646 + 1
    return P.DispatchRequestSerial
end

local function available()
    return (util.NetworkStringToID(requestName) or 0) > 0
end

local function transmit(packet)
    if not available() then return false end
    local raw = util.TableToJSON(packet)
    if not raw or #raw > 16384 then return false end
    net.Start(requestName)
    net.WriteString(raw)
    net.SendToServer()
    return true
end

function P.CanRequestDispatch()
    return available()
end

function P.RequestDispatchOpen()
    if not available() or RealTime() - lastOpen < 0.7 then return end
    lastOpen = RealTime()
    transmit({op = "open", id = nextID()})
end

function P.ToggleDispatch()
    if IsValid(frame) then frame:Close() else P.RequestDispatchOpen() end
end

local function fresh(owner)
    return owner.snapshot and RealTime() - owner.receivedAt <= 8
end

local function allowed(owner, permission)
    return fresh(owner) and owner.snapshot.permissions.view and owner.snapshot.permissions[permission] == true
end

local function send(owner, op, args)
    if not IsValid(owner) or owner ~= frame or owner.action then return false end
    if op == "snapshot" and owner.poll then return false end
    if op ~= "snapshot" and not allowed(owner, "view") then return false end
    local packet = args or {}
    local id, now = nextID(), RealTime()
    packet.op, packet.id = op, id
    if op == "snapshot" and owner.snapshot then packet.knownRevision = owner.snapshot.revision end
    if not transmit(packet) then
        notice(owner, "Запрос слишком большой или диспетчерская недоступна на сервере.", false)
        return false
    end
    local request = {op = op, id = id, time = now}
    if op == "snapshot" then
        owner.poll = request
    else
        owner.poll = nil
        owner.action = request
        notice(owner, "Ожидание ответа сервера…", true)
        refresh(owner)
    end
    owner.nextPoll = now + 1.5
    return true
end

local function byID(rows, id, key)
    for _, row in ipairs(rows or {}) do
        if row[key or "id"] == id then return row end
    end
end

local function sourceName(layout, id)
    local source = byID(layout.sources, id)
    return source and source.name or "—"
end

local function list(parent, columns, empty)
    local item = vgui.Create("DListView", parent)
    item:Dock(FILL)
    item:SetMultiSelect(false)
    item:SetDataHeight(26)
    item:SetHeaderHeight(26)
    item.Paint = function(_, w, h) draw.RoundedBox(4, 0, 0, w, h, C.bg) end
    item.PaintOver = function(self, w, h)
        if #self:GetLines() == 0 then
            draw.SimpleText(empty, "ATG.Zone.Small", w * 0.5, (h + 26) * 0.5, C.muted, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
        end
    end
    for _, col in ipairs(columns) do
        local column = item:AddColumn(col[1])
        if col[2] then column:SetFixedWidth(col[2]) end
        if IsValid(column.Header) then
            column.Header:SetFont("ATG.Zone.Small")
            column.Header:SetTextColor(C.muted)
            column.Header.Paint = function(_, w, h) draw.RoundedBox(0, 0, 0, w, h, C.raised) end
            column.Header.DoClick = function() end
        end
    end
    return item
end

applyRows = function(panel, rows, selected)
    local lines = panel:GetLines()
    local rebuild = #lines ~= #rows
    if not rebuild then
        for i, row in ipairs(rows) do
            if lines[i].dispatchID ~= row.id then rebuild = true break end
        end
    end
    if rebuild then
        panel:Clear()
        lines = panel:GetLines()
    end
    for i, row in ipairs(rows) do
        local line = lines[i]
        if not IsValid(line) then
            line = panel:AddLine(unpack(row.values))
            line.dispatchID = row.id
            line.Paint = function(self, w, h)
                if self:IsSelected() or self:IsHovered() then
                    draw.RoundedBox(0, 0, 0, w, h, self:IsSelected() and C.line or C.raised)
                end
            end
            for _, cell in ipairs(line.Columns) do
                cell:SetFont("ATG.Zone.Small")
                cell:SetTextColor(C.text)
            end
        else
            for j, cell in ipairs(row.values) do
                if line:GetColumnText(j) ~= cell then line:SetColumnText(j, cell) end
            end
        end
        if rebuild and row.id == selected then line:SetSelected(true) end
    end
end

local function top(panel, height, gap)
    panel:Dock(TOP)
    panel:SetTall(height)
    if gap then panel:DockMargin(0, 0, 0, gap) end
    return panel
end

local function heading(parent, title)
    return top(label(parent, title, "Heading"), 25, 4)
end

local function toolbar(parent)
    local panel = vgui.Create("DPanel", parent)
    panel.Paint = nil
    return top(panel, 34, 6)
end

local function action(parent, title, callback, width, color)
    local item = button(parent, title, callback, color)
    item:Dock(LEFT)
    item:SetWide(width or 104)
    item:DockMargin(0, 0, 6, 0)
    return item
end

local function dialog(owner, title, height)
    if IsValid(owner.dialog) then owner.dialog:MakePopup() return end
    local window = vgui.Create("DFrame")
    owner.dialog = window
    window:SetTitle(title)
    window:SetSize(math.min(ScrW() - 24, 420), height)
    window:Center()
    window:DockPadding(12, 30, 12, 12)
    window:SetDeleteOnClose(true)
    window:MakePopup()
    window:DoModal()
    window.Paint = function(_, w, h) draw.RoundedBox(6, 0, 0, w, h, C.bg) end
    return window
end

local function entry(parent, title, initial, numeric)
    top(label(parent, title, "Small", C.muted), 19)
    local item = top(vgui.Create("DTextEntry", parent), 30, 6)
    item:SetNumeric(numeric == true)
    item:SetValue(initial or "")
    UI.styleEntry(item, false)
    return item
end

local function choice(parent, title, entries, selected)
    top(label(parent, title, "Small", C.muted), 19)
    local item = top(vgui.Create("DComboBox", parent), 30, 6)
    item:SetSortItems(false)
    item:SetValue("Выбрать…")
    item.dispatchValue = selected
    for _, row in ipairs(entries) do item:AddChoice(row.name, row.id, row.id == selected) end
    item.OnSelect = function(self, _, _, id) self.dispatchValue = id end
    return item
end

local function editAllowed(owner)
    return allowed(owner, "configure") and not owner.snapshot.readOnly and not owner.action
end

local function setDraft(owner)
    owner.draft = table.Copy(owner.snapshot.layout)
    owner.draftRevision = owner.snapshot.revision
    owner.draftZoneRevision = owner.snapshot.zoneRevision
    owner.dirty = false
end

local function draftStale(owner)
    return owner.draftRevision ~= owner.snapshot.revision or owner.draftZoneRevision ~= owner.snapshot.zoneRevision
end

local function modify(owner, draft)
    if not editAllowed(owner) then return false, "Права на изменение схемы недоступны." end
    local checked, err = P.ValidateSupplyLayout(draft)
    if not checked then return false, err end
    owner.draft, owner.dirty = checked, true
    refresh(owner)
    return true
end

local function editSource(owner, current)
    local window = dialog(owner, current and "Изменить источник" or "Добавить источник", 225)
    if not IsValid(window) then return end
    local name = entry(window, "Название подстанции", current and current.name)
    local capacity = entry(window, "Допустимый ток, А", current and tostring(current.capacity) or "30000", true)
    local problem = top(label(window, "", "Small", C.amber), 34)
    problem:SetWrap(true)
    local accept = button(window, "Внести в черновик", function()
        local draft = table.Copy(owner.draft)
        local source = current and byID(draft.sources, current.id)
        if not source then
            local number = 1
            while byID(draft.sources, "source_" .. number) do number = number + 1 end
            source = {id = "source_" .. number}
            draft.sources[#draft.sources + 1] = source
        end
        source.name = string.Trim(name:GetValue())
        source.capacity = tonumber(capacity:GetValue())
        local ok, err = modify(owner, draft)
        if ok then owner.sourceID = source.id; window:Close(); refresh(owner)
        else text(problem, err) end
    end, C.blue, true)
    accept:Dock(BOTTOM)
end

local function checkBox(parent, title)
    local item = vgui.Create("DCheckBoxLabel", parent)
    item:SetText(title)
    item:SetFont("ATG.Zone.Text")
    item:SetTextColor(C.text)
    return item
end

local function editLink(owner, current)
    local window = dialog(owner, current and "Изменить питание секции" or "Подключить секцию", 308)
    if not IsValid(window) then return end
    local zoneChoices, sourceChoices = {}, {}
    for _, zone in ipairs(owner.snapshot.zones) do
        if (current and zone.id == current.zone) or not byID(owner.draft.links, zone.id, "zone") then
            zoneChoices[#zoneChoices + 1] = zone
        end
    end
    if current and not byID(zoneChoices, current.zone) then
        zoneChoices[#zoneChoices + 1] = {id = current.zone, name = "Секция #" .. current.zone}
    end
    local zone = choice(window, "Секция", zoneChoices, current and current.zone)
    local primary = choice(window, "Основной источник", owner.draft.sources, current and current.primary)
    sourceChoices[1] = {id = "", name = "Без резерва"}
    for _, source in ipairs(owner.draft.sources) do sourceChoices[#sourceChoices + 1] = source end
    local reserve = choice(window, "Резервный источник", sourceChoices, current and current.reserve or "")
    local dispatch = top(checkBox(window, "Доступно дежурному"), 22, 4)
    dispatch:SetValue(current and current.dispatch and 1 or 0)
    local problem = top(label(window, "", "Small", C.amber), 34)
    problem:SetWrap(true)
    local accept = button(window, "Внести в черновик", function()
        if not zone.dispatchValue or not primary.dispatchValue then
            text(problem, "Выберите секцию и основной источник.")
            return
        end
        local draft = table.Copy(owner.draft)
        local link = current and byID(draft.links, current.zone, "zone")
        if not link then link = {}; draft.links[#draft.links + 1] = link end
        link.zone, link.primary = zone.dispatchValue, primary.dispatchValue
        link.reserve = reserve.dispatchValue ~= "" and reserve.dispatchValue or nil
        link.dispatch = dispatch:GetChecked() == true
        local ok, err = modify(owner, draft)
        if ok then owner.linkID = link.zone; window:Close(); refresh(owner)
        else text(problem, err) end
    end, C.blue, true)
    accept:Dock(BOTTOM)
end

local function removeDraftRow(owner, collection, key, id)
    if not editAllowed(owner) then return end
    local draft = table.Copy(owner.draft)
    for i, row in ipairs(draft[collection]) do
        if row[key] == id then
            table.remove(draft[collection], i)
            local ok, err = modify(owner, draft)
            if not ok then notice(owner, err, false) end
            return
        end
    end
end

local function confirm(owner, title, description, callback)
    local window = dialog(owner, title, 164)
    if not IsValid(window) then return end
    local summary = top(label(window, description, "Text", C.muted), 66)
    summary:SetWrap(true)
    local row = toolbar(window)
    row:Dock(BOTTOM)
    action(row, "Подтвердить", function() window:Close(); callback() end, 118, C.amber)
    action(row, "Отмена", function() window:Close() end, 78)
end

local function drawFeed(_, w, h, zone, layout)
    draw.RoundedBox(5, 0, 0, w, h, C.bg)
    if not zone then
        draw.SimpleText("Выберите секцию в списке", "ATG.Zone.Text", w * 0.5, h * 0.5, C.muted, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
        return
    end
    local linked = byID(layout.links, zone.id, "zone")
    local mode = targets[zone.target] or "Штатное"
    local origin = sourceName(layout, zone.source)
    if origin == "—" then origin = linked and "Нет активного ввода" or "Питание карты" end
    local off = zone.off or zone.target == "off"
    local powered = not off and finite(zone.voltage) and zone.voltage > 0
    local color = powered and C.green or C.amber
    local left, right = w * 0.23, w * 0.77
    surface.SetDrawColor(color)
    surface.DrawLine(left, 25, right, 25)
    draw.RoundedBox(3, left - 5, 20, 10, 10, color)
    draw.RoundedBox(3, right - 5, 20, 10, 10, color)
    draw.SimpleText(origin, "ATG.Zone.Text", left, 38, C.text, TEXT_ALIGN_CENTER)
    draw.SimpleText("Секция #" .. zone.id, "ATG.Zone.Text", right, 38, C.text, TEXT_ALIGN_CENTER)
    draw.SimpleText(mode, "ATG.Zone.Small", w * 0.5, 6, color, TEXT_ALIGN_CENTER)
end

local function showSectionDetail(owner, data)
    if type(data)~="table" or data.zone~=owner.zoneID or type(data.wagons)~="table" or #data.wagons>24 then return end
    if IsValid(owner.dialog) then owner.dialog:Remove() end
    local window=vgui.Create("DFrame")
    owner.dialog=window
    window:SetSize(math.min(660,ScrW()-40),math.min(415,ScrH()-50))
    window:Center();window:SetTitle("ATG · "..textValue(data.name,96,"Секция"));window:SetDeleteOnClose(true)
    window:DockPadding(12,32,12,12);window:MakePopup()
    window.Paint=function(_,w,h) draw.RoundedBox(8,0,0,w,h,C.panel) end
    local order=data.order
    if type(order)=="table" and boundedString(order.note,160) and boundedString(order.operator,96) then
        local note="Открытая заявка · "..order.note
        if finite(order.time) and order.time>1000000000 and order.time<4102444800 then
            note=note.."\n"..os.date("%d.%m %H:%M",order.time)
        end
        if order.operator~="" then note=note.." · "..order.operator end
        local detail=top(label(window,note,"Text",C.amber),52,7)
        detail:SetWrap(true)
    end
    heading(window,"Подключённые вагоны · "..value(data.count))
    local entries=list(window,{{"Вагон",62},{"Передняя тележка"},{"Задняя тележка"}},"Подключённых вагонов нет")
    local rows={}
    for _, wagon in ipairs(data.wagons) do
        if type(wagon)=="table" and finite(wagon.id) then
            rows[#rows+1]={id=wagon.id,values={value(wagon.id),
                textValue(wagon.front,160,"Нет контакта"),textValue(wagon.rear,160,"Нет контакта")}}
        end
    end
    applyRows(entries,rows)
    if finite(data.count) and data.count>#rows then
        local more=label(window,"Первые "..#rows.." из "..value(data.count),"Small",C.muted)
        more:Dock(BOTTOM);more:SetTall(20)
    end
end

local function buildSections(owner, page)
    local overview = vgui.Create("DPanel", page)
    overview:Dock(LEFT)
    overview:SetWide(338)
    overview:DockMargin(0, 0, 8, 0)
    overview.Paint = nil
    owner.sectionList = list(overview, {{"Секция"}, {"Рельс, В", 55}, {"Ток, А", 54}, {"Возврат, А", 71}}, "Свои зоны питания ещё не размечены")
    owner.sectionList.OnRowSelected = function(_, _, row)
        owner.zoneID, owner.preview = row.dispatchID, nil
        refresh(owner)
    end
    local detail = box(page)
    detail:Dock(FILL)
    detail:DockPadding(12, 10, 12, 10)
    page.PerformLayout = function(_, w)
        overview:SetWide(math.Clamp(math.floor(w * 0.42), 251, 338))
    end
    local scroll = vgui.Create("DScrollPanel", detail)
    scroll:Dock(FILL)
    UI.styleScroll(scroll)
    detail = scroll:GetCanvas()
    owner.zoneName = heading(detail, "Секция")
    local line = top(vgui.Create("DPanel", detail), 61, 8)
    line.Paint = function(panel, w, h)
        drawFeed(panel, w, h, owner.zone, owner.snapshot and owner.snapshot.layout)
    end
    owner.zoneState = top(label(detail, "Ожидание данных…", "Text", C.muted), 42, 8)
    owner.zoneState:SetWrap(true)
    local switches = toolbar(detail)
    owner.switches = {}
    for _, target in ipairs({"primary", "reserve", "off"}) do
        local name = target
        owner.switches[name] = action(switches, name=="off" and "Отключить…" or targets[name], function()
            if not owner.zone then return end
            local zoneID=owner.zone.id
            local function preview(note)
                if not IsValid(owner) or owner.zoneID~=zoneID then return end
                if note and #note>160 then notice(owner,"Сократите причину отключения до 160 байт.",false);return end
                owner.preview = nil
                send(owner,"preview",{zone=zoneID,target=name,note=note})
            end
            if name=="off" then
                if IsValid(owner.dialog) then return end
                owner.dialog=Derma_StringRequest("ATG · Заявка на отключение",
                    "Укажите причину изоляции секции «"..owner.zone.name.."».",
                    "",preview,function() end,"Предпросмотр","Отмена")
            else preview() end
        end, name == "off" and 108 or 92, name == "off" and C.amber or C.blue)
    end
    owner.switchNote = top(label(detail, "", "Small", C.muted), 31, 4)
    owner.switchNote:SetWrap(true)
    owner.previewText = top(label(detail, "", "Text"), 58, 6)
    owner.previewText:SetWrap(true)
    local buttons = toolbar(detail)
    owner.applySwitch = action(buttons, "Подтвердить", function()
        local preview = owner.preview
        if preview then send(owner, "confirm", {token = preview.token}) end
    end, 116, C.green)
    owner.cancelSwitch = action(buttons, "Отмена", function() owner.preview = nil; refresh(owner) end, 76)
    local details=toolbar(detail)
    owner.sectionDetails=action(details,"Вагоны и заявка",function()
        if owner.zone then send(owner,"detail",{zone=owner.zone.id}) end
    end,143)
    owner.resetSection=action(details,"Сбросить защиту",function()
        if not owner.zone then return end
        local zoneID=owner.zone.id
        confirm(owner,"Сброс защиты","Сбросить срабатывание защиты выбранной секции?",function()
            if owner.zoneID==zoneID then send(owner,"reset",{zone=zoneID}) end
        end)
    end,143,C.amber)
end

local function eventTime(t)
    if not finite(t) or t < 0 then return "—" end
    if t > 1000000000 and t < 4102444800 then return os.date("%H:%M:%S", t) or "—" end
    return string.format("%02d:%02d", math.floor(t / 60), math.floor(t % 60))
end

local function drawIncident(_, w, h, incident)
    draw.RoundedBox(5, 0, 0, w, h, C.bg)
    local samples = incident and incident.samples
    if not samples or #samples < 2 then
        draw.SimpleText("Выберите инцидент, чтобы открыть график", "ATG.Zone.Small", w * 0.5, h * 0.5,
            C.muted, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
        return
    end
    local first, last = samples[1].time, samples[#samples].time
    local duration = math.max(1, last - first)
    local left, right, band = 12, w - 12, (h - 8) * 0.5
    if band < 36 or right <= left then return end
    local function xAt(t) return left + (right - left) * math.Clamp((t - first) / duration, 0, 1) end
    for index, spec in ipairs({{"voltage", "В", C.blue}, {"current", "А", C.green}}) do
        local field, unit, color = spec[1], spec[2], spec[3]
        local lo, hi = 0, 1
        for _, sample in ipairs(samples) do lo = math.min(lo, sample[field]); hi = math.max(hi, sample[field]) end
        local yTop, yBottom = (index - 1) * band + 22, index * band - 4
        local function yAt(n) return yBottom - (yBottom - yTop) * (n - lo) / (hi - lo) end
        draw.SimpleText((index == 1 and "Напряжение " or "Ток ") .. value(lo) .. " – " .. value(hi, unit),
            "ATG.Zone.Small", left, yTop - 17, color)
        surface.SetDrawColor(C.line)
        surface.DrawLine(left, yBottom, right, yBottom)
        if finite(incident.time) and incident.time >= first and incident.time <= last then
            local x = xAt(incident.time)
            surface.SetDrawColor(C.amber)
            surface.DrawLine(x, yTop, x, yBottom)
        end
        surface.SetDrawColor(color)
        for i = 2, #samples do
            local a, b = samples[i - 1], samples[i]
            surface.DrawLine(xAt(a.time), yAt(a[field]), xAt(b.time), yAt(b[field]))
        end
    end
end

local function buildEvents(owner, page)
    local detail = box(page)
    detail:Dock(BOTTOM)
    detail:SetTall(175)
    detail:DockMargin(0, 8, 0, 0)
    detail:DockPadding(9, 6, 9, 8)
    owner.incidentLabel = top(label(detail, "График инцидента", "Text"), 25, 2)
    local graph = vgui.Create("DPanel", detail)
    graph:Dock(FILL)
    graph.Paint = function(panel, w, h) drawIncident(panel, w, h, owner.incident) end
    local bar = toolbar(page)
    owner.readIncident = action(bar, "Открыть график", function()
        if owner.eventID then send(owner, "incident", {event = owner.eventID}) end
    end, 132)
    owner.ackIncident = action(bar, "Принять тревогу", function()
        if owner.eventID then send(owner, "ack", {event = owner.eventID}) end
    end, 136, C.amber)
    owner.eventList = list(page, {{"Время", 67}, {"Секция", 62}, {"Событие"}, {"Принято", 72}}, "Событий пока нет")
    owner.eventList.OnRowSelected = function(_, _, row)
        owner.eventID = row.dispatchID
        owner.incident = nil
        refresh(owner)
    end
    owner.eventList.DoDoubleClick = function(_, _, row)
        owner.eventID = row.dispatchID
        send(owner, "incident", {event = row.dispatchID})
    end
end

local function buildEditor(owner, page)
    local bar = toolbar(page)
    owner.enableScheme = checkBox(bar, "Использовать схему ATG")
    owner.enableScheme:Dock(LEFT)
    owner.enableScheme:SetWide(183)
    owner.enableScheme.OnChange = function(_, checked)
        if not editAllowed(owner) or not owner.draft then return end
        owner.draft.enabled, owner.dirty = checked == true, true
        refresh(owner)
    end
    owner.saveScheme = action(bar, "Применить", function()
        if not editAllowed(owner) or draftStale(owner) then return end
        local layout, err = P.ValidateSupplyLayout(owner.draft)
        if not layout then notice(owner, err, false); return end
        send(owner, "save", {layout = layout, revision = owner.draftRevision, zoneRevision = owner.draftZoneRevision})
    end, 105, C.green)
    owner.dropDraft = action(bar, "Сбросить черновик", function() setDraft(owner); refresh(owner) end, 139)
    owner.restore = action(bar, "Из резерва…", function()
        local revision = owner.snapshot.revision
        local zoneRevision = owner.snapshot.zoneRevision
        confirm(owner, "Восстановить схему", "Резервная схема заменит активную. Проверьте текущие отключения перед применением.", function()
            if editAllowed(owner) and owner.snapshot.revision == revision and owner.snapshot.zoneRevision == zoneRevision then
                send(owner, "restore", {revision = revision, zoneRevision = zoneRevision})
            end
        end)
    end, 101, C.amber)
    owner.editStatus = top(label(page, "", "Small", C.muted), 29, 6)
    owner.editStatus:SetWrap(true)
    local sourcePane = box(page)
    sourcePane:Dock(LEFT)
    sourcePane:SetWide(325)
    sourcePane:DockMargin(0, 0, 8, 0)
    sourcePane:DockPadding(8, 6, 8, 8)
    heading(sourcePane, "Подстанции")
    local sourceBar = toolbar(sourcePane)
    owner.newSource = action(sourceBar, "Добавить", function() editSource(owner) end, 83)
    owner.editSource = action(sourceBar, "Изменить", function() editSource(owner, byID(owner.draft.sources, owner.sourceID)) end, 86)
    owner.removeSource = action(sourceBar, "Удалить", function()
        for _, link in ipairs(owner.draft.links) do
            if link.primary == owner.sourceID or link.reserve == owner.sourceID then
                notice(owner, "Сначала переназначьте секции, подключённые к этому источнику.", false)
                return
            end
        end
        removeDraftRow(owner, "sources", "id", owner.sourceID)
    end, 72, C.amber)
    owner.sourceList = list(sourcePane, {{"Подстанция"}, {"Предел, А", 74}}, "Добавьте основной и резервный источники")
    owner.sourceList.OnRowSelected = function(_, _, row) owner.sourceID = row.dispatchID; refresh(owner) end
    local linkPane = box(page)
    linkPane:Dock(FILL)
    linkPane:DockPadding(8, 6, 8, 8)
    heading(linkPane, "Питание секций")
    local linkBar = toolbar(linkPane)
    owner.newLink = action(linkBar, "Подключить", function() editLink(owner) end, 93)
    owner.editLink = action(linkBar, "Изменить", function() editLink(owner, byID(owner.draft.links, owner.linkID, "zone")) end, 83)
    owner.removeLink = action(linkBar, "Удалить", function()
        removeDraftRow(owner, "links", "zone", owner.linkID)
    end, 70, C.amber)
    owner.linkList = list(linkPane, {{"Секция"}, {"Основной"}, {"Резерв"}, {"Доступ", 83}}, "Выберите источники для существующих зон")
    page.PerformLayout = function(_, w)
        sourcePane:SetWide(math.Clamp(math.floor(w * 0.44), 268, 350))
    end
end

local function refreshEditor(owner)
    local draft = owner.draft
    local editable = editAllowed(owner)
    local stale = draftStale(owner)
    enabled(owner.enableScheme, editable)
    enabled(owner.saveScheme, editable and owner.dirty and not stale)
    enabled(owner.dropDraft, editable and (owner.dirty or stale))
    enabled(owner.restore, editable and not owner.dirty and owner.snapshot.backup ~= false)
    enabled(owner.newSource, editable)
    enabled(owner.editSource, editable and byID(draft.sources, owner.sourceID))
    enabled(owner.removeSource, editable and byID(draft.sources, owner.sourceID))
    local unlinked = false
    for _, zone in ipairs(owner.snapshot.zones) do
        if not byID(draft.links, zone.id, "zone") then unlinked = true break end
    end
    enabled(owner.newLink, editable and #draft.sources > 0 and unlinked)
    enabled(owner.editLink, editable and byID(draft.links, owner.linkID, "zone"))
    enabled(owner.removeLink, editable and byID(draft.links, owner.linkID, "zone"))
    if owner.enableScheme:GetChecked() ~= draft.enabled then owner.enableScheme:SetChecked(draft.enabled) end
    text(owner.editStatus, stale and "Активная схема изменилась. Сбросьте черновик и начните с новой ревизии."
        or owner.snapshot.readOnly and "Схема открыта только для чтения."
        or owner.dirty and "Черновик изменён. Сеть обновится после применения."
        or "Свяжите существующие зоны с источниками и примените схему.")
    local sources, links = {}, {}
    for _, source in ipairs(draft.sources) do
        sources[#sources + 1] = {id = source.id, values = {source.name, value(source.capacity)}}
    end
    for _, link in ipairs(draft.links) do
        local zone = byID(owner.snapshot.zones, link.zone)
        links[#links + 1] = {id = link.zone, values = {zone and zone.name or ("Секция #" .. link.zone),
            sourceName(draft, link.primary), sourceName(draft, link.reserve), link.dispatch and "Дежурный" or "Админ"}}
    end
    applyRows(owner.sourceList, sources, owner.sourceID)
    applyRows(owner.linkList, links, owner.linkID)
end

local function refreshSections(owner)
    local snapshot = owner.snapshot
    local rows = {}
    for _, zone in ipairs(snapshot.zones) do
        local measured = snapshot.active and zone.usable ~= false and zone.measured ~= false
        rows[#rows + 1] = {id = zone.id, values = {zone.name, value(measured and zone.voltage),
            value(measured and zone.current), value(measured and zone.regen)}}
    end
    owner.zone = byID(snapshot.zones, owner.zoneID)
    if not owner.zone then owner.zone = snapshot.zones[1]; owner.zoneID = owner.zone and owner.zone.id end
    applyRows(owner.sectionList, rows, owner.zoneID)
    local zone = owner.zone
    local link = zone and byID(snapshot.layout.links, zone.id, "zone")
    text(owner.zoneName, zone and zone.name or "Секция")
    if zone then
        local measured = snapshot.active and zone.usable ~= false and zone.measured ~= false
        local power = "Рельс " .. value(measured and zone.voltage, "В") .. "   ·   Ток " .. value(measured and zone.current, "А")
        text(owner.zoneState, power .. "\n" .. textValue(zone.reason, 192, zone.off and "Обесточена" or "") .. (zone.order and " · открыта заявка" or ""))
    else
        text(owner.zoneState, "Добавьте зоны в редакторе ATG.")
    end
    local canSwitch = allowed(owner, "switch") and snapshot.shift.mine and snapshot.layout.enabled
        and snapshot.active and not snapshot.readOnly and not owner.action and link
        and zone.usable ~= false and (zone.delegated or snapshot.permissions.configure)
    for target, item in pairs(owner.switches) do
        enabled(item, canSwitch and target ~= zone.target and (target=="off" or not snapshot.held) and (target ~= "reserve" or link.reserve ~= nil))
    end
    text(owner.switchNote, not snapshot.layout.enabled and "Схема отключена в настройках."
        or not snapshot.active and "Контроллер ATG недоступен."
        or not snapshot.shift.mine and "Переключать секции может дежурный."
        or not link and "У секции нет связи с подстанцией."
        or zone.usable == false and "Проверьте привязку секции к пути."
        or not zone.delegated and not snapshot.permissions.configure and "Доступ к секции выдаёт администратор."
        or "Выберите действие для предварительной проверки.")
    enabled(owner.sectionDetails,zone~=nil and allowed(owner,"view") and not owner.action)
    enabled(owner.resetSection,zone and zone.tripped and allowed(owner,"reset") and snapshot.shift.mine
        and (zone.delegated or snapshot.permissions.configure) and not owner.action)
    local preview = owner.preview
    if preview and (preview.revision ~= snapshot.revision or owner.previewZoneRevision ~= snapshot.zoneRevision or preview.zone ~= owner.zoneID
        or RealTime() - owner.previewAt > 12 or not snapshot.shift.mine) then owner.preview = nil; preview = nil end
    if preview then
        local target = targets[preview.target]
        local description = preview.target == "off" and textValue(preview.note,160,"Изоляция выбранной секции.")
            or target .. " · " .. sourceName(snapshot.layout, preview.source)
            .. "\nНагрузка после переключения " .. value(preview.load, "А") .. " / " .. value(preview.capacity, "А")
        local count = type(preview.affected) == "table" and #preview.affected or preview.affected
        if finite(count) then description = description .. "   ·   Затронуто: " .. value(count) end
        text(owner.previewText, description)
    else
        text(owner.previewText, "")
    end
    enabled(owner.applySwitch, canSwitch and preview and (preview.target=="off" or not snapshot.held))
    enabled(owner.cancelSwitch, preview ~= nil and not owner.action)
end

local function refreshEvents(owner)
    local rows = {}
    for _, event in ipairs(owner.snapshot.events) do
        rows[#rows + 1] = {id = event.id, values = {eventTime(event.time), value(event.zone), event.text,
            event.acknowledged and "Да" or "—"}}
    end
    applyRows(owner.eventList, rows, owner.eventID)
    local event = byID(owner.snapshot.events, owner.eventID)
    enabled(owner.readIncident, allowed(owner, "view") and not owner.action and event)
    enabled(owner.ackIncident, allowed(owner, "shift") and owner.snapshot.shift.mine
        and not owner.action and event and not event.acknowledged)
    text(owner.incidentLabel, owner.incident and (eventTime(owner.incident.time) .. "  " .. owner.incident.text) or "График инцидента")
end

showPage = function(owner, name)
    owner.pageName = name
    for key, panel in pairs(owner.pages) do panel:SetVisible(key == name) end
    refresh(owner)
end

refresh = function(owner)
    if not IsValid(owner) or not owner.snapshot then return end
    local snapshot = owner.snapshot
    local current = fresh(owner) and snapshot.permissions.view
    local canConfigure = current and snapshot.permissions.configure
    owner.tabs.editor:SetVisible(canConfigure == true)
    if not canConfigure and owner.pageName == "editor" then
        if IsValid(owner.dialog) then owner.dialog:Remove() end
        showPage(owner, "sections")
        return
    end
    local status = current and textValue(snapshot.reason, 240, snapshot.active and "Контроллер активен" or "Контроллер недоступен")
        or "Данные устарели"
    if snapshot.layout.enabled then status = status .. "   ·   Схема включена" end
    owner.VersionBadge:SetRelease(snapshot.version,snapshot.release_kind)
    text(owner.status, status)
    owner.status:SetTextColor(current and snapshot.active and not snapshot.held and C.green or C.amber)
    text(owner.shiftLabel, snapshot.shift.mine and "Диспетчер Службы Электроснабжения · на смене"
        or snapshot.shift.active and ("Дежурный: " .. textValue(snapshot.shift.name, 128, "диспетчер"))
        or "Смена свободна")
    enabled(owner.take, current and snapshot.permissions.shift and not snapshot.shift.active and not owner.action)
    enabled(owner.leave, current and snapshot.shift.mine and not owner.action)
    owner.release:SetVisible(canConfigure == true)
    enabled(owner.release, canConfigure and snapshot.shift.active and not snapshot.shift.mine and not owner.action)
    if owner.pageName == "editor" and canConfigure then refreshEditor(owner)
    elseif owner.pageName == "events" then refreshEvents(owner)
    else refreshSections(owner) end
end

local function checkedSnapshot(data, previous)
    if type(data) ~= "table" or not finite(data.revision) or data.revision < 0 or data.revision % 1 ~= 0
        or not finite(data.zoneRevision) or data.zoneRevision < 0 or data.zoneRevision % 1 ~= 0
        or type(data.active) ~= "boolean" or type(data.permissions) ~= "table" or type(data.shift) ~= "table"
        or type(data.zones) ~= "table" or #data.zones > 64 or type(data.events) ~= "table" or #data.events > 64 then return end
    for _, key in ipairs(permissions) do
        if type(data.permissions[key]) ~= "boolean" then return end
    end
    local layout
    if data.layout == nil and previous and previous.revision == data.revision then
        layout = previous.layout
    else
        layout = P.ValidateSupplyLayout(data.layout)
    end
    if not layout then return end
    for _, zone in ipairs(data.zones) do
        if type(zone) ~= "table" or not finite(zone.id) or not boundedString(zone.name, 192) then return end
    end
    for _, event in ipairs(data.events) do
        if type(event) ~= "table" or (not finite(event.id) and not boundedString(event.id, 128))
            or not boundedString(event.text, 640) then return end
    end
    data.layout = layout
    return data
end

local function checkedIncident(data, id)
    if type(data) ~= "table" or data.id ~= id or not boundedString(data.text, 640)
        or type(data.samples) ~= "table" or #data.samples > 160 then return end
    for _, sample in ipairs(data.samples) do
        if type(sample) ~= "table" or not finite(sample.time) or not finite(sample.voltage) or not finite(sample.current) then return end
    end
    return data
end

local function revoke(owner, message)
    owner.snapshot, owner.preview, owner.action, owner.poll = nil, nil, nil, nil
    owner.dirty = false
    owner:Remove()
    notification.AddLegacy(textValue(message, 640, "Доступ к диспетчерской отозван."), NOTIFY_ERROR, 5)
end

local function receiveReply(owner, raw)
    if type(raw) ~= "string" or #raw > partCount * partSize then return end
    local ok, reply = pcall(util.JSONToTable, raw, false, true)
    if not ok or type(reply) ~= "table" or type(reply.ok) ~= "boolean" then return end
    if reply.op == "access" and not reply.ok then revoke(owner, reply.message); return end
    local request = owner.action or owner.poll
    if not request or request.id ~= reply.id or request.op ~= reply.op then return end
    owner.action, owner.poll = nil, nil
    if reply.op=="snapshot" and not reply.ok then
        notice(owner,reply.message,false)
        owner.receivedAt=-math.huge
        refresh(owner)
        return
    end
    if reply.snapshot then
        local snapshot = checkedSnapshot(reply.snapshot, owner.snapshot)
        if not snapshot then notice(owner, "Ответ сервера не прошёл проверку.", false); refresh(owner); return end
        if not snapshot.permissions.view then revoke(owner, reply.message); return end
        owner.snapshot, owner.receivedAt = snapshot, RealTime()
        if not owner.draft or not owner.dirty and draftStale(owner)
            or reply.ok and (request.op == "save" or request.op == "restore") then setDraft(owner) end
    end
    if reply.ok and request.op == "preview" then
        local preview = reply.preview
        if type(preview) == "table" and boundedString(preview.token, 160) and preview.zone == owner.zoneID
            and targets[preview.target] then
            owner.preview, owner.previewAt = preview, RealTime()
            owner.previewZoneRevision = owner.snapshot.zoneRevision
        end
    elseif request.op == "confirm" then
        owner.preview = nil
    elseif reply.ok and request.op=="detail" then
        showSectionDetail(owner,reply.detail)
    elseif reply.ok and request.op == "incident" then
        owner.incident = checkedIncident(reply.incident, owner.eventID)
    end
    if request.op ~= "snapshot" then
        notice(owner, reply.message or (reply.ok and "Готово." or "Действие отклонено."), reply.ok)
    elseif owner.message == "Подключение к диспетчерской…" then
        notice(owner, "Выберите секцию или откройте журнал.", true)
    end
    refresh(owner)
end

net.Receive("atg_dispatch_reply", function(length)
    if IsValid(frame) and length <= (partSize * partCount + 1) * 8 then receiveReply(frame, net.ReadString()) end
end)

net.Receive("atg_dispatch_reply_part", function(length)
    local owner = frame
    if not IsValid(owner) or length < partHeader then return end
    local serial = net.ReadUInt(32)
    local index, count = net.ReadUInt(3), net.ReadUInt(3)
    local size = net.ReadUInt(14)
    if count < 2 or count > partCount or index < 1 or index > count
        or size < 1 or size > partSize or length < partHeader + size * 8 then return end
    local now = RealTime()
    if index == 1 then owner.parts = {serial = serial, count = count, next = 1, untilTime = now + 5, data = {}} end
    local parts = owner.parts
    if not parts or parts.untilTime < now or parts.serial ~= serial or parts.count ~= count or parts.next ~= index then return end
    local data = net.ReadData(size)
    if type(data) ~= "string" or #data ~= size then owner.parts = nil; return end
    parts.data[index] = data
    parts.next = index + 1
    if index == count then
        owner.parts = nil
        receiveReply(owner, table.concat(parts.data))
    end
end)

local function createFrame()
    if IsValid(frame) then frame:MakePopup(); return end
    local owner = vgui.Create("DFrame")
    frame, P.DispatchFrame = owner, owner
    owner:SetSize(math.min(ScrW() - 24, 940), math.min(ScrH() - 40, 585))
    owner:Center()
    owner:SetTitle("ATG · Диспетчерская тягового питания")
    owner:SetDeleteOnClose(true)
    owner:DockPadding(12, 30, 12, 10)
    owner:MakePopup()
    owner.Paint = function(_, w, h) draw.RoundedBox(8, 0, 0, w, h, C.bg) end
    owner.OnRemove = function(self)
        if IsValid(self.dialog) then self.dialog:Remove() end
        if frame == self then frame, P.DispatchFrame = nil, nil end
    end
    local close = owner.Close
    owner.Close = function(self)
        if self.dirty and not IsValid(self.dialog) then
            confirm(self, "Закрыть черновик", "Несохранённые изменения схемы будут сброшены.", function() close(self) end)
        elseif not self.dirty then
            close(self)
        end
    end
    local statusRow=top(vgui.Create("DPanel",owner),25,4)
    statusRow.Paint=nil
    owner.VersionBadge=P.MakeVersionBadge(statusRow,"ATG.Zone.Small")
    owner.VersionBadge:Dock(RIGHT)
    owner.VersionBadge:DockMargin(8,0,0,0)
    owner.status=label(statusRow,"Подключение…","Heading")
    owner.status:Dock(FILL)
    local shift = toolbar(owner)
    owner.shiftLabel = label(shift, "Смена", "Text")
    owner.shiftLabel:Dock(LEFT)
    owner.shiftLabel:SetWide(326)
    owner.take = action(shift, "Принять смену", function() send(owner, "take_shift") end, 115, C.green)
    owner.leave = action(shift, "Сдать смену", function() send(owner, "leave_shift") end, 102)
    owner.release = action(shift, "Освободить пост", function()
        confirm(owner, "Освободить пост", "Текущий дежурный сдаст смену. Положение выключателей сохранится.", function()
            send(owner, "release_shift")
        end)
    end, 121, C.amber)
    enabled(owner.take, false)
    enabled(owner.leave, false)
    owner.release:SetVisible(false)
    local nav = toolbar(owner)
    owner.tabs, owner.pages = {}, {}
    for _, tab in ipairs({{"sections", "Секции"}, {"events", "Журнал"}, {"editor", "Настройка схемы"}}) do
        local key, name = tab[1], tab[2]
        owner.tabs[key] = action(nav, name, function() showPage(owner, key) end, key == "editor" and 126 or 86)
    end
    owner.tabs.editor:SetVisible(false)
    owner.notice = label(owner, "", "Small", C.muted)
    owner.notice:Dock(BOTTOM)
    owner.notice:SetTall(28)
    owner.notice:SetWrap(true)
    local body = vgui.Create("DPanel", owner)
    body:Dock(FILL)
    body.Paint = nil
    for key, build in pairs({sections = buildSections, events = buildEvents, editor = buildEditor}) do
        local page = vgui.Create("DPanel", body)
        page:Dock(FILL)
        page.Paint = nil
        owner.pages[key] = page
        build(owner, page)
    end
    for _, item in pairs(owner.switches) do enabled(item, false) end
    enabled(owner.applySwitch, false)
    enabled(owner.cancelSwitch, false)
    enabled(owner.readIncident, false)
    enabled(owner.ackIncident, false)
    -- A server-authorized open can arrive before the request rate window ends.
    owner.nextPoll = RealTime() + 0.15
    owner.Think = function(self)
        if not self:IsVisible() then return end
        local now = RealTime()
        if self.parts and self.parts.untilTime < now then self.parts = nil end
        if self.action and now - self.action.time > 7 then
            self.action, self.preview = nil, nil
            notice(self, "Сервер не подтвердил действие. Дождитесь свежих данных перед повтором.", false)
            self.receivedAt = -math.huge
            refresh(self)
        end
        if self.poll and now - self.poll.time > 4 then self.poll = nil end
        if now >= self.nextPoll and not self.action and not self.poll then
            if not send(self, "snapshot") then self.nextPoll = now + 2 end
        end
        if self.snapshot and not fresh(self) and not self.stale then refresh(self) end
        self.stale = self.snapshot ~= nil and not fresh(self)
    end
    notice(owner, "Подключение к диспетчерской…", true)
    showPage(owner, "sections")
end

function P.OpenDispatch()
    if not available() then return end
    local ok, err = xpcall(createFrame, debug.traceback)
    if ok then return end
    if IsValid(frame) then frame:Remove() end
    ErrorNoHalt("[ATG] Диспетчерская: " .. tostring(err) .. "\n")
    notification.AddLegacy("Не удалось открыть диспетчерскую. Подробности в консоли.", NOTIFY_ERROR, 5)
end

net.Receive("atg_dispatch_open", function() P.OpenDispatch() end)
concommand.Add("atg_dispatch", function() P.ToggleDispatch() end)
