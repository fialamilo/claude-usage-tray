# Instalace i aktualizace Claude usage tray. Opakované spuštění je bezpečné:
# přepíše jen soubory nástroje (předchozí verzi změněných uloží do
# ~/.claude/usage-tray-backup), data, nastavení a uložená cookie zůstanou.
#
#   install.cmd                          instalace / aktualizace
#   install.cmd -AddAccount claude1      navíc příkaz a složka dalšího účtu
#   install.cmd -CliOnly                 bez dotazů na claude.ai (jen statusline)
#   install.cmd -NoStatusLine | -NoAutostart | -NoStart

[CmdletBinding()]
param(
    [string[]]$AddAccount = @(),
    [string]$BinDir = (Join-Path $env:USERPROFILE 'bin'),
    [switch]$CliOnly,
    [switch]$NoStatusLine,
    [switch]$NoAutostart,
    [switch]$NoStart,
    [string]$StartupDir = [Environment]::GetFolderPath('Startup')   # mění jen testy
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'scripts\common.ps1')

$src = Join-Path $PSScriptRoot 'src'
$dir = Join-Path $env:USERPROFILE '.claude'
$backup = Join-Path $dir 'usage-tray-backup'
$tray = Join-Path $dir 'usage-tray.ps1'

# --- kontroly (než se cokoli změní) ---

# "-File install.ps1 -AddAccount a,b" předá PowerShell jako jeden řetězec.
$accounts = @($AddAccount | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
foreach ($a in $accounts) {
    if ($a -notmatch '^claude[\w-]+$') { throw "Neplatný název účtu '$a': musí začínat 'claude' a pokračovat písmeny, číslicemi nebo pomlčkou (např. claude1, claude-prace)." }
}

$node = Find-Node
if (-not $node) { throw 'Node.js nenalezen. Nainstaluj ho z https://nodejs.org (verze 22 nebo novější) a spusť instalaci znovu.' }
$nodeVersion = (& $node --version).TrimStart('v')

$desktop = @(
    Get-ChildItem -Path (Join-Path $env:LOCALAPPDATA 'Claude-Data\claude_*\config.json') -ErrorAction SilentlyContinue
    Get-ChildItem -Path (Join-Path $env:LOCALAPPDATA 'Packages\Claude_*\LocalCache\Roaming\Claude\config.json') -ErrorAction SilentlyContinue
    Get-ChildItem -Path (Join-Path $env:APPDATA 'Claude\config.json') -ErrorAction SilentlyContinue
)
$withCookie = -not $CliOnly -and $desktop.Count -gt 0

# --- soubory ---

function Install-File {
    param([string]$From, [string]$To)
    if (Test-Path -LiteralPath $To) {
        if ((Get-FileHash -LiteralPath $From).Hash -eq (Get-FileHash -LiteralPath $To).Hash) { return }
        New-Item -ItemType Directory -Force -Path $backup | Out-Null
        $name = "$((Split-Path (Split-Path $To) -Leaf).TrimStart('.'))-$(Split-Path $To -Leaf)"
        Copy-Item -LiteralPath $To -Destination (Join-Path $backup $name) -Force
    }
    Copy-Item -LiteralPath $From -Destination $To -Force
    Write-Host "  $To"
}

New-Item -ItemType Directory -Force -Path $dir | Out-Null
Stop-Tray $tray

Write-Host "Soubory ($(if ($withCookie) { 'desktopová aplikace + CLI' } else { 'jen CLI' })):"
foreach ($f in $CoreFiles) { Install-File (Join-Path $src $f) (Join-Path $dir $f) }
Install-File (Join-Path $PSScriptRoot 'README.md') (Join-Path $dir $ReadmeName)
foreach ($f in $CookieFiles) {
    if ($withCookie) { Install-File (Join-Path $src $f) (Join-Path $dir $f) }
    elseif ($CliOnly) { Remove-Item -LiteralPath (Join-Path $dir $f) -ErrorAction SilentlyContinue }
}

# --- další účty ---

foreach ($a in $accounts) {
    New-Item -ItemType Directory -Force -Path (Join-Path $env:USERPROFILE ".$a"), $BinDir | Out-Null
    $cmd = Join-Path $BinDir "$a.cmd"
    if (Test-Path -LiteralPath $cmd) { Write-Host "Příkaz $cmd už existuje, nechávám ho být." }
    else { Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'templates\claude-account.cmd') -Destination $cmd; Write-Host "Nový příkaz: $cmd" }
}

# --- statusline všech účtů ---

if (-not $NoStatusLine) {
    $targets = @(Get-AccountDirs $dir) + @($accounts | ForEach-Object { Join-Path $env:USERPROFILE ".$_" }) | Select-Object -Unique
    foreach ($d in $targets) {
        $label = Split-Path $d -Leaf
        $sl = Join-Path $d 'statusline.js'
        if ((Test-Path -LiteralPath $sl) -and -not (Test-OurStatusLine $sl)) {
            Write-Warning "${label}: statusline.js tam už je a není náš, nechávám ho být. Účet v okně nebude mít data ze statusline."
            continue
        }
        Install-File (Join-Path $src 'statusline.js') $sl
        $r = & $node (Join-Path $PSScriptRoot 'scripts\statusline-setting.js') add $d
        switch ($r) {
            'set' { Write-Host "Statusline zapnutá: $label" }
            'already' { }
            'foreign' { Write-Warning "${label}: v settings.json je jiná statusline, nechávám ji být. Účet v okně nebude mít data ze statusline." }
            default { Write-Warning "${label}: settings.json nejde přečíst, statusline jsem nezapnul." }
        }
    }
}

# --- spouštění po přihlášení ---

$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$trayArgs = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$tray`""
if (-not $NoAutostart -and -not (Find-TrayShortcut $StartupDir $tray)) {
    $lnk = Join-Path $StartupDir 'Claude usage.lnk'
    $s = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
    $s.TargetPath = $psExe
    $s.Arguments = $trayArgs
    $s.WorkingDirectory = $dir
    $s.WindowStyle = 7
    $s.Save()
    Write-Host "Spouštění po přihlášení: $lnk"
}

if (-not $NoStart) { Start-Process $psExe -WindowStyle Hidden -ArgumentList $trayArgs }

# --- co zbývá udělat ručně ---

Write-Host ''
Write-Host 'Hotovo.' -ForegroundColor Green
$status = Join-Path $dir 'usage-cookie-status.json'
if ($withCookie -and -not (Test-Path -LiteralPath $status)) {
    Write-Host "Zbývá načíst cookie: úplně zavři aplikaci Claude a spusť $(Join-Path $dir 'grab-cookie.cmd')"
    if ([int]($nodeVersion -split '\.')[0] -lt 22) { Write-Warning "K tomu je potřeba Node 22 nebo novější, máš $nodeVersion." }
}
if ($accounts.Count) {
    Write-Host "Další účty: spusť $($accounts -join ', ') a přihlas se; v okně se ukážou samy."
    if (($env:Path -split ';' | ForEach-Object { $_.TrimEnd('\') }) -notcontains $BinDir.TrimEnd('\')) {
        Write-Warning "$BinDir není v PATH. Přidej ho tam, jinak příkazy spustíš jen celou cestou."
    }
}
