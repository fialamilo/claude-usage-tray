'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const { makeHome, copyTool, parallel, ps, write, now, usage } = require('./helpers');

const TIME = '(?:[a-zúčá]{2} )?\\d\\d:\\d\\d';

const ICON = { green: '#4caf50', red: '#e53935', grey: '#8c8c8c' };

// Text okna po radcich (-Snapshot: vykresli okno do PNG a skonci); lines.icon = stav ikony.
async function snapshot(h) {
  const png = h.p('okno.png');
  const r = await ps(h, path.join(h.dir, 'usage-tray.ps1'), '-Snapshot', png);
  assert.equal(r.status, 0, r.stderr);
  assert.ok(fs.statSync(png).size > 0);
  const lines = r.stdout.trim().split(/\r?\n/);
  lines.icon = lines.pop().replace('ikona: ', '');
  return lines;
}
const profile = (name, tier) => ({ oauthAccount: { fullName: name, ...(tier && { userRateLimitTier: tier }) } });
const headers = (lines) => lines.filter((l) => l.startsWith('Claude usage: '));

parallel('okno a ikona', () => {
  test('data z claude.ai maji prednost pred cerstvejsi statusline', async (t) => {
    const h = makeHome(t); copyTool(h);
    write(h.p('.claude.json'), profile('Žofie Nováková', 'default_claude_max_5x'));
    write(path.join(h.dir, 'usage-cache.json'), usage(11, 22, { age: 60 }));
    write(path.join(h.dir, 'usage-statusline-cache.json'), usage(33, 44));
    write(path.join(h.dir, 'usage-cookie-status.json'), { ok: true });
    const lines = await snapshot(h);
    assert.equal(lines.icon, `22 % ${ICON.green}`);
    const [head, five, seven, ...rest] = lines;
    assert.equal(head, 'Claude usage: Žofie Nováková (Max 5×)');
    assert.match(five, new RegExp(`^5 h:   11 % do ${TIME}$`));
    assert.match(seven, new RegExp(`^Týden: 22 % do ${TIME}$`));
    assert.deepEqual(rest, []);
  });

  test('blokace claude.ai: data ze statusline a cas dalsiho pokusu', async (t) => {
    const h = makeHome(t); copyTool(h);
    write(path.join(h.dir, 'usage-cache.json'), usage(11, 22, { age: 60 }));
    write(path.join(h.dir, 'usage-statusline-cache.json'), usage(33, 44));
    const status = (at) => write(path.join(h.dir, 'usage-cookie-status.json'), { ok: false, reason: 'blocked', at });
    status(now() - 60);
    let lines = await snapshot(h);
    assert.match(lines[1], /33 %/);
    assert.equal(lines[3], 'claude.ai blokuje dotazy → statusline');
    assert.match(lines[4], new RegExp(`^další pokus v ${TIME}$`));
    status(now() - 1000);
    lines = await snapshot(h);
    assert.equal(lines.length, 4, 'po pauze uz radek s dalsim pokusem neni');
  });

  test('kdyz cookie nejde, vyhraje cerstvejsi zdroj a casy resetu se nemichaji', async (t) => {
    const h = makeHome(t); copyTool(h);
    // claude.ai pred pul hodinou uz v novem tydnu, statusline 9 dni stara z toho minuleho
    write(path.join(h.dir, 'usage-cookie-status.json'), { ok: false, reason: 'auth', at: now() });
    write(path.join(h.dir, 'usage-cache.json'), usage(3, 1, { age: 1800 }));
    const old = usage(90, 42, { age: 9 * 86400, fiveIn: -8 * 86400, sevenIn: -4 * 86400 });
    write(path.join(h.dir, 'usage-statusline-cache.json'), old);
    let lines = await snapshot(h);
    assert.match(lines[2], /^Týden: 1 % do /);
    assert.deepEqual(lines.slice(3), ['cookie vypršela', 'neaktuální (30 min)']);
    // opacne: cerstvejsi je statusline, ale jeji obdobi uz skoncilo => zadny cas z druheho zdroje
    write(path.join(h.dir, 'usage-cache.json'), usage(3, 1, { age: 20 * 86400 }));
    lines = await snapshot(h);
    assert.equal(lines[2], 'Týden: obnoveno');
    assert.equal(lines[3], 'cookie vypršela → statusline');
    assert.equal(lines.icon, `0 % ${ICON.grey}`);
  });

  test('skoncene obdobi: "obnoveno" misto procent, bez vlivu na sirku sloupce a ikonu', async (t) => {
    const h = makeHome(t); copyTool(h);
    // petihodinove okno skoncilo pred minutou, data jsou jeste cerstva
    write(path.join(h.dir, 'usage-cookie-status.json'), { ok: true });
    write(path.join(h.dir, 'usage-cache.json'), usage(100, 20, { age: 120, fiveIn: -60 }));
    write(h.p('.claude1', '.claude.json'), profile('Druhý'));
    write(h.p('.claude1', 'usage-statusline-cache.json'), usage(0, 100, { age: 9 * 86400, fiveIn: -8 * 86400, sevenIn: -7 * 86400 }));
    const lines = await snapshot(h);
    assert.equal(lines[1], '5 h:   obnoveno');
    assert.match(lines[2], /^Týden: 20 % do /);
    assert.equal(lines.icon, `20 % ${ICON.green}`);
    assert.deepEqual(lines.slice(3), ['---', 'Claude usage: Druhý', '5 h:   obnoveno', 'Týden: obnoveno', 'neaktuální (9 d)']);
  });

  test('dalsi ucty najde sam, seradi je a cizi slozky ignoruje', async (t) => {
    const h = makeHome(t); copyTool(h);
    for (const n of ['10', '2', '-prace']) write(h.p(`.claude${n}`, '.claude.json'), profile(`Účet ${n}`));
    fs.mkdirSync(h.p('.claude-cizi-nastroj'));
    write(h.p('.claude2', 'usage-statusline-cache.json'), usage(100, 7, { age: 5000 }));
    const lines = await snapshot(h);
    assert.deepEqual(headers(lines), ['Claude usage: claude', 'Claude usage: Účet 2', 'Claude usage: Účet 10', 'Claude usage: Účet -prace']);
    const i = lines.indexOf('Claude usage: Účet 2');
    assert.match(lines[i + 1], /^5 h: {3}100 % do /);
    assert.match(lines[i + 2], /^Týden: {3}7 % do /);
    assert.equal(lines[i + 3], 'neaktuální (1 h)');
  });

  test('nastaveni urci ucty, poradi i nadpis; [] je vypne', async (t) => {
    const h = makeHome(t); copyTool(h);
    for (const n of ['1', '2', '3']) write(h.p(`.claude${n}`, '.claude.json'), profile(`Účet ${n}`));
    const cfg = path.join(h.dir, 'usage-tray.config.json');
    write(cfg, { accounts: [{ dir: '.claude3' }, { dir: h.p('.claude1'), name: 'Práce' }, { dir: '.claude9' }] });
    assert.deepEqual(headers(await snapshot(h)).slice(1), ['Claude usage: Účet 3', 'Claude usage: Práce']);
    write(cfg, { accounts: [] });
    assert.equal(headers(await snapshot(h)).length, 1);
  });

  test('zaloha aplikace: posledni vzorek s hodnotami, cas resetu z cache, dokud neprosel', async (t) => {
    const h = makeHome(t); copyTool(h);
    const history = h.p('AppData', 'Local', 'Claude-Data', 'claude_x', 'plan-usage-history.json');
    const sample = (age, u) => ({ t: (now() - age) * 1000, org: 'x', u });
    write(path.join(h.dir, 'usage-cookie-status.json'), { ok: false, reason: 'no-cookie', at: now() });
    write(path.join(h.dir, 'usage-statusline-cache.json'), usage(90, 80, { age: 7200, fiveIn: -60 }));
    write(history, { samples: [sample(600, { fh: 1, sd: 2 }), sample(60, { fh: 14, sd: 53 }), sample(5, {})] });
    const lines = await snapshot(h);
    assert.equal(lines[1], '5 h:   14 %');
    assert.match(lines[2], new RegExp(`^Týden: 53 % do ${TIME}$`));
    assert.equal(lines[3], 'chybí cookie');
    assert.equal(lines.icon, '53 % #ffb300');
  });

  test('varovani, ze limit dojde pred resetem, je v obou radcich pod sebou', async (t) => {
    const h = makeHome(t); copyTool(h);
    write(path.join(h.dir, 'usage-cookie-status.json'), { ok: true });
    write(path.join(h.dir, 'usage-cache.json'), usage(80, 60, { fiveIn: 9000, sevenIn: 3.5 * 86400 }));
    const [, five, seven] = await snapshot(h);
    for (const l of [five, seven]) assert.match(l, new RegExp(` % do ${TIME} +\\(100 % ve? ${TIME}\\)$`));
    assert.equal(five.indexOf('('), seven.indexOf('('));
  });

  test('chybne nastaveni tray neshodi a okno to rekne', async (t) => {
    const h = makeHome(t); copyTool(h);
    write(path.join(h.dir, 'usage-tray.config.json'), '{ "accounts": [');
    assert.ok((await snapshot(h)).includes('chyba v usage-tray.config.json'));
  });
});
