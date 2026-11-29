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
    'food'            = 'MafiaFood'
    'menu'            = 'MafiaMenu'
}
foreach ($entry in $modules.GetEnumerator()) {
    $src = Join-Path $root "mods\lua\$($entry.Value)\Scripts\main.lua"
    if (-not (Test-Path $src)) { throw "Falta $src" }
    # Windows PowerShell 5.1 lê este .ps1 (sem BOM) como ANSI: o "ã" do cabeçalho vai por [char],
    # e o fonte é lido como UTF-8 explícito (Get-Content -Raw sem BOM corrompia o texto).
    $header = "-- GERADO por scripts/build-freeride.ps1 a partir de mods/lua/$($entry.Value)/Scripts/main.lua. N$([char]0x00E3)o editar.`n"
    $body = [IO.File]::ReadAllText($src, [Text.UTF8Encoding]::new($false))
    $body = $body -replace "`r`n", "`n"  # LF como no repositório (.gitattributes eol=lf)
    [IO.File]::WriteAllText((Join-Path $target "$($entry.Key).lua"), $header + $body, [Text.UTF8Encoding]::new($false))
    Write-Host "copiado $($entry.Value) -> $($entry.Key).lua"
}
$enabled = Join-Path $root 'mods\lua\MafiaFreeRide\enabled.txt'
if (-not (Test-Path $enabled)) { New-Item -ItemType File $enabled | Out-Null }
