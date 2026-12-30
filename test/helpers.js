'use strict';
// Testy bezi nad docasnym "domovem" (USERPROFILE), takze nesahnou na skutecne
// ucty, ulozenou cookie ani bezici tray, a nic neposilaji na claude.ai.
const { describe } = require('node:test');
const crypto = require('crypto');
const fs = require('fs');
const http = require('http');
const os = require('os');
const path = require('path');
const { execFile } = require('child_process');

const ROOT = path.join(__dirname, '..');
const now = () => Math.floor(Date.now() / 1000);

function write(file, data) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, typeof data === 'string' ? data : JSON.stringify(data));
}
const readJson = (file) => JSON.parse(fs.readFileSync(file, 'utf8'));

// Novy domov; po testu se smaze.
function makeHome(t) {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'usage-tray-test-'));
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  const env = {
    ...process.env,
    USERPROFILE: home,
    LOCALAPPDATA: path.join(home, 'AppData', 'Local'),
    APPDATA: path.join(home, 'AppData', 'Roaming'),
  };
  delete env.CLAUDE_CONFIG_DIR;
  return { home, env, dir: path.join(home, '.claude'), p: (...a) => path.join(home, ...a) };
}

// Nastroj "nainstalovany" v ~/.claude docasneho domova (jen kopie souboru).
function copyTool(h) {
  fs.cpSync(path.join(ROOT, 'src'), h.dir, { recursive: true });
}

// Skupina testu, ktere bezi soubezne: vetsinu casu jen cekaji na spusteny proces.
const parallel = (name, tests) => describe(name, { concurrency: 4 }, tests);

// Spusti proces, pocka na nej a vrati { status, stdout, stderr }.
function run(cmd, args, { input = '', ...opts } = {}) {
  return new Promise((resolve, reject) => {
    const p = execFile(cmd, args, { encoding: 'utf8', ...opts }, (err, stdout, stderr) => {
      if (err && typeof err.code !== 'number') reject(err);   // vubec se nespustil
      else resolve({ status: err ? err.code : 0, stdout, stderr });
    });
    p.stdin.on('error', () => {});   // proces skoncil driv, nez si vstup precetl
    p.stdin.end(input);
  });
}
const ps = (h, file, ...args) =>
  run('powershell.exe', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', file, ...args], { env: h.env });

// Spusti skript nastroje, kteremu misto claude.ai odpovida answer(req, res) na mistnim
// serveru. K vysledku prida prijate pozadavky.
async function runMocked(t, h, script, answer, input) {
  const requests = [];
  const server = http.createServer((req, res) => { requests.push(req); answer(req, res); });
  await new Promise((done) => server.listen(0, '127.0.0.1', done));
  t.after(() => server.close());
  const args = ['--no-warnings', '-r', path.join(__dirname, 'mock-claude.js'), path.join(h.dir, script)];
  const r = await run(process.execPath, args, { env: { ...h.env, MOCK_PORT: server.address().port }, input });
  return { ...r, requests };
}

// Hodnota cookie zasifrovana jako v databazi aplikace (novejsi Chromium pred ni dava hash domeny).
function encryptCookie(key, value, domainHash = true) {
  const iv = crypto.randomBytes(12);
  const c = crypto.createCipheriv('aes-256-gcm', key, iv);
  const prefix = domainHash ? crypto.createHash('sha256').update('.claude.ai').digest() : '';
  return Buffer.concat([Buffer.from('v10'), iv, c.update(prefix), c.update(value), c.final(), c.getAuthTag()]);
}

// Limity ve formatu cache; reset za zadany pocet sekund.
const usage = (five, seven, { age = 0, fiveIn = 3600, sevenIn = 86400 } = {}) => ({
  updated_at: now() - age,
  five_hour: { used_percentage: five, resets_at: now() + fiveIn },
  seven_day: { used_percentage: seven, resets_at: now() + sevenIn },
});

module.exports = { ROOT, now, write, readJson, makeHome, copyTool, parallel, run, ps, runMocked, encryptCookie, usage };
