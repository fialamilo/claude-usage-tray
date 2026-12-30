'use strict';
// Sdilena logika pro usage nastroje. Zadna hodnota tajemstvi se nikdy nevypisuje
// na stdout/stderr - cookie i klic zustavaji jen v pameti procesu.
const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');
const https = require('https');
const { execFileSync } = require('child_process');

const HOME = os.homedir();

// Datova slozka desktopove aplikace Claude (MSIX balicek). Podle verze aplikace:
//   1) %LOCALAPPDATA%\Claude-Data\claude_<id>   - novejsi verze (od 10/2026),
//   2) %LOCALAPPDATA%\Packages\Claude_<id>\LocalCache\Roaming\Claude - starsi
//      verze; zevnitr kontejneru se sem presmerovava %APPDATA%\Claude, ale
//      EXTERNI proces (grab pri zavrene aplikaci) vidi fyzicky prazdny Roaming,
//   3) %APPDATA%\Claude - pripadna ne-MSIX instalace.
// Bere se prvni, ktera obsahuje config.json (stara mista po presunu dat
// obsahuji jen znacku .user-data-left.*).
function claudeDataDirs() {
  const local = path.join(HOME, 'AppData', 'Local');
  const sub = (root, re, ...rest) => {
    try { return fs.readdirSync(root).filter((n) => re.test(n)).map((n) => path.join(root, n, ...rest)); }
    catch { return []; }
  };
  return [
    ...sub(path.join(local, 'Claude-Data'), /^claude_/i),
    ...sub(path.join(local, 'Packages'), /^Claude_/i, 'LocalCache', 'Roaming', 'Claude'),
    path.join(HOME, 'AppData', 'Roaming', 'Claude'),
  ];
}

function resolveDataDir() {
  const dirs = claudeDataDirs();
  return dirs.find((d) => fs.existsSync(path.join(d, 'config.json'))) || dirs[dirs.length - 1];
}

const DATA_DIR = resolveDataDir();
const LOCAL_STATE = path.join(DATA_DIR, 'Local State');
const CONFIG = path.join(DATA_DIR, 'config.json');
const COOKIES_DB = path.join(DATA_DIR, 'Network', 'Cookies');
// Soubory nastroje lezi vedle sebe (po instalaci ~/.claude, pri vyvoji src/).
const CRED_PS = path.join(__dirname, 'usage-cred.ps1');
const CRED_TARGET = 'claude-usage-tray/claude.ai-cookie';
const COOKIE_NAME = 'sessionKey';

// PowerShell se vstupem na stdin, vraci jeho vystup. Jen pro odber cookie; casovy limit,
// aby nezustal viset.
function ps(args, input) {
  return execFileSync(
    'powershell.exe',
    ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', ...args],
    { input, timeout: 15000, encoding: 'utf8' }
  );
}

// DPAPI unprotect: chraneny blob i plaintext jdou rourou jako base64.
function dpapiUnprotect(buf) {
  const script =
    '$b=[Convert]::FromBase64String([Console]::In.ReadToEnd());' +
    'Add-Type -AssemblyName System.Security;' +
    '$p=[System.Security.Cryptography.ProtectedData]::Unprotect($b,$null,0);' +
    '[Console]::Out.Write([Convert]::ToBase64String($p));';
  return Buffer.from(ps(['-Command', script], buf.toString('base64')), 'base64');
}

// Klic se desifruje jednou za beh procesu (kazde DPAPI = start PowerShellu).
let masterKey = null;
function getMasterKey() {
  if (masterKey) return masterKey;
  const ls = JSON.parse(fs.readFileSync(LOCAL_STATE, 'utf8'));
  let raw = Buffer.from(ls.os_crypt.encrypted_key, 'base64');
  if (raw.subarray(0, 5).toString('latin1') === 'DPAPI') raw = raw.subarray(5);
  return (masterKey = dpapiUnprotect(raw));
}

// os_crypt v10/v11: 'v1x' + IV(12) + ciphertext + tag(16), AES-256-GCM.
function decryptV10(blob, key) {
  const iv = blob.subarray(3, 15);
  const tag = blob.subarray(blob.length - 16);
  const enc = blob.subarray(15, blob.length - 16);
  const d = crypto.createDecipheriv('aes-256-gcm', key, iv);
  d.setAuthTag(tag);
  return Buffer.concat([d.update(enc), d.final()]);
}

function codedError(code, message) {
  const err = new Error(message);
  err.code = code;
  return err;
}

// Otevre cookie DB jen pro cteni, preda ji fn a zase zavre. Vyhazuje
// .code='NOSQLITE' (stary Node) nebo .code='LOCKED' (DB drzi bezici aplikace).
function withCookieDb(fn) {
  let DatabaseSync;
  try { ({ DatabaseSync } = require('node:sqlite')); }
  catch { throw codedError('NOSQLITE', 'node:sqlite neni k dispozici'); }
  let db;
  try { db = new DatabaseSync(COOKIES_DB, { readOnly: true }); }
  catch { throw codedError('LOCKED', 'Cookies DB nelze otevrit (bezi Claude?)'); }
  try { return fn(db); }
  finally { db.close(); }
}

// Precte a desifruje cookie claude.ai z (odemcene) DB; vychozi je session
// cookie. Vraci retezec hodnoty.
function readCookieFromDb(name = COOKIE_NAME) {
  return withCookieDb((db) => {
    const row = db.prepare(
      "SELECT encrypted_value FROM cookies WHERE host_key LIKE '%claude.ai' AND name = ? LIMIT 1"
    ).get(name);
    if (!row) throw codedError('NOCOOKIE', 'cookie ' + name + ' nenalezena');
    return decryptCookieValue(Buffer.from(row.encrypted_value), getMasterKey());
  });
}

// Desifruje jednu hodnotu cookie a odrizne pripadny 32B SHA-256 prefix domeny,
// ktery novejsi Chromium predrazuje (poznatelny podle netisknutelnych bajtu).
function decryptCookieValue(blob, key) {
  const tag = blob.subarray(0, 3).toString('latin1');
  let plain = (tag === 'v10' || tag === 'v11') ? decryptV10(blob, key) : dpapiUnprotect(blob);
  if (plain.length > 32 && plain.subarray(0, 32).some((b) => b < 0x20 || b > 0x7e)) plain = plain.subarray(32);
  return plain.toString('utf8').replace(/[\r\n\0]+$/, '').trim();
}

// Vraci kompletni Cookie hlavicku "n=v; n2=v2" pro vsechny claude.ai cookies.
// Pouziva se jako pojistka, kdyz samotny sessionKey endpoint neprijme.
function readAllCookies() {
  return withCookieDb((db) => {
    const key = getMasterKey();
    const rows = db.prepare(
      "SELECT name, encrypted_value FROM cookies WHERE host_key LIKE '%claude.ai' ORDER BY name"
    ).all();
    const parts = [];
    for (const r of rows) {
      try {
        const v = decryptCookieValue(Buffer.from(r.encrypted_value), key);
        if (v) parts.push(r.name + '=' + v);
      } catch { /* preskoc necitelnou cookie */ }
    }
    return parts.join('; ');
  });
}

// Ulozi cookie do Credential Manageru (cte ji odtamtud tray a predava polleru).
function credWrite(value) {
  ps(['-File', CRED_PS, '-Target', CRED_TARGET], Buffer.from(value, 'utf8').toString('base64'));
}

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ORG_FILE = path.join(__dirname, 'usage-org.json');

// Vsechny organizace zminene v config.json aplikace (klice dxt:allowlist*:<uuid>),
// bez duplicit. Muze jich byt vic - aplikace si pamatuje i drivejsi prihlaseni.
function findOrgs() {
  try {
    const keys = Object.keys(JSON.parse(fs.readFileSync(CONFIG, 'utf8')));
    const orgs = keys.map((k) => k.match(/dxt:allowlist\w+:([0-9a-f-]{36})/i)?.[1].toLowerCase());
    return [...new Set(orgs.filter(Boolean))];
  } catch { return []; }
}

// Organizace overena pri odberu cookie (usage-org.json), nebo null.
function readSavedOrg() {
  try {
    const org = JSON.parse(fs.readFileSync(ORG_FILE, 'utf8')).org;
    return UUID_RE.test(org) ? org : null;
  } catch { return null; }
}

function saveOrg(org) {
  fs.writeFileSync(ORG_FILE, JSON.stringify({ org }));
}

// Organizace pro dotaz: overena pri odberu, jinak prvni z config.json.
function findOrg() {
  return readSavedOrg() || findOrgs()[0] || null;
}

// ISO cas nebo unix cas (v s i ms) -> unix sekundy, jinak null.
function toUnixSeconds(v) {
  const ms = typeof v === 'number' ? (v > 1e12 ? v : v * 1000) : Date.parse(v);
  return Number.isFinite(ms) ? Math.floor(ms / 1000) : null;
}

// Jeden limit z odpovedi endpointu ve tvaru pro usage-cache.json.
function toLimit(w) {
  if (w?.utilization == null) return undefined;
  return { used_percentage: w.utilization, resets_at: toUnixSeconds(w.resets_at) };
}

// Dotaz na usage endpoint. cookieHeader je hotova hodnota hlavicky Cookie ("n=v" nebo
// "n=v; n2=v2"), nikam se neloguje. Vraci { status, challenged } a k tomu bud data
// (obsah pro usage-cache.json) a rawKeys (klice odpovedi), nebo body / error.
function fetchUsage(cookieHeader, org) {
  return new Promise((resolve) => {
    const failed = (e) => resolve({ status: 0, error: e.message });
    const req = https.get(`https://claude.ai/api/organizations/${org}/usage`, {
      headers: {
        Cookie: String(cookieHeader).replace(/[^\x20-\x7e]/g, ''),   // obranne: jen tisknutelne ASCII
        Accept: 'application/json',
        Referer: 'https://claude.ai/',
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) claude-usage-tray',
      },
      timeout: 15000,
    }, (res) => {
      let body = '';
      res.on('error', failed);   // spojeni spadlo uprostred odpovedi
      res.setEncoding('utf8');   // vicebajtovy znak rozdeleny mezi bloky se nerozbije
      res.on('data', (c) => (body += c));
      res.on('end', () => {
        // Cloudflare "challenge" = claude.ai docasne blokuje automaticke dotazy
        // (typicky pri caste obnove); cookie je pritom v poradku.
        const r = { status: res.statusCode, challenged: res.headers['cf-mitigated'] === 'challenge' };
        if (r.status !== 200) return resolve({ ...r, body });
        try {
          const j = JSON.parse(body);
          const data = { updated_at: Math.floor(Date.now() / 1000), five_hour: toLimit(j.five_hour), seven_day: toLimit(j.seven_day) };
          resolve({ ...r, data, rawKeys: Object.keys(j) });
        } catch (e) {
          resolve({ ...r, error: e.message });
        }
      });
    });
    req.on('error', failed);
    req.on('timeout', () => req.destroy(new Error('timeout')));
  });
}

module.exports = {
  readCookieFromDb, readAllCookies, credWrite, fetchUsage,
  findOrg, findOrgs, readSavedOrg, saveOrg, UUID_RE,
  resolveDataDir, decryptCookieValue,
  CACHE: path.join(__dirname, 'usage-cache.json'),
  STATUS: path.join(__dirname, 'usage-cookie-status.json'),
  CRED_TARGET, COOKIE_NAME,
};
