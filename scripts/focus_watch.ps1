# Vigia de foco (desenvolvimento): cria bridge/unfocused enquanto a janela do jogo NÃO está em primeiro
# plano e apaga quando está. O módulo keepalive do MafiaDevTools despausa o jogo só com esse arquivo
# presente, então uma pausa feita pelo jogador com o jogo em foco nunca é desfeita.
# Uso: powershell -NoProfile -WindowStyle Hidden -File scripts\focus_watch.ps1
$ErrorActionPreference = 'SilentlyContinue'
Add-Type -Namespace FW -Name U -MemberDefinition @'
[DllImport("user32.dll")] public static extern System.IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern int GetWindowThreadProcessId(System.IntPtr h, out int pid);
'@
$flag = Join-Path (Split-Path $PSScriptRoot -Parent) 'bridge\unfocused'
while ($true) {
    $game = Get-Process MafiaTheOldCountry -ErrorAction SilentlyContinue | Select-Object -First 1
    $focused = $false
    if ($game) {
        $fgPid = 0
        [void][FW.U]::GetWindowThreadProcessId([FW.U]::GetForegroundWindow(), [ref]$fgPid)
        $focused = ($fgPid -eq $game.Id)
    }
    if ($game -and -not $focused) {
        if (-not (Test-Path $flag)) { New-Item -ItemType File $flag -Force | Out-Null }
    } elseif (Test-Path $flag) {
        Remove-Item $flag -Force
    }
    Start-Sleep -Milliseconds 700
}
