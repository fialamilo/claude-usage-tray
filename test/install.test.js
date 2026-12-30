'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const { makeHome, parallel, ps, write, readJson, ROOT } = require('./helpers');

const COOKIE_FILES = ['usage-lib.js', 'usage-poller.js', 'usage-cookie-grab.js', 'usage-cred.ps1', 'grab-cookie.cmd'];

function setup(t) {
  const h = makeHome(t);
  h.startup = h.p('Startup');
  fs.mkdirSync(h.startup);
  h.script = async (name, ...args) => {
    const r = await ps(h, path.join(ROOT, name), '-StartupDir', h.startup, ...args);
    return { ...r, out: r.stdout + r.stderr };
  };
  h.install = async (...args) => {
    const r = await h.script('install.ps1', '-NoStart', ...args);
    assert.equal(r.status, 0, r.out);
    return r;
  };
  h.has = (...a) => fs.existsSync(h.p(...a));
  return h;
}
const withDesktop = (h) => write(h.p('AppData', 'Local', 'Claude-Data', 'claude_x', 'config.json'), {});

parallel('instalace', () => {
  test('bez desktopove aplikace nainstaluje jen CLI cast', async (t) => {
    const h = setup(t);
    await h.install();
    assert.ok(h.has('.claude', 'usage-tray.ps1') && h.has('.claude', 'statusline.js'));
    for (const f of COOKIE_FILES) assert.ok(!h.has('.claude', f), f);
    assert.equal(readJson(h.p('.claude', 'settings.json')).statusLine.command, `node "${h.p('.claude', 'statusline.js')}"`);
    assert.deepEqual(fs.readdirSync(h.startup), ['Claude usage.lnk']);
  });

  test('s desktopovou aplikaci prida cookie cast; -CliOnly ji zase odebere', async (t) => {
    const h = setup(t); withDesktop(h);
    assert.match((await h.install()).out, /grab-cookie\.cmd/);
    for (const f of COOKIE_FILES) assert.ok(h.has('.claude', f), f);
    await h.install('-CliOnly');
    for (const f of COOKIE_FILES) assert.ok(!h.has('.claude', f), f);
  });

  test('aktualizace: zachova data a nastaveni, zmeneny soubor zalohuje, zastupce nezdvoji', async (t) => {
    const h = setup(t); withDesktop(h);
    write(h.p('.claude', 'settings.json'), { theme: 'dark', permissions: { allow: ["Bash(echo 'x' && ls)"] } });
    await h.install();
    fs.renameSync(path.join(h.startup, 'Claude usage.lnk'), path.join(h.startup, 'Jiny nazev.lnk'));
    write(h.p('.claude', 'usage-org.json'), { org: 'x' });
    write(h.p('.claude', 'usage-tray.config.json'), { accounts: [] });
    write(h.p('.claude', 'usage-poller.js'), '// moje uprava');
    const settings = fs.readFileSync(h.p('.claude', 'settings.json'), 'utf8');
    await h.install();
    const cfg = JSON.parse(settings);
    assert.equal(cfg.theme, 'dark');
    assert.deepEqual(cfg.permissions.allow, ["Bash(echo 'x' && ls)"]);
    assert.equal(fs.readFileSync(h.p('.claude', 'settings.json'), 'utf8'), settings, 'podruhe uz na nastaveni nesaha');
    assert.deepEqual(readJson(h.p('.claude', 'usage-org.json')), { org: 'x' });
    assert.deepEqual(readJson(h.p('.claude', 'usage-tray.config.json')), { accounts: [] });
    assert.deepEqual(fs.readdirSync(h.p('.claude', 'usage-tray-backup')), ['claude-usage-poller.js']);
    assert.deepEqual(fs.readdirSync(h.startup), ['Jiny nazev.lnk']);
  });

  test('cizi statusline ani neplatne settings.json neprepise', async (t) => {
    const h = setup(t);
    const foreign = JSON.stringify({ statusLine: { type: 'command', command: 'moje-statusline' } });
    write(h.p('.claude', 'settings.json'), foreign);
    write(h.p('.claude1', '.claude.json'), {});
    write(h.p('.claude1', 'statusline.js'), '// cizi skript');
    write(h.p('.claude2', '.claude.json'), {});
    write(h.p('.claude2', 'settings.json'), '{ rozbite');
    await h.install();
    assert.equal(fs.readFileSync(h.p('.claude', 'settings.json'), 'utf8'), foreign);
    assert.equal(fs.readFileSync(h.p('.claude1', 'statusline.js'), 'utf8'), '// cizi skript');
    assert.ok(!h.has('.claude1', 'settings.json'));
    assert.equal(fs.readFileSync(h.p('.claude2', 'settings.json'), 'utf8'), '{ rozbite');
  });

  test('-AddAccount vytvori prikazy a zapne statusline, existujici prikaz necha', async (t) => {
    const h = setup(t);
    write(h.p('bin', 'claude2.cmd'), 'muj obal');
    await h.install('-AddAccount', 'claude1,claude2');
    assert.match(fs.readFileSync(h.p('bin', 'claude1.cmd'), 'utf8'), /CLAUDE_CONFIG_DIR=%USERPROFILE%\\\.%~n0/);
    assert.equal(fs.readFileSync(h.p('bin', 'claude2.cmd'), 'utf8'), 'muj obal');
    for (const a of ['.claude1', '.claude2']) assert.match(readJson(h.p(a, 'settings.json')).statusLine.command, /statusline\.js/);
  });

  test('ucet mimo ~/.claude* uvedeny v nastaveni dostane statusline taky', async (t) => {
    const h = setup(t);
    fs.mkdirSync(h.p('jinde', 'prace'), { recursive: true });
    write(h.p('.claude', 'usage-tray.config.json'), { accounts: [{ dir: h.p('jinde', 'prace') }, { dir: '.claude-chybi' }] });
    await h.install();
    assert.match(readJson(h.p('jinde', 'prace', 'settings.json')).statusLine.command, /prace/);
    assert.ok(!h.has('.claude-chybi'));
  });

  test('neplatny nazev uctu skonci drive, nez se cokoli zmeni', async (t) => {
    const h = setup(t);
    assert.notEqual((await h.script('install.ps1', '-NoStart', '-AddAccount', '..\\zle')).status, 0);
    assert.ok(!h.has('.claude'));
  });

  test('odinstalace uklidi nastroj a necha ucty i ostatni nastaveni', async (t) => {
    const h = setup(t); withDesktop(h);
    write(h.p('.claude', 'settings.json'), { theme: 'dark' });
    write(h.p('.claude1', '.claude.json'), {});
    await h.install();
    write(h.p('.claude', 'usage-cache.json'), {});
    write(h.p('.claude', 'usage-cache.json.123.tmp'), '');
    const r = await h.script('uninstall.ps1', '-KeepCookie');   // bez toho by smazala skutecnou cookie
    assert.equal(r.status, 0, r.out);
    assert.deepEqual(fs.readdirSync(h.startup), []);
    assert.deepEqual(readJson(h.p('.claude', 'settings.json')), { theme: 'dark' });
    assert.deepEqual(readJson(h.p('.claude1', 'settings.json')), {});
    assert.ok(h.has('.claude1', '.claude.json'));
    assert.deepEqual(fs.readdirSync(h.dir).filter((f) => /usage|statusline|grab/.test(f) && !f.includes('.bak-')), []);
  });
});
