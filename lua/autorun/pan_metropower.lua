-- Advanced TractionGrid for Metrostroi. Legacy namespace and paths are stable APIs.
PanMetroPower=PanMetroPower or {}
AdvancedTractionGrid=PanMetroPower
-- Release the old controller before replacing its Physics table on Lua refresh.
if SERVER and PanMetroPower.Release and PanMetroPower.Release("Перезагрузка аддона") == false then return end
local shared={"sh_model.lua","sh_gslpe.lua","sh_track.lua","sh_zones.lua","sh_supply.lua","sh_layouts.lua","sh_transfer.lua","sh_infrastructure.lua"}
if SERVER then
    for _,name in ipairs(shared) do AddCSLuaFile("pan_metropower/"..name) end
    AddCSLuaFile("pan_metropower/cl_panel.lua")
    AddCSLuaFile("pan_metropower/cl_zones.lua")
    AddCSLuaFile("pan_metropower/cl_layouts.lua")
    AddCSLuaFile("pan_metropower/cl_track.lua")
    AddCSLuaFile("pan_metropower/cl_dispatch.lua")
    AddCSLuaFile("pan_metropower/cl_gslpe_edit.lua")
    AddCSLuaFile("pan_metropower/cl_infrastructure.lua")
    resource.AddFile("materials/advanced_tractiongrid/logo.png")
end
for _,name in ipairs(shared) do include("pan_metropower/"..name) end
if SERVER then
    include("pan_metropower/sv_trains.lua")
    include("pan_metropower/sv_pickups.lua")
    include("pan_metropower/sv_ownership.lua")
    include("pan_metropower/sv_gslpe.lua")
    include("pan_metropower/sv_salix.lua")
    include("pan_metropower/sv_grid.lua")
    include("pan_metropower/sv_track_index.lua")
    include("pan_metropower/sv_track.lua")
    include("pan_metropower/sv_zones.lua")
    include("pan_metropower/sv_layouts.lua")
    include("pan_metropower/sv_dispatch_access.lua")
    include("pan_metropower/sv_supply.lua")
    include("pan_metropower/sv_dispatch.lua")
    include("pan_metropower/sv_admin.lua")
    include("pan_metropower/sv_gslpe_edit.lua")
    include("pan_metropower/sv_infrastructure_placement.lua")
    include("pan_metropower/sv_infrastructure_tunnels.lua")
    include("pan_metropower/sv_infrastructure.lua")
    local infrastructure=PanMetroPower.Infrastructure
    for _,model in ipairs(infrastructure.AssetNames) do resource.AddFile(infrastructure.Assets..model..".mdl") end
    for _,name in ipairs({"atgis_finish","atgis_sign"}) do
        resource.AddFile("materials/models/atgis/"..name..".vmt")
        resource.AddFile("materials/models/atgis/"..name..".vtf")
    end
    hook.Run("GTPM_RegisterAdapters",PanMetroPower)
    hook.Run("ATG_RegisterAdapters",PanMetroPower)
else
    include("pan_metropower/cl_zones.lua")
    include("pan_metropower/cl_track.lua")
    include("pan_metropower/cl_layouts.lua")
    include("pan_metropower/cl_dispatch.lua")
    include("pan_metropower/cl_gslpe_edit.lua")
    include("pan_metropower/cl_infrastructure.lua")
    include("pan_metropower/cl_panel.lua")
end
