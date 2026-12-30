#!/usr/bin/env node
// Statusline pro Claude Code.
// Vedle vykresleni pruhu zapisuje limity do usage-statusline-cache.json VE SVE
// SLOZCE (~/.claude pro `claude`, ~/.claude1 pro `claude1`... - kazdy ucet ma svou
// kopii skriptu, roznasi ji install.ps1), odkud je cte tray ikona (usage-tray.ps1).
// Zadne prihlasovaci udaje se nectou – cisla chodi primo ve vstupnim JSONu z API
// odpovedi.

const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFileSync } = require('child_process');

const CACHE = path.join(__dirname, 'usage-statusline-cache.json');

const C = {
  reset: '\x1b[0m',
  dim: '\x1b[2m',
  gray: '\x1b[38;5;245m',
  white: '\x1b[38;5;255m',  // popisky ctx / 5 h: / Tyden: (jako v okne tray ikony)
  muted: '\x1b[38;5;248m',  // casy resetu a usili: svetle seda (dim byl v terminalu skoro necitelny)
  blue: '\x1b[38;5;110m',
  green: '\x1b[38;5;114m',
  amber: '\x1b[38;5;179m',
  red: '\x1b[38;5;203m',    // >= 80 % a varovani, ze limit dojde pred resetem
};

const DAYS = ['ne', 'po', 'út', 'st', 'čt', 'pá', 'so'];
// Hodiny, pred kterymi se rika "ve" (ve dve, ve dvanact, ve dvacet...), jinak "v".
const VE_HOURS = [2, 3, 4, 12, 13, 14, 20, 21, 22, 23];

// Okna limitu: klic v rate_limits, popisek a delka okna v sekundach.
const WINDOWS = [
  ['five_hour', '5 h:', 5 * 3600],
  ['seven_day', 'Týden:', 7 * 86400],
];

let raw = '';
process.stdin.setEncoding('utf8');
process.stdin.on('data', (chunk) => (raw += chunk));
process.stdin.on('end', () => {
  let data = {};
  try {
    data = JSON.parse(raw);
  } catch {
    // prazdny nebo poskozeny vstup – porad chceme vykreslit aspon neco
  }
  try {
    writeCache(data);
  } catch {
    // cache je best-effort, statusline kvuli ni nesmi spadnout
  }
  process.stdout.write(render(data));
});

// --- vykresleni ------------------------------------------------------------

function render(data) {
  const dir = data.workspace?.current_dir || data.cwd;

  const head = [];
  if (data.model?.display_name) {
    // Za lomitkem usili (low, medium, high...); u modelu, ktere ho nepodporuji, pole chybi.
    const effort = data.effort?.level ? muted(' / ' + data.effort.level) : '';
    head.push(C.blue + data.model.display_name + C.reset + effort);
  }
  if (dir) head.push(C.gray + path.basename(dir) + C.reset);
  const branch = gitBranch(dir);
  if (branch) head.push(C.dim + branch + C.reset);

  // Ucet (profil), pod kterym sezeni bezi a ke kteremu patri limity - na zacatku
  // prave casti, pred Ctx.
  const tail = [C.white + accountName() + C.reset];

  const ctx = data.context_window?.used_percentage;
  if (typeof ctx === 'number') {
    tail.push(C.white + 'Ctx:' + C.reset + ' ' + paint(ctx, `${Math.round(ctx)} %`));   // popisek jako u limitu
  }

  // Limity: "5 h: 34 % do 03:20 (100 % ve 02:50)" - popisek bile, procento
  // barevne, cas resetu svetle sede a odhad, ze limit dojde jeste pred resetem,
  // cervene jako varovani.
  const rl = data.rate_limits || {};
  for (const [key, label, len] of WINDOWS) {
    const pct = rl[key]?.used_percentage;
    if (typeof pct !== 'number') continue;
    const reset = shortReset(rl[key].resets_at);
    const full = exhaustAt(pct, rl[key].resets_at, len, Date.now() / 1000);
    tail.push(C.white + label + C.reset + ' ' + paint(pct, `${Math.round(pct)} %`) +
      (reset ? muted(' do ' + reset) : '') + (full ? C.red + ` (100 % ${full})` + C.reset : ''));
  }

  const sep = C.dim + ' │ ' + C.reset;
  return [head.join(C.dim + ' · ' + C.reset), tail.join(C.dim + ' · ' + C.reset)]
    .filter(Boolean)
    .join(sep);
}

function paint(pct, text) {
  const color = pct >= 80 ? C.red : pct >= 50 ? C.amber : C.green;
  return color + text + C.reset;
}

// Svetle seda pro casy resetu a usili (stejna jako v okne tray ikony).
function muted(text) {
  return C.muted + text + C.reset;
}

function shortReset(resetsAt) {
  if (typeof resetsAt !== 'number') return '';
  const d = new Date(resetsAt * 1000);
  if (Number.isNaN(d.getTime())) return '';
  const hm = String(d.getHours()).padStart(2, '0') + ':' + String(d.getMinutes()).padStart(2, '0');
  const sameDay = d.toDateString() === new Date().toDateString();
  return sameDay ? hm : `${DAYS[d.getDay()]} ${hm}`;
}

// Kdy limit dojde: pri dosavadni prumerne rychlosti od zacatku okna (resets_at -
// delka okna) dosahne 100 %. Vraci "ve 12:51" / "v pá 14:00" jen tehdy, kdyz to
// nastane pred resetem, jinak ''. Prvnich 5 % delky okna se nepocita (par minut
// dat by davalo nesmyslne odhady).
function exhaustAt(pct, resetsAt, len, now) {
  if (typeof resetsAt !== 'number' || !(pct > 0) || pct >= 100) return '';
  const start = resetsAt - len;
  const elapsed = now - start;
  if (elapsed < len * 0.05 || elapsed > len) return '';
  const full = start + (elapsed * 100) / pct;
  if (full >= resetsAt || full <= now) return '';
  return withPrep(full);
}

// Cas s predlozkou: "ve 12:51", "v 09:30", "v pá 14:00", "ve st 08:00".
function withPrep(ts) {
  const text = shortReset(ts);
  if (!text) return '';
  const d = new Date(ts * 1000);
  const ve = text.includes(' ') ? [3, 4].includes(d.getDay()) : VE_HOURS.includes(d.getHours());
  return (ve ? 've ' : 'v ') + text;
}

// Jmeno uctu, pod kterym statusline bezi, stejne jako v hlavicce tray ikony:
// oauthAccount.fullName (jinak displayName) z .claude.json profilu. Profil urcuje
// CLAUDE_CONFIG_DIR (nastavuji ho prikazy dalsich uctu); bez nej je to hlavni
// profil `claude` s ~/.claude.json. Soubor je velky, proto se jmeno jen vytahne
// regexem. Kdyz chybi, vrati nazev profilu podle slozky skriptu (claude, claude1...).
function accountName() {
  const cfg = process.env.CLAUDE_CONFIG_DIR;
  const file = cfg ? path.join(cfg, '.claude.json') : path.join(os.homedir(), '.claude.json');
  try {
    const text = fs.readFileSync(file, 'utf8');
    for (const key of ['fullName', 'displayName']) {
      const m = text.match(new RegExp(`"${key}"\\s*:\\s*"((?:[^"\\\\]|\\\\.)*)"`));
      const name = m ? JSON.parse(`"${m[1]}"`).trim() : '';
      if (name) return name;
    }
  } catch { /* soubor se zrovna prepisuje nebo chybi */ }
  return path.basename(__dirname).replace(/^\./, '');
}

// Vetev pro hlavicku. Statusline se vola casto, proto se primarne cte .git/HEAD
// primo (bez spousteni gitu); jen v neobvykle situaci se zeptame gitu.
function gitBranch(dir) {
  if (!dir) return '';
  try {
    const head = readGitHead(dir);
    if (head !== null) return head;
  } catch { /* neobvykla situace -> git */ }
  try {
    return execFileSync('git', ['rev-parse', '--abbrev-ref', 'HEAD'], {
      cwd: dir,
      encoding: 'utf8',
      timeout: 800,
      stdio: ['ignore', 'pipe', 'ignore'],
    }).trim();
  } catch {
    return '';
  }
}

// Stejny vysledek jako `git rev-parse --abbrev-ref HEAD`: nazev vetve, 'HEAD'
// u odpojeneho HEAD, '' mimo repozitar. null = neznamy tvar -> at rozhodne git.
function readGitHead(dir) {
  for (let d = path.resolve(dir); ; d = path.dirname(d)) {
    const dotGit = path.join(d, '.git');
    let st = null;
    try { st = fs.statSync(dotGit); } catch { /* tady neni */ }
    if (st) {
      let gitDir = dotGit;
      if (st.isFile()) {   // worktree / submodul: "gitdir: <cesta>"
        const m = fs.readFileSync(dotGit, 'utf8').match(/^gitdir:\s*(.+?)\s*$/m);
        if (!m) return null;
        gitDir = path.resolve(d, m[1]);
      }
      const head = fs.readFileSync(path.join(gitDir, 'HEAD'), 'utf8').trim();
      const ref = head.match(/^ref:\s*refs\/heads\/(.+)$/);
      if (ref) return ref[1];
      return /^[0-9a-f]{40,64}$/.test(head) ? 'HEAD' : null;
    }
    if (path.dirname(d) === d) return '';   // dosli jsme ke koreni disku
  }
}

// --- cache pro tray --------------------------------------------------------

function writeCache(data) {
  const rl = data.rate_limits;
  if (!rl) return; // nic k ulozeni – necháme posledni znamy stav byt

  const out = { updated_at: Math.floor(Date.now() / 1000) };
  for (const key of ['five_hour', 'seven_day']) {
    const w = rl[key];
    if (w && typeof w.used_percentage === 'number') {
      out[key] = { used_percentage: w.used_percentage, resets_at: w.resets_at };
    }
  }
  if (!out.five_hour && !out.seven_day) return;

  writeJsonAtomic(CACHE, out);
}

// Atomicky zapis, aby tray nikdy neprecetl rozepsany soubor (PID v nazvu kvuli
// soubeznym procesum). Windows nahrazeni odmitnou, kdyz ma cil zrovna nekdo
// otevreny; proto par pokusu a pri neuspechu po sobe uklidit.
function writeJsonAtomic(file, obj) {
  const tmp = `${file}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(obj));
  for (let left = 5; ; left--) {
    try { return fs.renameSync(tmp, file); }
    catch (e) {
      if (!left) { fs.rmSync(tmp, { force: true }); throw e; }
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 20);   // 20 ms
    }
  }
}
