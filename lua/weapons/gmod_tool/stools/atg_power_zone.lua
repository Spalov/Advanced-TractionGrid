TOOL.Category="ATG"
TOOL.Name="#tool.atg_power_zone.name"
TOOL.Command=nil
TOOL.ConfigName=""
TOOL.ClientConVar={name="Депо",height="512"}
if CLIENT then
    language.Add("tool.atg_power_zone.name","Зоны питания")
    language.Add("tool.atg_power_zone.desc","Своё питание для линии, депо и других участков ATG")
    language.Add("tool.atg_power_zone.0","ЛКМ: два угла зоны. ПКМ: выбрать зону для новых границ. R: отмена.")
end
function TOOL:LeftClick(trace)
    if not trace.Hit or trace.HitSky then return false end
    if CLIENT then return true end
    local P=PanMetroPower
    return P and P.ZoneToolClick and P.ZoneToolClick(self:GetOwner(),trace.HitPos,self:GetClientInfo("name"),self:GetClientNumber("height",512)) or false
end
function TOOL:RightClick(trace)
    if not trace.Hit or trace.HitSky then return false end
    if CLIENT then return true end
    local P=PanMetroPower
    return P and P.ZoneToolSelect and P.ZoneToolSelect(self:GetOwner(),trace.HitPos) or false
end
function TOOL:Reload()
    if CLIENT then return true end
    return PanMetroPower and PanMetroPower.ZoneToolReset and PanMetroPower.ZoneToolReset(self:GetOwner()) or false
end
function TOOL:Deploy()
    if SERVER and PanMetroPower and PanMetroPower.SendPowerZones then PanMetroPower.SendPowerZones(self:GetOwner()) end
end
function TOOL:Holster()
    if SERVER and PanMetroPower and PanMetroPower.ZoneToolReset then PanMetroPower.ZoneToolReset(self:GetOwner()) end
    return true
end
function TOOL.BuildCPanel(panel)
    if PanMetroPower and PanMetroPower.BuildZoneToolPanel then return PanMetroPower.BuildZoneToolPanel(panel) end
    panel:Help("ЛКМ по двум углам выделяет объём. При выборе двух точек пола высота добавляется вверх. Пересечения зон запрещены.")
    panel:TextEntry("Название новой зоны","atg_power_zone_name")
    panel:NumSlider("Высота от пола","atg_power_zone_height",64,2048,0)
    panel:Help("ПКМ внутри зоны — выбрать её для изменения границ. R — вернуться к созданию новой зоны. Настройки сохраняются для текущей карты.")
    panel:Button("Управление зонами","atg_zones")
end
