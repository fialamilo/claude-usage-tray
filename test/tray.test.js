'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const { makeHome, copyTool, ps, write, now, usage } = require('./helpers');

const TIME = '(?:[a-zúčá]{2} )?\\d\\d:\\d\\d';

// Text okna po radcich (-Snapshot: vykresli okno do PNG a skonci).
function snapshot(h) {
  const png = h.p('okno.png');
  const r = ps(h, path.join(h.dir, 'usage-tray.ps1'), '-Snapshot', png);
  assert.equal(r.status, 0, r.stderr);
  assert.ok(fs.statSync(png).size > 0);
  return r.stdout.trim().split(/\r?\n/);
}
const profile = (name, tier) => ({ oauthAccount: { fullName: name, ...(tier && { userRateLimitTier: tier }) } });
const headers = (lines) => lines.filter((l) => l.startsWith('Claude usage: '));

test('data z claude.ai maji prednost pred cerstvejsi statusline', (t) => {
  const h = makeHome(t); copyTool(h);
  write(h.p('.claude.json'), profile('Žofie Nováková', 'default_claude_max_5x'));
  write(path.join(h.dir, 'usage-cache.json'), usage(11, 22, { age: 60 }));
  write(path.join(h.dir, 'usage-statusline-cache.json'), usage(33, 44));
  write(path.join(h.dir, 'usage-cookie-status.json'), { ok: true });
  const [head, five, seven, ...rest] = snapshot(h);
  assert.equal(head, 'Claude usage: Žofie Nováková (Max 5×)');
  assert.match(five, new RegExp(`^5 h:   11 % do ${TIME}$`));
  assert.match(seven, new RegExp(`^Týden: 22 % do ${TIME}$`));
  assert.deepEqual(rest, []);
});

test('blokace claude.ai: data ze statusline a cas dalsiho pokusu', (t) => {
  const h = makeHome(t); copyTool(h);
  write(path.join(h.dir, 'usage-cache.json'), usage(11, 22, { age: 60 }));
  write(path.join(h.dir, 'usage-statusline-cache.json'), usage(33, 44));
  const status = (at) => write(path.join(h.dir, 'usage-cookie-status.json'), { ok: false, reason: 'blocked', at });
  status(now() - 60);
  let lines = snapshot(h);
  assert.match(lines[1], /33 %/);
  assert.equal(lines[3], 'claude.ai blokuje dotazy → statusline');
  assert.match(lines[4], new RegExp(`^další pokus v ${TIME}$`));
  status(now() - 1000);
  lines = snapshot(h);
  assert.equal(lines.length, 4, 'po pauze uz radek s dalsim pokusem neni');
});

test('kdyz cookie nejde, vyhraje cerstvejsi zdroj a casy resetu se nemichaji', (t) => {
  const h = makeHome(t); copyTool(h);
  // claude.ai pred pul hodinou uz v novem tydnu, statusline 9 dni stara z toho minuleho
  write(path.join(h.dir, 'usage-cookie-status.json'), { ok: false, reason: 'auth', at: now() });
  write(path.join(h.dir, 'usage-cache.json'), usage(3, 1, { age: 1800 }));
  const old = usage(90, 42, { age: 9 * 86400, fiveIn: -8 * 86400, sevenIn: -4 * 86400 });
  write(path.join(h.dir, 'usage-statusline-cache.json'), old);
  let lines = snapshot(h);
  assert.match(lines[2], /^Týden: 1 % do /);
  assert.deepEqual(lines.slice(3), ['cookie vypršela', 'neaktuální (30 min)']);
  // opacne: cerstvejsi je statusline, ale jeji okno uz skoncilo => bez casu z druheho zdroje
  write(path.join(h.dir, 'usage-cache.json'), usage(3, 1, { age: 20 * 86400 }));
  lines = snapshot(h);
  assert.equal(lines[2], 'Týden: 42 %');
  assert.equal(lines[3], 'cookie vypršela → statusline');
});

test('dalsi ucty najde sam, seradi je a cizi slozky ignoruje', (t) => {
  const h = makeHome(t); copyTool(h);
  for (const n of ['10', '2', '-prace']) write(h.p(`.claude${n}`, '.claude.json'), profile(`Účet ${n}`));
  fs.mkdirSync(h.p('.claude-cizi-nastroj'));
  write(h.p('.claude2', 'usage-statusline-cache.json'), usage(100, 7, { age: 5000 }));
  const lines = snapshot(h);
  assert.deepEqual(headers(lines), ['Claude usage: claude', 'Claude usage: Účet 2', 'Claude usage: Účet 10', 'Claude usage: Účet -prace']);
  const i = lines.indexOf('Claude usage: Účet 2');
  assert.match(lines[i + 1], /^5 h: {3}100 % do /);
  assert.match(lines[i + 2], /^Týden: {3}7 % do /);
  assert.equal(lines[i + 3], 'neaktuální (1 h)');
});

test('nastaveni urci ucty, poradi i nadpis; [] je vypne', (t) => {
  const h = makeHome(t); copyTool(h);
  for (const n of ['1', '2', '3']) write(h.p(`.claude${n}`, '.claude.json'), profile(`Účet ${n}`));
  const cfg = path.join(h.dir, 'usage-tray.config.json');
  write(cfg, { accounts: [{ dir: '.claude3' }, { dir: h.p('.claude1'), name: 'Práce' }, { dir: '.claude9' }] });
  assert.deepEqual(headers(snapshot(h)).slice(1), ['Claude usage: Účet 3', 'Claude usage: Práce']);
  write(cfg, { accounts: [] });
  assert.equal(headers(snapshot(h)).length, 1);
});

test('chybne nastaveni tray neshodi a okno to rekne', (t) => {
  const h = makeHome(t); copyTool(h);
  write(path.join(h.dir, 'usage-tray.config.json'), '{ "accounts": [');
  assert.ok(snapshot(h).includes('chyba v usage-tray.config.json'));
});
