# Liga um mod Lua do workspace à pasta de mods do UE4SS por junction,
# para editar aqui e o jogo enxergar na hora.
# Uso: .\link-mod.ps1 MafiaDevTools        (liga)
#      .\link-mod.ps1 MafiaDevTools -Unlink (desliga, sem apagar o mod)
param(
    [Parameter(Mandatory)] [string] $ModName,
    [switch] $Unlink
)
$ErrorActionPreference = 'Stop'

$source = Join-Path $PSScriptRoot "mods\lua\$ModName"
$gameMods = 'E:\SteamLibrary\steamapps\common\Mafia The Old Country\MafiaTheOldCountry\Binaries\Win64\ue4ss\Mods'
$target = Join-Path $gameMods $ModName

if ($Unlink) {
    if (Test-Path $target) {
        # Remove só a junction; o conteúdo no workspace fica intacto.
        (Get-Item $target).Delete()
        Write-Host "Desligado: $target"
    }
    return
}

if (-not (Test-Path $source)) { throw "Mod não existe no workspace: $source" }
if (-not (Test-Path $gameMods)) { throw "UE4SS não instalado: $gameMods" }
if (Test-Path $target) { throw "Já existe no jogo: $target" }

New-Item -ItemType Junction -Path $target -Target $source | Out-Null
$enabled = Join-Path $source 'enabled.txt'
if (-not (Test-Path $enabled)) { New-Item -ItemType File $enabled | Out-Null }
Write-Host "Ligado: $target -> $source"
