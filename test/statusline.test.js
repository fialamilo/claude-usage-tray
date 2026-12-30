'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const { makeHome, copyTool, run, write, readJson, now, ROOT } = require('./helpers');

function render(h, input, { dir = h.dir, configDir } = {}) {
  const env = configDir ? { ...h.env, CLAUDE_CONFIG_DIR: configDir } : h.env;
  const r = run(process.execPath, [path.join(dir, 'statusline.js')], { env, input: typeof input === 'string' ? input : JSON.stringify(input) });
  assert.equal(r.status, 0, r.stderr);
  return r.stdout.replace(/\x1b\[[0-9;]*m/g, '');
}

test('vypise ucet, kontext a limity a ulozi je pro tray', (t) => {
  const h = makeHome(t); copyTool(h);
  write(h.p('.claude.json'), { oauthAccount: { fullName: 'Žofie Nováková' } });
  const out = render(h, {
    context_window: { used_percentage: 14.4 },
    rate_limits: { five_hour: { used_percentage: 9, resets_at: now() + 600 }, seven_day: { used_percentage: 61, resets_at: now() + 600 } },
  });
  assert.match(out, /^Žofie Nováková · Ctx: 14 % · 5 h: 9 % do .*\d\d:\d\d · Týden: 61 % do .*\d\d:\d\d$/);
  const cache = readJson(path.join(h.dir, 'usage-statusline-cache.json'));
  assert.equal(cache.five_hour.used_percentage, 9);
  assert.equal(cache.seven_day.used_percentage, 61);
});

test('za modelem ukaze usili, a kdyz ho model nema, vynecha ho', (t) => {
  const h = makeHome(t); copyTool(h);
  const model = { display_name: 'Opus' };
  assert.equal(render(h, { model, effort: { level: 'xhigh' } }), 'Opus / xhigh │ claude');
  assert.equal(render(h, { model }), 'Opus │ claude');
});

test('dalsi ucet zapisuje do sve slozky a bere jmeno ze sveho profilu', (t) => {
  const h = makeHome(t); copyTool(h);
  const acc = h.p('.claude1');
  write(path.join(acc, '.claude.json'), { oauthAccount: { displayName: 'Druhý' } });
  fs.copyFileSync(path.join(ROOT, 'src', 'statusline.js'), path.join(acc, 'statusline.js'));
  const out = render(h, { rate_limits: { five_hour: { used_percentage: 5, resets_at: now() + 600 } } }, { dir: acc, configDir: acc });
  assert.match(out, /^Druhý · 5 h: 5 %/);
  assert.ok(fs.existsSync(path.join(acc, 'usage-statusline-cache.json')));
  assert.ok(!fs.existsSync(path.join(h.dir, 'usage-statusline-cache.json')));
});

test('varuje, jen kdyz limit pri dosavadnim tempu dojde pred resetem', (t) => {
  const h = makeHome(t); copyTool(h);
  // pulka petihodinoveho okna: 80 % => dojde drive, 40 % => vystaci
  const at = (pct) => render(h, { rate_limits: { five_hour: { used_percentage: pct, resets_at: now() + 9000 } } });
  assert.match(at(80), /\(100 % v/);
  assert.doesNotMatch(at(40), /100 %/);
});

test('kdyz cache nejde nahradit, vykresli se a docasny soubor po ni nezustane', (t) => {
  const h = makeHome(t); copyTool(h);
  fs.mkdirSync(path.join(h.dir, 'usage-statusline-cache.json'));   // slozku prejmenovani nenahradi
  assert.match(render(h, { rate_limits: { five_hour: { used_percentage: 5, resets_at: now() + 600 } } }), /5 h: 5 %/);
  assert.deepEqual(fs.readdirSync(h.dir).filter((f) => f.endsWith('.tmp')), []);
});

test('poskozeny vstup ji neshodi a posledni data nesmaze', (t) => {
  const h = makeHome(t); copyTool(h);
  const cache = path.join(h.dir, 'usage-statusline-cache.json');
  write(cache, '{"updated_at":1}');
  assert.equal(render(h, '{tohle neni json'), 'claude');
  assert.equal(fs.readFileSync(cache, 'utf8'), '{"updated_at":1}');
});
