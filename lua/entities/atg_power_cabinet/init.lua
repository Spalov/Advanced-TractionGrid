AddCSLuaFile("shared.lua")
AddCSLuaFile("cl_init.lua")
include("shared.lua")

function ENT:Initialize()
    local I = PanMetroPower.Infrastructure
    local model = I.Models[self:GetCabinetKind()] or I.Models.feed
    self:SetModel(I.Assets .. model.model .. ".mdl")
    self:SetMoveType(MOVETYPE_NONE)
    self:SetSolid(SOLID_NONE)
    self:DrawShadow(false)
    self.PhysgunDisabled = true
end

function ENT:UpdateTransmitState()
    return TRANSMIT_PVS
end
