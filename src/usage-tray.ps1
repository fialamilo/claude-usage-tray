# usage-tray.ps1 - tray ikona s přehledem využití limitů Claude (5h + týden).
#
# Zdroje dat (soubory, které plní jiné skripty):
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
# daty), pak každých HoverRefreshSec, dokud je okno vidět; sama po startu a pak
# každých FallbackSec. Během načítání se na ikoně točí spinner (po dobu běhu polleru).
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

using namespace System.Drawing
using namespace System.Windows.Forms

param([string]$Snapshot)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Jen jedna ikona: druhá by zdvojila dotazy na claude.ai a přivolala blokaci.
if (-not $Snapshot) {
    $first = $false
    $script:Mutex = [Threading.Mutex]::new($true, 'claude-usage-tray', [ref]$first)
    if (-not $first) { exit }
}

Add-Type -AssemblyName System.Windows.Forms, System.Drawing

# Všechno v jednom Add-Type: každý další překlad C# by start prodloužil o stovky ms.
Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Forms;

// Okno tooltipu: bez rámečku, vždy nahoře, neaktivuje se (nekrade fokus) a nechodí do Alt+Tabu.
public class TipForm : Form {
  public TipForm() {
    DoubleBuffered = true;   // proti problikávání kreslení
    FormBorderStyle = FormBorderStyle.None;
    StartPosition = FormStartPosition.Manual;
    ShowInTaskbar = false;
    TopMost = true;
  }
  protected override bool ShowWithoutActivation { get { return true; } }
  protected override CreateParams CreateParams {
    get {
      CreateParams cp = base.CreateParams;
      cp.ExStyle |= 0x08000000 | 0x00000080;   // WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW
      return cp;
    }
  }
}

public static class Native {
  [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr icon);

  [DllImport("kernel32.dll")] static extern IntPtr GetConsoleWindow();
  [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr window, int cmd);
  public static void HideConsole() { ShowWindow(GetConsoleWindow(), 0); }

  [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr window, IntPtr after, int x, int y, int cx, int cy, uint flags);
  // Vyzdvihne okno i nad ostatní, která jsou vždy nahoře (nabídka skrytých ikon), bez aktivace.
  public static void TopFront(IntPtr window) {
    SetWindowPos(window, new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010 | 0x0040);   // NOSIZE | NOMOVE | NOACTIVATE | SHOWWINDOW
  }

  [StructLayout(LayoutKind.Sequential)] struct RECT { public int Left, Top, Right, Bottom; }
  [StructLayout(LayoutKind.Sequential)] struct NOTIFYICONIDENTIFIER { public int Size; public IntPtr Window; public int Id; public Guid Item; }
  [DllImport("shell32.dll")] static extern int Shell_NotifyIconGetRect(ref NOTIFYICONIDENTIFIER icon, out RECT rect);
  // Obdélník tray ikony v obrazovkových pixelech, nebo prázdný.
  public static Rectangle IconRect(IntPtr window, int id) {
    var icon = new NOTIFYICONIDENTIFIER { Size = Marshal.SizeOf(typeof(NOTIFYICONIDENTIFIER)), Window = window, Id = id };
    RECT r;
    if (Shell_NotifyIconGetRect(ref icon, out r) != 0) return Rectangle.Empty;
    return Rectangle.FromLTRB(r.Left, r.Top, r.Right, r.Bottom);
  }

  [StructLayout(LayoutKind.Sequential)] struct CREDENTIAL {
    public int Flags, Type; public IntPtr TargetName, Comment; public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
    public int BlobSize; public IntPtr Blob; public int Persist, AttributeCount; public IntPtr Attributes, TargetAlias, UserName;
  }
  [DllImport("advapi32.dll", CharSet = CharSet.Unicode)] static extern bool CredReadW(string target, int type, int flags, out IntPtr cred);
  [DllImport("advapi32.dll")] static extern void CredFree(IntPtr cred);
  // Pošle cookie ze Správce pověření rovnou do roury a tu zavře (i když žádná uložená není).
  public static void SendCookie(string target, Stream pipe) {
    using (pipe) {
      IntPtr p;
      if (!CredReadW(target, 1, 0, out p)) return;   // 1 = CRED_TYPE_GENERIC
      try {
        var cred = (CREDENTIAL)Marshal.PtrToStructure(p, typeof(CREDENTIAL));
        var value = new byte[cred.BlobSize];
        Marshal.Copy(cred.Blob, value, 0, value.Length);
        try { pipe.Write(value, 0, value.Length); }
        finally { Array.Clear(value, 0, value.Length); }
      }
      finally { CredFree(p); }
    }
  }
}
'@

if (-not $Snapshot) { [Native]::HideConsole() }   # při náhledu je to terminál uživatele

# --- konfigurace -----------------------------------------------------------

# Hodnota z JSON objektu, nebo $null, když tam není.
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
    try { $script:Config = [IO.File]::ReadAllText($configPath) | ConvertFrom-Json }
    catch { $script:ConfigError = 'chyba v usage-tray.config.json' }
}

# Počet sekund z nastavení; když chybí nebo je mimo $Min až den, výchozí hodnota.
function Get-ConfigSec {
    param([string]$Name, [int]$Default, [int]$Min)
    $v = Get-Field $script:Config $Name
    if ($v -is [int] -and $v -ge $Min -and $v -le 86400) { return $v }
    return $Default
}

$script:FallbackSec = Get-ConfigSec 'backgroundRefreshSec' 900 60   # záložní refresh (15 min), když se nehoveruje
$script:StaleAfter = [Math]::Max(900, $script:FallbackSec)          # s; starší data = neaktuální (šedá ikona)
$script:HoverRefreshSec = Get-ConfigSec 'hoverRefreshSec' 10 5      # dokud visíš nad ikonou, obnova každých N s (od najetí)
$script:RetrySec = 60           # bez připojení k síti to místo FallbackSec zkoušíme takhle často
$script:BlockPauseSec = 900     # po blokaci od claude.ai (Cloudflare) se tak dlouho neptáme API

# Skripty a jejich data leží vedle sebe (po instalaci ~/.claude, při vývoji src/);
# statusline hlavního účtu zapisuje vždy do ~/.claude.
$script:CachePath = Join-Path $PSScriptRoot 'usage-cache.json'
$script:StatusPath = Join-Path $PSScriptRoot 'usage-cookie-status.json'
$script:StatusLineCachePath = Join-Path $env:USERPROFILE '.claude\usage-statusline-cache.json'
$script:PollScript = Join-Path $PSScriptRoot 'usage-poller.js'
$script:GrabCmd = Join-Path $PSScriptRoot 'grab-cookie.cmd'
$script:HasPoller = Test-Path -LiteralPath $script:PollScript    # v CLI-only instalaci není
$script:CredTarget = 'claude-usage-tray/claude.ai-cookie'        # stejně jako v usage-lib.js

# Záloha desktopové aplikace, nebo $null. Datová složka podle verze aplikace (stejné
# pořadí jako claudeDataDirs v usage-lib.js).
$script:PlanHistoryPath = Get-ChildItem -ErrorAction SilentlyContinue -Path @(
    "$env:LOCALAPPDATA\Claude-Data\claude_*\plan-usage-history.json"
    "$env:LOCALAPPDATA\Packages\Claude_*\LocalCache\Roaming\Claude\plan-usage-history.json"
    "$env:APPDATA\Claude\plan-usage-history.json"
) | Select-Object -First 1 -ExpandProperty FullName

# Node: nvm-windows drží aktuální verzi v pevné cestě, jinak PATH.
$script:NodeExe = @(
    if ($env:NVM_SYMLINK) { "$env:NVM_SYMLINK\node.exe" }
    "$env:SystemDrive\nvm4w\nodejs\node.exe"
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $script:NodeExe) { $script:NodeExe = 'node.exe' }

# Sledované limity: klíč v cache, popisek (stejně dlouhé, ať sloupce sedí pod sebou)
# a délka období v sekundách.
$script:LimitDefs = @(
    @{ Key = 'five_hour'; Label = '5 h:   '; Len = 5 * 3600 }
    @{ Key = 'seven_day'; Label = 'Týden: '; Len = 7 * 86400 }
)
$script:Days = 'ne', 'po', 'út', 'st', 'čt', 'pá', 'so'

# Další účty (CLAUDE_CONFIG_DIR=~/.claude1 apod.). Nejsou přihlášené v desktopové
# aplikaci, takže jediný zdroj je jejich statusline (vlastní kopie statusline.js ve
# složce účtu zapisuje cache vedle sebe). Bez nastavení se najdou samy: každá složka
# ~/.claude<něco>, ve které má Claude Code svůj .claude.json, seřazené podle názvu.
# "accounts" v nastavení určí přesný seznam, pořadí a případně pevný nadpis; [] = žádné.
# Volá se při každém překreslení, takže nový účet se ukáže bez restartu.
# Vrací @{ Dir; Name } každého účtu (Name = pevný nadpis, nebo $null).
function Get-ExtraAccounts {
    $listed = if ($script:Config -is [psobject]) { $script:Config.PSObject.Properties['accounts'] }
    if (-not $listed) {
        return Get-ChildItem -LiteralPath $env:USERPROFILE -Directory -Filter '.claude*' -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -ne '.claude' -and (Test-Path -LiteralPath (Join-Path $_.FullName '.claude.json')) } |
            Sort-Object { [regex]::Replace($_.Name, '\d+', { $args[0].Value.PadLeft(6, '0') }) } |
            ForEach-Object { @{ Dir = $_.FullName; Name = $null } }
    }
    foreach ($a in @($listed.Value)) {
        $dir = [string](Get-Field $a 'dir')
        if (-not $dir) { continue }
        if (-not [IO.Path]::IsPathRooted($dir)) { $dir = Join-Path $env:USERPROFILE $dir }
        if (Test-Path -LiteralPath $dir) { @{ Dir = $dir; Name = Get-Field $a 'name' } }
    }
}

# Barvy ikony (živé, na průhledném pozadí lišty) podle úrovně z Get-Level.
$script:IconColors = [Color[]]('#4caf50', '#ffb300', '#e53935')
$script:ColGrey = [Color]'#8c8c8c'
$script:ColSpin = [Color]'#78a0dc'

# Barvy okna podle světlého/tmavého režimu Windows: pozadí, text, rámeček, šedá (časy
# resetu a poznámky, v tmavém stejná jako ve statusline) a čísla podle úrovně.
$dark = [Microsoft.Win32.Registry]::GetValue('HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize', 'AppsUseLightTheme', 1) -eq 0
if ($dark) {
    $script:TipBg, $script:TipFg, $script:TipBorder, $script:TipDim = [Color[]]('#2b2b2b', '#f0f0f0', '#5a5a5a', '#a8a8a8')
    $script:NumColors = [Color[]]('#57c85c', '#ffbe28', '#f05a55')
}
else {
    $script:TipBg, $script:TipFg, $script:TipBorder, $script:TipDim = [Color[]]('#fffff0', '#1e1e1e', '#767676', '#6e6e6e')
    $script:NumColors = [Color[]]('#1e7828', '#b47800', '#c82828')
}

# --- data ------------------------------------------------------------------

function Now-Unix { return [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() }

# Výsledek $Parse z textu souboru, nebo $null, když soubor není nebo nejde přečíst
# (rozepsaný či poškozený se zkusí příště znovu). Čte jen po změně souboru (čas zápisu
# + velikost), obnova totiž běží každých pár sekund.
$script:FileCache = @{}         # cesta -> @{ Stamp; Value }
function Read-Parsed {
    param([string]$Path, [scriptblock]$Parse)
    try {
        $fi = [IO.FileInfo]::new($Path)
        if (-not $fi.Exists) { return $null }
        $stamp = "$($fi.LastWriteTimeUtc.Ticks)|$($fi.Length)"
        $hit = $script:FileCache[$Path]
        if (-not $hit -or $hit.Stamp -ne $stamp) {
            $hit = @{ Stamp = $stamp; Value = & $Parse ([IO.File]::ReadAllText($Path)) }
            $script:FileCache[$Path] = $hit
        }
        return $hit.Value
    }
    catch { return $null }
}

function Read-Json {
    param([string]$Path)
    return Read-Parsed $Path { param($text) $text | ConvertFrom-Json }
}

# Hodnota prvního textového klíče $Key v JSONu (bez parsování celého souboru), jinak ''.
function Get-JsonString {
    param([string]$Text, [string]$Key)
    $m = [regex]::Match($Text, '"' + $Key + '"\s*:\s*"((?:[^"\\]|\\.)*)"')
    return [regex]::Unescape($m.Groups[1].Value).Trim()   # JSON escapy (\uXXXX, \")
}

# Úroveň limitů účtu (oauthAccount.userRateLimitTier) jako krátký popisek:
# default_claude_max_5x -> "Max 5×", default_raven (týmové standardní místo) -> "Standard".
# Neznámou hodnotu ukáže bez předpony "default_", podtržítka jako mezery.
function Format-Tier {
    param([string]$Tier)
    $t = $Tier -replace '^default_', ''
    if ($t -match '^(?:claude_)?max_(\d+)x$') { return "Max $($Matches[1])×" }
    if ($t -eq 'raven') { return 'Standard' }
    return $t -replace '_', ' '
}

# Jméno účtu a úroveň jeho limitů, @{ Name; Tier }, z profilu, který si Claude Code
# ukládá do .claude.json (oauthAccount.fullName, jinak displayName; userRateLimitTier).
# Soubor je velký, proto se hodnoty jen vytáhnou regexem. Co v něm chybí nebo nejde
# přečíst, zůstane z minula; jméno jinak $Fallback.
$script:AccountInfo = @{}       # cesta -> naposledy zjištěné
function Get-AccountInfo {
    param([string]$Path, [string]$Fallback)
    $info = $script:AccountInfo[$Path]
    if (-not $info) { $info = $script:AccountInfo[$Path] = @{ Name = $Fallback; Tier = '' } }
    $read = Read-Parsed $Path {
        param($text)
        $name = Get-JsonString $text 'fullName'
        if (-not $name) { $name = Get-JsonString $text 'displayName' }
        @{ Name = $name; Tier = Format-Tier (Get-JsonString $text 'userRateLimitTier') }
    }
    if ($read) { foreach ($k in 'Name', 'Tier') { if ($read[$k]) { $info[$k] = $read[$k] } } }
    return $info
}

# Záloha z desktopové aplikace převedená na formát cache: nejnovější vzorek, ve kterém
# jsou hodnoty (aplikace ukládá i prázdné). Časy resetu v ní nejsou.
function Read-PlanHistory {
    return Read-Parsed $script:PlanHistoryPath {
        param($text)
        $best = $null
        foreach ($s in @(Get-Field ($text | ConvertFrom-Json) 'samples')) {
            $u = Get-Field $s 'u'
            $five = Get-Field $u 'fh'; $seven = Get-Field $u 'sd'
            $at = [Math]::Floor([double](Get-Field $s 't') / 1000)   # 't' je v milisekundách
            if (($null -ne $five -or $null -ne $seven) -and (-not $best -or $at -gt $best.updated_at)) {
                $best = [pscustomobject]@{
                    updated_at = $at
                    five_hour  = [pscustomobject]@{ used_percentage = $five }
                    seven_day  = [pscustomobject]@{ used_percentage = $seven }
                }
            }
        }
        $best
    }
}

# Využití jednoho účtu z obsahu cache (poller i statusline mají stejný formát), nebo
# $null, když v něm žádný limit není. Vrací @{ Source; UpdatedAt; Limits }, kde Limits
# jsou @{ Def; Pct; Reset; Over }. Over = období už skončilo: limit se od té doby
# obnovil, takže procenta neplatí a nová zatím neznáme.
function ConvertTo-Usage {
    param($Doc, [string]$Source)
    $limits = @(
        foreach ($d in $script:LimitDefs) {
            $w = Get-Field $Doc $d.Key
            $pct = Get-Field $w 'used_percentage'
            $reset = Get-Field $w 'resets_at'
            if ($null -ne $pct) { @{ Def = $d; Pct = [double]$pct; Reset = $reset; Over = $null -ne $reset -and $reset -le (Now-Unix) } }
        }
    )
    if (-not $limits) { return $null }
    return @{ Source = $Source; UpdatedAt = [int64](Get-Field $Doc 'updated_at'); Limits = $limits }
}

# Využití hlavního účtu z vybraného zdroje (viz hlavička souboru), nebo $null.
function Get-MainUsage {
    $cookie = ConvertTo-Usage (Read-Json $script:CachePath) 'cookie'
    if ($cookie -and (Get-Field (Read-Json $script:StatusPath) 'ok')) { return $cookie }

    $statusline = ConvertTo-Usage (Read-Json $script:StatusLineCachePath) 'statusline'
    $best = $null
    foreach ($u in $cookie, $statusline, (ConvertTo-Usage (Read-PlanHistory) 'plan')) {
        if ($u -and (-not $best -or $u.UpdatedAt -gt $best.UpdatedAt)) { $best = $u }
    }
    # Čas resetu patří ke zdroji procent: jiný zdroj už může mluvit o dalším období a z dvojice
    # by vyšel nesmysl. Jen záloha aplikace časy nemá, tam se doplní z cache ty, co ještě neprošly.
    if ($best -and $best.Source -eq 'plan') {
        foreach ($l in $best.Limits) {
            $l.Reset = $cookie, $statusline | Where-Object { $_ } | ForEach-Object { $_.Limits } |
                Where-Object { $_.Def -eq $l.Def -and -not $_.Over } | Select-Object -First 1 | ForEach-Object { $_.Reset }
        }
    }
    return $best
}

# Pauza po blokaci: když poslední dotaz claude.ai odmítl (Cloudflare challenge),
# neptáme se API BlockPauseSec. Vrací unix čas konce pauzy, nebo 0 (pauza není).
function Get-PauseUntil {
    $st = Read-Json $script:StatusPath
    if ((Get-Field $st 'reason') -ne 'blocked') { return 0 }
    $until = [int64](Get-Field $st 'at') + $script:BlockPauseSec
    if ($until -gt (Now-Unix)) { return $until }
    return 0
}

# --- obsah okna ------------------------------------------------------------

# Čas "14:20", v jiný den "čt 12:00"; '' když ho neznáme.
function Format-Time {
    param($Ts)
    if ($null -eq $Ts) { return '' }
    try { $t = [DateTimeOffset]::FromUnixTimeSeconds($Ts).LocalDateTime }
    catch { return '' }
    $hm = $t.ToString('HH:mm')
    if ($t.Date -eq [DateTime]::Today) { return $hm }
    return "$($script:Days[[int]$t.DayOfWeek]) $hm"
}

# Kdy limit dojde: při dosavadní průměrné rychlosti od začátku období (reset - délka)
# k času měření $At dosáhne 100 %. Vrací "100 % ve 12:51" jen tehdy, když to nastane
# před resetem a ještě to neproběhlo, jinak ''. Prvních 5 % období se nepočítá (pár
# minut dat by dávalo nesmyslné odhady). Stejně počítá statusline.js.
function Format-Exhaust {
    param($Limit, [int64]$At)
    $pct = $Limit.Pct; $reset = $Limit.Reset; $len = $Limit.Def.Len
    if ($null -eq $reset -or $pct -le 0 -or $pct -ge 100) { return '' }
    $elapsed = $At - ($reset - $len)
    if ($elapsed -lt $len * 0.05 -or $elapsed -gt $len) { return '' }
    $full = [int64][Math]::Floor($reset - $len + $elapsed * 100 / $pct)
    if ($full -ge $reset -or $full -le (Now-Unix)) { return '' }
    $time = Format-Time $full
    $prep = if ($time -match '^(0[2-4]|1[2-4]|2|st|čt)') { 've' } else { 'v' }   # ve dvě, ve dvanáct, ve středu...
    return "100 % $prep $time"
}

# "neaktuální (…)", když jsou data starší než StaleAfter, jinak ''.
function Get-AgeText {
    param($Usage)
    $age = (Now-Unix) - $Usage.UpdatedAt
    if ($age -le $script:StaleAfter -or $Usage.UpdatedAt -le 0) { return '' }
    $text = if ($age -lt 3600) { "$([Math]::Round($age / 60)) min" }
    elseif ($age -lt 86400) { "$([Math]::Floor($age / 3600)) h" }
    else { "$([Math]::Floor($age / 86400)) d" }
    return "neaktuální ($text)"
}

# Poznámky k hlavnímu účtu: chyba v nastavení, proč nejde cookie (a že hodnoty jsou ze
# statusline) a do kdy trvá pauza po blokaci.
function Get-MainNotes {
    param($Usage)
    if ($script:ConfigError) { $script:ConfigError }
    $st = Read-Json $script:StatusPath
    if ($script:HasPoller -and $st -and -not (Get-Field $st 'ok')) {
        $issue = switch (Get-Field $st 'reason') {
            'auth' { 'cookie vypršela' }
            'no-cookie' { 'chybí cookie' }
            'http' { 'API nedostupné' }
            'blocked' { 'claude.ai blokuje dotazy' }
            default { 'cookie nedostupná' }
        }
        if ($Usage -and $Usage.Source -eq 'statusline') { "$issue → statusline" } else { $issue }
    }
    $until = Get-PauseUntil
    if ($until) { "další pokus v $(Format-Time $until)" }
}

# Úroveň procent: 0 = <50 %, 1 = 50-79 %, 2 = >=80 % (index do IconColors/NumColors).
function Get-Level {
    param([double]$Percent)
    return [int]($Percent -ge 50) + [int]($Percent -ge 80)
}

# Řádek okna = pole segmentů @{ Text; Color }, bez segmentů dělicí linka mezi účty.
# Monospace font zajistí, že stejný počet znaků => stejná pozice, takže sloupce
# ("%", "do", čas) sedí pod sebou.
function New-Seg { param([string]$Text, $Color) return @{ Text = $Text; Color = $Color } }
function New-Line { param([array]$Segments) return @{ Segments = $Segments } }

# Řádky "5 h:" a "Týden:" jednoho účtu. NumW a ResetW = šířka čísla a času resetu
# společná pro všechny účty v okně, aby sloupce seděly i přes dělicí linku.
function Get-UsageLines {
    param($Usage, [int]$NumW, [int]$ResetW)
    foreach ($l in $Usage.Limits) {
        $segs = @(New-Seg $l.Def.Label $script:TipFg)
        if ($l.Over) { $segs += New-Seg 'obnoveno' $script:TipDim }
        else {
            $segs += New-Seg ("$([Math]::Round($l.Pct))".PadLeft($NumW) + ' %') $script:NumColors[(Get-Level $l.Pct)]
            $reset = Format-Time $l.Reset
            if ($reset) { $segs += New-Seg " do $reset" $script:TipDim }
            # za časem červeně varování, že limit při dosavadní rychlosti dojde ještě před resetem
            $full = Format-Exhaust $l $Usage.UpdatedAt
            if ($full) { $segs += New-Seg (' ' * ($ResetW - $reset.Length) + " ($full)") $script:NumColors[2] }
        }
        New-Line $segs
    }
}

# Vrací @{ Percent; Color; Lines } - stav ikony (jen hlavní účet) i řádky okna.
function Get-TrayState {
    $main = Get-MainUsage
    $accounts = @(
        @{
            Usage = $main
            Info  = Get-AccountInfo (Join-Path $env:USERPROFILE '.claude.json') 'claude'
            Name  = $null
            Notes = @(Get-MainNotes $main)
        }
        foreach ($a in Get-ExtraAccounts) {
            @{
                Usage = ConvertTo-Usage (Read-Json (Join-Path $a.Dir 'usage-statusline-cache.json')) 'statusline'
                Info  = Get-AccountInfo (Join-Path $a.Dir '.claude.json') (Split-Path $a.Dir -Leaf).TrimStart('.')
                Name  = $a.Name
                Notes = @()
            }
        }
    )

    # Společné šířky sloupců ve znacích (skončená období se do nich nepočítají).
    $numW = 0; $resetW = 0
    foreach ($a in $accounts) {
        if (-not $a.Usage) { continue }
        foreach ($l in $a.Usage.Limits) {
            if ($l.Over) { continue }
            $numW = [Math]::Max($numW, "$([Math]::Round($l.Pct))".Length)
            $resetW = [Math]::Max($resetW, (Format-Time $l.Reset).Length)
        }
    }

    $lines = @()
    foreach ($a in $accounts) {
        if ($lines) { $lines += New-Line @() }
        $name = if ($a.Name) { $a.Name } else { $a.Info.Name }
        $head = @(New-Seg "Claude usage: $name" $script:TipFg)
        if ($a.Info.Tier) { $head += New-Seg " ($($a.Info.Tier))" $script:TipDim }
        $lines += New-Line $head
        if ($a.Usage) { $lines += @(Get-UsageLines $a.Usage $numW $resetW) }
        $notes = @(
            if (-not $a.Usage) { 'zatím žádná data' }
            $a.Notes
            if ($a.Usage) { Get-AgeText $a.Usage }
        )
        foreach ($n in $notes) { if ($n) { $lines += New-Line (New-Seg $n $script:TipDim) } }
    }

    # Ikona: nejvyšší z platných procent -> barva a výseč; žádná nebo zastaralá data -> šedá.
    $peak = 0; $color = $script:ColGrey
    if ($main) {
        foreach ($l in $main.Limits) { if (-not $l.Over) { $peak = [Math]::Max($peak, [int][Math]::Round($l.Pct)) } }
        if (-not (Get-AgeText $main)) { $color = $script:IconColors[(Get-Level $peak)] }
    }
    return @{ Percent = $peak; Color = $color; Lines = $lines }
}

# --- okno ------------------------------------------------------------------

$script:PadX = 9
$script:PadRight = 16
$script:PadY = 6
$script:RuleH = 11   # výška řádku s dělicí linkou (linka uprostřed)
$script:MonoFont = [Font]::new('Consolas', 9.5)
$script:BorderPen = [Pen]::new($script:TipBorder)
$script:MaxSize = [Size]::new([int]::MaxValue, [int]::MaxValue)
$script:TextFlags = [TextFormatFlags]'NoPadding, NoPrefix, SingleLine'
$script:PopupLines = @()

$script:Popup = [TipForm]::new()
$script:Popup.BackColor = $script:TipBg
$script:Popup.Add_Paint({
        param($sender, $e)
        $right = $sender.ClientSize.Width - 1
        $e.Graphics.DrawRectangle($script:BorderPen, 0, 0, $right, $sender.ClientSize.Height - 1)
        foreach ($ln in $script:PopupLines) {
            if (-not $ln.Segments) {
                $y = $ln.Y + [int][Math]::Floor($script:RuleH / 2)
                $e.Graphics.DrawLine($script:BorderPen, $script:PadX, $y, $right - $script:PadX, $y)
            }
            foreach ($s in $ln.Segments) {
                [TextRenderer]::DrawText($e.Graphics, $s.Text, $script:MonoFont, [Point]::new($s.X, $ln.Y), $s.Color, $script:TextFlags)
            }
        }
    })

# Rozvrhne řádky (pozice řádků a segmentů) a přizpůsobí jim velikost okna; je-li okno
# vidět, překreslí se, ale nepřemístí.
function Set-PopupContent {
    param([array]$Lines)
    $g = [Graphics]::FromHwnd([IntPtr]::Zero)   # bez kontextu by MeasureText nedodržel NoPadding
    $width = 0; $y = $script:PadY
    foreach ($ln in $Lines) {
        $ln.Y = $y
        $x = $script:PadX
        foreach ($s in $ln.Segments) {
            $s.X = $x
            $x += [TextRenderer]::MeasureText($g, $s.Text, $script:MonoFont, $script:MaxSize, $script:TextFlags).Width
        }
        $width = [Math]::Max($width, $x + $script:PadRight)
        $y += if ($ln.Segments) { $script:MonoFont.Height } else { $script:RuleH }
    }
    $g.Dispose()
    $script:PopupLines = $Lines
    $script:Popup.ClientSize = [Size]::new($width, $y + $script:PadY)
    $script:Popup.Invalidate()
}

if ($Snapshot) {
    [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
    $state = Get-TrayState
    Set-PopupContent $state.Lines
    $bmp = [Bitmap]::new($script:Popup.Width, $script:Popup.Height)
    $script:Popup.DrawToBitmap($bmp, $script:Popup.ClientRectangle)
    $bmp.Save($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Snapshot), [System.Drawing.Imaging.ImageFormat]::Png)
    foreach ($ln in $state.Lines) {
        if ($ln.Segments) { -join @(foreach ($s in $ln.Segments) { $s.Text }) } else { '---' }
    }
    'ikona: {0} % #{1:x6}' -f $state.Percent, ($state.Color.ToArgb() -band 0xffffff)
    exit 0
}

# --- ikona -----------------------------------------------------------------

# 16px kolečko: slabý plný kruh a přes něj oblouk. Handle ikony uvolňuje volající (DestroyIcon).
function New-ArcIcon {
    param([Color]$Color, [int]$PenWidth, [int]$TrackAlpha, [double]$StartAngle, [double]$Sweep)
    $bmp = [Bitmap]::new(16, 16)
    $g = [Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'
    $pen = [Pen]::new([Color]::FromArgb($TrackAlpha, $Color), $PenWidth)
    $g.DrawEllipse($pen, 2, 2, 11, 11)
    if ($Sweep -gt 0) {
        $pen.Color = $Color
        $pen.StartCap = $pen.EndCap = 'Round'
        $g.DrawArc($pen, 2, 2, 11, 11, $StartAngle, $Sweep)
    }
    $pen.Dispose(); $g.Dispose()
    $icon = [Icon]::FromHandle($bmp.GetHicon())
    $bmp.Dispose()
    return $icon
}

$script:Ring = $null            # barevný prstenec se stavem limitů...
$script:RingKey = ''            # ...a co je na něm nakreslené (aby se zbytečně nepřekresloval)
$script:SpinFrames = @(foreach ($i in 0..11) { New-ArcIcon $script:ColSpin 2 55 ($i * 30) 100 })   # spinner po 30°
$script:SpinIdx = 0
$script:Notify = [NotifyIcon]::new()

# Načte data a překreslí ikonu i obsah okna.
function Update-Tray {
    $state = Get-TrayState
    $key = "$($state.Percent)|$($state.Color.ToArgb())"
    $old = $null
    if ($key -ne $script:RingKey) {
        $old = $script:Ring
        $sweep = if ($state.Percent -gt 0) { [Math]::Max(10, [Math]::Min(360, 3.6 * $state.Percent)) } else { 0 }
        $script:Ring = New-ArcIcon $state.Color 3 85 -90 $sweep
        $script:RingKey = $key
    }
    $script:Notify.Icon = $script:Ring
    if ($old) { [void][Native]::DestroyIcon($old.Handle) }   # až když ho lišta nepoužívá
    Set-PopupContent $state.Lines
}

# --- obnova ----------------------------------------------------------------

$script:PollProc = $null        # běžící poller; obnova končí jeho doběhnutím
$script:GrabProc = $null        # běžící odběr cookie
$script:ShowAfterRefresh = $false
$script:HotRect = [Rectangle]::Empty   # kde musí být kurzor, aby okno zůstalo (viz Get-HotRect)

# Spustí poller (neblokuje) a na vstup mu předá uloženou cookie. Vrací proces, nebo $null.
# Cookie čte tray, protože ten na to má C# už přeložené: poller by kvůli ní musel pokaždé
# spustit PowerShell a obnova by trvala skoro o vteřinu déle.
function Start-Poller {
    $p = $null
    try {
        $psi = [Diagnostics.ProcessStartInfo]::new($script:NodeExe, "`"$($script:PollScript)`"")
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardInput = $true
        $psi.WorkingDirectory = $PSScriptRoot
        $p = [Diagnostics.Process]::Start($psi)
        [Native]::SendCookie($script:CredTarget, $p.StandardInput.BaseStream)
    }
    catch { }   # Node nejde spustit, nebo skončil dřív, než cookie převzal
    return $p
}

# Zahájí obnovu: spinner + dotaz. Konec pozná časovač Spin podle doběhnutí polleru (ten
# má vlastní 15s síťový limit, takže vždy skončí). Bez polleru (CLI-only) nebo během
# pauzy po blokaci jen překreslí z cache; -Force (ruční Obnovit) pauzu přeskočí.
function Start-Refresh {
    param([switch]$Force)
    if ($script:Spin.Enabled) { return }   # už běží, jen se počká na její konec
    if ($script:HasPoller -and ($Force -or -not (Get-PauseUntil))) {
        $script:PollProc = Start-Poller
        $script:Spin.Start()
    }
    else { Complete-Refresh }
}

# Nová data jsou připravená: překreslit a po najetí na ikonu ukázat okno (jen když na ní
# kurzor pořád je; jinak mezitím odjel a interval se ruší).
function Complete-Refresh {
    $script:Spin.Stop()
    if ($script:PollProc) { $script:PollProc.Dispose(); $script:PollProc = $null }
    # Status 0 = žádná odpověď: po přihlášení nebo probuzení počítače síť chvíli není.
    $offline = (Get-Field (Read-Json $script:StatusPath) 'status') -eq 0
    $script:FallbackTimer.Interval = 1000 * $(if ($offline) { $script:RetrySec } else { $script:FallbackSec })
    Update-Tray
    if (-not $script:ShowAfterRefresh) { return }
    $script:ShowAfterRefresh = $false
    if ($script:HotRect.Contains([Cursor]::Position)) { Show-Popup } else { $script:HoverRefresh.Stop() }
}

# Nové najetí myší na ikonu: vždy spustí obnovu, okno ukáže až po ní (Complete-Refresh).
# MouseMove chodí mnohokrát za sekundu, proto nejdřív levná kontrola: okno už je vidět,
# nebo tohle najetí už na obnovu čeká.
function Handle-Hover {
    if ($script:Popup.Visible -or $script:ShowAfterRefresh) { return }
    $script:HotRect = Get-HotRect
    $script:ShowAfterRefresh = $true
    $script:HoverRefresh.Start()   # interval od najetí
    Start-Refresh
}

# Obdélník tray ikony (HWND a ID NotifyIconu jsou privátní pole, proto reflexe). Když ho
# nejde zjistit nebo nesedí na kurzor (DPI, rezerva 8 px), místo něj okolí kurzoru.
$bf = [Reflection.BindingFlags]'NonPublic, Instance'
$script:NiWindow = [NotifyIcon].GetField('window', $bf)
$script:NiId = [NotifyIcon].GetField('id', $bf)
function Get-HotRect {
    $c = [Cursor]::Position
    try { $icon = [Native]::IconRect($script:NiWindow.GetValue($script:Notify).Handle, $script:NiId.GetValue($script:Notify)) }
    catch { $icon = [Rectangle]::Empty }
    if ([Rectangle]::Inflate($icon, 8, 8).Contains($c)) { return $icon }
    return [Rectangle]::new($c.X - 14, $c.Y - 14, 28, 28)
}

# Ukáže okno vodorovně vycentrované na ikonu a těsně nad ní; není-li tam místo, pod ní.
function Show-Popup {
    $hot = $script:HotRect; $size = $script:Popup.Size
    $wa = [Screen]::FromRectangle($hot).WorkingArea
    $x = $hot.X + [int](($hot.Width - $size.Width) / 2)
    $y = $hot.Top - $size.Height
    if ($y -lt $wa.Top) { $y = $hot.Bottom }
    $script:Popup.Location = [Point]::new(
        [Math]::Max($wa.Left, [Math]::Min($x, $wa.Right - $size.Width)),
        [Math]::Min($y, $wa.Bottom - $size.Height))
    $script:Popup.Show()
    [Native]::TopFront($script:Popup.Handle)
    $script:HideTimer.Start()
}

function Hide-Popup {
    $script:HoverRefresh.Stop()
    $script:HideTimer.Stop()
    $script:Popup.Hide()
}

# Odběr cookie = spustí grab-cookie.cmd ve vlastním konzolovém okně (to si samo
# řekne o zavření aplikace Claude).
function Start-CookieGrab {
    if ($script:GrabProc -and -not $script:GrabProc.HasExited) { return }   # už běží
    try { $script:GrabProc = Start-Process -FilePath $script:GrabCmd -WorkingDirectory $PSScriptRoot -PassThru }
    catch { }
}

# --- sestavení -------------------------------------------------------------

function New-Timer {
    param([int]$Ms, [scriptblock]$OnTick)
    $t = [Timer]::new()
    $t.Interval = $Ms
    $t.Add_Tick($OnTick)
    return $t
}

# Spinner: dokud běží poller, střídá snímky; po jeho doběhnutí dokončí obnovu.
$script:Spin = New-Timer 90 {
    if (-not $script:PollProc -or $script:PollProc.HasExited) { Complete-Refresh; return }
    $script:SpinIdx = ($script:SpinIdx + 1) % $script:SpinFrames.Count
    $script:Notify.Icon = $script:SpinFrames[$script:SpinIdx]
}

# Záložní obnova i bez najetí, ať barva ikony nezůstane zastaralá.
$script:FallbackTimer = New-Timer ($script:FallbackSec * 1000) { Start-Refresh }

# Obnova, dokud visíš nad ikonou (okno se po doběhnutí samo přepíše). Spouští ji
# Handle-Hover, zastavuje Hide-Popup nebo Complete-Refresh.
$script:HoverRefresh = New-Timer ($script:HoverRefreshSec * 1000) { Start-Refresh }

# Běží jen při zobrazeném okně: skryje ho, až kurzor opustí ikonu I okno (podle
# polohy, ne času - jinak by při nehybném kurzoru zmizelo a zase naskočilo).
$script:HideTimer = New-Timer 200 {
    $c = [Cursor]::Position
    if (-not $script:Popup.Bounds.Contains($c) -and -not $script:HotRect.Contains($c)) { Hide-Popup }
}

$menu = [ContextMenuStrip]::new()
[void]$menu.Items.Add('Obnovit', $null, { Start-Refresh -Force })
if ($script:HasPoller) { [void]$menu.Items.Add('Znovu načíst cookie…', $null, { Start-CookieGrab }) }
[void]$menu.Items.Add('Otevřít zdroj dat', $null, {
        if ($script:PlanHistoryPath) { Start-Process notepad.exe "`"$($script:PlanHistoryPath)`"" }
    })
[void]$menu.Items.Add([ToolStripSeparator]::new())
[void]$menu.Items.Add('Ukončit', $null, {
        $script:Notify.Dispose()   # jinak by ikona na liště zůstala, dokud na ni nenajede myš
        [Application]::ExitThread()
    })

$script:Notify.ContextMenuStrip = $menu
$script:Notify.Add_MouseMove({ Handle-Hover })
Update-Tray
$script:Notify.Visible = $true
$script:FallbackTimer.Start()
Start-Refresh   # data z minula můžou být stará, ať ikona nezůstane do najetí šedá
[Application]::Run()
