# Gera mods/lua/MafiaFreeRide copiando os módulos de gameplay para dentro dele (um estado Lua só).
# Uso: .\scripts\build-freeride.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$target = Join-Path $root 'mods\lua\MafiaFreeRide\Scripts'
$modules = [ordered]@{
    'ui'              = 'MafiaUI'
    'civilian_combat' = 'MafiaCivilianCombat'
    'ambient'         = 'MafiaAmbient'
    'voice'           = 'MafiaVoice'
    'car_theft'       = 'MafiaCarTheft'
    'traffic'         = 'MafiaTraffic'
    'police'          = 'MafiaPolice'
    'pedestrians'     = 'MafiaPedestrians'
    'ai'              = 'MafiaAI'
    'allies'          = 'MafiaAllies'
    'vehicle_damage'  = 'MafiaVehicleDamage'
    'world'           = 'MafiaWorld'
    'economy'         = 'MafiaEconomy'
    'map_markers'     = 'MafiaMapMarkers'
    'bodyshop'        = 'MafiaBodyshop'
    'garage'          = 'MafiaGarage'
    'interiors'       = 'MafiaInteriors'
    'jobs'            = 'MafiaJobs'
    'events'          = 'MafiaEvents'
    'menu'            = 'MafiaMenu'
}
foreach ($entry in $modules.GetEnumerator()) {
    $src = Join-Path $root "mods\lua\$($entry.Value)\Scripts\main.lua"
    if (-not (Test-Path $src)) { throw "Falta $src" }
    $header = "-- GERADO por scripts/build-freeride.ps1 a partir de mods/lua/$($entry.Value)/Scripts/main.lua. Não editar.`r`n"
    $body = Get-Content $src -Raw -Encoding UTF8
    [IO.File]::WriteAllText((Join-Path $target "$($entry.Key).lua"), $header + $body, [Text.UTF8Encoding]::new($false))
    Write-Host "copiado $($entry.Value) -> $($entry.Key).lua"
}
$enabled = Join-Path $root 'mods\lua\MafiaFreeRide\enabled.txt'
if (-not (Test-Path $enabled)) { New-Item -ItemType File $enabled | Out-Null }
