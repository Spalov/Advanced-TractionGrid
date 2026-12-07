$modelname "atgis/switch_cabinet.mdl"
$body "equipment" "switch_cabinet.smd"
$staticprop
$surfaceprop "metal"
$cdmaterials "models/atgis/"
$sequence "idle" "idle.smd" fps 1
$lod 120 {
    replacemodel "switch_cabinet.smd" "switch_cabinet_lod.smd"
}
$collisionmodel "switch_cabinet_collision.smd" {
    $mass 64
}
