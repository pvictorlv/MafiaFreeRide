# Monta os zips de release do MafiaFreeRide, prontos para o jogador extrair na pasta do jogo.
# Uso: .\scripts\package-release.ps1 -Version 0.1.0
# Saída em dist/:
#   MafiaFreeRide-<v>-full.zip      UE4SS + assinaturas + mod. Extrair e jogar.
#   MafiaFreeRide-<v>-mod-only.zip  assinaturas + mod, para quem já tem o UE4SS instalado.
#
# Os dois espelham a pasta do jogo ("Mafia The Old Country"), então extrair na raiz dela põe cada
# arquivo no lugar:
#   MafiaTheOldCountry/Binaries/Win64/dwmapi.dll                  (só no full)
#   MafiaTheOldCountry/Binaries/Win64/ue4ss/...                   UE4SS (só no full)
#   MafiaTheOldCountry/Binaries/Win64/ue4ss/Mods/MafiaFreeRide/   o mod (scripts + enabled.txt)
#   MafiaTheOldCountry/Binaries/Win64/ue4ss/UE4SS_Signatures/     assinaturas da build 24975580
#   MafiaTheOldCountry/Binaries/Win64/ue4ss/MemberVariableLayout.ini
# config.ini e economy/ ficam de fora: são estado gravado pelo menu F12 no PC de quem joga.
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^\d+\.\d+\.\d+(-[0-9A-Za-z.]+)?$')]
    [string] $Version
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest fica lento com a barra de progresso

# UE4SS fixado: o UE4SS.dll e o dwmapi.dll deste zip têm o mesmo SHA-256 dos que foram testados no
# jogo (v4.0.0, commit 30afe5ff). Trocar de versão = testar no jogo e atualizar os dois valores.
$Ue4ssUrl = 'https://github.com/UE4SS-RE/RE-UE4SS/releases/download/v4.0.0/UE4SS_v4.0.0.zip'
$Ue4ssSha256 = '251AD0D1381A241750E036F5918CBF2B5D7EC58EBC608CB2DD09D459D0C81E45'

$root = Split-Path $PSScriptRoot -Parent
$dist = Join-Path $root 'dist'
$win64Rel = 'MafiaTheOldCountry/Binaries/Win64'

function Copy-ModFiles([string] $stage) {
    $ue4ss = Join-Path $stage "$win64Rel/ue4ss"
    $modOut = Join-Path $ue4ss 'Mods/MafiaFreeRide'
    New-Item -ItemType Directory -Force (Join-Path $modOut 'Scripts'), (Join-Path $ue4ss 'UE4SS_Signatures') | Out-Null

    $scripts = Get-ChildItem (Join-Path $root 'mods/lua/MafiaFreeRide/Scripts') -Filter *.lua
    if ($scripts.Count -eq 0) { throw 'MafiaFreeRide/Scripts está vazio: rode scripts/build-freeride.ps1 antes' }
    $scripts | Copy-Item -Destination (Join-Path $modOut 'Scripts')
    New-Item -ItemType File -Force (Join-Path $modOut 'enabled.txt') | Out-Null
    Copy-Item (Join-Path $root 'LICENSE') (Join-Path $modOut 'LICENSE.txt')

    $signatures = Get-ChildItem (Join-Path $root 'ue4ss-config/UE4SS_Signatures') -Filter *.lua
    if ($signatures.Count -eq 0) { throw 'ue4ss-config/UE4SS_Signatures está vazio' }
    $signatures | Copy-Item -Destination (Join-Path $ue4ss 'UE4SS_Signatures')
    Copy-Item (Join-Path $root 'ue4ss-config/MemberVariableLayout.ini') $ue4ss
}

function Get-Ue4ssZip {
    $cache = Join-Path $dist 'cache'
    New-Item -ItemType Directory -Force $cache | Out-Null
    $zip = Join-Path $cache (Split-Path $Ue4ssUrl -Leaf)
    if (-not (Test-Path $zip)) {
        Write-Host "baixando $Ue4ssUrl"
        Invoke-WebRequest -Uri $Ue4ssUrl -OutFile $zip
    }
    $hash = (Get-FileHash $zip -Algorithm SHA256).Hash
    if ($hash -ne $Ue4ssSha256) {
        Remove-Item -Force $zip
        throw "SHA-256 do UE4SS não confere: esperado $Ue4ssSha256, veio $hash"
    }
    return $zip
}

function Set-TestedUe4ssSettings([string] $iniPath) {
    # O mod foi testado com o cache de GUObjectArray ligado (padrão do build DEV). O zip normal vem
    # com ele desligado; aqui volta para o valor testado. Console e GUI continuam desligados.
    $text = [IO.File]::ReadAllText($iniPath)
    $pattern = '(?m)^bUseUObjectArrayCache[ \t]*=[^\r\n]*'
    if ($text -notmatch $pattern) { throw "bUseUObjectArrayCache não encontrado em $iniPath" }
    $text = [regex]::Replace($text, $pattern, 'bUseUObjectArrayCache = true')
    [IO.File]::WriteAllText($iniPath, $text, [Text.UTF8Encoding]::new($false))
}

function New-Zip([string] $stage, [string] $name) {
    $zip = Join-Path $dist $name
    if (Test-Path $zip) { Remove-Item -Force $zip }
    Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zip
    $files = (Get-ChildItem -Recurse -File $stage).Count
    Write-Host "release: $zip ($files arquivos, $([math]::Round((Get-Item $zip).Length / 1KB)) KB)"
}

$stageRoot = Join-Path $dist 'stage'
if (Test-Path $stageRoot) { Remove-Item -Recurse -Force $stageRoot }

# mod-only
$modOnly = Join-Path $stageRoot 'mod-only'
Copy-ModFiles $modOnly
New-Zip $modOnly "MafiaFreeRide-$Version-mod-only.zip"

# full: UE4SS primeiro, o mod por cima
$full = Join-Path $stageRoot 'full'
$win64 = Join-Path $full $win64Rel
New-Item -ItemType Directory -Force $win64 | Out-Null
Expand-Archive -Path (Get-Ue4ssZip) -DestinationPath $win64
foreach ($required in 'dwmapi.dll', 'ue4ss/UE4SS.dll', 'ue4ss/UE4SS-settings.ini', 'ue4ss/Mods/shared/UEHelpers/UEHelpers.lua') {
    if (-not (Test-Path (Join-Path $win64 $required))) { throw "zip do UE4SS sem ${required}: layout mudou?" }
}
Set-TestedUe4ssSettings (Join-Path $win64 'ue4ss/UE4SS-settings.ini')
Copy-ModFiles $full
New-Zip $full "MafiaFreeRide-$Version-full.zip"

Remove-Item -Recurse -Force $stageRoot
