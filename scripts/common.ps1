# Společné funkce pro install.ps1 a uninstall.ps1 (načítá se tečkou).

# Soubory nástroje. Core stačí pro CLI-only, Cookie přidává dotazy na claude.ai.
$CoreFiles = @('usage-tray.ps1', 'usage-tray.config.example.json')
$CookieFiles = @('usage-lib.js', 'usage-poller.js', 'usage-cookie-grab.js', 'usage-cred.ps1', 'grab-cookie.cmd')
$ReadmeName = 'README-claude-usage-tray.md'
$CredTarget = 'claude-usage-tray/claude.ai-cookie'

# Podle tohohle textu se pozná naše statusline.js od cizí stejného jména.
$StatusLineMarker = 'usage-statusline-cache.json'

function Find-Node {
    $cands = @()
    if ($env:NVM_SYMLINK) { $cands += Join-Path $env:NVM_SYMLINK 'node.exe' }
    $cands += Join-Path $env:SystemDrive 'nvm4w\nodejs\node.exe'
    foreach ($c in $cands) { if (Test-Path -LiteralPath $c) { return $c } }
    $cmd = Get-Command node.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    return $null
}

# Složky účtů: hlavní ~/.claude a další ~/.claude<něco>, kde už Claude Code běžel.
function Get-AccountDirs {
    param([string]$MainDir)
    $MainDir
    Get-ChildItem -LiteralPath (Split-Path $MainDir) -Directory -Filter '.claude*' -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -ne '.claude' -and (Test-Path -LiteralPath (Join-Path $_.FullName '.claude.json')) } |
        ForEach-Object { $_.FullName }
}

function Test-OurStatusLine {
    param([string]$Path)
    return ((Test-Path -LiteralPath $Path) -and [System.IO.File]::ReadAllText($Path).Contains($StatusLineMarker))
}

# Ukončí běžící tray spuštěný z daného souboru (jiné kopie nechá být).
function Stop-Tray {
    param([string]$TrayPath)
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.CommandLine -and $_.CommandLine.IndexOf($TrayPath, [StringComparison]::OrdinalIgnoreCase) -ge 0 } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}

# Zástupce v "Po spuštění", který spouští náš tray (ať se jmenuje jakkoli), nebo $null.
function Find-TrayShortcut {
    param([string]$StartupDir, [string]$TrayPath)
    $shell = New-Object -ComObject WScript.Shell
    foreach ($l in Get-ChildItem -LiteralPath $StartupDir -Filter '*.lnk' -ErrorAction SilentlyContinue) {
        if ($shell.CreateShortcut($l.FullName).Arguments.IndexOf($TrayPath, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $l.FullName }
    }
    return $null
}
