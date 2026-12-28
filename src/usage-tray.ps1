# usage-tray.ps1 - tray ikona s přehledem využití limitů Claude (5h + týden).
#
# Zdroje dat (tray sám cookie nikdy nevidí, jen čte soubory):
#   - usage-cache.json: plní usage-poller.js dotazem na claude.ai přes cookie
#     z desktopové aplikace; použije se vždy, když poslední dotaz prošel,
#   - když neprošel, to nejčerstvější z: poslední známá data z claude.ai,
#     usage-statusline-cache.json (plní statusline.js z CLI sezení) a
#     plan-usage-history.json (záloha desktopové aplikace).
# Pod dělicími linkami okno ukazuje další účty (složky ~/.claude1, ~/.claude-prace...,
# viz Get-ExtraAccounts) - jen z jejich statusline cache; ikona se řídí hlavním účtem.
#
# Nastavení pro konkrétní PC je v usage-tray.config.json vedle skriptu (nepovinné,
# vzor usage-tray.config.example.json). Do kódu nic specifického pro PC nepatří.
#
# Obnova: při každém novém najetí myší na ikonu (okno se ukáže až s čerstvými
# daty), pak každých HoverRefreshSec, dokud je okno vidět, a záložně každých
# FallbackSec. Během načítání se na ikoně točí spinner (po dobu běhu polleru).
# Když claude.ai dotazy blokuje (Cloudflare), API se BlockPauseSec neptáme.
#
# Tooltip je VLASTNÍ kreslené okno (ne systémový NotifyIcon.Text): monospace font
# => sloupce (čísla, "do", časy) sedí pixelově přesně, a procenta jsou obarvená
# přímo (bez emoji).
#
# KÓDOVÁNÍ: soubor musí zůstat v UTF-8 *s BOM*. Windows PowerShell 5.1 čte .ps1
# bez BOM jako ANSI (u nás Windows-1250), což by diakritiku rozsypalo.
#
# Spuštění: powershell -ExecutionPolicy Bypass -WindowStyle Hidden -File usage-tray.ps1
# Náhled:   powershell -ExecutionPolicy Bypass -File usage-tray.ps1 -Snapshot okno.png
#           (vykreslí okno do PNG, vypíše jeho text a stav ikony a skončí; bez ikony a bez dotazu)

param([string]$Snapshot)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Jen jedna ikona: druhá by zdvojila dotazy na claude.ai a přivolala blokaci.
if (-not $Snapshot) {
    $first = $false
    $script:Mutex = New-Object System.Threading.Mutex($true, 'claude-usage-tray', [ref]$first)
    if (-not $first) { exit }
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace Native {
  public static class Win {
    [DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr hIcon);

    [StructLayout(LayoutKind.Sequential)] struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] struct NOTIFYICONIDENTIFIER {
      public uint cbSize; public IntPtr hWnd; public uint uID; public Guid guidItem;
    }
    [DllImport("shell32.dll")] static extern int Shell_NotifyIconGetRect(ref NOTIFYICONIDENTIFIER nid, out RECT r);

    // Obdelnik tray ikony v obrazovkovych pixelech {L,T,R,B}, nebo prazdne pole.
    public static int[] IconRect(IntPtr hwnd, int id) {
      var nid = new NOTIFYICONIDENTIFIER();
      nid.cbSize = (uint)Marshal.SizeOf(typeof(NOTIFYICONIDENTIFIER));
      nid.hWnd = hwnd; nid.uID = (uint)id;
      RECT r;
      if (Shell_NotifyIconGetRect(ref nid, out r) == 0) return new int[] { r.Left, r.Top, r.Right, r.Bottom };
      return new int[0];
    }

    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    // Vyzdvihne okno na vrchol topmost pásma (nad shell flyout), bez aktivace.
    public static void TopFront(IntPtr h) {
      SetWindowPos(h, new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010 | 0x0040); // NOSIZE|NOMOVE|NOACTIVATE|SHOWWINDOW
    }
  }
}
'@

# Okno tooltipu: bez rámečku, topmost, neaktivuje se (nekrade fokus) a nechodí
# do Alt+Tabu. Vlastní kreslení v Paint handleru.
Add-Type -WarningAction SilentlyContinue -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System.Windows.Forms;
public class TipForm : Form {
  public TipForm() { this.DoubleBuffered = true; }   // proti problikávání kreslení
  protected override bool ShowWithoutActivation { get { return true; } }
  protected override CreateParams CreateParams {
    get {
      CreateParams cp = base.CreateParams;
      cp.ExStyle |= 0x08000000; // WS_EX_NOACTIVATE
      cp.ExStyle |= 0x00000080; // WS_EX_TOOLWINDOW
      return cp;
    }
  }
}
'@

# --- konfigurace -----------------------------------------------------------

function Get-Field {
    param($Object, [string]$Name)
    if ($Object -isnot [psobject]) { return $null }
    $p = $Object.PSObject.Properties[$Name]
    if ($p) { return $p.Value }
    return $null
}

# Nepovinné nastavení pro tohle PC. Chybný soubor se ignoruje a okno to řekne.
$script:Config = $null
$script:ConfigError = ''
$configPath = Join-Path $PSScriptRoot 'usage-tray.config.json'
if (Test-Path -LiteralPath $configPath) {
    try { $script:Config = [System.IO.File]::ReadAllText($configPath) | ConvertFrom-Json }
    catch { $script:ConfigError = 'chyba v usage-tray.config.json' }
}

# Počet sekund z nastavení; když chybí nebo je mimo $Min až den, výchozí hodnota.
function Get-ConfigSec {
    param([string]$Name, [int]$Default, [int]$Min)
    $v = Get-Field $script:Config $Name
    if ($v -is [int] -and $v -ge $Min -and $v -le 86400) { return $v }
    return $Default
}

# Záloha desktopové aplikace. Datová složka podle verze aplikace (stejné pořadí
# jako claudeDataDirs v usage-lib.js): novější %LOCALAPPDATA%\Claude-Data\claude_*,
# starší MSIX balíčková cesta (fyzická, na rozdíl od přesměrovaného %APPDATA%\Claude),
# nakonec %APPDATA%\Claude.
function Resolve-PlanHistory {
    $cands = @(
        foreach ($d in Get-ChildItem -LiteralPath (Join-Path $env:LOCALAPPDATA 'Claude-Data') -Directory -Filter 'claude_*' -ErrorAction SilentlyContinue) {
            Join-Path $d.FullName 'plan-usage-history.json'
        }
        foreach ($d in Get-ChildItem -LiteralPath (Join-Path $env:LOCALAPPDATA 'Packages') -Directory -Filter 'Claude_*' -ErrorAction SilentlyContinue) {
            Join-Path $d.FullName 'LocalCache\Roaming\Claude\plan-usage-history.json'
        }
    )
    foreach ($f in $cands) { if (Test-Path -LiteralPath $f) { return $f } }
    return Join-Path $env:APPDATA 'Claude\plan-usage-history.json'
}

# Skripty a jejich data leží vedle sebe (po instalaci ~/.claude, při vývoji src/);
# statusline hlavního účtu zapisuje vždy do ~/.claude.
$script:Dir = $PSScriptRoot
$script:CachePath = Join-Path $script:Dir 'usage-cache.json'
$script:StatusLineCachePath = Join-Path $env:USERPROFILE '.claude\usage-statusline-cache.json'
$script:StatusPath = Join-Path $script:Dir 'usage-cookie-status.json'
$script:PollScript = Join-Path $script:Dir 'usage-poller.js'
$script:GrabCmd = Join-Path $script:Dir 'grab-cookie.cmd'
$script:PlanHistoryPath = Resolve-PlanHistory

# Node: nvm-windows drží aktuální verzi v pevné cestě, jinak PATH.
$script:NodeExe = 'node.exe'
foreach ($n in @(
        $(if ($env:NVM_SYMLINK) { Join-Path $env:NVM_SYMLINK 'node.exe' }),
        (Join-Path $env:SystemDrive 'nvm4w\nodejs\node.exe'))) {
    if ($n -and (Test-Path -LiteralPath $n)) { $script:NodeExe = $n; break }
}

$script:FallbackSec = Get-ConfigSec 'backgroundRefreshSec' 900 60   # záložní refresh (15 min), když se nehoveruje
$script:StaleAfter = [Math]::Max(900, $script:FallbackSec)          # s; starší data = neaktuální (šedá ikona)
$script:HoverRefreshSec = Get-ConfigSec 'hoverRefreshSec' 10 5      # dokud visíš nad ikonou, obnova každých N s (od najetí)
$script:BlockPauseSec = 900     # po blokaci od claude.ai (Cloudflare) se tak dlouho neptáme API

$script:Days = @('ne', 'po', 'út', 'st', 'čt', 'pá', 'so')
$script:LabelFive = '5 h:'
$script:LabelSeven = 'Týden:'
$script:HeaderPrefix = 'Claude usage: '   # za dvojtečkou jméno účtu z jeho profilu
$script:Acc1Json = Join-Path $env:USERPROFILE '.claude.json'   # profil hlavního účtu (claude)

# Další účty (CLAUDE_CONFIG_DIR=~/.claude1 apod.). Nejsou přihlášené v desktopové
# aplikaci, takže jediný zdroj je jejich statusline (vlastní kopie statusline.js ve
# složce účtu zapisuje cache vedle sebe). Bez nastavení se najdou samy: každá složka
# ~/.claude<něco>, ve které má Claude Code svůj .claude.json, seřazené podle názvu.
# "accounts" v nastavení určí přesný seznam, pořadí a případně pevný nadpis; [] = žádné.
# Volá se při každém překreslení, takže nový účet se ukáže bez restartu.
function Get-ExtraAccounts {
    $listed = if ($script:Config -is [psobject]) { $script:Config.PSObject.Properties['accounts'] }
    $found = if ($listed) {
        foreach ($a in @($listed.Value)) {
            $dir = [string](Get-Field $a 'dir')
            if (-not $dir) { continue }
            if (-not [System.IO.Path]::IsPathRooted($dir)) { $dir = Join-Path $env:USERPROFILE $dir }
            if (Test-Path -LiteralPath $dir) { @{ Dir = $dir; Name = Get-Field $a 'name' } }
        }
    }
    else {
        Get-ChildItem -LiteralPath $env:USERPROFILE -Directory -Filter '.claude*' -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -ne '.claude' -and (Test-Path -LiteralPath (Join-Path $_.FullName '.claude.json')) } |
            Sort-Object { [regex]::Replace($_.Name, '\d+', { $args[0].Value.PadLeft(6, '0') }) } |
            ForEach-Object { @{ Dir = $_.FullName; Name = $null } }
    }
    foreach ($a in $found) {
        @{
            Cmd       = (Split-Path $a.Dir -Leaf).TrimStart('.')   # záložní nadpis, když jméno z profilu nejde zjistit
            Name      = $a.Name
            CachePath = Join-Path $a.Dir 'usage-statusline-cache.json'
            Json      = Join-Path $a.Dir '.claude.json'
        }
    }
}

# Barvy podle úrovně (index z Get-Level: 0 = <50 %, 1 = 50-79 %, 2 = >=80 %).
# Ikona: živé barvy na průhledném pozadí lišty.
$script:IconColors = @(
    [System.Drawing.Color]::FromArgb(76, 175, 80),
    [System.Drawing.Color]::FromArgb(255, 179, 0),
    [System.Drawing.Color]::FromArgb(229, 57, 53))
$script:ColGrey = [System.Drawing.Color]::FromArgb(140, 140, 140)
$script:ColSpin = [System.Drawing.Color]::FromArgb(120, 160, 220)

# Tooltip: podle světlého/tmavého režimu Windows (kvůli čitelnosti čísel).
$dark = $false
try {
    $dark = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0
}
catch { }
if ($dark) {
    $script:TipBg = [System.Drawing.Color]::FromArgb(43, 43, 43)
    $script:TipFg = [System.Drawing.Color]::FromArgb(240, 240, 240)
    $script:TipBorder = [System.Drawing.Color]::FromArgb(90, 90, 90)
    $script:TipDim = [System.Drawing.Color]::FromArgb(168, 168, 168)   # časy resetu i poznámky = #a8a8a8, jako ve statusline (xterm 248)
    $script:NumColors = @(
        [System.Drawing.Color]::FromArgb(87, 200, 92),
        [System.Drawing.Color]::FromArgb(255, 190, 40),
        [System.Drawing.Color]::FromArgb(240, 90, 85))
    $script:TipWarn = $script:NumColors[2]   # odhad "(100 % …)" před resetem: červeně jako >= 80 %
}
else {
    $script:TipBg = [System.Drawing.Color]::FromArgb(255, 255, 240)
    $script:TipFg = [System.Drawing.Color]::FromArgb(30, 30, 30)
    $script:TipBorder = [System.Drawing.Color]::FromArgb(118, 118, 118)
    $script:TipDim = [System.Drawing.Color]::FromArgb(110, 110, 110)   # tmavší - světlá šedá by na světlém pozadí nebyla čitelná
    $script:NumColors = @(
        [System.Drawing.Color]::FromArgb(30, 120, 40),
        [System.Drawing.Color]::FromArgb(180, 120, 0),
        [System.Drawing.Color]::FromArgb(200, 40, 40))
    $script:TipWarn = $script:NumColors[2]   # odhad "(100 % …)" před resetem: červeně jako >= 80 %
}

# --- stav ------------------------------------------------------------------

$script:IconHandle = [IntPtr]::Zero
$script:IconOwned = $false      # patří aktuální HICON nám (ne sdílený snímek spinneru)?
$script:IconKey = ''            # co je na ikoně nakreslené (aby se zbytečně nepřekreslovala)
$script:Refreshing = $false
$script:ShowAfterRefresh = $false
$script:SpinIdx = 0
$script:PollProc = $null        # běžící poller; refresh končí jeho doběhnutím
$script:GrabProc = $null        # běžící odběr cookie
$script:JsonCache = @{}         # cesta -> @{ Stamp; Doc }
$script:AccountCache = @{}      # cesta k .claude.json -> @{ Stamp; Name; Tier }
$script:HotRect = $null         # obdélník ikony (nebo náhrada u kurzoru) pro skrývání
$script:PopupLines = @()

# --- data ------------------------------------------------------------------

# JSON soubor jako objekt, nebo $null. Parsuje jen při změně souboru (čas zápisu
# + velikost), jinak vrátí minule načtený objekt - obnova běží každých pár sekund.
function Read-JsonFile {
    param([string]$Path)
    try {
        $fi = [System.IO.FileInfo]::new($Path)
        if (-not $fi.Exists) { return $null }
        $stamp = "$($fi.LastWriteTimeUtc.Ticks)|$($fi.Length)"
        $hit = $script:JsonCache[$Path]
        if ($hit -and $hit.Stamp -eq $stamp) { return $hit.Doc }
        $text = [System.IO.File]::ReadAllText($Path)
        $doc = if ([string]::IsNullOrWhiteSpace($text)) { $null } else { $text | ConvertFrom-Json }
        $script:JsonCache[$Path] = @{ Stamp = $stamp; Doc = $doc }
        return $doc
    }
    catch { return $null }   # rozepsaný/poškozený soubor - zkusí se příště znovu
}

function Now-Unix { return [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() }

# Hodnota prvního textového klíče $Key v JSONu (bez parsování celého souboru), jinak ''.
function Get-JsonString {
    param([string]$Text, [string]$Key)
    $m = [regex]::Match($Text, '"' + $Key + '"\s*:\s*"((?:[^"\\]|\\.)*)"')
    if (-not $m.Success) { return '' }
    return [regex]::Unescape($m.Groups[1].Value).Trim()   # JSON escapy (\uXXXX, \")
}

# Úroveň limitů účtu (oauthAccount.userRateLimitTier) jako krátký popisek:
# default_claude_max_5x -> "Max 5×", default_raven (týmové standardní místo) -> "Standard".
# Neznámou hodnotu ukáže bez předpony "default_", podtržítka jako mezery.
function Format-Tier {
    param([string]$Tier)
    if (-not $Tier) { return '' }
    $t = $Tier -replace '^default_', ''
    if ($t -match '^(?:claude_)?max_(\d+)x$') { return 'Max ' + $Matches[1] + '×' }
    if ($t -eq 'raven') { return 'Standard' }
    return $t -replace '_', ' '
}

# Jméno účtu a úroveň jeho limitů z profilu, který si Claude Code ukládá do
# .claude.json (oauthAccount.fullName, jinak displayName; userRateLimitTier).
# Vrací @{ Name; Tier }. Soubor je velký a často se mění, proto se hodnoty jen
# vytáhnou regexem a drží se, dokud se soubor nezmění. Co v souboru chybí nebo
# nejde přečíst, zůstane z minula; jméno jinak $Fallback, úroveň jinak ''.
function Get-AccountInfo {
    param([string]$Path, [string]$Fallback)
    $hit = $script:AccountCache[$Path]
    try {
        $fi = [System.IO.FileInfo]::new($Path)
        if ($fi.Exists) {
            $stamp = "$($fi.LastWriteTimeUtc.Ticks)|$($fi.Length)"
            if ($hit -and $hit.Stamp -eq $stamp) { return $hit }
            $text = [System.IO.File]::ReadAllText($Path)
            $name = Get-JsonString $text 'fullName'
            if (-not $name) { $name = Get-JsonString $text 'displayName' }
            $tier = Format-Tier (Get-JsonString $text 'userRateLimitTier')
            if (-not $name) { $name = $(if ($hit) { $hit.Name } else { $Fallback }) }
            if (-not $tier -and $hit) { $tier = $hit.Tier }
            $info = @{ Stamp = $stamp; Name = $name; Tier = $tier }
            $script:AccountCache[$Path] = $info
            return $info
        }
    }
    catch { }   # soubor se zrovna přepisuje - zkusí se příště
    if ($hit) { return $hit }
    return @{ Name = $Fallback; Tier = '' }
}

function Test-HasPoller { return (Test-Path -LiteralPath $script:PollScript) }

# Pauza po blokaci: když poslední dotaz claude.ai odmítl (Cloudflare challenge),
# neptáme se API BlockPauseSec. Vrací unix čas konce pauzy, nebo 0 (pauza není).
function Get-PauseUntil {
    $st = Read-JsonFile $script:StatusPath
    if ((Get-Field $st 'reason') -ne 'blocked') { return 0 }
    $until = [int64](Get-Field $st 'at') + $script:BlockPauseSec
    if ($until -gt (Now-Unix)) { return $until }
    return 0
}

# Záloha z desktopové aplikace (nejnovější vzorek). Vrací @{ Five; Seven; UpdatedAt } nebo $null.
function Read-PlanHistory {
    $best = $null; $bestT = -1.0
    foreach ($s in @(Get-Field (Read-JsonFile $script:PlanHistoryPath) 'samples')) {
        $t = Get-Field $s 't'
        if ($null -ne $t -and [double]$t -gt $bestT) { $bestT = [double]$t; $best = $s }
    }
    $u = Get-Field $best 'u'
    $fh = Get-Field $u 'fh'; $sd = Get-Field $u 'sd'
    if ($null -eq $fh -and $null -eq $sd) { return $null }
    return @{
        Five      = $(if ($null -ne $fh) { [double]$fh })
        Seven     = $(if ($null -ne $sd) { [double]$sd })
        UpdatedAt = [int64][Math]::Floor($bestT / 1000)   # 't' je v milisekundách
    }
}

# Živá cache (poller nebo statusline, stejný formát).
# Vrací @{ Five; Seven; FiveReset; SevenReset; UpdatedAt } nebo $null.
function Read-Cache {
    param([string]$Path)
    $doc = Read-JsonFile $Path
    $five = Get-Field $doc 'five_hour'
    $seven = Get-Field $doc 'seven_day'
    if ($null -eq $five -and $null -eq $seven) { return $null }
    $updated = Get-Field $doc 'updated_at'
    return @{
        Five       = Get-Field $five 'used_percentage'
        Seven      = Get-Field $seven 'used_percentage'
        FiveReset  = Get-Field $five 'resets_at'
        SevenReset = Get-Field $seven 'resets_at'
        UpdatedAt  = $(if ($null -ne $updated) { [int64]$updated } else { 0 })
    }
}

# Poslední dotaz polleru prošel => cookie z desktopové aplikace je k dispozici.
function Test-CookieOk { return [bool](Get-Field (Read-JsonFile $script:StatusPath) 'ok') }

# Vybere zdroj (viz hlavička souboru).
# Vrací @{ Five; Seven; FiveReset; SevenReset; FiveOver; SevenOver; UpdatedAt; Source } nebo $null.
function Get-Usage {
    $cookie = Read-Cache $script:CachePath
    $sl = Read-Cache $script:StatusLineCachePath
    $primary = $null; $src = ''
    if ($null -ne $cookie -and (Test-CookieOk)) { $primary = $cookie; $src = 'cookie' }
    else {
        foreach ($c in @(@{ D = $cookie; S = 'cookie' }, @{ D = $sl; S = 'statusline' }, @{ D = (Read-PlanHistory); S = 'plan' })) {
            if ($null -ne $c.D -and ($null -eq $primary -or $c.D.UpdatedAt -gt $primary.UpdatedAt)) {
                $primary = $c.D; $src = $c.S
            }
        }
        if ($null -eq $primary) { return $null }
    }

    # Časy resetu jen ze stejného zdroje jako procenta: jiný zdroj už může mluvit o
    # dalším okně a z dvojice by vyšel nesmysl. Jen záloha aplikace časy vůbec nemá,
    # tam se doplní z cache.
    $resets = if ($src -eq 'plan') { @($cookie, $sl) } else { @(, $primary) }
    return @{
        Five = $primary.Five; Seven = $primary.Seven
        FiveReset = Get-FutureReset $resets 'FiveReset'
        SevenReset = Get-FutureReset $resets 'SevenReset'
        FiveOver = Test-WindowOver $primary 'FiveReset'
        SevenOver = Test-WindowOver $primary 'SevenReset'
        UpdatedAt = $primary.UpdatedAt; Source = $src
    }
}

# Skončilo období, ze kterého procenta jsou? Limit se od té doby obnovil, takže
# procenta už neplatí a nová zatím neznáme.
function Test-WindowOver {
    param($U, [string]$Key)
    return ($null -ne $U[$Key] -and [int64]$U[$Key] -le (Now-Unix))
}

# První dosud neprošlý čas resetu $Key z daných cache, jinak $null.
function Get-FutureReset {
    param([array]$Usages, [string]$Key)
    $now = Now-Unix
    foreach ($u in $Usages) {
        if ($null -ne $u -and $null -ne $u[$Key] -and [int64]$u[$Key] -gt $now) { return [int64]$u[$Key] }
    }
    return $null
}

# --- obsah tooltipu --------------------------------------------------------

function Format-Reset {
    param($ResetsAt)
    if ($null -eq $ResetsAt) { return '' }
    try { $t = [DateTimeOffset]::FromUnixTimeSeconds([int64]$ResetsAt).ToLocalTime().DateTime }
    catch { return '' }
    $hm = $t.ToString('HH:mm')
    if ($t.Date -eq [DateTime]::Today) { return $hm }
    return "$($script:Days[[int]$t.DayOfWeek]) $hm"
}

# Čas s předložkou: "ve 12:51", "v 09:30", "v pá 14:00", "ve st 08:00".
function Format-At {
    param([int64]$Ts)
    $txt = Format-Reset $Ts
    if (-not $txt) { return '' }
    $t = [DateTimeOffset]::FromUnixTimeSeconds($Ts).ToLocalTime().DateTime
    $ve = if ($t.Date -ne [DateTime]::Today) { @(3, 4) -contains [int]$t.DayOfWeek }   # ve středu, ve čtvrtek
    else { @(2, 3, 4, 12, 13, 14, 20, 21, 22, 23) -contains $t.Hour }                  # ve dvě, ve dvanáct...
    return $(if ($ve) { 've ' } else { 'v ' }) + $txt
}

# Kdy limit dojde: při dosavadní průměrné rychlosti od začátku okna (reset - délka
# okna) k času měření $At dosáhne 100 %. Vrací "100 % ve 12:51" jen tehdy, když to
# nastane před resetem a ještě to neproběhlo, jinak ''. Prvních 5 % délky okna se
# nepočítá (pár minut dat by dávalo nesmyslné odhady). Stejně počítá statusline.js.
function Format-Exhaust {
    param($Pct, $ResetsAt, [int64]$At, [int64]$WinLen)
    if ($null -eq $Pct -or $null -eq $ResetsAt -or $At -le 0) { return '' }
    $p = [double]$Pct
    if ($p -le 0 -or $p -ge 100) { return '' }
    $start = [int64]$ResetsAt - $WinLen
    $elapsed = $At - $start
    if ($elapsed -lt $WinLen * 0.05 -or $elapsed -gt $WinLen) { return '' }
    $full = $start + [int64][Math]::Floor($elapsed * 100 / $p)
    if ($full -ge [int64]$ResetsAt -or $full -le (Now-Unix)) { return '' }
    return '100 % ' + (Format-At $full)
}

function Format-Age {
    param([int64]$Seconds)
    if ($Seconds -lt 3600) { return "neaktuální ($([int][Math]::Round($Seconds / 60)) min)" }
    if ($Seconds -lt 86400) { return "neaktuální ($([int][Math]::Floor($Seconds / 3600)) h)" }
    return "neaktuální ($([int][Math]::Floor($Seconds / 86400)) d)"
}

# Proč cookie zdroj nejede ('' = jede, nebo poller není nainstalovaný / ještě neběžel).
function Get-PollerIssue {
    if (-not (Test-HasPoller)) { return '' }
    $st = Read-JsonFile $script:StatusPath
    if ($null -eq $st -or (Get-Field $st 'ok')) { return '' }
    switch (Get-Field $st 'reason') {
        'auth' { return 'cookie vypršela' }
        'no-cookie' { return 'chybí cookie' }
        'http' { return 'API nedostupné' }
        'blocked' { return 'claude.ai blokuje dotazy' }
        default { return 'cookie nedostupná' }
    }
}

# Úroveň procent: 0 = <50 %, 1 = 50-79 %, 2 = >=80 % (index do IconColors/NumColors).
function Get-Level {
    param([double]$Percent)
    if ($Percent -ge 80) { return 2 }
    if ($Percent -ge 50) { return 1 }
    return 0
}

# Řádek tooltipu = pole segmentů @{ Text; Color }. Monospace font zajistí, že
# stejný počet znaků => stejná pozice, takže sloupce ("%", "do", čas) sedí pod sebou.
function New-Line { param([array]$Segments) return @{ Segments = $Segments; Rule = $false } }
function New-Seg { param([string]$Text, $Color) return @{ Text = $Text; Color = $Color } }
function New-DimLine { param([string]$Text) return New-Line @((New-Seg $Text $script:TipDim)) }
# Hlavička účtu: jméno, za ním šedě úroveň limitů (stejně jako časy "do").
function New-Header {
    param([string]$Text, [string]$Tier)
    $segs = @((New-Seg $Text $script:TipFg))
    if ($Tier) { $segs += New-Seg (' (' + $Tier + ')') $script:TipDim }
    return New-Line $segs
}
function New-Rule { return @{ Segments = @(); Rule = $true } }   # dělicí linka mezi účty

# Jsou o účtu vůbec nějaká data?
function Test-HasData {
    param($U)
    return ($null -ne $U -and ($null -ne $U.Five -or $null -ne $U.Seven))
}

# Platná procenta účtu (0-2 hodnoty), bez limitů, jejichž období už skončilo.
function Get-Pcts {
    param($U)
    if (-not $U) { return }
    if ($null -ne $U.Five -and -not $U.FiveOver) { [double]$U.Five }
    if ($null -ne $U.Seven -and -not $U.SevenOver) { [double]$U.Seven }
}

# Text "neaktuální (…)", když jsou data starší než StaleAfter, jinak ''.
function Get-AgeText {
    param($U)
    if ($U.UpdatedAt -le 0) { return '' }
    $age = (Now-Unix) - $U.UpdatedAt
    if ($age -gt $script:StaleAfter) { return Format-Age $age }
    return ''
}

# Řádky "5 h:" a "Týden:" jednoho účtu. NumW = šířka čísla a ResetW = šířka
# " do <čas>" společné pro všechny účty v okně, aby "%", "do" i odhad "(100 % …)"
# seděly pod sebou i přes dělicí linku.
function Get-UsageLines {
    param($U, [int]$NumW, [int]$ResetW)
    $labelW = [Math]::Max($script:LabelFive.Length, $script:LabelSeven.Length)
    foreach ($w in @(
            @{ Label = $script:LabelFive; Pct = $U.Five; Reset = $U.FiveReset; Over = $U.FiveOver; Len = 5 * 3600 },
            @{ Label = $script:LabelSeven; Pct = $U.Seven; Reset = $U.SevenReset; Over = $U.SevenOver; Len = 7 * 86400 })) {
        if ($null -eq $w.Pct) { continue }
        $label = New-Seg ($w.Label.PadRight($labelW) + ' ') $script:TipFg
        if ($w.Over) { New-Line @($label, (New-Seg 'obnoveno' $script:TipDim)); continue }
        $segs = @(
            $label,
            (New-Seg (([string][Math]::Round([double]$w.Pct)).PadLeft($NumW) + ' %') $script:NumColors[(Get-Level $w.Pct)])
        )
        $reset = Format-Reset $w.Reset
        if ($reset) {
            # čas resetu šedě, stejně jako poznámky; za ním červeně varování,
            # že limit při dosavadní rychlosti dojde ještě před resetem
            $t = ' do ' + $reset
            $full = Format-Exhaust $w.Pct $w.Reset $U.UpdatedAt $w.Len
            if ($full) {
                $segs += New-Seg ($t.PadRight($ResetW)) $script:TipDim
                $segs += New-Seg (' (' + $full + ')') $script:TipWarn
            }
            else { $segs += New-Seg $t $script:TipDim }
        }
        New-Line $segs
    }
}

# Šířka " do <čas resetu>" - nejdelší přes všechny zobrazené limity všech účtů.
function Get-ResetWidth {
    param([array]$Usages)
    $w = 0
    foreach ($x in $Usages) {
        if ($null -eq $x) { continue }
        foreach ($k in @(@($x.Five, $x.FiveReset), @($x.Seven, $x.SevenReset))) {
            if ($null -eq $k[0]) { continue }
            $t = Format-Reset $k[1]
            if ($t) { $w = [Math]::Max($w, (' do ' + $t).Length) }
        }
    }
    return $w
}

# Další účet ze statusline cache; časy resetu jen dosud neprošlé.
# Vrací @{ Five; Seven; FiveReset; SevenReset; FiveOver; SevenOver; UpdatedAt } nebo $null.
function Get-UsageExtra {
    param($Acc)
    $c = Read-Cache $Acc.CachePath
    if ($null -eq $c) { return $null }
    $c.FiveOver = Test-WindowOver $c 'FiveReset'
    $c.SevenOver = Test-WindowOver $c 'SevenReset'
    foreach ($k in 'FiveReset', 'SevenReset') { $c[$k] = Get-FutureReset @(, $c) $k }
    return $c
}

# Vrací @{ Percent; Color; Lines } - stav ikony (jen hlavní účet) i řádky pro tooltip.
function Get-TrayState {
    $u = Get-Usage
    $pcts = @(Get-Pcts $u)
    $hasData = Test-HasData $u
    $extras = @(
        foreach ($a in @(Get-ExtraAccounts)) {
            $ue = Get-UsageExtra $a
            @{ Acc = $a; U = $ue; Pcts = @(Get-Pcts $ue) }
        }
    )

    # Šířka čísla ve znacích (monospace) společná pro všechny účty.
    $numW = 0
    foreach ($p in @($pcts) + @(foreach ($e in $extras) { $e.Pcts })) { $numW = [Math]::Max($numW, ([string][Math]::Round($p)).Length) }
    $resetW = Get-ResetWidth (@(, $u) + @(foreach ($e in $extras) { , $e.U }))

    $acc1 = Get-AccountInfo $script:Acc1Json 'claude'
    $lines = @((New-Header ($script:HeaderPrefix + $acc1.Name) $acc1.Tier))

    # Šedé poznámky pod hodnotami: proč cookie nejede (a že data jsou ze
    # statusline) a do kdy trvá pauza po blokaci.
    $notes = @()
    if ($script:ConfigError) { $notes += $script:ConfigError }
    $issue = Get-PollerIssue
    if ($issue) { $notes += $(if ($hasData -and $u.Source -eq 'statusline') { "$issue → statusline" } else { $issue }) }
    $until = Get-PauseUntil
    if ($until) { $notes += 'další pokus v ' + (Format-Reset $until) }

    if (-not $hasData) {
        # "zdroj nelze přečíst" = data vůbec nešla načíst, ale zdrojový soubor je
        # (nejspíš změněný formát). Jinak prostě zatím nic není.
        $msg = if ($null -eq $u -and (Test-Path -LiteralPath $script:PlanHistoryPath)) { 'zdroj nelze přečíst' } else { 'zatím žádná data' }
        $notes = @($msg) + $notes
        $peak = 0; $iconColor = $script:ColGrey
    }
    else {
        # Nejvyšší z platných procent -> barva/výseč ikony; zastaralá data -> šedá.
        $peak = if ($pcts.Count) { [int][Math]::Round([Linq.Enumerable]::Max([double[]]$pcts)) } else { 0 }
        $ageText = Get-AgeText $u
        $iconColor = if ($ageText) { $script:ColGrey } else { $script:IconColors[(Get-Level $peak)] }
        foreach ($l in @(Get-UsageLines $u $numW $resetW)) { $lines += $l }
        if ($ageText) { $notes += $ageText }
    }
    foreach ($t in $notes) { $lines += New-DimLine $t }

    # Další účty, každý pod svou dělicí linkou, ve stejném tvaru.
    foreach ($e in $extras) {
        $lines += New-Rule
        $info = Get-AccountInfo $e.Acc.Json $e.Acc.Cmd
        $name = if ($e.Acc.Name) { $e.Acc.Name } else { $info.Name }
        $lines += New-Header ($script:HeaderPrefix + $name) $info.Tier
        if (-not (Test-HasData $e.U)) { $lines += New-DimLine 'zatím žádná data' }
        else {
            foreach ($l in @(Get-UsageLines $e.U $numW $resetW)) { $lines += $l }
            $ageE = Get-AgeText $e.U
            if ($ageE) { $lines += New-DimLine $ageE }
        }
    }

    return @{ Percent = $peak; Color = $iconColor; Lines = $lines }
}

# --- ikona -----------------------------------------------------------------

# Nakreslí 16px kolečko: slabý plný kruh (track) + oblouk. Vrací HICON.
function New-ArcIcon {
    param([System.Drawing.Color]$Color, [int]$PenWidth, [int]$TrackAlpha, [double]$StartAngle, [double]$Sweep)
    $bmp = New-Object System.Drawing.Bitmap -ArgumentList 16, 16
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.Clear([System.Drawing.Color]::Transparent)
        $track = New-Object System.Drawing.Pen -ArgumentList ([System.Drawing.Color]::FromArgb($TrackAlpha, $Color)), $PenWidth
        $g.DrawEllipse($track, 2, 2, 11, 11); $track.Dispose()
        if ($Sweep -gt 0) {
            $arc = New-Object System.Drawing.Pen -ArgumentList $Color, $PenWidth
            $arc.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
            $arc.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
            $g.DrawArc($arc, 2, 2, 11, 11, $StartAngle, $Sweep); $arc.Dispose()
        }
    }
    finally { $g.Dispose() }
    $handle = $bmp.GetHicon(); $bmp.Dispose(); return $handle
}

function New-RingIcon {
    param([int]$Percent, [System.Drawing.Color]$Color)
    $sweep = if ($Percent -gt 0) { [Math]::Max(10, [Math]::Min(360, 3.6 * $Percent)) } else { 0 }
    return New-ArcIcon $Color 3 85 -90 $sweep
}

# Nasadí novou ikonu a uvolní starou (až po nasazení - kvůli platnosti handle).
# -Shared = sdílený snímek spinneru, ten se neuvolňuje.
function Set-Icon {
    param([IntPtr]$Handle, [switch]$Shared)
    $old = $script:IconHandle; $oldOwned = $script:IconOwned
    $script:Notify.Icon = [System.Drawing.Icon]::FromHandle($Handle)
    $script:IconHandle = $Handle; $script:IconOwned = -not $Shared
    if ($oldOwned -and $old -ne [IntPtr]::Zero) { [void][Native.Win]::DestroyIcon($old) }
}

# Překreslí ikonu (barevný prstenec) a je-li tooltip vidět, obnoví i jeho obsah.
function Refresh-Icon {
    $state = Get-TrayState
    $key = "$($state.Percent)|$($state.Color.ToArgb())"
    if ($key -ne $script:IconKey) {
        Set-Icon (New-RingIcon -Percent $state.Percent -Color $state.Color)
        $script:IconKey = $key
    }
    if ($script:Popup.Visible) { Update-PopupContent $state }
}

# Spustí poller (neblokuje, jen odpálí Node). Vrací proces, nebo $null.
function Invoke-Poller {
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo $script:NodeExe, ('"' + $script:PollScript + '"')
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.WorkingDirectory = $script:Dir
        return [System.Diagnostics.Process]::Start($psi)
    }
    catch { return $null }
}

# Zahájí obnovu: spinner + dotaz. Dokončení pozná Spin timer podle doběhnutí polleru
# (ten má vlastní 15s síťový timeout, takže vždy skončí). Bez polleru (CLI-only)
# nebo během pauzy po blokaci jen překreslí z cache; -Force (ruční Obnovit)
# pauzu přeskočí.
function Start-Refresh {
    param([switch]$Force)
    if ($script:Refreshing) { return }
    if (-not (Test-HasPoller) -or (-not $Force -and (Get-PauseUntil))) { Refresh-Icon; return }
    $script:Refreshing = $true
    $script:SpinIdx = 0
    $script:IconKey = ''   # po spinneru prstenec vždy znovu nakreslit
    $script:PollProc = Invoke-Poller
    $script:Spin.Start()
}

# Poller doběhl: prstenec s novými daty a po hover-refreshi okno (jen když kurzor
# pořád visí na ikoně; jinak mezitím odjel a interval se ruší).
function Complete-Refresh {
    $script:Spin.Stop()
    if ($script:PollProc) { $script:PollProc.Dispose(); $script:PollProc = $null }
    $script:Refreshing = $false
    Refresh-Icon
    if ($script:ShowAfterRefresh) {
        $script:ShowAfterRefresh = $false
        if (Test-CursorOnIcon) { Show-Popup } else { $script:HoverRefresh.Stop() }
    }
}

# --- tooltip (vlastní okno) ------------------------------------------------

$script:PadX = 9
$script:PadY = 6
$script:RuleH = 11   # výška řádku s dělicí linkou (linka uprostřed)
$script:MaxSz = New-Object System.Drawing.Size ([int]::MaxValue), ([int]::MaxValue)
$script:TxtFlags = [System.Windows.Forms.TextFormatFlags]::NoPadding `
    -bor [System.Windows.Forms.TextFormatFlags]::NoPrefix `
    -bor [System.Windows.Forms.TextFormatFlags]::SingleLine

function Measure-Text {
    param([string]$Text, $Graphics)
    if ($Graphics) { return [System.Windows.Forms.TextRenderer]::MeasureText($Graphics, $Text, $script:MonoFont, $script:MaxSz, $script:TxtFlags).Width }
    return [System.Windows.Forms.TextRenderer]::MeasureText($Text, $script:MonoFont, $script:MaxSz, $script:TxtFlags).Width
}

# Přepočítá obsah + velikost okna (bez přemístění); je-li vidět, překreslí.
function Update-PopupContent {
    param($State = (Get-TrayState))
    $script:PopupLines = $State.Lines
    $maxw = 0; $h = 0
    foreach ($ln in $State.Lines) {
        if ($ln.Rule) { $h += $script:RuleH; continue }
        $h += $script:MonoFont.Height
        $maxw = [Math]::Max($maxw, (Measure-Text (-join @(foreach ($s in $ln.Segments) { $s.Text }))))
    }
    $script:Popup.ClientSize = New-Object System.Drawing.Size ($maxw + 2 * $script:PadX), ($h + 2 * $script:PadY)
    if ($script:Popup.Visible) { $script:Popup.Invalidate() }
}

# Leží bod v obdélníku {L,T,R,B}? (Pravá/dolní hrana exkluzivní, jako Rectangle.Contains.)
function Test-In {
    param($Pt, $R)
    return ($null -ne $R -and $Pt.X -ge $R[0] -and $Pt.X -lt $R[2] -and $Pt.Y -ge $R[1] -and $Pt.Y -lt $R[3])
}

# Obdélník tray ikony {L,T,R,B} přes Shell_NotifyIconGetRect; HWND a ID NotifyIconu
# jsou privátní pole (reflexe, FieldInfo se zjišťuje jen jednou). Jinak $null.
$bf = [Reflection.BindingFlags]'NonPublic,Instance'
$script:NiWindow = [System.Windows.Forms.NotifyIcon].GetField('window', $bf)
$script:NiId = [System.Windows.Forms.NotifyIcon].GetField('id', $bf)
function Get-IconRect {
    try {
        $r = [Native.Win]::IconRect($script:NiWindow.GetValue($script:Notify).Handle, [int]$script:NiId.GetValue($script:Notify))
        if ($r.Length -eq 4) { return $r }
    }
    catch { }
    return $null
}

# Je kurzor nad tray ikonou? (Když se rect nezjistí, radši ano - okno pak
# případně skryje HideTimer.)
function Test-CursorOnIcon {
    $r = Get-IconRect
    return ((-not $r) -or (Test-In ([System.Windows.Forms.Cursor]::Position) $r))
}

# Ukáže tooltip vycentrovaný vodorovně na ikonu a NAD ní. Když se obdélník ikony
# nepodaří zjistit (nebo nesedí na kurzor kvůli DPI), použije pozici kurzoru.
function Show-Popup {
    Update-PopupContent
    $w = $script:Popup.Width; $h = $script:Popup.Height
    $c = [System.Windows.Forms.Cursor]::Position

    $rect = Get-IconRect
    # Kontrola příčetnosti: kurzor musí ležet (s rezervou 8 px) v obdélníku ikony,
    # jinak souřadnice nesedí (DPI) a radši centrujeme na kurzor.
    if ($rect -and $c.X -ge ($rect[0] - 8) -and $c.X -le ($rect[2] + 8) -and
        $c.Y -ge ($rect[1] - 8) -and $c.Y -le ($rect[3] + 8)) {
        $cx = [int](($rect[0] + $rect[2]) / 2); $top = $rect[1]; $bottom = $rect[3]
        $script:HotRect = $rect
    }
    else {
        $cx = $c.X; $top = $c.Y - 10; $bottom = $c.Y + 10
        $script:HotRect = @(($c.X - 14), ($c.Y - 14), ($c.X + 14), ($c.Y + 14))
    }

    $wa = [System.Windows.Forms.Screen]::FromPoint($c).WorkingArea
    $x = $cx - [int]($w / 2)
    $y = $top - $h                          # těsně nad ikonou (dolní hrana na horní hraně ikony)
    if ($y -lt $wa.Top) { $y = $bottom }     # kdyby nahoře nebylo místo, pod ni
    $x = [Math]::Max($wa.Left, [Math]::Min($x, $wa.Right - $w))
    $y = [Math]::Min($y, $wa.Bottom - $h)
    $script:Popup.Location = New-Object System.Drawing.Point $x, $y
    if (-not $script:Popup.Visible) { $script:Popup.Show() }
    if (-not $script:HoverRefresh.Enabled) { $script:HoverRefresh.Start() }
    $script:HideTimer.Start()
    [Native.Win]::TopFront($script:Popup.Handle)   # nad shell flyout
    $script:Popup.Invalidate()
}

function Hide-Popup {
    $script:HoverRefresh.Stop()
    $script:HideTimer.Stop()
    $script:Popup.Hide()
}

# Nové najetí myší na ikonu: vždy spustí refresh, okno ukáže až po jeho dokončení
# (Complete-Refresh) a hned od tohoto okamžiku rozběhne HoverRefresh interval.
function Handle-Hover {
    # okno už je vidět, nebo tenhle hover už čeká na refresh (MouseMove chodí
    # mnohokrát za sekundu - bez sahání na disk)
    if ($script:Popup.Visible -or $script:ShowAfterRefresh) { return }
    # bez pollera (CLI-only) nebo při pauze po blokaci není na co čekat -> ukázat
    # rovnou (interval spustí Show-Popup a jen překresluje z cache)
    if (-not (Test-HasPoller) -or (Get-PauseUntil)) { Show-Popup; return }
    $script:ShowAfterRefresh = $true
    $script:HoverRefresh.Stop(); $script:HoverRefresh.Start()   # interval od teď
    Start-Refresh   # běží-li už (např. záložní), jen se počká na jeho konec
}

# Odběr cookie = spustí grab-cookie.cmd ve vlastním konzolovém okně (to si samo
# řekne o zavření aplikace Claude).
function Start-CookieGrab {
    if ($script:GrabProc -and -not $script:GrabProc.HasExited) { return }   # už běží
    if ($script:GrabProc) { $script:GrabProc.Dispose() }
    try {
        $script:GrabProc = Start-Process -FilePath $script:GrabCmd -WorkingDirectory $script:Dir -PassThru
    }
    catch { $script:GrabProc = $null }
}

# --- sestavení -------------------------------------------------------------

# Schovat konzolové okno, ať nebliká na obrazovce (při náhledu je to terminál uživatele).
$console = [Native.Win]::GetConsoleWindow()
if (-not $Snapshot -and $console -ne [IntPtr]::Zero) { [void][Native.Win]::ShowWindow($console, 0) }

$script:MonoFont = New-Object System.Drawing.Font 'Consolas', 9.5
$script:BorderPen = New-Object System.Drawing.Pen $script:TipBorder

# 12 snímků spinneru (po 30°) se nakreslí jednou a pak se jen střídají.
$script:SpinFrames = @(foreach ($i in 0..11) { New-ArcIcon $script:ColSpin 2 55 ($i * 30) 100 })

$script:Popup = New-Object TipForm
$script:Popup.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
$script:Popup.ShowInTaskbar = $false
$script:Popup.TopMost = $true
$script:Popup.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
$script:Popup.BackColor = $script:TipBg
$script:Popup.Add_Paint({
        param($sender, $e)
        $g = $e.Graphics
        $g.Clear($script:TipBg)
        $g.DrawRectangle($script:BorderPen, 0, 0, ($sender.ClientSize.Width - 1), ($sender.ClientSize.Height - 1))
        $y = $script:PadY
        foreach ($ln in $script:PopupLines) {
            if ($ln.Rule) {
                $ry = $y + [int][Math]::Floor($script:RuleH / 2)
                $g.DrawLine($script:BorderPen, $script:PadX, $ry, ($sender.ClientSize.Width - $script:PadX - 1), $ry)
                $y += $script:RuleH
                continue
            }
            $x = $script:PadX
            foreach ($seg in $ln.Segments) {
                [System.Windows.Forms.TextRenderer]::DrawText($g, $seg.Text, $script:MonoFont, (New-Object System.Drawing.Point $x, $y), $seg.Color, $script:TxtFlags)
                $x += Measure-Text $seg.Text $g
            }
            $y += $script:MonoFont.Height
        }
    })

$script:Notify = New-Object System.Windows.Forms.NotifyIcon
$script:Notify.Text = ''   # bez systémového tooltipu - kreslíme si vlastní
$script:Notify.Visible = -not $Snapshot
$script:Notify.Add_MouseMove({ Handle-Hover })

function New-Timer {
    param([int]$Ms, [scriptblock]$OnTick)
    $t = New-Object System.Windows.Forms.Timer
    $t.Interval = $Ms
    $t.Add_Tick($OnTick)
    return $t
}

# Spinner: dokud běží poller, střídá snímky; po jeho doběhnutí dokončí refresh.
$script:Spin = New-Timer 90 {
    $script:SpinIdx = ($script:SpinIdx + 1) % $script:SpinFrames.Count
    Set-Icon $script:SpinFrames[$script:SpinIdx] -Shared
    if ($null -eq $script:PollProc -or $script:PollProc.HasExited) { Complete-Refresh }
}

# Záložní refresh: obnoví data i bez hoveru, ať barva ikony nezůstane zastaralá.
$script:FallbackTimer = New-Timer ($script:FallbackSec * 1000) { Start-Refresh }

# Dokud visíš nad ikonou, obnovuje data (okno se po doběhnutí samo přepíše).
# Spouští ho Handle-Hover (resp. Show-Popup), zastavuje Hide-Popup nebo Complete-Refresh.
# Běží-li zrovna refresh, tik se přeskočí (Start-Refresh).
$script:HoverRefresh = New-Timer ($script:HoverRefreshSec * 1000) { Start-Refresh }

# Běží jen při zobrazeném okně: skryje ho, až kurzor opustí ikonu I okno (podle
# polohy, ne času - jinak by při nehybném kurzoru zmizelo a zase naskočilo).
$script:HideTimer = New-Timer 200 {
    $c = [System.Windows.Forms.Cursor]::Position
    if (-not $script:Popup.Bounds.Contains($c) -and -not (Test-In $c $script:HotRect)) { Hide-Popup }
}

$menu = New-Object System.Windows.Forms.ContextMenuStrip
[void]$menu.Items.Add('Obnovit', $null, { Start-Refresh -Force })
# Jen u cookie varianty (v CLI-only instalaci grab-cookie.cmd není).
if (Test-Path -LiteralPath $script:GrabCmd) {
    [void]$menu.Items.Add('Znovu načíst cookie…', $null, { Start-CookieGrab })
}
[void]$menu.Items.Add('Otevřít zdroj dat', $null, {
        if (Test-Path -LiteralPath $script:PlanHistoryPath) { Start-Process notepad.exe $script:PlanHistoryPath }
    })
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
[void]$menu.Items.Add('Ukončit', $null, {
        foreach ($t in $script:Spin, $script:FallbackTimer, $script:HoverRefresh, $script:HideTimer) { $t.Stop() }
        $script:Notify.Visible = $false
        $script:Notify.Dispose()
        $script:Popup.Dispose()
        if ($script:IconOwned) { [void][Native.Win]::DestroyIcon($script:IconHandle) }
        foreach ($h in $script:SpinFrames) { [void][Native.Win]::DestroyIcon($h) }
        $script:BorderPen.Dispose(); $script:MonoFont.Dispose()
        $script:Context.ExitThread()
    })
$script:Notify.ContextMenuStrip = $menu

if ($Snapshot) {
    [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false
    $state = Get-TrayState
    Update-PopupContent $state
    $sz = $script:Popup.ClientSize
    $bmp = New-Object System.Drawing.Bitmap $sz.Width, $sz.Height
    $script:Popup.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle 0, 0, $sz.Width, $sz.Height))
    $bmp.Save($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Snapshot), [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    foreach ($ln in $script:PopupLines) {
        if ($ln.Rule) { '---' } else { -join @(foreach ($s in $ln.Segments) { $s.Text }) }
    }
    'ikona: {0} % #{1:x2}{2:x2}{3:x2}' -f $state.Percent, $state.Color.R, $state.Color.G, $state.Color.B
    exit 0
}

Refresh-Icon
$script:FallbackTimer.Start()

$script:Context = New-Object System.Windows.Forms.ApplicationContext
[System.Windows.Forms.Application]::Run($script:Context)
