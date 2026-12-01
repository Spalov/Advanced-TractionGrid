if not CLIENT then return end
local P, E = PanMetroPower, PanMetroPower.Physics
local UI = P.ZoneUI
local C = UI.colors
local requestName, responseName = "atg_gslpe_edit_request", "atg_gslpe_edit_response"
local warning, ticket
if IsValid(P.EngineEditorFrame) then P.EngineEditorFrame:Remove() end

local function send(op, id, fields)
    if util.NetworkStringToID(requestName) == 0 then return end
    local packet = fields or {}
    packet.op, packet.ticket = op, id
    net.Start(requestName)
    net.WriteString(util.TableToJSON(packet))
    net.SendToServer()
end

local function topLabel(parent, value, font, color, height)
    local label = UI.label(parent, value, font, color)
    label:Dock(TOP)
    label:SetTall(height)
    return label
end

local function openEditor(id)
    local frame = vgui.Create("DFrame")
    P.EngineEditorFrame = frame
    frame.Ticket, frame.Inputs = id, {}
    frame:SetSize(math.min(760, ScrW()-28), math.min(680, ScrH()-28))
    frame:Center()
    frame:SetTitle("")
    frame:SetSizable(false)
    frame:DockPadding(16, 34, 16, 14)
    frame:MakePopup()
    frame.Paint = function(_, w, h)
        draw.RoundedBox(8, 0, 0, w, h, C.bg)
        draw.SimpleText("ATG  /  Параметры gSLPE", "ATG.Zone.Heading", 16, 17, C.text, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
    end

    frame.Summary = topLabel(frame, "", "Small", C.muted, 22)
    topLabel(frame, "Изменения применяются к симуляции этой карты после сохранения.", "Small", C.amber, 22)
    local footer = vgui.Create("DPanel", frame)
    footer:Dock(BOTTOM)
    footer:SetTall(108)
    footer:DockMargin(0, 6, 0, 0)
    footer.Paint = nil
    frame.Estimate = topLabel(footer, "", "Small", C.blue, 24)
    frame.Status = topLabel(footer, "", "Small", C.muted, 42)
    frame.Status:SetWrap(true)

    local controls = vgui.Create("DPanel", footer)
    controls:Dock(FILL)
    controls.Paint = nil
    frame.SaveButton = UI.button(controls, "Сохранить", function()
        local settings, reason = frame:ReadInputs()
        if not settings then frame:SetStatus(reason, true); return end
        frame.Pending = RealTime() + 10
        frame:SetStatus("Сохранение…")
        send("save", id, {settings=settings,revision=frame.Revision})
    end, C.green, true)
    frame.SaveButton:Dock(RIGHT)
    frame.SaveButton:SetWide(115)
    local reload = UI.button(controls, "Загрузить сохранённое", function()
        Derma_Query("Сбросить изменения в форме и загрузить параметры сервера?", "Параметры gSLPE", "Загрузить", function()
            if not IsValid(frame) then return end
            frame.Pending = RealTime() + 10
            send("reload", id)
        end, "Остаться")
    end, C.blue)
    frame.ReloadButton = reload
    reload:Dock(RIGHT)
    reload:SetWide(168)
    reload:DockMargin(8, 0, 8, 0)
    local preset = vgui.Create("DComboBox", controls)
    preset:Dock(FILL)
    preset:SetFont("ATG.Zone.Text")
    preset:SetSortItems(false)
    preset:SetValue("Параметры профиля…")
    for _, name in ipairs(P.ProfileOrder) do preset:AddChoice(P.ProfileLabels[name], name) end
    preset.OnSelect = function(_, _, _, name)
        frame:Fill(P.Profiles[name].gslpe)
        frame:Changed()
        frame:SetStatus("В форму подставлены значения профиля «"..P.ProfileLabels[name].."».")
        preset:SetValue("Параметры профиля…")
    end

    local body = vgui.Create("DScrollPanel", frame)
    body:Dock(FILL)
    UI.styleScroll(body)
    local group
    for _, field in ipairs(P.EngineSchema) do
        if field.group ~= group then
            group = field.group
            topLabel(body, group, "Heading", C.blue, 30)
        end
        local row = UI.box(body)
        row:Dock(TOP)
        row:DockPadding(10, 5, 10, 5)
        row:DockMargin(0, 0, 6, 5)
        row:SetTall(59)
        local input = vgui.Create("DNumberWang", row)
        input:Dock(RIGHT)
        input:SetWide(110)
        input:SetMinMax(field.min,field.max)
        input:SetDecimals(field.decimals)
        input:SetInterval(10^-field.decimals)
        input:SetTooltip(field.help)
        UI.styleEntry(input, true)
        input.OnValueChanged = function() if not frame.Filling then frame:Changed() end end
        frame.Inputs[field.key] = input
        topLabel(row, field.label, "Text", C.text, 20)
        local help = UI.label(row, field.help, "Small", C.muted)
        help:Dock(FILL)
        help:SetWrap(true)
    end

    function frame:ReadInputs()
        local values = {}
        for key, input in pairs(self.Inputs) do
            local value = tonumber(input:GetValue())
            if value == nil then return nil, "Заполните все числовые поля." end
            values[key]=value
        end
        return P.ValidateEngineSettings(values)
    end
    function frame:Fill(settings)
        self.Filling = true
        for key, input in pairs(self.Inputs) do input:SetValue(settings[key]) end
        self.Filling = false
    end
    function frame:SetStatus(message, error)
        UI.text(self.Status, message or "")
        self.Status:SetTextColor(error and C.amber or C.muted)
    end
    function frame:Changed()
        local settings = self:ReadInputs()
        self.Dirty = false
        for key, value in pairs(settings or {}) do
            if value ~= self.Baseline[key] then self.Dirty = true; break end
        end
        if settings then
            local resistance = settings.track_resistance
            UI.text(self.Estimate, string.format("Пример на 1 км при 500 А   ·   Падение %.1f В   ·   Потери %.1f кВт",
                500 * resistance, E.CopperLoss(500,resistance)/1000))
        else UI.text(self.Estimate, "") end
    end
    function frame:Receive(message, settings)
        self.Pending, self.Stale, self.ReadOnly = nil, false, message.readOnly == true
        self.Revision, self.Baseline = message.revision, settings
        self:Fill(settings)
        self:Changed()
        UI.text(self.Summary, tostring(message.map or game.GetMap()).."   ·   Ревизия "..self.Revision.."   ·   "..(P.ProfileLabels[message.profile] or "Пользовательский"))
        self:SetStatus(self.ReadOnly and "Файл настроек доступен для чтения." or message.message, self.ReadOnly)
    end
    function frame:Think()
        if self.Pending and RealTime() > self.Pending then
            self.Pending = nil
            self.Stale = true
            self:SetStatus("Ответ задержался. Загрузите параметры с сервера.", true)
        end
        self.SaveButton:SetEnabled(self.Dirty and not self.Pending and not self.Stale and not self.ReadOnly)
        self.ReloadButton:SetEnabled(not self.Pending)
        preset:SetEnabled(not self.Pending and not self.ReadOnly)
    end
    frame.OnRemove = function(self)
        if not self.ServerClosed then send("close", id) end
        if P.EngineEditorFrame == self then P.EngineEditorFrame = nil; ticket = nil end
    end
    return frame
end

net.Receive(responseName, function(length)
    if length < 8 or length > 16384 then return end
    local ok, packet = pcall(util.JSONToTable, net.ReadString(), false, true)
    if not ok or type(packet) ~= "table" or type(packet.ticket) ~= "number" then return end
    local frame = P.EngineEditorFrame
    if packet.op == "warning" then
        if IsValid(warning) then warning:Remove() end
        if IsValid(frame) then frame:Remove() end
        local id = packet.ticket
        ticket = id
        warning = Derma_Query("Вы открываете параметры расчёта gSLPE. Ошибочные значения могут нарушить питание поездов и стабильность симуляции. Изменения применяются после сохранения.",
            "Редактор gSLPE", "Открыть редактор", function()
                if ticket == id then send("accept", id) end
            end, "Отмена", function()
                if ticket == id then send("close", id); ticket = nil end
            end)
        return
    end
    if ticket ~= packet.ticket then return end
    if packet.op == "closed" then
        if IsValid(warning) then warning:Remove() end
        if IsValid(frame) then frame.ServerClosed = true; frame:Remove() end
        ticket = nil
        if packet.message then notification.AddLegacy(packet.message, NOTIFY_ERROR, 5) end
    elseif packet.op == "focus" and IsValid(frame) then
        frame:MakePopup()
    elseif packet.op == "state" and packet.format == P.EngineSettingsFormat then
        local settings = P.ValidateEngineSettings(packet.settings)
        if not settings or type(packet.revision) ~= "number" then return end
        if not IsValid(frame) then frame = openEditor(packet.ticket) end
        frame:Receive(packet, settings)
    elseif packet.op == "error" and IsValid(frame) then
        frame.Pending, frame.Stale, frame.ReadOnly = nil, packet.stale == true, packet.readOnly == true
        frame:SetStatus(packet.message or "Сохранение отклонено.", true)
    end
end)
