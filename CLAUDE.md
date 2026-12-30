# claude-usage-tray

Tray ikona pro Windows s využitím limitů Claude (5 h a týden) pro hlavní účet
i další účty Claude Code. `README.md` je **uživatelská příručka** (česky, bez
technických detailů), technické věci patří sem. Komentáře i texty jsou česky.

## Příkazy

```bash
npm test
```

```bash
npm run snapshot
```

- `npm test`: Node 22+, bez závislostí. Běží nad dočasným domovem (`USERPROFILE`),
  nesahá na skutečné účty, cookie ani běžící tray a neposílá nic na claude.ai (místo
  něj odpovídá místní server, `runMocked`). Test odběru si do Credential Manageru uloží
  zkušební položku s vlastním názvem a zase ji smaže.
  Jeden soubor: `node --test test/tray.test.js`.
- `npm run snapshot`: vykreslí okno se skutečnými účty do `snapshot.png` a vypíše
  jeho text a stav ikony. Nejrychlejší kontrola změny vzhledu; nedělá dotaz ani ikonu.
- Nasazení na tomto PC: `install.cmd` (opakovaně bezpečné, tray restartuje).

## Struktura

| cesta | co to je |
|---|---|
| `src/usage-tray.ps1` | ikona, okno, výběr zdroje dat, čtení cookie z Credential Manageru (Windows PowerShell 5.1, WinForms) |
| `src/usage-poller.js` | jeden dotaz na claude.ai s cookie ze stdin → `usage-cache.json` + `usage-cookie-status.json` |
| `src/usage-lib.js` | data desktopové aplikace, dešifrování a uložení cookie, dotaz |
| `src/usage-cookie-grab.js`, `grab-cookie.cmd` | jednorázový odběr cookie při zavřené aplikaci |
| `src/usage-cred.ps1` | zápis cookie do Credential Manageru (P/Invoke) |
| `src/statusline.js` | řádek stavu Claude Code, zároveň plní `usage-statusline-cache.json` |
| `templates/claude-account.cmd` | příkaz dalšího účtu; účet určuje název souboru |
| `install.ps1`, `uninstall.ps1`, `scripts/` | instalace do `~/.claude`, společné funkce, úprava `settings.json` |

Skripty hledají sebe a svá data vedle sebe (`$PSScriptRoot` / `__dirname`), takže
fungují z `src/` i po instalaci. Statusline má každý účet jako vlastní kopii ve své
složce a zapisuje cache vedle sebe; proto se při změně musí znovu instalovat.

Výběr zdroje (`Get-MainUsage`): cookie cache, když poslední dotaz prošel, jinak
nejčerstvější z cookie cache, statusline cache a `plan-usage-history.json`. Procenta
a čas resetu musí být ze stejného zdroje, jinak se smíchají dvě různá období.
Další účty mají jen statusline. Skončené období (`Over`) se ukáže jako „obnoveno" a do
barvy ikony ani šířky sloupce se nepočítá.

Obnova: najetí myší spustí poller a okno se ukáže až po něm; pak každých
`hoverRefreshSec`, dokud je okno vidět. Sama od sebe po startu a pak každých
`backgroundRefreshSec`; bez připojení (`status: 0`) každou minutu.
Cookie polleru pošle tray na stdin (`Native.SendCookie`) a rouru vždy hned zavře.
Refresh končí doběhnutím procesu polleru, žádný umělý timeout; proto musí mít časový
limit všechno, na co poller čeká (síť).

Běžet může jen jedna ikona (mutex `claude-usage-tray`). Spuštění ze `src/` vedle
nainstalované tedy hned skončí; na vzhled stačí `npm run snapshot`.

## Pravidla

- **Nic specifického pro konkrétní PC nebo osobu do kódu** (jména, cesty, ID
  organizací, seznam účtů). Patří do `usage-tray.config.json`, který není v gitu.
- **Hodnota cookie se nikdy nevypisuje** ani neloguje, neposílá jinam než na
  claude.ai a neukládá mimo Credential Manager.
- **Ochranu Cloudflare neobcházet.** Na `cf-mitigated: challenge` se reaguje pauzou
  (`BlockPauseSec`). Častější dotazy blokaci vyvolávají, proto je minimum 5 s.
- Do `config.json` desktopové aplikace ani do `.credentials.json` nezapisovat
  (souběžný zápis může uživatele odhlásit).
- `.ps1` s diakritikou musí mít **UTF-8 BOM**, jinak je PowerShell 5.1 čte jako ANSI.
  `usage-cred.ps1` je záměrně čisté ASCII. Hlídá to `test/files.test.js`.
- Instalátor nesmí přepsat cizí statusline ani rozbít `settings.json`.
- Po změně chování aktualizovat `README.md`.

## Ověřená zjištění (ať se nezjišťují znovu)

- `claude.ai/api/organizations/{org}/usage` nepřijme OAuth token Claude Code (403),
  jen cookie `sessionKey`. Endpoint je neoficiální a může se změnit.
- Databáze cookies je za běhu aplikace výhradně zamčená, proto odběr jen při zavřené.
- Chromium předřazuje hodnotě cookie 32 B hash domény; musí se odříznout.
- Data aplikace se stěhují mezi verzemi, viz `claudeDataDirs()` v `usage-lib.js` a
  `$script:PlanHistoryPath` v tray (stejné pořadí). Staré místo může zůstat prázdné.
- `config.json` obsahuje i organizace dřívějších přihlášení. Správná se ověří při
  odběru (404 = nepatří k účtu) a uloží do `usage-org.json`.
- `plan-usage-history.json` je jen nouzová záloha: zamrzá, když uživatel ~10 min nic
  nedělá, a novější verze aplikace ho zapisují jen zřídka (12/2026: jednou pár vzorků
  denně, jindy 101 dní starý). Vzorek může být i bez hodnot (`u` prázdné), ten se přeskočí.
- Skutečně vypršelá cookie vrací 403 s `error_code: account_session_invalid`; blokace
  Cloudflare je taky 403, ale s hlavičkou `cf-mitigated: challenge`.
- Windows odmítnou nahradit soubor, který má někdo otevřený, i když je otevřený
  sdíleně. Proto `writeJsonAtomic` zkouší víckrát a uklízí po sobě.
- Start PowerShellu s překladem C# trvá skoro vteřinu. Proto cookie čte přímo tray (dřív
  kvůli ní poller při každé obnově spouštěl `usage-cred.ps1`) a všechno C# je v něm
  v jednom `Add-Type`.
- `TextRenderer.MeasureText` bez kontextu (`Graphics`) ignoruje `NoPadding` a každý text
  vyjde asi o 7 px širší.
- Systémový tooltip má limit 63 znaků a proporcionální font, proto vlastní okno
  s Consolas. Okno se skrývá podle polohy kurzoru, ne podle času (jinak bliká).
- V PowerShellu má čárka přednost před mínusem: `@($x - 1, $y)` je chyba, je nutné
  `@(($x - 1), $y)`. Funkce při návratu rozbalí pole, volání proto do `@(...)`.
- `Shell_NotifyIconGetRect` potřebuje HWND a ID ikony; ty jsou v privátních polích
  `NotifyIcon` (reflexe).
