'use strict';
// Testy bezi nad docasnym "domovem" (USERPROFILE), takze nesahnou na skutecne
// ucty, ulozenou cookie ani bezici tray, a nic neposilaji na claude.ai.
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');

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

function run(cmd, args, opts) {
  const r = spawnSync(cmd, args, { encoding: 'utf8', ...opts });
  if (r.error) throw r.error;
  return r;
}
const ps = (h, file, ...args) =>
  run('powershell.exe', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', file, ...args], { env: h.env });

// Limity ve formatu cache; reset za zadany pocet sekund.
const usage = (five, seven, { age = 0, fiveIn = 3600, sevenIn = 86400 } = {}) => ({
  updated_at: now() - age,
  five_hour: { used_percentage: five, resets_at: now() + fiveIn },
  seven_day: { used_percentage: seven, resets_at: now() + sevenIn },
});

module.exports = { ROOT, now, write, readJson, makeHome, copyTool, run, ps, usage };
