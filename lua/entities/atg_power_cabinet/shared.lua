ENT.Type = "anim"
ENT.Base = "base_anim"
ENT.PrintName = "Шкаф тягового электроснабжения ATG"
ENT.Spawnable = false
ENT.DoNotDuplicate = true
ENT.RenderGroup = RENDERGROUP_OPAQUE

function ENT:SetupDataTables()
    self:NetworkVar("String", 0, "CabinetKind")
    self:NetworkVar("Int", 0, "CabinetNumber")
    self:NetworkVar("Int", 1, "NominalVoltage")
    self:NetworkVar("Int", 2, "Lamp")
    self:NetworkVar("Vector", 0, "CableTerminal")
    self:NetworkVar("Bool", 0, "HasCable")
    self:NetworkVar("Bool", 1, "HasTerminalSupports")
    self:NetworkVar("Bool", 2, "NightSound")
end
