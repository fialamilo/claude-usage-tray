# Odinstalace Claude usage tray. Složky účtů, přihlášení ani příkazy dalších účtů
# se nemažou; ze settings.json zmizí jen naše statusline.
#
#   uninstall.cmd                odinstaluje vše včetně uložené cookie
#   uninstall.cmd -KeepCookie    cookie ve Správci pověření nechá

[CmdletBinding()]
param(
    [switch]$KeepCookie,
    [string]$StartupDir = [Environment]::GetFolderPath('Startup')   # mění jen testy
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'scripts\common.ps1')

$dir = Join-Path $env:USERPROFILE '.claude'
$tray = Join-Path $dir 'usage-tray.ps1'
$node = Find-Node

Stop-Tray $tray
$lnk = Find-TrayShortcut $StartupDir $tray
if ($lnk) { Remove-Item -LiteralPath $lnk; Write-Host "Smazáno: $lnk" }

foreach ($d in @(Get-AccountDirs $dir)) {
    $sl = Join-Path $d 'statusline.js'
    if (-not (Test-OurStatusLine $sl)) { continue }
    if ($node) { & $node (Join-Path $PSScriptRoot 'scripts\statusline-setting.js') remove $d | Out-Null }
    else { Write-Warning "Node.js nenalezen: odeber blok statusLine ručně ze $(Join-Path $d 'settings.json')" }
    foreach ($f in $sl, (Join-Path $d 'usage-statusline-cache.json')) { Remove-Item -LiteralPath $f -ErrorAction SilentlyContinue }
    Write-Host "Statusline odebraná: $(Split-Path $d -Leaf)"
}

$data = 'usage-cache.json', 'usage-cookie-status.json', 'usage-org.json', 'usage-tray.config.json'
foreach ($f in $CoreFiles + $CookieFiles + $data + $ReadmeName) {
    Remove-Item -LiteralPath (Join-Path $dir $f) -ErrorAction SilentlyContinue
}

Remove-Item -Path (Join-Path $dir 'usage-*.json.*.tmp') -ErrorAction SilentlyContinue

if (-not $KeepCookie) {
    cmdkey.exe "/delete:$CredTarget" | Out-Null
    Write-Host $(if ($LASTEXITCODE -eq 0) { 'Cookie smazaná ze Správce pověření.' } else { 'Uložená cookie nenalezena.' })
}
Write-Host 'Hotovo.' -ForegroundColor Green
