include("shared.lua")
local I = PanMetroPower.Infrastructure
local finish = Material("models/atgis/atgis_finish")
local glow = Material("sprites/light_glow02_add")
local lamps = {Color(52, 239, 126), Color(255, 182, 40), Color(255, 58, 58)}
local labelColor = Color(220, 233, 222)
local facing = Angle(0, 90, 90)
local up = Vector(0, 0, 1)
local tubeSides = 8
local meshes = {}

surface.CreateFont("ATGIS.PlateID", {font = "Tahoma", size = 56, weight = 900, extended = true})
surface.CreateFont("ATGIS.PlateVoltage", {font = "Tahoma", size = 39, weight = 700, extended = true})

local function appendTube(vertices, points, tile)
    local prior
    for step, point in ipairs(points) do
        local direction = (points[math.min(step + 1, #points)] - points[math.max(1, step - 1)]):GetNormalized()
        local side = direction:Cross(up):GetNormalized()
        local radial = side:Cross(direction)
        local ring = {}
        for index = 0, tubeSides do
            local phase = math.pi * 2 * index / tubeSides
            local normal = side * math.cos(phase) + radial * math.sin(phase)
            ring[index] = {pos = point + normal * 1.08, normal = normal,
                u = (tile % 4 + .18 + .64 * index / tubeSides) * .25,
                v = (math.floor(tile / 4) + .2 + .6 * (step - 1) / (#points - 1)) * .25}
        end
        if prior then
            for index = 0, tubeSides - 1 do
                local n = #vertices
                vertices[n + 1], vertices[n + 2], vertices[n + 3] = prior[index], ring[index], ring[index + 1]
                vertices[n + 4], vertices[n + 5], vertices[n + 6] = prior[index], ring[index + 1], prior[index + 1]
            end
        end
        prior = ring
    end
end

local function appendFitting(vertices, name, origin, orientation, scale)
    if meshes[name] == nil then meshes[name] = util.GetModelMeshes(I.Assets .. name .. ".mdl", 0, 0) or false end
    if not meshes[name] then return end
    for _, meshData in ipairs(meshes[name]) do
        for _, v in ipairs(meshData.triangles) do
            vertices[#vertices + 1] = {pos = LocalToWorld(v.pos * scale, angle_zero, origin, orientation),
                normal = LocalToWorld(v.normal, angle_zero, vector_origin, orientation), u = v.u, v = v.v}
        end
    end
end

local function cableMesh(ent, model, terminal)
    local vertices = {}
    local pos, angle = ent:GetPos(), ent:GetAngles()
    local onSupports = ent:GetHasTerminalSupports()
    for lane = -1, 1 do
        local curve = I.CableCurve(pos, angle, model, terminal, lane)
        local points = {}
        for step = 0, I.CableSteps do points[#points + 1] = I.CurvePoint(curve, step / I.CableSteps) end
        appendTube(vertices, points, lane == 1 and 12 or 5)
        if onSupports then
            local last = points[#points]
            local direction = (last - points[#points - 1]):Angle()
            appendFitting(vertices, "insulator", last - up * I.TerminalHeight, Angle(0, direction.y, 0), .42)
            if lane == 0 then appendFitting(vertices, "splice", last - direction:Forward() * 2.9, direction, .50) end
        end
        if lane == 0 and not onSupports then
            local fittingAngle = (points[11] - points[10]):Angle()
            appendFitting(vertices, "splice", points[10], fittingAngle, .71)
            for _, index in ipairs({5, 8}) do
                appendFitting(vertices, "insulator", points[index] - up * 2.8, Angle(0, fittingAngle.y, 0), .42)
            end
        end
    end
    local mesh = Mesh(finish)
    mesh:BuildFromTriangles(vertices)
    return mesh
end

local function bounds(ent)
    local model = I.Models[ent:GetCabinetKind()]
    if not model then return end
    local mins, maxs = I.Bounds(model)
    if ent:GetHasCable() then
        local target = ent:WorldToLocal(ent:GetCableTerminal())
        mins.x, mins.y, mins.z = math.min(mins.x, target.x - 16), math.min(mins.y, target.y - 16), math.min(mins.z, target.z - 7)
        maxs.x, maxs.y, maxs.z = math.max(maxs.x, target.x + 28), math.max(maxs.y, target.y + 16), math.max(maxs.z, target.z + 8)
    end
    ent:SetRenderBounds(mins, maxs)
end

function ENT:ClearCable()
    if self.CableMesh then self.CableMesh:Destroy() end
    self.CableMesh, self.MeshPoint = nil, nil
end

function ENT:Initialize()
    local function refresh(self)
        if self.CableUpdate then return end
        self.CableUpdate = true
        timer.Simple(0, function()
            if not IsValid(self) then return end
            self.CableUpdate = nil
            self:ClearCable()
            bounds(self)
        end)
    end
    self:NetworkVarNotify("HasCable", refresh)
    self:NetworkVarNotify("HasTerminalSupports", refresh)
    self:NetworkVarNotify("CableTerminal", refresh)
    self:NetworkVarNotify("CabinetKind", refresh)
    refresh(self)
end

-- Only audible cabinets enter the list. One short-lived timer also stops
-- loops after leaving the PVS, where Draw no longer runs.
local audible = {}
local function stopHum(ent)
    if audible[ent] then audible[ent]:Stop(); audible[ent] = nil end
end

local function startHum(ent)
    if audible[ent] then return end
    local hum = CreateSound(ent, "ambient/machines/transformer_loop.wav")
    if not hum then return end
    audible[ent] = hum
    hum:SetSoundLevel(55)
    hum:PlayEx(.15, 95)
    if timer.Exists("ATGIS.Hum") then return end
    timer.Create("ATGIS.Hum", .5, 0, function()
        for cabinet in pairs(audible) do
            if not IsValid(cabinet) or cabinet:IsDormant() or not cabinet:GetNightSound()
                or EyePos():DistToSqr(cabinet:GetPos()) > 420 ^ 2 then stopHum(cabinet) end
        end
        if not next(audible) then timer.Remove("ATGIS.Hum") end
    end)
end

function ENT:OnRemove()
    stopHum(self)
    self:ClearCable()
end

function ENT:Draw()
    self:DrawModel()
    local model = I.Models[self:GetCabinetKind()]
    if not model then return end
    local eye = EyePos() - self:GetPos()
    local distance = eye:LengthSqr()
    if distance < 360 ^ 2 and self:GetNightSound() then startHum(self) end
    if distance < 1100 ^ 2 and self:GetHasCable() then
        local terminal = self:GetCableTerminal()
        if not self.CableMesh or self.MeshPoint ~= terminal then
            self:ClearCable()
            self.CableMesh = cableMesh(self, model, terminal)
            self.MeshPoint = terminal
        end
        render.SetMaterial(finish)
        self.CableMesh:Draw()
    end
    if eye:Dot(self:GetForward()) < model.plate[1] or distance > 900 ^ 2 then return end
    local mode = self:GetLamp()
    local color = lamps[mode]
    if mode == 4 and CurTime() % 1 < .55 then color = lamps[3] end
    if color then
        render.SetMaterial(glow)
        render.DrawSprite(self:LocalToWorld(Vector(unpack(model.lamp))), 5.6, 5.6, color)
    end
    if distance > 480 ^ 2 or self:GetCabinetNumber() <= 0 then return end
    cam.Start3D2D(self:LocalToWorld(Vector(unpack(model.plate))), self:LocalToWorldAngles(facing), .027)
        draw.SimpleText(I.Tag(self:GetCabinetNumber()), "ATGIS.PlateID", 0, -43, labelColor, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
        local voltage = self:GetNominalVoltage() .. " В"
        surface.SetFont("ATGIS.PlateVoltage")
        local width = surface.GetTextSize(voltage)
        local left = -(width + 40) / 2
        draw.SimpleText(voltage, "ATGIS.PlateVoltage", left, 48, labelColor, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
        surface.SetDrawColor(labelColor)
        surface.DrawRect(left + width + 9, 42, 30, 3)
        for offset = 0, 2 do surface.DrawRect(left + width + 9 + offset * 11, 52, 8, 3) end
    cam.End3D2D()
end
