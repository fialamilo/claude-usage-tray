'use strict';
// Zapne / vypne nasi statusline v settings.json jednoho uctu. Ostatni nastaveni
// necha byt; cizi statusline nikdy neprepise. Vola install.ps1 a uninstall.ps1.
//
//   node statusline-setting.js add|remove <slozka uctu>
//
// Vypise jedno slovo: set | already | foreign | removed | none | invalid
const fs = require('fs');
const path = require('path');

const [action, dir] = process.argv.slice(2);
const file = path.join(dir, 'settings.json');
const script = path.join(dir, 'statusline.js');

function done(word) { console.log(word); process.exit(0); }

let text = '';
try { text = fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, ''); } catch { /* jeste neexistuje */ }
let cfg = {};
if (text.trim()) {
  try { cfg = JSON.parse(text); } catch { done('invalid'); }
  if (!cfg || typeof cfg !== 'object' || Array.isArray(cfg)) done('invalid');
}

const norm = (s) => String(s).replace(/[\\/]+/g, '/').toLowerCase();
const current = cfg.statusLine?.command;
const ours = current != null && norm(current).includes(norm(script));

if (action === 'add') {
  if (ours) done('already');
  if (cfg.statusLine) done('foreign');
  cfg.statusLine = { type: 'command', command: `node "${script}"` };
} else {
  if (!ours) done('none');
  delete cfg.statusLine;
}

if (text) fs.writeFileSync(file + '.bak-usage-tray', text);
fs.writeFileSync(file, JSON.stringify(cfg, null, 2) + '\n');
done(action === 'add' ? 'set' : 'removed');
