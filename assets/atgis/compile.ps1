param(
    [Parameter(Mandatory=$true)][string]$Blender,
    [Parameter(Mandatory=$true)][string]$GMod,
    [string]$Build = (Join-Path ([IO.Path]::GetTempPath()) "atgis-$PID"),
    [string]$Python = 'python'
)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
$bin = Join-Path (Resolve-Path -LiteralPath $GMod).Path 'bin\win64'
$game = Join-Path $Build 'game'
$materials = Join-Path $game 'materialsrc\models\atgis'
$logs = Join-Path $Build 'logs'
New-Item -ItemType Directory -Force -Path $materials,$logs,(Join-Path $game 'cfg') | Out-Null
Copy-Item -LiteralPath (Join-Path $GMod 'garrysmod\gameinfo.txt') -Destination $game -Force
Set-Content -LiteralPath (Join-Path $game 'cfg\mount.cfg') -Value '"mountcfg" {}' -Encoding ascii

& $Python (Join-Path $PSScriptRoot 'make_textures.py') $materials
if ($LASTEXITCODE) { throw 'Texture generation failed' }
$blenderArgs = @('-b','--factory-startup','--python-exit-code','1','--python',(Join-Path $PSScriptRoot 'build_assets.py'),
    '--','--assets',$PSScriptRoot,'--textures',$materials,'--preview',(Join-Path $Build 'atgis_blender.png'),
    '--rear-preview',(Join-Path $Build 'atgis_mounts.png'))
& $Blender @blenderArgs > (Join-Path $logs 'blender.log')
if ($LASTEXITCODE) { throw "Blender failed. See $logs." }

foreach ($name in 'atgis_finish','atgis_sign') {
    & (Join-Path $bin 'vtex.exe') -nopause -game $game (Join-Path $materials "$name.tga") > (Join-Path $logs "$name.log")
    if ($LASTEXITCODE) { throw "VTEX failed for $name. See $logs." }
}
foreach ($qc in Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'source') -Filter '*.qc') {
    & (Join-Path $bin 'studiomdl.exe') -game $game $qc.FullName > (Join-Path $logs ($qc.BaseName+'.log'))
    if ($LASTEXITCODE) { throw "StudioMDL failed for $($qc.Name). See $logs." }
}

foreach ($relative in 'models\atgis','materials\models\atgis') {
    $destination = Join-Path $repo $relative
    New-Item -ItemType Directory -Force -Path $destination | Out-Null
    Get-ChildItem -File -LiteralPath (Join-Path $game $relative) | Copy-Item -Destination $destination -Force
}
Write-Output "Compiled VTEX and StudioMDL resources in $Build."
