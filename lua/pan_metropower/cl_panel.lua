-- Advanced TractionGrid: administrator dashboard. Authority remains on the server.
PanMetroPower = PanMetroPower or {}
local P = PanMetroPower

local C = {
    bg = Color(7, 15, 23), panel = Color(12, 26, 39), raised = Color(17, 37, 54),
    line = Color(34, 59, 79), text = Color(231, 238, 246), muted = Color(149, 169, 189),
    blue = Color(36, 166, 255), green = Color(57, 223, 169), amber = Color(255, 197, 95),
    red = Color(248, 113, 113)
}

surface.CreateFont("PMP.Title", {font = "Tahoma", size = 23, weight = 700, extended = true})
surface.CreateFont("PMP.Heading", {font = "Tahoma", size = 17, weight = 700, extended = true})
surface.CreateFont("PMP.Text", {font = "Tahoma", size = 14, weight = 400, extended = true})
surface.CreateFont("PMP.Small", {font = "Tahoma", size = 12, weight = 400, extended = true})
surface.CreateFont("PMP.Value", {font = "Tahoma", size = 23, weight = 700, extended = true})

local S = {
    snapshot = nil, draft = nil, draftRevision = nil, dirty = false, samples = {},
    train_page=1, section_page=1, train_type="generic", pending = nil, nextPoll = 0, nextAction = 0,
    selected = "all", lastReceived = 0, editSerial = 0, view_id = 0, selectedTrain = nil,
    activeView = "overview", receiveError = false, metricDeltas = {}
}
local menuKey = CreateClientConVar("gtp_menu_key", tostring(KEY_BREAK), true, false,
    "Клавиша меню ATG. 0 — отключить; по умолчанию Pause / Break.", 0, KEY_LAST)
local dialogs = {}
local keyDown, boundKeys = {}, {}
local nextBindingScan, nextToggle, bindingGuard = 0, 0, 0
local chatOpen = false
local HandleMenuInput
local IsFresh
local bindingPanel, bindingHeld
P.NextRequestID = P.NextRequestID or 0
P.NextViewID = P.NextViewID or 0

local function AdvanceView()
    P.NextViewID = P.NextViewID % 2147483647 + 1
    S.view_id = P.NextViewID
end

local function TrackDialog(dialog)
    if not IsValid(dialog) then return dialog end
    dialogs[dialog] = true
    local removed = dialog.OnRemove
    dialog.OnRemove = function(self)
        dialogs[self] = nil
        if removed then removed(self) end
    end
    return dialog
end

local function Query(...)
    return TrackDialog(Derma_Query(...))
end

local function IsAdmin()
    local ply = LocalPlayer()
    return IsValid(ply) and (ply:IsAdmin() or ply:IsSuperAdmin())
end

local function Num(value, decimals)
    value = tonumber(value)
    if not value or value ~= value or math.abs(value) == math.huge then return "—" end
    return string.format("%." .. (decimals or 0) .. "f", value)
end

local function Text(value)
    if value == nil then return "—" end
    return tostring(tostring(value))
end

local function Notice(message, ok)
    notification.AddLegacy(tostring(tostring(message or "Нет ответа сервера")), ok and NOTIFY_GENERIC or NOTIFY_ERROR, 5)
end

local function ReadJSON()
    local raw = net.ReadString()
    if #raw > 64000 then return nil end
    local ok, data = pcall(util.JSONToTable, raw, false, true)
    if not ok or not istable(data) then return nil end
    return data
end

-- Reject before replacing S.snapshot; malformed packets leave the last good view intact.
local function NormalizeSnapshot(data)
    if type(data) ~= "table" or type(data.config) ~= "table" then return nil end
    local function finite(value)
        return type(value) == "number" and value == value and math.abs(value) <= 1e15
    end
    local function scalar(value, kind)
        if kind == "n" then return finite(value) end
        if kind == "i" then return finite(value) and value >= 0 and value % 1 == 0 end
        if kind == "s" then return type(value) == "string" and #value <= 64000 end
        if kind == "b" then return type(value) == "boolean" end
        if kind == "id" then return type(value) == "string" and #value <= 256 or scalar(value, "i") end
        return false
    end
    local function record(source, fields)
        if type(source) ~= "table" then return nil end
        local result = {}
        for key, kind in pairs(fields) do
            local value = source[key]
            if value ~= nil then
                if not scalar(value, kind) then return nil end
                result[key] = value
            end
        end
        return result
    end
    local function array(source, limit, transform)
        if source == nil then return {} end
        if type(source) ~= "table" then return nil end
        local count = 0
        for key in pairs(source) do
            if not scalar(key, "i") or key < 1 or key > limit then return nil end
            count = count + 1
        end
        local result = {}
        for index = 1, count do
            local value = transform(source[index])
            if value == nil then return nil end
            result[index] = value
        end
        return result
    end
    local function parameters(source)
        if type(source) ~= "table" then return nil end
        local result = {}
        for key, value in pairs(source) do
            local field
            for _, candidate in ipairs(P.TrainParameterSchema) do
                if candidate.key == key then field = candidate break end
            end
            if not field then return nil end
            if field.kind == "boolean" then
                if type(value) ~= "boolean" then return nil end
            elseif not finite(value) or value < field.min or value > field.max then return nil end
            result[key] = value
        end
        return result
    end
    local function types(source)
        if type(source) ~= "table" then return nil end
        local result, count = {}, 0
        for id, values in pairs(source) do
            count = count + 1
            if count > 32 or type(id) ~= "string" or #id > 32 or not id:match("^[a-zA-Z0-9_]+$") then return nil end
            result[id] = parameters(values)
            if not result[id] then return nil end
        end
        return result
    end
    local result = record(data, {
        revision="i", version="s", engine="s", profile="s", release_kind="s", map="s", active="b", reason="s", sample_time="n", event_revision="i",
        train_page="i", train_pages="i", section_page="i", section_pages="i",
        train_count="i", section_count="i", event_count="i", estimated="i", view_id="i"
    })
    if not result or result.revision == nil then return nil end
    if data.salix ~= nil then
        local info = record(data.salix, {status="s", requested="i", effective="i", runtime="s", version="s",
            shadow_checks="i", mismatches="i", native_uses="i", fallbacks="i", last_error="s",
            dc="b", thermal="b", electrothermal="b"})
        if not info or not info.status or #info.status > 16 or not info.requested or info.requested > 2
            or (info.effective or 0) > 2 or #(info.version or "") > 32 or #(info.runtime or "") > 16
            or #(info.last_error or "") > 512 or not info.shadow_checks or not info.mismatches
            or not info.native_uses or not info.fallbacks then return nil end
        result.salix = info
    end
    if data.ownership ~= nil then
        result.ownership=record(data.ownership,{mode="s",displaced="i",reclaim_count="i",feeder_bridge="b",
            bogey_source="s",hook_source="s",last_error="s"})
        if not result.ownership then return nil end
        for _,key in ipairs({"mode","bogey_source","hook_source","last_error"}) do
            if result.ownership[key] and #result.ownership[key]>256 then return nil end
        end
        if (result.ownership.displaced or 0)>1000000 or (result.ownership.reclaim_count or 0)>1000000 then return nil end
    end
    result.config = {}
    for _, field in ipairs(P.Schema) do
        local value = data.config[field.key]
        if value == nil then value = field.default end
        if field.kind == "boolean" then
            if type(value) ~= "boolean" then return nil end
        elseif not finite(value) or value < field.min or value > field.max then return nil end
        result.config[field.key] = value
    end
    result.config.train_overrides = types(data.config.train_overrides or {})
    if not result.config.train_overrides then return nil end
    if data.train_types ~= nil then
        result.train_types = types(data.train_types)
        if not result.train_types or not result.train_types.generic then return nil end
    end
    for _, kind in ipairs({"train", "section"}) do
        local page, pages = result[kind .. "_page"] or 1, result[kind .. "_pages"] or 1
        if page < 1 or pages < 1 or pages > 10000 or page > pages then return nil end
        result[kind .. "_page"], result[kind .. "_pages"] = page, pages
    end
    result.totals = record(data.totals or {}, {
        voltage="n", source="n", current="n", draw="n", regen="n", sections="i", trips="i",
        kwh_draw="n", kwh_regen="n", overloaded="i", active_sections="i",
        kw_input="n", kw_draw="n", kw_regen="n", kw_unaccepted="n", kw_loss="n", rail_limited="i"
    })
    if not result.totals then return nil end
    -- Wider than the current 24/40/40 page sizes to accept older, smaller unpaged snapshots.
    result.sections = array(data.sections, 128, function(row)
        local copy = record(row, {id="id", label="s", voltage="n", source="n", current="n", heat="n",
            status="s", trips="i", draw="n", regen="n", kwh_draw="n", kwh_regen="n", kw_loss="n", rail_limited="b"})
        if not copy or copy.id == nil then return nil end
        return copy
    end)
    result.trains = array(data.trains, 256, function(row)
        local copy = record(row, {id="i", class="s", voltage="n", current="n", traction="n", aux="n",
            compressor="n", regen="n", model="s", adapter="s", mode="s", mk="s", quality="s", adapter_status="s",
            estimated_contact="b", compatible="b", regen_offered="n", line_kw="n", line_voltage="n"})
        if not copy or copy.id == nil then return nil end
        if type(row.feeders) == "table" then
            local feeders = array(row.feeders, 128, function(id)
                if scalar(id, "id") then return tostring(id) end
            end)
            if not feeders then return nil end
            copy.feeders = table.concat(feeders, ", ")
        elseif row.feeders ~= nil then
            if not scalar(row.feeders, "s") then return nil end
            copy.feeders = row.feeders
        end
        return copy
    end)
    result.events = array(data.events, 64, function(row)
        local copy = record(row, {text="s"})
        if not copy then return nil end
        if type(row.time) == "number" then
            if not finite(row.time) then return nil end
            local ok, stamp = pcall(os.date, "%H:%M:%S", row.time)
            if not ok then return nil end
            copy.time = stamp
        elseif row.time ~= nil then
            if not scalar(row.time, "s") then return nil end
            copy.time = row.time
        end
        return copy
    end)
    if not result.sections or not result.trains or not result.events then return nil end
    return result
end

local function RequestSnapshot(force)
    if not IsAdmin() then return end
    if not force and RealTime() < S.nextPoll then return end
    S.nextPoll = RealTime() + (S.snapshot and S.snapshot.config.telemetry_interval or 1)
    net.Start("pmp_request")
    net.WriteString(util.TableToJSON({train_page=S.train_page,section_page=S.section_page,view_id=S.view_id}))
    net.SendToServer()
end

local function Submit(payload)
    if not IsAdmin() then Notice("Управление доступно администраторам сервера.", false) return false end
    if S.pending then Notice("Дождитесь ответа сервера на предыдущую команду.", false) return false end
    if RealTime() < S.nextAction then return false end
    if not S.snapshot then Notice("Сначала дождитесь данных сервера.", false) return false end
    if not IsFresh() then Notice("Дождитесь свежих данных сервера перед выполнением команды.", false) return false end
    P.NextRequestID = P.NextRequestID % 2147483647 + 1
    payload.request_id = P.NextRequestID
    local json = util.TableToJSON(payload)
    if not json or #json > 32768 then Notice("Слишком большой запрос.", false) return false end
    S.nextAction = RealTime() + 0.65
    S.pending = {action = payload.action, time = RealTime(), editSerial = S.editSerial,
        request_id = payload.request_id, revision = S.snapshot.revision}
    net.Start("pmp_action")
    net.WriteString(json)
    net.SendToServer()
    return true
end

local function Label(parent, text, font, color)
    local label = vgui.Create("DLabel", parent)
    label:SetText(tostring(text or ""))
    label:SetFont(font or "PMP.Text")
    label:SetTextColor(color or C.text)
    return label
end

local function Button(parent, text, click, accent)
    local button = vgui.Create("DButton", parent)
    button:SetText(tostring(text))
    button:SetFont("PMP.Text")
    button:SetTextColor(C.text)
    button:SetTall(32)
    button.Paint = function(self, w, h)
        local color = self:IsEnabled() and (self:IsHovered() and C.line or C.raised) or C.panel
        draw.RoundedBox(5, 0, 0, w, h, color)
        if accent then draw.RoundedBox(2, 0, 5, 3, h - 10, accent) end
    end
    button.DoClick = click
    return button
end

local function Box(parent)
    local panel = vgui.Create("DPanel", parent)
    panel.Paint = function(_, w, h) draw.RoundedBox(6, 0, 0, w, h, C.panel) end
    return panel
end

local function Scroll(parent)
    local scroll = vgui.Create("DScrollPanel", parent)
    scroll:Dock(FILL)
    local bar = scroll:GetVBar()
    bar:SetWide(9)
    bar.Paint = function() end
    bar.btnUp.Paint = function() end
    bar.btnDown.Paint = function() end
    bar.btnGrip.Paint = function(_, w, h) draw.RoundedBox(4, 1, 0, w - 2, h, C.line) end
    return scroll
end

local function List(parent, headings, height, emptyKind)
    local list = vgui.Create("DListView", parent)
    list:Dock(TOP)
    list:SetTall(height)
    list:DockMargin(0, 0, 0, 12)
    list:SetMultiSelect(false)
    list:SetDataHeight(25)
    list:SetHeaderHeight(28)
    list.Paint = function(_, w, h) draw.RoundedBox(4, 0, 0, w, h, C.panel) end
    if emptyKind then
        list.PMPEmptyKind = emptyKind
        list.PMPEmptyText = "Ожидание данных сервера…"
        list.PaintOver = function(self, w, h)
            if #self:GetLines() == 0 and self.PMPEmptyText then
                draw.SimpleText(self.PMPEmptyText, "PMP.Small", w / 2, math.max(33, (h + 28) / 2),
                    C.muted, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
            end
        end
    end
    for _, heading in ipairs(headings) do
        local column = list:AddColumn(tostring(heading[1]))
        if heading[2] then column:SetFixedWidth(heading[2]) end
        if IsValid(column.Header) then
            column.Header:SetFont("PMP.Small")
            column.Header:SetTextColor(C.muted)
            column.Header.Paint = function(_, w, h) draw.RoundedBox(0, 0, 0, w, h, C.raised) end
        end
    end
    return list
end

local function AddLine(list, values, id, warning)
    local row = list:AddLine(unpack(values))
    row.PMPID = id
    row.Paint = function(self, w, h)
        if self:IsSelected() then draw.RoundedBox(0, 0, 0, w, h, C.line)
        elseif self:IsHovered() then draw.RoundedBox(0, 0, 0, w, h, C.raised) end
    end
    for _, cell in ipairs(row.Columns or {}) do
        cell:SetFont("PMP.Small")
        cell:SetTextColor(warning and C.amber or C.text)
    end
    return row
end

-- Keep native row objects while membership/order is unchanged. Hidden pages are
-- refreshed only when selected, so telemetry does not rebuild every table.
local function SyncRows(list, rows)
    if not IsValid(list) then return end
    if list.PMPEmptyKind then
        local count = S.snapshot and S.snapshot[list.PMPEmptyKind .. "_count"] or 0
        list.PMPEmptyText = count > 0 and "На этой странице нет записей."
            or (list.PMPEmptyKind == "train" and "В сети пока нет вагонов." or "Секции питания пока не обнаружены.")
    end
    local lines, same = list:GetLines(), true
    if #lines ~= #rows then same = false end
    if same then
        for index, data in ipairs(rows) do
            if lines[index].PMPID ~= data.id then same = false break end
        end
    end
    if not same then
        local selected = list:GetSelectedLine()
        local selectedRow = selected and list:GetLine(selected)
        local selectedID = IsValid(selectedRow) and selectedRow.PMPID or nil
        local oldScroll = IsValid(list.VBar) and list.VBar:GetScroll() or 0
        list:Clear()
        for _, data in ipairs(rows) do
            local row = AddLine(list, data.values, data.id, data.warning)
            row.PMPValues, row.PMPWarning = data.values, data.warning
            if selectedID == data.id then row:SetSelected(true) end
        end
        list:PerformLayout()
        if IsValid(list.VBar) then list.VBar:SetScroll(oldScroll) end
        return
    end
    for index, data in ipairs(rows) do
        local row = lines[index]
        for column, value in ipairs(data.values) do
            if not row.PMPValues or row.PMPValues[column] ~= value then row:SetColumnText(column, value) end
        end
        if row.PMPWarning ~= data.warning then
            for _, cell in ipairs(row.Columns or {}) do cell:SetTextColor(data.warning and C.amber or C.text) end
        end
        row.PMPValues, row.PMPWarning = data.values, data.warning
    end
end

local function SectionName(id)
    if id == "all" then return "Все секции" end
    for _, section in ipairs((S.snapshot and S.snapshot.sections) or {}) do
        if tostring(section.id) == tostring(id) then return Text(section.label or section.id) end
    end
    return Text(id)
end

local function SetDraft()
    if not S.snapshot then return end
    S.draft = table.Copy(S.snapshot.config or {})
    S.draftRevision = S.snapshot.revision
    S.dirty = false
    if IsValid(S.frame) and S.frame.BuildSettings then S.frame:BuildSettings() end
end

local function ConfirmDiscard(callback)
    if not S.dirty then callback() return end
    Query("Есть несохранённые настройки. Сбросить черновик?", "ATG (Advanced TractionGrid)",
        "Сбросить", callback, "Вернуться", function() end)
end

local function EventDialog(kind)
    if not S.snapshot then return end
    local blackout = kind == "blackout"
    local selected = S.selected
    local dialog = TrackDialog(vgui.Create("DFrame"))
    dialog:SetSize(math.min(490, ScrW() - 24), blackout and 275 or 345)
    dialog:Center()
    dialog:SetTitle(blackout and "Отключение питания" or "Просадка напряжения")
    dialog:SetDeleteOnClose(true)
    dialog:MakePopup()
    dialog.Paint = function(_, w, h) draw.RoundedBox(8, 0, 0, w, h, C.bg) end
    local body = Box(dialog)
    body:Dock(FILL)
    body:DockPadding(14, 10, 14, 12)
    local target = Label(body, "Секция: " .. SectionName(selected), "PMP.Heading")
    target:Dock(TOP)
    target:SetTall(28)
    local description = Label(body, blackout and "Отключает подачу энергии на выбранные секции.\nШтатные защиты и реле поездов продолжают работать."
        or "Временно снижает напряжение на рельсе.\nГлубина задаётся в вольтах: 150 = снижение на 150 В.", "PMP.Text", C.muted)
    description:Dock(TOP)
    description:SetTall(50)
    description:SetWrap(true)
    local duration = vgui.Create("DNumSlider", body)
    duration:Dock(TOP)
    duration:SetTall(42)
    duration:SetText("Длительность, с")
    duration:SetMinMax(1, 120)
    duration:SetDecimals(0)
    duration:SetValue(10)
    duration.Label:SetTextColor(C.text)
    local depth
    if not blackout then
        depth = vgui.Create("DNumSlider", body)
        depth:Dock(TOP)
        depth:SetTall(48)
        depth:SetText("Глубина просадки, В")
        depth:SetMinMax(0, 500)
        depth:SetDecimals(0)
        depth:SetValue(150)
        depth.Label:SetTextColor(C.text)
    end
    local apply = Button(body, blackout and "Отключить питание" or "Запустить просадку", function()
        if Submit({action = "event", kind = kind, section = selected,
            duration = math.Round(duration:GetValue()), depth = depth and depth:GetValue() or 0}) then dialog:Close() end
    end, blackout and C.red or C.amber)
    apply:Dock(BOTTOM)
end

local function DrawGraph(_, w, h)
    draw.RoundedBox(6, 0, 0, w, h, C.panel)
    draw.SimpleText("Напряжение сети · последние 120 замеров", "PMP.Heading", 14, 10, C.text)
    draw.SimpleText("Рельс", "PMP.Small", w - 165, 13, C.blue)
    draw.SimpleText("Источник", "PMP.Small", w - 99, 13, C.green)
    local left, right, top, bottom = 51, w - 18, 44, h - 27
    local maximum = 1000
    for _, sample in ipairs(S.samples) do maximum = math.max(maximum, sample.rail or 0, sample.source or 0) end
    maximum = math.ceil(maximum / 100) * 100
    for line = 0, 4 do
        local y = top + (bottom - top) * line / 4
        surface.SetDrawColor(C.line)
        surface.DrawLine(left, y, right, y)
        draw.SimpleText(Num(maximum * (1 - line / 4)), "PMP.Small", left - 8, y, C.muted, TEXT_ALIGN_RIGHT, TEXT_ALIGN_CENTER)
    end
    local count = #S.samples
    local function Trace(key, color)
        surface.SetDrawColor(color)
        for i = 2, count do
            local a, b = S.samples[i - 1][key], S.samples[i][key]
            if a and b then
                local x1 = right - (count - i + 1) * (right - left) / 119
                local x2 = right - (count - i) * (right - left) / 119
                local y1 = bottom - math.Clamp(a / maximum, 0, 1) * (bottom - top)
                local y2 = bottom - math.Clamp(b / maximum, 0, 1) * (bottom - top)
                surface.DrawLine(x1, y1, x2, y2)
            end
        end
    end
    Trace("source", C.green)
    Trace("rail", C.blue)
    draw.SimpleText("В · среднее по всем секциям; частота задаётся в настройках", "PMP.Small", left, h - 17, C.muted)
    if count < 2 then draw.SimpleText("Ожидание замеров…", "PMP.Text", w / 2, h / 2, C.muted, TEXT_ALIGN_CENTER) end
end

local function Group(parent, title)
    local panel = Box(parent)
    panel:DockPadding(10, 5, 10, 7)
    local heading = Label(panel, title, "PMP.Heading")
    heading:Dock(TOP)
    heading:SetTall(28)
    panel.Heading = heading
    return panel
end

local function BuildLive(frame, parent)
    local right = vgui.Create("DPanel", parent)
    right:Dock(RIGHT)
    right:SetWide(292)
    right:DockMargin(10, 0, 0, 0)
    right.Paint = function() end
    frame.OverviewRight = right
    local actions = Group(right, "Быстрые действия")
    actions:Dock(TOP)
    actions:SetTall(170)
    actions:DockMargin(0, 0, 0, 10)
    local combo = vgui.Create("DComboBox", actions)
    combo:Dock(TOP)
    combo:SetTall(28)
    combo:SetFont("PMP.Text")
    combo:SetValue("Все секции")
    combo:AddChoice("Все секции", "all", true)
    combo.OnSelect = function(_, _, _, data) S.selected = data or "all" end
    frame.SectionCombo = combo
    local first = vgui.Create("DPanel", actions)
    first:Dock(TOP) first:SetTall(34) first:DockMargin(0, 7, 0, 0) first.Paint = function() end
    local second = vgui.Create("DPanel", actions)
    second:Dock(TOP) second:SetTall(34) second:DockMargin(0, 6, 0, 0) second.Paint = function() end
    local dip = Button(first, "Просадка", function() EventDialog("dip") end, C.amber)
    dip:Dock(LEFT) dip:SetWide(130)
    local blackout = Button(first, "Отключить", function() EventDialog("blackout") end, C.red)
    blackout:Dock(FILL) blackout:DockMargin(8, 0, 0, 0)
    local reset = Button(second, "Сброс защиты", function()
        local selected = S.selected
        Query("Сбросить защиту и учебное событие: " .. SectionName(selected) .. "?\nПри сохраняющейся перегрузке защита может отключиться снова.", "Сброс секции",
            "Сбросить", function() Submit({action = "reset", section = selected}) end, "Отмена", function() end)
    end, C.green)
    reset:Dock(LEFT) reset:SetWide(130)
    local refresh = Button(second, "Обновить", function() RequestSnapshot(true) end, C.blue)
    refresh:Dock(FILL) refresh:DockMargin(8, 0, 0, 0)
    local note = Label(actions, "Команда действует на выбранные секции.", "PMP.Small", C.muted)
    note:Dock(FILL) note:SetWrap(true)
    frame.ActionButtons = {reset, blackout, dip}
    local balance = Group(right, "Баланс gSLPE · кВт")
    balance:Dock(TOP) balance:SetTall(86) balance:DockMargin(0, 0, 0, 10)
    frame.PowerBalance = Label(balance, "Ожидание данных…", "PMP.Small", C.muted)
    frame.PowerBalance:Dock(FILL) frame.PowerBalance:SetWrap(true)
    local recent = Group(right, "Последние события")
    recent:Dock(FILL)
    frame.OverviewEvents = List(recent, {{"Время", 64}, {"Событие"}}, 180)
    frame.OverviewEvents:SetDataHeight(31)
    frame.OverviewEvents:Dock(FILL)
    frame.OverviewEvents:SetTooltip("Полный доступный журнал находится в разделе «События».")
    local left = vgui.Create("DPanel", parent)
    left:Dock(FILL) left.Paint = function() end
    local graph = Box(left)
    graph:Dock(TOP) graph:SetTall(173) graph:DockMargin(0, 0, 0, 9)
    graph.Paint = DrawGraph
    frame.Graph = graph
    local sections = Group(left, "Секции питания")
    sections:Dock(TOP) sections:SetTall(136) sections:DockMargin(0, 0, 0, 9)
    frame.OverviewSectionGroup = sections
    frame.OverviewSections = List(sections, {{"Секция"}, {"Рельс, В", 67}, {"Ток, А", 67}, {"Состояние", 108}}, 90, "section")
    frame.OverviewSections:SetDataHeight(22)
    frame.OverviewSections:Dock(FILL)
    frame.OverviewSections.OnRowSelected = function(_, _, row)
        S.selected = row.PMPID or "all"
        frame.SectionCombo:SetValue(SectionName(S.selected))
    end
    local trains = Group(left, "Поезда в сети")
    trains:Dock(FILL)
    frame.OverviewTrainGroup = trains
    frame.OverviewTrains = List(trains, {{"ID", 42}, {"Класс"}, {"Тяга, А", 67}, {"МК, А", 58}, {"Итого, А", 73}}, 95, "train")
    frame.OverviewTrains:SetDataHeight(22)
    frame.OverviewTrains:Dock(FILL)
    frame.Energy=Label(trains,"", "PMP.Small",C.muted)
    frame.Energy:Dock(BOTTOM)
    frame.Energy:SetTall(19)
    frame.Energy:SetWrap(true)
end

local function Pager(frame,parent,kind)
    local row=vgui.Create("DPanel",parent)
    row:Dock(BOTTOM) row:SetTall(36) row.Paint=function() end
    local previous=Button(row,"Назад",function()
        S[kind.."_page"]=math.max(1,S[kind.."_page"]-1)
        AdvanceView(); RequestSnapshot(true)
    end)
    previous:Dock(LEFT) previous:SetWide(100)
    local nextPage=Button(row,"Далее",function()
        S[kind.."_page"]=math.min(S.snapshot and S.snapshot[kind.."_pages"] or 1,S[kind.."_page"]+1)
        AdvanceView(); RequestSnapshot(true)
    end)
    nextPage:Dock(RIGHT) nextPage:SetWide(100)
    local label=Label(row,"", "PMP.Small") label:Dock(FILL) label:SetContentAlignment(5)
    frame[kind.."Pager"]={label=label,previous=previous,nextPage=nextPage}
end

local function BuildTables(frame,sectionPanel,trainPanel,eventPanel)
    local sectionTools=vgui.Create("DPanel",sectionPanel)
    sectionTools:Dock(TOP) sectionTools:SetTall(30) sectionTools:DockMargin(0,0,0,6)
    sectionTools.Paint=nil
    local zoneButton=Button(sectionTools,"Свои зоны питания…",function()
        if P.OpenZones then P.OpenZones() end
    end,C.blue)
    zoneButton:Dock(LEFT) zoneButton:SetWide(180) zoneButton:DockMargin(0,0,6,0)
    if P.CanRequestDispatch and P.CanRequestDispatch() then
        local dispatchButton=Button(sectionTools,"Схема питания…",P.RequestDispatchOpen,C.green)
        dispatchButton:Dock(LEFT) dispatchButton:SetWide(155)
    end
    Pager(frame,sectionPanel,"section")
    frame.Sections=List(sectionPanel,{{"Секция"},{"Рельс, В",76},{"Источник, В",88},{"Ток, А",76},
        {"Нагрев",64},{"Состояние",132},{"Защита",59},{"кВт·ч + / −",101}},183,"section")
    frame.Sections:Dock(FILL)
    frame.Sections.OnRowSelected=function(_,_,row)
        S.selected=row.PMPID or "all"
        frame.SectionCombo:SetValue(SectionName(S.selected))
    end
    Pager(frame,trainPanel,"train")
    frame.TrainDetail=Label(trainPanel,"Выберите вагон, чтобы увидеть тип и подключение.","PMP.Small",C.muted)
    frame.TrainDetail:Dock(BOTTOM) frame.TrainDetail:SetTall(64) frame.TrainDetail:SetWrap(true)
    frame.Trains=List(trainPanel,{{"ID",40},{"Класс поезда"},{"Тяга, А",68},{"Собств., А",75},
        {"МК, А",120},{"Возврат, А",80},{"Итого, А",74},{"Режим",95},{"Модель",112}},180,"train")
    frame.Trains:Dock(FILL)
    frame.Trains.OnRowSelected=function(_,_,row) S.selectedTrain=row.PMPID; frame:RefreshTrainDetail() end
    frame.Events=List(eventPanel,{{"Время",90},{"Событие"}},150)
    frame.Events:Dock(FILL)
end

local function BuildSettingsTab(frame, parent)
    local top = Box(parent)
    top:Dock(TOP)
    top:SetTall(212)
    top:DockMargin(0, 0, 0, 10)
    top:DockPadding(12, 8, 12, 8)
    local explanation = Label(top, "Выберите профиль сети. Профиль задаёт диапазон напряжения, защиту и базовые параметры gSLPE.", "PMP.Text", C.muted)
    explanation:Dock(TOP)
    explanation:SetTall(30)
    explanation:SetWrap(true)
    local presets = vgui.Create("DPanel", top)
    presets:Dock(TOP)
    presets:SetTall(34)
    presets.Paint = function() end
    local selected = "balanced"
    local selector = vgui.Create("DComboBox", presets)
    selector:Dock(LEFT) selector:SetWide(166) selector:SetFont("PMP.Text")
    selector:SetSortItems(false)
    for _, id in ipairs(P.ProfileOrder) do selector:AddChoice(P.ProfileLabels[id],id,id==selected) end
    selector.OnSelect = function(_,_,_,id) selected = id end
    local apply = Button(presets, "Применить профиль", function()
        local id = selected
        local preset = P.Profiles[id]
        local summary = string.format("%s · %d–%d В · фидер %.3f Ом · нижний предел %d В.\n"
            .."Коэффициенты gSLPE загрузятся из этого профиля.",P.ProfileLabels[id],preset.source_min,
            preset.source_max,preset.resistance,preset.floor_voltage)
        if S.dirty then summary=summary.."\nНесохранённые правки будут сброшены." end
        Query(summary, "Профиль электроснабжения", "Применить", function()
            Submit({action="profile",name=id,revision=S.draftRevision})
        end, "Отмена", function() end)
    end, C.green)
    apply:Dock(LEFT) apply:SetWide(166) apply:DockMargin(8,0,8,0)
    local engine = Button(presets, "Редактор gSLPE", function()
        RunConsoleCommand("atg_gslpe_edit")
    end,C.amber)
    engine:Dock(LEFT) engine:SetWide(150)
    local equipment = Button(top, "Инфраструктура", function()
        P.OpenInfrastructure(frame)
    end, C.blue)
    equipment:Dock(TOP) equipment:DockMargin(0, 7, 0, 0) equipment:SetTall(33)
    frame.ProfileButtons = {selector,apply}
    frame.CurrentProfile=Label(top,"Профиль сервера · ожидание данных","PMP.Small",C.blue)
    frame.CurrentProfile:Dock(TOP) frame.CurrentProfile:SetTall(24)
    local ownership=Label(top,"Управление сетью: ожидание данных сервера.","PMP.Small",C.muted)
    ownership:Dock(TOP) ownership:SetTall(36) ownership:SetWrap(true)
    ownership:SetMouseInputEnabled(true)
    frame.OwnershipStatus=ownership
    local diagnosticRow = vgui.Create("DPanel", top)
    diagnosticRow:Dock(TOP)
    diagnosticRow:SetTall(30)
    diagnosticRow:SetPaintBackground(false)
    frame.SalixDetails = Button(diagnosticRow, "Диагностика", function()
        if not S.snapshot or not S.snapshot.salix then return end
        if IsValid(frame.SalixWindow) then frame.SalixWindow:MakePopup() return end
        local window = TrackDialog(vgui.Create("DFrame", frame))
        frame.SalixWindow = window
        window:SetTitle("ATG · Диагностика Salix")
        window:SetSize(math.min(590, frame:GetWide() - 20), 242)
        window:Center()
        window:SetSizable(false)
        window:SetDeleteOnClose(true)
        window:DockPadding(16, 34, 16, 14)
        window.Paint = function(_, w, h)
            draw.RoundedBox(6, 0, 0, w, h, C.line)
            draw.RoundedBox(6, 1, 1, w-2, h-2, C.panel)
        end
        local note = Label(window, "", "PMP.Small", C.muted)
        note:Dock(BOTTOM)
        note:SetTall(24)
        note.Think = function(self)
            local fresh = IsFresh()
            if self.Fresh == fresh then return end
            self.Fresh = fresh
            self:SetText(fresh and "Данные сервера · настройка в консоли сервера" or "Ожидание свежих данных сервера…")
            self:SetTextColor(fresh and C.muted or C.amber)
        end
        window.Readout = Label(window, frame.SalixStatus:GetTooltip(), "PMP.Text", C.text)
        window.Readout:SetContentAlignment(7)
        window.Readout:SetWrap(true)
        window.Readout:Dock(FILL)
        window:MakePopup()
    end, C.blue)
    frame.SalixDetails:Dock(RIGHT)
    frame.SalixDetails:SetWide(130)
    frame.SalixDetails:SetEnabled(false)
    frame.SalixStatus = Label(diagnosticRow, "Расчёт ветвей · ожидание данных", "PMP.Small", C.muted)
    frame.SalixStatus:Dock(FILL)
    frame.SalixStatus:SetMouseInputEnabled(true)
    local bottom = Box(parent)
    bottom:Dock(BOTTOM)
    bottom:SetTall(77)
    bottom:DockMargin(0, 10, 0, 0)
    bottom:DockPadding(10, 6, 10, 8)
    frame.DraftStatus = Label(bottom, "Загрузка настроек…", "PMP.Small", C.muted)
    frame.DraftStatus:Dock(TOP)
    frame.DraftStatus:SetTall(25)
    local buttons = vgui.Create("DPanel", bottom)
    buttons:Dock(FILL)
    buttons.Paint = function() end
    frame.Save = Button(buttons, "Сохранить настройки", function()
        if not S.draft then return end
        if S.snapshot and S.draftRevision ~= S.snapshot.revision then
            Notice("Настройки изменились на сервере. Загрузите их заново перед сохранением.", false)
            return
        end
        Submit({action = "configure", revision = S.draftRevision, config = table.Copy(S.draft)})
    end, C.green)
    frame.Save:Dock(LEFT)
    frame.Save:SetWide(190)
    frame.Reload = Button(buttons, "Отменить правки / загрузить", function()
        ConfirmDiscard(function() SetDraft() RequestSnapshot(true) end)
    end, C.blue)
    frame.Reload:Dock(LEFT)
    frame.Reload:SetWide(243)
    frame.Reload:DockMargin(10, 0, 0, 0)
    local hint = Label(buttons, "Изменения применяются только кнопкой «Сохранить».", "PMP.Small", C.muted)
    hint:Dock(FILL)
    hint:DockMargin(12, 0, 0, 0)
    hint:SetWrap(true)
    frame.SettingsScroll = Scroll(parent)

    function frame:BuildSettings()
        if S.activeView ~= "settings" then self.SettingsNeedBuild = true return end
        self.SettingsNeedBuild = false
        self.SettingsScroll:Clear()
        if not S.draft then return end
        local fields={}
        local categories={}
        for _,item in ipairs(P.Schema or {}) do
            local category=item.category or ""
            if not item.zoneOnly and not categories[category] then
                categories[category]=true
                for _,candidate in ipairs(P.Schema) do if not candidate.zoneOnly and candidate.category==item.category then fields[#fields+1]=candidate end end
            end
        end
        local selector=vgui.Create("DComboBox",self.SettingsScroll)
        selector:Dock(TOP) selector:SetTall(32)
        selector:SetValue("Тип поезда: "..S.train_type)
        local ids={} for id in pairs(P.TrainTypes) do ids[#ids+1]=id end table.sort(ids)
        for _,id in ipairs(ids) do selector:AddChoice(id,id,id==S.train_type) end
        selector.OnSelect=function(_,_,_,id) S.train_type=id; self:BuildSettings() end
        local defaults=P.TrainParameters(S.train_type,S.draft)
        S.draft.train_overrides=S.draft.train_overrides or {}
        S.draft.train_overrides[S.train_type]=S.draft.train_overrides[S.train_type] or {}
        for _,parameter in ipairs(P.TrainParameterSchema) do
            local copy=table.Copy(parameter)
            local key=copy.key
            copy.category=(key=="has_compressor" or key:sub(1,3)=="mk_") and "Мотор-компрессор"
                or key:sub(1,6)=="regen_" and "Рекуперация" or "Тяга и собственные нужды"
            copy.category=copy.category.." · "..S.train_type
            copy.train_type=S.train_type
            copy.default=defaults[copy.key]
            copy.decimals=2
            fields[#fields+1]=copy
        end
        local category
        for _, item in ipairs(fields) do
            if item.category and item.category ~= category then
                category = item.category
                local heading = Label(self.SettingsScroll, tostring(category), "PMP.Heading", C.blue)
                heading:Dock(TOP)
                heading:SetTall(32)
            end
            local key = item.key
            local row = Box(self.SettingsScroll)
            row:Dock(TOP)
            row:SetTall(item.help and 92 or 55)
            row:DockMargin(0, 0, 0, 7)
            row:DockPadding(12, 8, 12, 8)
            local values=item.train_type and S.draft.train_overrides[item.train_type] or S.draft
            local value = values[key]
            if value == nil then value = item.default end
            local line = vgui.Create("DPanel", row)
            line:Dock(TOP)
            line:SetTall(30)
            line.Paint = function() end
            local title = Label(line, item.label or key, "PMP.Text")
            title:Dock(FILL)
            title:SetZPos(1)
            title:SetTooltip(tostring(key) .. (item.help and ("\n" .. tostring(item.help)) or ""))
            if item.kind == "boolean" then
                local toggle = vgui.Create("DCheckBoxLabel", line)
                toggle:Dock(RIGHT)
                toggle:SetWide(130)
                toggle:SetFont("PMP.Text")
                toggle:SetTextColor(C.text)
                toggle:SetText(value and "Включено" or "Выключено")
                toggle:SetValue(value and 1 or 0)
                toggle.OnChange = function(self, checked)
                    values[key] = checked
                    S.dirty = true
                    S.editSerial = S.editSerial + 1
                    self:SetText(checked and "Включено" or "Выключено")
                end
            else
                local control = vgui.Create("DNumberWang", line)
                control:Dock(RIGHT)
                control:SetWide(130)
                control:SetFont("PMP.Text")
                control:SetMinMax(item.min or -1000000, item.max or 1000000)
                control:SetDecimals(item.decimals or 0)
                control:SetInterval(10 ^ -(item.decimals or 0))
                control:SetValue(tonumber(value) or 0)
                control:SetTooltip("Допустимо: " .. Text(item.min) .. " … " .. Text(item.max))
                control.OnValueChanged = function(_, newValue)
                    local number = tonumber(newValue)
                    if not number then return end
                    values[key] = number
                    S.dirty = true
                    S.editSerial = S.editSerial + 1
                end
            end
            if item.help then
                local help = Label(row, item.help, "PMP.Small", C.muted)
                help:Dock(FILL)
                help:DockMargin(0, 3, 5, 0)
                help:SetWrap(true)
                help:SetContentAlignment(7)
            end
        end
    end
    frame:BuildSettings()
end

local statuses = {normal = "Норма", disabled = "Отключена", tripped = "Защита отключила",
    blackout = "Без питания", dip = "Просадка", overload = "Перегрузка", recovering = "Восстановление"}
local models = {native="Штатная", estimated="Расчётная", fallback="Резервная", error="Ошибка"}
local modes = {off="Без питания", traction="Тяга", brake="Торможение", idle="Стоянка"}
local compressors = {off="Выкл.", starting="Пуск", running="Работа"}
local qualities = {native_total="Штатный итог", mixed="Штатная тяга + расчёт МК",
    estimated="Расчётная оценка", fallback="Резервное считывание"}

IsFresh = function()
    return S.snapshot and S.receivedViewID == S.view_id and not S.receiveError
        and RealTime() - S.lastReceived <= math.max(6, (S.snapshot.config.telemetry_interval or 1) * 3)
end

local function ConnectionState()
    if not IsAdmin() then return "Нет прав администратора", C.red end
    if S.receiveError then return "Ошибка данных сервера", C.red end
    if not S.snapshot then return "Подключение к серверу…", C.muted end
    if S.receivedViewID ~= S.view_id then return "Обновление данных сервера…", C.muted end
    if not IsFresh() then return "Нет свежих данных сервера", C.amber end
    if S.pending then return "Применение команды…", C.blue end
    if not S.snapshot.active then
        if S.snapshot.config.enabled==false then return "ATG выключен в настройках", C.amber end
        return "ATG ожидает запуска · подробности в настройках", C.amber
    end
    if (S.snapshot.totals.overloaded or 0) > 0 then return "Секции требуют внимания", C.amber end
    return "Система работает", C.green
end

local function RefreshTrainDetail(frame)
    local selected
    for _, train in ipairs(S.snapshot and S.snapshot.trains or {}) do
        if train.id == S.selectedTrain then selected = train break end
    end
    if not selected then
        S.selectedTrain = nil
        frame.TrainDetail:SetText("Выберите вагон, чтобы увидеть тип и подключение.")
        return
    end
    frame.TrainDetail:SetText(Text(selected.class) .. " · " .. Text(selected.adapter) .. " · Секции: " .. Text(selected.feeders)
        .. "\n" .. (qualities[selected.quality] or models[selected.model] or "Источник данных не указан")
        .. (selected.adapter_status == "quarantined" and " · Адаптер временно изолирован" or "")
        .. (selected.estimated_contact and " · Расчётное подключение к общей сети" or "")
        .. (selected.line_kw and ("\nРельс у вагона: "..Num(selected.line_voltage).." В · Мощность из сети: "..Num(selected.line_kw,1)
            .." кВт · Возврат: "..Num(selected.regen).." / "..Num(selected.regen_offered).." А") or ""))
end

local function UpdateView()
    local frame, snapshot = S.frame, S.snapshot
    if not IsValid(frame) or not snapshot then return end
    local sections, trains, totals = snapshot.sections, snapshot.trains, snapshot.totals
    frame.MetricValues = {
        totals.voltage and (Num(totals.voltage).." В") or "—",
        totals.current and (Num(totals.current).." А") or "—",
        totals.active_sections and (Num(totals.active_sections).." / "..Num(snapshot.section_count or #sections))
            or Num(snapshot.section_count or #sections),
        Num(snapshot.train_count or #trains), Num(totals.overloaded)
    }
    frame.MetricDeltas = S.metricDeltas
    frame.Energy:SetText("Потреблено: "..Num(totals.kwh_draw, 2).." кВт·ч  ·  Возвращено: "..Num(totals.kwh_regen, 2).." кВт·ч")
    frame.Energy:SetTooltip("Нагрузка: "..Num(totals.draw).." А · Рекуперация: "..Num(totals.regen).." А · Расчётных вагонов: "..Num(snapshot.estimated))
    frame.PowerBalance:SetText(totals.kw_input and ("Источники  "..Num(totals.kw_input,1).."   ·   Нагрузка  "..Num(totals.kw_draw,1)
        .."\nВозврат  "..Num(totals.kw_regen,1).."   ·   Не принято  "..Num(totals.kw_unaccepted,1)
        .."\nПотери  "..Num(totals.kw_loss,1)) or "Нет измерений")
    frame.PowerBalance:SetTooltip("Нагрузка включает энергию, полученную от других поездов. Потери рассчитаны по сопротивлению сети."
        .. ((totals.rail_limited or 0)>0 and ("\nДействуют пределы напряжения в путевых зонах: "..totals.rail_limited) or ""))
    for _, kind in ipairs({"train", "section"}) do
        local pager = frame[kind.."Pager"]
        local page, pages = snapshot[kind.."_page"], snapshot[kind.."_pages"]
        local loading = S[kind.."_page"] ~= page
        pager.label:SetText(loading and ("Загрузка страницы "..S[kind.."_page"].."…") or ("Страница "..page.." / "..pages))
        pager.previous:SetEnabled(S[kind.."_page"] > 1)
        pager.nextPage:SetEnabled(S[kind.."_page"] < pages)
    end
    frame.VersionBadge:SetRelease(snapshot.version,snapshot.release_kind)
    local engine = snapshot.engine
    if snapshot.salix then
        if snapshot.salix.status == "native" then engine = "Salix Electrical"
        elseif snapshot.salix.status == "shadow" then engine = "Lua + Salix"
        elseif snapshot.salix.status == "fallback" then engine = "Резервный Lua"
        elseif snapshot.salix.status == "blocked" then engine = "Salix · сеть недоступна" end
    end
    frame.Subtitle:SetText("Карта: "..Text(snapshot.map).."   ·   "
        ..(snapshot.active and "Модель питания активна" or "Модель питания отключена")
        ..(engine and ("   ·   "..Text(engine)) or ""))
    local ownership=snapshot.ownership or {}
    frame.CurrentProfile:SetText("Профиль сервера · "..(P.ProfileLabels[snapshot.profile or ""] or "нет данных"))
    local details=Text(snapshot.reason)
    if ownership.mode then
        local mode=ownership.mode=="authoritative" and "ATG управляет сетью"
            or ownership.mode=="released" and "Прежняя система восстановлена" or ownership.mode
        details=details.."\nРежим: "..mode.." · Заменено обработчиков: "..Num(ownership.displaced)
            .."\nПредыдущая сеть: "..Text(ownership.hook_source)
            .."\nПредыдущее питание тележек: "..Text(ownership.bogey_source)
    end
    frame.Subtitle:SetTooltip(details)
    local info = snapshot.salix
    frame.SalixDetails:SetEnabled(info ~= nil)
    if info then
        local label, diagnostic = P.Physics.DescribeSalix(info)
        frame.SalixStatus:SetText("Расчёт ветвей · " .. label)
        frame.SalixStatus:SetTextColor(info.status == "blocked" and C.red or info.last_error and C.amber or C.blue)
        frame.SalixStatus:SetTooltip(diagnostic)
        if IsValid(frame.SalixWindow) then frame.SalixWindow.Readout:SetText(diagnostic) end
        frame.Subtitle:SetTooltip(details .. "\n" .. diagnostic)
    else
        if IsValid(frame.SalixWindow) then frame.SalixWindow:Close() end
        frame.SalixStatus:SetText("Расчёт ветвей · сервер без диагностики Salix")
        frame.SalixStatus:SetTooltip("")
    end
    if frame.OwnershipStatus then
        local description=snapshot.active and "Сеть и питание тележек: под управлением ATG." or Text(snapshot.reason)
        if snapshot.active and ownership.feeder_bridge then description=description.." Секции карты подключены." end
        description=description.."\nПодробности в консоли: atg_diagnostics"
        frame.OwnershipStatus:SetText(description)
        frame.OwnershipStatus:SetTooltip(details)
        frame.OwnershipStatus:SetTextColor(snapshot.active and C.green or C.amber)
    end
    frame.Subtitle:SetTextColor(snapshot.active and C.muted or C.amber)
    RefreshTrainDetail(frame)
    local sectionRows, trainRows, eventRows = {}, {}, {}
    if S.activeView == "sections" or S.activeView == "overview" then
        for _, section in ipairs(sections) do
            local values
            if S.activeView == "overview" then
                values = {Text(section.label or section.id), Num(section.voltage), Num(section.current), statuses[section.status] or Text(section.status)}
            else
                values = {Text(section.label or section.id), Num(section.voltage), Num(section.source), Num(section.current),
                    Num((section.heat or 0)*100).."%", statuses[section.status] or Text(section.status), Num(section.trips),
                    Num(section.kwh_draw,2).." / "..Num(section.kwh_regen,2)}
            end
            sectionRows[#sectionRows+1] = {id=tostring(section.id), values=values, warning=section.status=="tripped" or section.status=="overload"}
        end
        SyncRows(S.activeView == "overview" and frame.OverviewSections or frame.Sections, sectionRows)
    end
    if S.activeView == "trains" or S.activeView == "overview" then
        for _, train in ipairs(trains) do
            local values
            if S.activeView == "overview" then
                values = {Text(train.id), Text(train.class):gsub("^gmod_subway_", ""), Num(train.traction), Num(train.compressor), Num(train.current)}
            else
                values = {Text(train.id), Text(train.class), Num(train.traction), Num(train.aux),
                    Num(train.compressor).." · "..(compressors[train.mk] or "—"), Num(train.regen), Num(train.current),
                    modes[train.mode] or "—", qualities[train.quality] or models[train.model] or "—"}
            end
            trainRows[#trainRows+1] = {id=train.id, values=values, warning=train.model=="error" or train.model=="fallback" or train.adapter_status=="quarantined"}
        end
        SyncRows(S.activeView == "overview" and frame.OverviewTrains or frame.Trains, trainRows)
    end
    if S.activeView == "events" or S.activeView == "overview" then
        for index, event in ipairs(snapshot.events) do
            if S.activeView == "overview" and index > 8 then break end
            local stamp = Text(event.time):match("(%d%d:%d%d:%d%d)$") or Text(event.time)
            eventRows[#eventRows+1] = {id=stamp..":"..Text(event.text)..":"..index, values={stamp, Text(event.text)}}
        end
        SyncRows(S.activeView == "overview" and frame.OverviewEvents or frame.Events, eventRows)
    end
    frame.OverviewSectionGroup.Heading:SetText("Секции питания · стр. "..snapshot.section_page.." / "..snapshot.section_pages)
    frame.OverviewTrainGroup.Heading:SetText("Поезда в сети · стр. "..snapshot.train_page.." / "..snapshot.train_pages)
    local signature = {}
    for _, section in ipairs(sections) do signature[#signature+1] = tostring(section.id)..":"..Text(section.label) end
    signature = table.concat(signature, "|")
    if signature ~= frame.SectionSignature then
        frame.SectionSignature = signature
        frame.SectionCombo:Clear()
        frame.SectionCombo:AddChoice("Все секции", "all", S.selected == "all")
        local found = S.selected == "all"
        for _, section in ipairs(sections) do
            local id = tostring(section.id)
            frame.SectionCombo:AddChoice(Text(section.label or id), id, S.selected == id)
            if S.selected == id then found = true end
        end
        if not found then frame.SectionCombo:AddChoice(SectionName(S.selected), S.selected, true) end
        frame.SectionCombo:SetValue(SectionName(S.selected))
    end
end

local function CreatePanel()
    if not IsAdmin() then Notice("Управление доступно администраторам сервера.", false) return end
    if IsValid(S.frame) then S.frame:MakePopup() RequestSnapshot(true) return end
    AdvanceView()
    local frame = vgui.Create("DFrame")
    S.frame = frame
    frame.OnRemove = function(self)
        if S.frame == self then S.frame = nil end
        bindingPanel = nil
        local owned = table.Copy(dialogs)
        for dialog in pairs(owned) do if IsValid(dialog) then dialog:Remove() end end
    end
    frame:SetSize(math.min(1380, ScrW() - 24), math.min(850, ScrH() - 32))
    frame:SetMinWidth(math.min(1060, ScrW() - 24))
    frame:SetMinHeight(math.min(650, ScrH() - 32))
    frame:SetSizable(true)
    frame:SetTitle("")
    frame:SetDeleteOnClose(true)
    frame:Center()
    frame:MakePopup()
    local baseKeyPressed = frame.OnKeyCodePressed
    frame.OnKeyCodePressed = function(self, code)
        if HandleMenuInput(false, code) then return true end
        if baseKeyPressed then return baseKeyPressed(self, code) end
    end
    frame:DockPadding(14, 28, 14, 10)
    frame.Paint = function(_, w, h) draw.RoundedBox(8, 0, 0, w, h, C.bg) end
    local header = vgui.Create("DPanel", frame)
    header:Dock(TOP)
    header:SetTall(78)
    header.Paint = function() end
    local logo = vgui.Create("DImage", header)
    logo:Dock(LEFT)
    logo:SetWide(132)
    logo:SetKeepAspect(true)
    logo:DockMargin(0, 0, 12, 8)
    logo:SetImage("advanced_tractiongrid/logo.png")
    local keyPanel = vgui.Create("DPanel", header)
    keyPanel:Dock(RIGHT)
    keyPanel:SetWide(180)
    keyPanel.Paint = function() end
    local keyTitle = Label(keyPanel, "Клавиша меню", "PMP.Small", C.muted)
    keyTitle:Dock(TOP)
    keyTitle:SetTall(22)
    local binder = vgui.Create("DBinder", keyPanel)
    binder:Dock(TOP)
    binder:SetTall(28)
    binder:SetConVar("gtp_menu_key")
    binder:SetValue(menuKey:GetInt())
    binder:SetTooltip("Нажмите для выбора клавиши. ПКМ — отключить. По умолчанию Pause / Break.")
    -- Capture keyboard events locally. Some engine branches return KEY_NONE
    -- from native key trapping before a key arrives; DBinder treats 0 as a
    -- completed selection and silently clears the binding.
    binder.DoClick = function(self)
        bindingPanel, bindingHeld = self, {}
        for code = 1, KEY_LAST do bindingHeld[code] = input.IsKeyDown(code) end
        self:SetText("Нажмите клавишу…")
        self:RequestFocus()
    end
    binder.OnKeyCodePressed = function(_, code) return HandleMenuInput(false, code) end
    binder.Think = function(self)
        if bindingPanel ~= self then self:ConVarNumberThink() end
    end
    binder.DoRightClick = function(self) bindingPanel = nil; self:SetValue(0) end
    binder.UpdateText = function(self)
        local code = self:GetValue()
        self:SetText(code == KEY_BREAK and "Pause / Break"
            or (code == 0 and "Отключена" or string.upper(input.GetKeyName(code) or "Отключена")))
    end
    binder:UpdateText()
    binder.OnChange = function(self, code)
        bindingGuard = RealTime() + 0.25
        if code < 0 or code > KEY_LAST or code == KEY_ESCAPE then
            RunConsoleCommand("gtp_menu_key", tostring(KEY_BREAK))
            Notice("Выберите клавишу клавиатуры. Восстановлена Pause / Break.", false)
            return
        end
        RunConsoleCommand("gtp_menu_key", tostring(code))
        -- The key used to finish binding must be released before it can toggle.
        if code > 0 then keyDown[code] = true end
    end
    local resetKey = Button(keyPanel, "Вернуть Pause / Break", function()
        bindingPanel = nil
        RunConsoleCommand("gtp_menu_key", tostring(KEY_BREAK))
    end)
    resetKey:Dock(TOP)
    resetKey:SetTall(24)
    resetKey:DockMargin(0, 4, 0, 0)
    frame.MenuKeyBinder = binder
    local identity = vgui.Create("DPanel", header)
    identity:Dock(FILL)
    identity.Paint = function() end
    local title = Label(identity, "ATG (Advanced TractionGrid)", "PMP.Title")
    title:Dock(TOP)
    title:SetTall(32)
    local tagline = Label(identity, "Подключение к серверу…", "PMP.Text", C.muted)
    frame.ConnectionStatus = tagline
    tagline:Dock(TOP)
    tagline:SetTall(22)
    local releaseRow=vgui.Create("DPanel",identity)
    releaseRow:Dock(TOP)
    releaseRow:SetTall(23)
    releaseRow.Paint=nil
    frame.VersionBadge=P.MakeVersionBadge(releaseRow,"PMP.Small")
    frame.VersionBadge:Dock(LEFT)
    frame.VersionBadge:DockMargin(0,0,8,0)
    frame.Subtitle = Label(releaseRow, "Подключение к данным сервера…", "PMP.Small", C.muted)
    frame.Subtitle:SetMouseInputEnabled(true)
    frame.Subtitle:Dock(FILL)
    local footer = vgui.Create("DPanel", frame)
    footer:Dock(BOTTOM)
    footer:SetTall(26)
    footer.Paint = function(_, w, h)
        local status, color = ConnectionState()
        draw.SimpleText("● "..status, "PMP.Small", 2, h/2, color, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
        draw.SimpleText("Только администраторы · atg_menu", "PMP.Small", w-2, h/2, C.muted, TEXT_ALIGN_RIGHT, TEXT_ALIGN_CENTER)
    end
    local navigation = vgui.Create("DPanel", frame)
    navigation:Dock(LEFT)
    navigation:SetWide(132)
    navigation:DockMargin(0, 0, 12, 0)
    navigation.Paint = function(_, w, h)
        surface.SetDrawColor(C.line)
        surface.DrawLine(w-1, 0, w-1, h)
        draw.SimpleText("Advanced TractionGrid", "PMP.Small", 7, h-23, C.muted)
    end
    local workspace = vgui.Create("DPanel", frame)
    workspace:Dock(FILL)
    workspace.Paint = function() end
    local metrics = vgui.Create("DPanel", workspace)
    metrics:Dock(TOP)
    metrics:SetTall(84)
    metrics:DockMargin(0, 0, 0, 10)
    local titles = {"Среднее на рельсе", "Суммарный ток", "Активные / все секции", "Вагонов в сети", "Аварии / защита"}
    metrics.Paint = function(_, w, h)
        local width = (w-32)/5
        for i=1,5 do
            local x = (i-1)*(width+8)
            draw.RoundedBox(5, x, 0, width, h, C.panel)
            draw.SimpleText(titles[i], "PMP.Small", x+10, 12, C.muted)
            draw.SimpleText((frame.MetricValues or {})[i] or "—", "PMP.Value", x+10, 35, i==1 and C.blue or C.text)
            local delta = (frame.MetricDeltas or {})[i]
            if delta and IsFresh() then
                draw.SimpleText(delta, "PMP.Small", x+width-10, 59, C.muted, TEXT_ALIGN_RIGHT)
            end
            -- Bars only describe meaningful ratios. No decorative fake usage.
            local ratio
            local totals = S.snapshot and S.snapshot.totals
            if totals and i==1 and totals.voltage and S.snapshot.config.source_max > 0 then
                ratio = math.Clamp(totals.voltage / S.snapshot.config.source_max, 0, 1)
            elseif totals and i==3 and totals.active_sections and (S.snapshot.section_count or 0) > 0 then
                ratio = totals.active_sections / S.snapshot.section_count
            end
            if ratio then
                draw.RoundedBox(2, x+10, h-11, width-20, 3, C.line)
                draw.RoundedBox(2, x+10, h-11, (width-20)*math.Clamp(ratio,0,1), 3, C.blue)
            end
        end
    end
    local body = vgui.Create("DPanel", workspace)
    body:Dock(FILL) body.Paint = function() end
    frame.Views, frame.NavItems = {}, {}
    for _, id in ipairs({"overview", "sections", "trains", "events", "settings"}) do
        local panel = vgui.Create("DPanel", body)
        panel:Dock(FILL)
        panel.Paint = function() end
        frame.Views[id] = panel
    end
    BuildLive(frame, frame.Views.overview)
    BuildSettingsTab(frame, frame.Views.settings)
    BuildTables(frame, frame.Views.sections, frame.Views.trains, frame.Views.events)
    frame.RefreshTrainDetail = RefreshTrainDetail
    function frame:SetPage(id)
        if not self.Views[id] then return end
        S.activeView = id
        for key, panel in pairs(self.Views) do panel:SetVisible(key == id) end
        if id == "settings" and self.SettingsNeedBuild then self:BuildSettings() end
        UpdateView()
    end
    local items = {{"overview", "Обзор"}, {"sections", "Секции"}, {"trains", "Поезда"}, {"events", "События"}, {"settings", "Настройки"}}
    for _, item in ipairs(items) do
        local id, name = item[1], item[2]
        local button = Button(navigation, name, function() frame:SetPage(id) end)
        button:Dock(TOP)
        button:SetTall(43)
        button:DockMargin(0, 0, 7, 5)
        button.Paint = function(self, w, h)
            if S.activeView == id then
                draw.RoundedBox(4, 0, 0, w, h, C.raised)
                draw.RoundedBox(2, 0, 4, 3, h-8, C.blue)
            elseif self:IsHovered() then draw.RoundedBox(4, 0, 0, w, h, C.panel) end
        end
        frame.NavItems[id] = button
    end
    local baseLayout = frame.PerformLayout
    frame.PerformLayout = function(self, w, h)
        if baseLayout then baseLayout(self, w, h) end
        local height = self:GetTall()
        self.Graph:SetTall(math.Clamp(math.floor(height*0.25), 162, 225))
        self.OverviewSectionGroup:SetTall(math.Clamp(math.floor(height*0.20), 127, 168))
    end
    frame:SetPage(S.activeView)
    local baseThink = frame.Think
    frame.Think = function(self)
        if baseThink then baseThink(self) end
        if not IsAdmin() then self:Close() return end
        if self:IsVisible() then RequestSnapshot(false) end
        local connection, connectionColor = ConnectionState()
        self.ConnectionStatus:SetText("● "..connection)
        self.ConnectionStatus:SetTextColor(connectionColor)
        local stale = S.snapshot and S.draftRevision ~= S.snapshot.revision
        local status, color = "Настройки совпадают с сервером.", C.muted
        if not S.snapshot then status = "Загрузка настроек…"
        elseif stale then status = "Настройки на сервере изменились. Загрузите актуальную версию; черновик сохранён." color = C.amber
        elseif S.dirty then status = "Есть несохранённые изменения. Они ещё не влияют на сервер." color = C.amber end
        if S.pending then status = "Ожидание подтверждения сервера…" color = C.blue end
        self.DraftStatus:SetText(status)
        self.DraftStatus:SetTextColor(color)
        self.Save:SetEnabled(S.dirty and not stale and not S.pending and IsFresh() and true or false)
        self.Reload:SetEnabled(not S.pending and S.snapshot ~= nil)
        for _, button in ipairs(self.ProfileButtons or {}) do button:SetEnabled(not S.pending and not stale and IsFresh() and true or false) end
        for _, button in ipairs(self.ActionButtons or {}) do button:SetEnabled(not S.pending and IsFresh() and S.snapshot.active and true or false) end
    end
    UpdateView()
    RequestSnapshot(true)
    frame:Think()
end

function P.OpenPanel()
    local ok, err = xpcall(CreatePanel, debug.traceback)
    if ok then return end
    -- A failed construction must not leave a blank frame cached forever.
    if IsValid(S.frame) then S.frame:Remove() end
    S.frame = nil
    ErrorNoHalt("[Advanced TractionGrid] " .. tostring(err) .. "\n")
    Notice("Не удалось открыть панель. Подробности в консоли; окно можно открыть повторно.", false)
end

function P.TogglePanel()
    if IsValid(bindingPanel) or RealTime() < bindingGuard or RealTime() < nextToggle then return end
    nextToggle = RealTime() + 0.15
    if IsValid(P.DispatchFrame) or not IsAdmin() then
        if P.ToggleDispatch then P.ToggleDispatch() end
    elseif IsValid(S.frame) then
        S.frame:Close()
    else
        P.OpenPanel()
    end
end

hook.Add("StartChat", "PanMetroPower.MenuKey", function() chatOpen = true end)
hook.Add("FinishChat", "PanMetroPower.MenuKey", function() chatOpen = false end)
HandleMenuInput = function(move, eventCode)
    if IsValid(bindingPanel) then
        if not IsAdmin() then bindingPanel = nil return end
        local selected = eventCode
        for code = 1, KEY_LAST do
            local down = input.IsKeyDown(code)
            if not selected and ((move and input.WasKeyPressed(code)) or (down and not bindingHeld[code])) then selected = code end
            bindingHeld[code] = down
        end
        if selected and selected > 0 and selected <= KEY_LAST then
            local panel = bindingPanel
            bindingPanel = nil
            bindingGuard = RealTime() + 0.25
            if selected == KEY_ESCAPE then panel:UpdateText() else panel:SetValue(selected) end
            return true
        end
        return
    end
    -- Source binds stop firing when a popup takes keyboard focus. Poll their
    -- keys as well as the personal binding, so the same key can close the menu.
    if RealTime() >= nextBindingScan then
        nextBindingScan = RealTime() + 1
        boundKeys = {}
        for _, command in ipairs({"atg_toggle", "atg_menu", "gtp_toggle", "gtp_menu", "pmp_menu"}) do
            local name = input.LookupBinding(command, true)
            local code = name and input.GetKeyCode(name)
            if code and code > 0 and code <= KEY_LAST then boundKeys[code] = true end
        end
    end
    local keys = {}
    for code in pairs(boundKeys) do keys[code] = true end
    local configured = menuKey:GetInt()
    if configured > 0 and configured <= KEY_LAST and configured ~= KEY_ESCAPE then keys[configured] = true end
    local focus = vgui.GetKeyboardFocus()
    local available = IsAdmin() or P.CanRequestDispatch and P.CanRequestDispatch()
    local blocked = RealTime() < bindingGuard or not available or chatOpen or gui.IsGameUIVisible() or gui.IsConsoleVisible()
        or input.IsKeyTrapping() or (IsValid(focus) and focus.IsEditing and focus:IsEditing())
    local pressed = false
    for code in pairs(keys) do
        local down = input.IsKeyDown(code)
        local tapped = eventCode == code or (move and input.WasKeyPressed(code))
        if (down or tapped) and not keyDown[code] then pressed = true end
        keyDown[code] = down or tapped
    end
    for code in pairs(keyDown) do if not keys[code] then keyDown[code] = nil end end
    if pressed and not blocked then P.TogglePanel() return true end
end

hook.Add("Think", "PanMetroPower.MenuKey", function()
    if S.pending and RealTime() - S.pending.time > 12 then
        S.pending = nil
        Notice("Ответ на команду не получен. Проверьте данные сервера перед повтором.", false)
        if IsValid(S.frame) then RequestSnapshot(true) end
    end
    if not IsAdmin() and IsValid(S.frame) then S.frame:Close() end
    HandleMenuInput(false)
end)
hook.Add("CreateMove", "PanMetroPower.MenuKey", function()
    -- WasKeyPressed is only valid in movement hooks. It catches a complete
    -- press/release between Think frames, including Pause/Break key pulses.
    HandleMenuInput(true)
end)

net.Receive("pmp_open", function() P.TogglePanel() end)

-- Only distinct server samples may advance the comparison; changing tabs or
-- receiving the cached sample again must not replace a real delta with zero.
local function TrackMetricSample(snapshot)
    local previous, stamp, now = S.metricSample, snapshot.sample_time, RealTime()
    if not stamp or snapshot.active == false then
        S.metricSample, S.metricDeltas = nil, {}
        return
    end
    local previousFresh = previous and now - previous.received <= math.max(6, snapshot.config.telemetry_interval * 3)
    if not previousFresh then S.metricDeltas = {} end
    if previous and previous.time == stamp and previous.map == snapshot.map then
        -- A repeated packet does not renew the sample's lifetime. A disabled
        -- or partially unavailable reading must never retain its old delta.
        for index, key in ipairs({"voltage", "current"}) do
            if snapshot.totals[key] == nil then
                S.metricDeltas[index], previous[key] = nil, nil
            end
        end
        return
    end
    local deltas = {}
    if previousFresh and previous.map == snapshot.map and stamp > previous.time then
        for index, key in ipairs({"voltage", "current"}) do
            local value, old = snapshot.totals[key], previous[key]
            if value ~= nil and old ~= nil then
                local delta = value - old
                -- Match the precision of the displayed metric and avoid -0.
                local rounded = math.floor(math.abs(delta) + 0.5)
                local sign = rounded == 0 and "" or (delta < 0 and "−" or "+")
                deltas[index] = "Δ " .. sign .. Num(rounded) .. (index == 1 and " В" or " А")
            end
        end
    end
    S.metricDeltas = deltas
    S.metricSample = {time=stamp, map=snapshot.map, received=now,
        voltage=snapshot.totals.voltage, current=snapshot.totals.current}
end

net.Receive("pmp_snapshot", function()
    local data = ReadJSON()
    if not IsAdmin() then return end
    if not data then S.receiveError = true return end
    -- New servers echo the requested view generation. Once negotiated, an
    -- untagged or delayed page response cannot overwrite the current view.
    if data and data.view_id ~= nil and data.view_id ~= S.view_id then return end
    if S.taggedSnapshots and (not data or data.view_id == nil) then return end
    local snapshot = NormalizeSnapshot(data)
    if not snapshot then S.receiveError = true return end
    if S.snapshot and snapshot.revision < S.snapshot.revision then return end
    if S.snapshot and snapshot.revision == S.snapshot.revision and snapshot.sample_time
        and S.snapshot.sample_time and snapshot.sample_time < S.snapshot.sample_time then return end
    if snapshot.view_id ~= nil then S.taggedSnapshots = true end
    local previousRevision = S.snapshot and S.snapshot.revision
    TrackMetricSample(snapshot)
    S.snapshot = snapshot
    S.receivedViewID = S.view_id
    S.receiveError = false
    -- The server clamps pages after trains/sections disappear. Adopt the
    -- accepted page so polling does not request a now-nonexistent page forever.
    S.train_page, S.section_page = snapshot.train_page, snapshot.section_page
    if istable(snapshot.train_types) then P.TrainTypes=table.Copy(snapshot.train_types) end
    S.lastReceived = RealTime()
    local reload = S.reloadOnSnapshot
    if reload and (S.dirty or S.editSerial ~= reload.editSerial) then
        S.reloadOnSnapshot = nil
        reload = nil
    end
    local acknowledged = reload and snapshot.revision >= reload.revision
    if not S.draft or (not S.dirty and (acknowledged or (not reload and previousRevision ~= snapshot.revision))) then
        if acknowledged then S.reloadOnSnapshot = nil end
        SetDraft()
    end
    if IsValid(S.frame) and S.frame:IsVisible() and (not snapshot.sample_time or S.lastSample~=snapshot.sample_time) then
        S.lastSample=snapshot.sample_time
        local rail, source, railCount, sourceCount = 0, 0, 0, 0
        for _, section in ipairs(snapshot.sections) do
            local r, v = tonumber(section.voltage), tonumber(section.source)
            if r then rail = rail + r railCount = railCount + 1 end
            if v then source = source + v sourceCount = sourceCount + 1 end
        end
        local totals=snapshot.totals or {}
        S.samples[#S.samples + 1] = {rail = totals.voltage or (railCount>0 and rail/railCount or nil),
            source=totals.source or (sourceCount>0 and source/sourceCount or nil)}
        while #S.samples > 120 do table.remove(S.samples, 1) end
    end
    UpdateView()
end)

net.Receive("pmp_reply", function()
    local reply = ReadJSON()
    if not reply then return end
    local pending = S.pending
    local matched = pending and reply.request_id == pending.request_id
    -- Console replies and delayed replies cannot acknowledge another request.
    if reply.request_id ~= nil and not matched then return end
    if matched then S.pending = nil end
    if reply.ok == true and matched and (pending.action == "configure" or pending.action == "profile") then
        if S.editSerial == pending.editSerial then
            S.dirty = false
            local revision = tonumber(reply.revision) or (pending.revision + 1)
            S.reloadOnSnapshot = {revision = revision, editSerial = S.editSerial}
            if S.snapshot and S.snapshot.revision >= revision then
                S.reloadOnSnapshot = nil
                SetDraft()
            end
        end
    end
    Notice(reply.message or (reply.ok and "Изменения применены." or "Сервер отклонил команду."), reply.ok == true)
    if IsValid(S.frame) then RequestSnapshot(true) end
end)

concommand.Add("atg_menu", function() P.TogglePanel() end)
concommand.Add("atg_toggle", function() P.TogglePanel() end)
concommand.Add("pmp_menu", function() P.TogglePanel() end)
concommand.Add("gtp_menu", function() P.TogglePanel() end)
concommand.Add("gtp_toggle", function() P.TogglePanel() end)

hook.Add("PopulateToolMenu", "PanMetroPower.AdminMenu", function()
    spawnmenu.AddToolMenuOption("Utilities", "ATG (Advanced TractionGrid)", "ATG (Advanced TractionGrid)", "Электроснабжение", "", "", function(panel)
        panel:ClearControls()
        panel:Help("ATG — питание контактного рельса, нагрузка поездов и управление напряжением.")
        if not IsAdmin() then
            if P.CanRequestDispatch and P.CanRequestDispatch() then
                local dispatchButton = panel:Button("Открыть диспетчерскую")
                dispatchButton.DoClick = P.RequestDispatchOpen
                panel:Help("Доступ к диспетчерской выдаёт администратор сервера.")
            else
                panel:Help("Панель управления доступна администраторам и суперадминистраторам сервера.")
            end
            return
        end
        local button = panel:Button("Открыть диспетчерскую")
        button.DoClick = function() P.OpenPanel() end
        panel:Help("Pause / Break открывает и закрывает меню. Переназначение — в шапке диспетчерской. ПКМ по выбору клавиши отключает её.")
        panel:Help('Команда-переключатель: atg_toggle. Пример: bind F6 atg_toggle. Сохранены gtp_toggle, gtp_menu, pmp_menu и !power.')
    end)
end)
