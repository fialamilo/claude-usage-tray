# Claude usage – uživatelská příručka

Malá ikona v oznamovací oblasti Windows (tray), která ukazuje, kolik máš
vyčerpáno z limitů Claude: **5hodinového** a **týdenního**. Hodnoty odpovídají
tomu, co ukazuje samotná aplikace Claude (a příkaz `/usage`). Umí i víc účtů
najednou.

Není to oficiální součást Clauda, je to samostatný doplněk.

- [Instalace](#instalace)
- [Jak to vypadá a jak se to používá](#jak-to-vypadá-a-jak-se-to-používá)
- [Další účty](#další-účty)
- [Nastavení](#nastavení)
- [Když vyprší cookie](#když-vyprší-cookie)
- [Řešení potíží](#řešení-potíží)
- [Bezpečnost](#bezpečnost)
- [Aktualizace a odinstalace](#aktualizace-a-odinstalace)

---

## Instalace

### Co potřebuješ
- Windows 10/11.
- **Node.js** verze **22 nebo novější** (`node` v terminálu; funguje i nvm-windows).
- Doporučeně **desktopovou aplikaci Claude**, ve které jsi přihlášený. Bez ní
  nástroj funguje taky, jen se hodnoty obnovují pouze při spuštěném `claude`.

### 1) Spusť instalátor
Naklonuj nebo stáhni tenhle repozitář a spusť **`install.cmd`** (dvojklikem nebo
z terminálu). Instalátor:

- zkopíruje nástroj do `%USERPROFILE%\.claude\`,
- zapne řádek stavu (statusline) v Claude Code; jinou statusline, kterou už
  případně máš, nepřepíše,
- nastaví spouštění po přihlášení do Windows a ikonu rovnou spustí.

Ikona se objeví nejspíš mezi skrytými ikonami (šipka „rozbalit"). Můžeš ji myší
přetáhnout přímo na lištu.

Nechceš-li některou část, spusť instalátor s parametrem: `-CliOnly` (bez dotazů na
claude.ai a bez cookie), `-NoStatusLine` (bez řádku stavu), `-NoAutostart` (bez
spouštění po přihlášení).

### 2) Načti cookie (jen s desktopovou aplikací, jednorázově)
Ikona potřebuje přihlášení z desktopové aplikace. To jde přečíst jen, když je
aplikace **zavřená**.

1. **Úplně zavři aplikaci Claude** (i z tray). Pozor, tím skončí i sezení
   Claude Code, která v ní běží.
2. Pravý klik na ikonu → **Znovu načíst cookie…** (nebo spusť
   `%USERPROFILE%\.claude\grab-cookie.cmd`).
3. V okně stiskni klávesu, počkej na hlášení **„Hotovo"** s aktuálními procenty
   a okno zavři.
4. **Spusť aplikaci Claude znovu.**

---

## Jak to vypadá a jak se to používá

### Ikona
Barevný prstenec. Výseč a barva odpovídají **vyššímu** z obou limitů hlavního účtu:

| barva | význam |
|---|---|
| zelená | pod 50 % (nebo se limit právě obnovil) |
| žlutá | 50–79 % |
| červená | 80 % a víc |
| šedá | data se nepodařilo načíst nebo jsou starší než 15 min |
| točící se kolečko | právě se načítají data |

### Okno s hodnotami
**Najeď myší na ikonu.** Ikona se na okamžik roztočí, načtou se čerstvá data a
nad ikonou se ukáže okno:

```
Claude usage: Jana Nováková (Standard)
5 h:   64 % do 14:20 (100 % ve 13:05)
Týden: 46 % do čt 12:00
──────────────────────────────────────
Claude usage: Pracovní účet (Max 5×)
5 h:    7 % do 14:31
Týden: 83 % do čt 12:31
```

- nahoře je hlavní účet (příkaz `claude` a desktopová aplikace), pod linkami
  případné [další účty](#další-účty),
- za `Claude usage:` je jméno z profilu účtu na claude.ai (**Nastavení →
  Profil**) a v závorce úroveň jeho limitů. Změna jména se propíše, až si Claude
  Code profil znovu načte (případně pomůže odhlásit a znovu přihlásit),
- za `do` je čas, kdy se limit vynuluje; šedé `obnoveno` místo procent znamená, že
  se to od posledních známých dat už stalo a nové hodnoty zatím nejsou,
- červená závorka `(100 % ve 13:05)` varuje, že při dosavadním tempu limit
  **dojde ještě před vynulováním**, a kdy přibližně,
- **dokud myší visíš nad ikonou**, hodnoty se samy obnovují **každých 10 s**; po
  odjetí okno zmizí a při dalším najetí se data načtou znovu,
- i když na ikonu nenajíždíš, data se načtou **hned po jejím spuštění** (tedy i po
  přihlášení do Windows) a pak **každých 15 minut**. Když zrovna není připojení
  k internetu, zkouší to ikona znovu každou minutu.

Pod hodnotami se může objevit poznámka:

| poznámka | co znamená |
|---|---|
| `chybí cookie` | ještě neproběhlo načtení cookie (instalace, krok 2) |
| `cookie vypršela` | je potřeba cookie [načíst znovu](#když-vyprší-cookie) |
| `API nedostupné` | claude.ai zrovna neodpovídá (síť, výpadek), zkus to později |
| `claude.ai blokuje dotazy` | claude.ai dočasně odmítá automatické dotazy (ochrana proti robotům, typicky po častém obnovování); cookie je v pořádku. Nástroj se pak 15 minut neptá |
| `další pokus v 16:24` | do tohoto času trvá pauza po blokaci. **Obnovit** v menu zkusí claude.ai hned |
| `cookie nedostupná` | chybí údaje desktopové aplikace (není nainstalovaná / přihlášená?) |
| `… → statusline` | cookie nejde a nejčerstvější hodnoty jsou z řádku stavu CLI `claude` |
| `neaktuální (25 min)` | poslední známá data jsou takto stará |
| `zatím žádná data` | ještě se nic nenačetlo |
| `chyba v usage-tray.config.json` | v souboru [nastavení](#nastavení) je překlep, platí výchozí hodnoty |

### Menu (pravý klik na ikonu)

- **Obnovit**: hned načte data (i během pauzy po blokaci).
- **Znovu načíst cookie…**: spustí načtení cookie (jen s desktopovou aplikací).
- **Otevřít zdroj dat**: otevře záložní data aplikace Claude v Poznámkovém bloku.
- **Ukončit**: zavře ikonu. Po příštím přihlášení se zase spustí; hned ji spustíš
  přes `Win+R` → `shell:startup` → dvojklik na **Claude usage**.

### Řádek stavu v Claude Code
Dole v CLI `claude` přibude řádek s modelem a za lomítkem jeho úsilím (effort),
složkou, git větví, jménem účtu, zaplněním kontextu a oběma limity, například:

```
Opus / xhigh · muj-projekt · main │ Jana Nováková · Ctx: 14 % · 5 h: 9 % do 17:40 · Týden: 1 % do čt 12:00
```

Úsilí je to, které máš v sezení nastavené: `low`, `medium`, `high`, `xhigh` nebo
`max`. U modelu, který ho nepodporuje, se ukáže jen název modelu.

Limity v něm poskytují novější verze Claude Code s předplatným Pro/Max/Team.

### Odkud se data berou
Hlavní zdroj je **claude.ai přes přihlášení desktopové aplikace** (cookie). Když ten
nejde, okno samo přepne na **nejčerstvější hodnoty, které zná**: z řádku stavu CLI
`claude` (obnovuje se, jen když `claude` běží), nebo poslední načtené z claude.ai. Pod
nimi napíše důvod a stáří. U dalších účtů je jediným zdrojem jejich řádek stavu.

---

## Další účty

Claude Code můžeš mít přihlášený pod víc účty najednou, každý má svůj příkaz a
vlastní složku s přihlášením, nastavením i historií. Účet přidáš instalátorem:

```powershell
.\install.cmd -AddAccount claude1
```

1. Vznikne příkaz `claude1` ve složce `%USERPROFILE%\bin` (instalátor upozorní,
   když není v `PATH`; jinou složku určíš parametrem `-BinDir`).
2. Spusť `claude1` a přihlas se druhým účtem.
3. V okně nad ikonou se účet ukáže sám pod vlastní linkou.

Název musí začínat `claude` (`claude2`, `claude-prace`…). Víc účtů najednou:
`-AddAccount claude1,claude2`.

Další účty nejsou přihlášené v desktopové aplikaci, takže se jejich hodnoty
obnovují **jen když máš příslušný příkaz spuštěný**. Jinak okno ukazuje poslední
známý stav s poznámkou `neaktuální (…)`.

---

## Nastavení

Nic nastavovat nemusíš. Když chceš něco změnit, zkopíruj v `%USERPROFILE%\.claude\`
soubor `usage-tray.config.example.json` jako **`usage-tray.config.json`**, nech
v něm jen to, co měníš, a ikonu [ukonči a spusť znovu](#menu-pravý-klik-na-ikonu).
Aktualizace ho nepřepíše.

| klíč | význam | výchozí |
|---|---|---|
| `hoverRefreshSec` | po kolika sekundách se obnovuje, když visíš nad ikonou (nejméně 5). Čím kratší, tím spíš claude.ai dotazy zablokuje | `10` |
| `backgroundRefreshSec` | po kolika sekundách se obnovuje na pozadí (nejméně 60) | `900` |
| `accounts` | přesný seznam dalších účtů a jejich pořadí. `dir` je složka účtu, `name` nepovinný vlastní nadpis. `[]` další účty skryje. Pro účet ve složce mimo `%USERPROFILE%\.claude…` pak spusť znovu `install.cmd` | najdou se samy |

---

## Když vyprší cookie

Cookie vydrží týdny. Až vyprší, okno ukáže `cookie vypršela` a stačí zopakovat
[krok 2 instalace](#2-načti-cookie-jen-s-desktopovou-aplikací-jednorázově): zavřít
Claude → **Znovu načíst cookie…** → spustit Claude.

---

## Řešení potíží

| projev | co udělat |
|---|---|
| instalátor hlásí `Node.js nenalezen`, i když ho máš přes nvm-windows | verze je jen stažená, ne zapnutá: `nvm list` ukáže nainstalované, `nvm use <verze>` ji zapne; pak spusť `install.cmd` znovu |
| načítání cookie hlásí `nepodarilo se zjistit org UUID` | ověř, že je aplikace Claude nainstalovaná a že ses v ní aspoň jednou přihlásil; po velké aktualizaci mohla data přesunout jinam a je potřeba novější verze nástroje |
| načítání cookie hlásí, že je databáze zamčená | aplikace Claude pořád běží, úplně ji zavři (i z tray) a zkus znovu |
| načítání cookie hlásí, že Node neumí `node:sqlite` | máš starý Node, přepni na 22+ (např. `nvm use 24`) |
| načítání cookie vypíše u některé organizace `HTTP 404` | to je v pořádku, aplikace si pamatuje i organizace dřívějších přihlášení; použije se ta správná |
| načítání cookie skončí chybou `HTTP 404` nebo `HTTP 403` | v aplikaci Claude se odhlas, znovu přihlas a načtení zopakuj |
| načítání cookie hlásí, že claude.ai dočasně blokuje dotazy | cookie je v pořádku, zkus to znovu později (třeba za hodinu) |
| blokace se opakuje i po pauze | nenechávej myš dlouho stát nad ikonou, případně zvětši `hoverRefreshSec` |
| ikona je pořád šedá | ověř, že v terminálu funguje `node`; pak menu → **Obnovit** a podívej se na poznámku v okně |
| po najetí na ikonu se nic neukáže | najeď na ikonu pomalu; pomůže přetáhnout ji ze skrytých ikon přímo na lištu |
| v okně je rozsypaná diakritika, ikona se po přihlášení neobjeví | spusť znovu `install.cmd` |
| po přepnutí světlého a tmavého režimu Windows má okno staré barvy | ikonu ukonči a spusť znovu |
| nový účet se v okně neukazuje | objeví se až po prvním spuštění a přihlášení; když máš v nastavení `accounts`, doplň ho tam |

---

## Bezpečnost

- Cookie znamená **přístup k tvému účtu Claude**. Používají ji jen tyto skripty
  pod tvým uživatelským účtem Windows, nikde se nezobrazuje.
- Je uložená šifrovaně ve **Správci pověření Windows** (přečte ji jen tvůj
  uživatel) a posílá se jen na `claude.ai`. V repozitáři ani v souborech není.
- Na jiný počítač se nepřenáší, tam si ji načti znovu.
- Bez desktopové aplikace, nebo s `install.cmd -CliOnly`, se žádná cookie nepoužívá.

---

## Aktualizace a odinstalace

**Aktualizace:** stáhni novou verzi (`git pull`) a spusť znovu `install.cmd`. Data,
nastavení i cookie zůstanou. Parametry jako `-CliOnly` si instalátor nepamatuje,
zadej je znovu. Předchozí verzi nahrazených souborů najdeš v
`%USERPROFILE%\.claude\usage-tray-backup` (drží se jen poslední).

**Odinstalace:** `uninstall.cmd`. Smaže nástroj, spouštění po přihlášení, řádek
stavu i uloženou cookie (`-KeepCookie` ji nechá). Další účty, jejich příkazy a
přihlášení zůstanou, stejně tak složka `usage-tray-backup` a zálohy
`settings.json.bak-usage-tray`.
