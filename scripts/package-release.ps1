# Monta o zip de release do MafiaFreeRide, pronto para o jogador extrair na pasta do jogo.
# Uso: .\scripts\package-release.ps1 -Version 0.1.0     (saída: dist/MafiaFreeRide-0.1.0.zip)
#
# O zip espelha a pasta do jogo ("Mafia The Old Country"), então extrair na raiz dela põe cada
# arquivo no lugar:
#   MafiaTheOldCountry/Binaries/Win64/ue4ss/Mods/MafiaFreeRide/   o mod (scripts + enabled.txt)
#   MafiaTheOldCountry/Binaries/Win64/ue4ss/UE4SS_Signatures/     assinaturas da build 24975580
#   MafiaTheOldCountry/Binaries/Win64/ue4ss/MemberVariableLayout.ini
# O UE4SS em si não vai junto: o jogador instala a build dele e o zip só acrescenta arquivos.
# config.ini e economy/ ficam de fora: são estado gravado pelo menu F12 no PC de quem joga.
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^\d+\.\d+\.\d+(-[0-9A-Za-z.]+)?$')]
    [string] $Version
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$dist = Join-Path $root 'dist'
$stage = Join-Path $dist 'stage'
$ue4ss = Join-Path $stage 'MafiaTheOldCountry/Binaries/Win64/ue4ss'
$modOut = Join-Path $ue4ss 'Mods/MafiaFreeRide'

if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
New-Item -ItemType Directory -Force (Join-Path $modOut 'Scripts'), (Join-Path $ue4ss 'UE4SS_Signatures') | Out-Null

$scripts = Get-ChildItem (Join-Path $root 'mods/lua/MafiaFreeRide/Scripts') -Filter *.lua
if ($scripts.Count -eq 0) { throw 'MafiaFreeRide/Scripts está vazio: rode scripts/build-freeride.ps1 antes' }
$scripts | Copy-Item -Destination (Join-Path $modOut 'Scripts')
New-Item -ItemType File (Join-Path $modOut 'enabled.txt') | Out-Null
Copy-Item (Join-Path $root 'LICENSE') (Join-Path $modOut 'LICENSE.txt')

$signatures = Get-ChildItem (Join-Path $root 'ue4ss-config/UE4SS_Signatures') -Filter *.lua
if ($signatures.Count -eq 0) { throw 'ue4ss-config/UE4SS_Signatures está vazio' }
$signatures | Copy-Item -Destination (Join-Path $ue4ss 'UE4SS_Signatures')
Copy-Item (Join-Path $root 'ue4ss-config/MemberVariableLayout.ini') $ue4ss

$zip = Join-Path $dist "MafiaFreeRide-$Version.zip"
if (Test-Path $zip) { Remove-Item -Force $zip }
Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zip
Remove-Item -Recurse -Force $stage

$count = $scripts.Count + $signatures.Count + 3
Write-Host "release: $zip ($count arquivos, $([math]::Round((Get-Item $zip).Length / 1KB)) KB)"
