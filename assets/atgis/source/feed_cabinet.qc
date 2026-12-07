$modelname "atgis/feed_cabinet.mdl"
$body "equipment" "feed_cabinet.smd"
$staticprop
$surfaceprop "metal"
$cdmaterials "models/atgis/"
$sequence "idle" "idle.smd" fps 1
$lod 120 {
    replacemodel "feed_cabinet.smd" "feed_cabinet_lod.smd"
}
$collisionmodel "feed_cabinet_collision.smd" {
    $mass 64
}
