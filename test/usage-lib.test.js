'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('crypto');
const path = require('path');
const { makeHome, copyTool, run, write, encryptCookie, ROOT } = require('./helpers');

const OLD = '11111111-1111-4111-8111-111111111111';
const NEW = '22222222-2222-4222-8222-222222222222';

// Vyraz nad knihovnou v novem procesu (cesty se urcuji pri nacteni podle domova).
async function evalLib(h, expr) {
  const r = await run(process.execPath, ['-e', `const lib=require('./usage-lib');console.log(JSON.stringify(${expr}))`], { env: h.env, cwd: h.dir });
  assert.equal(r.status, 0, r.stderr);
  return JSON.parse(r.stdout);
}

test('desifruje cookie v10 s prefixem domeny i bez nej', () => {
  const { decryptCookieValue } = require(path.join(ROOT, 'src', 'usage-lib'));
  const key = crypto.randomBytes(32);
  const value = 'testovaci-hodnota-delsi-nez-tricet-dva-znaku-0123456789';
  assert.equal(decryptCookieValue(encryptCookie(key, value, false), key), value);
  assert.equal(decryptCookieValue(encryptCookie(key, value), key), value);
});

test('organizace: vsechny z konfigurace bez duplicit, overena ma prednost', async (t) => {
  const h = makeHome(t); copyTool(h);
  write(h.p('AppData', 'Local', 'Claude-Data', 'claude_x', 'config.json'),
    { [`dxt:allowlistEnabled:${OLD}`]: 1, [`dxt:allowlistLastUpdated:${OLD}`]: 1, [`dxt:allowlistEnabled:${NEW}`]: 1 });
  assert.deepEqual(await evalLib(h, 'lib.findOrgs()'), [OLD, NEW]);
  assert.equal(await evalLib(h, 'lib.findOrg()'), OLD);
  write(path.join(h.dir, 'usage-org.json'), { org: NEW });
  assert.equal(await evalLib(h, 'lib.findOrg()'), NEW);
});

test('datova slozka aplikace: nove umisteni pred starym, prazdne se preskoci', async (t) => {
  const h = makeHome(t); copyTool(h);
  const legacy = h.p('AppData', 'Local', 'Packages', 'Claude_x', 'LocalCache', 'Roaming', 'Claude');
  const current = h.p('AppData', 'Local', 'Claude-Data', 'claude_x');
  write(path.join(legacy, 'config.json'), {});
  write(path.join(current, 'jen-znacka'), '');
  assert.equal(await evalLib(h, 'lib.resolveDataDir()'), legacy);
  write(path.join(current, 'config.json'), {});
  assert.equal(await evalLib(h, 'lib.resolveDataDir()'), current);
});
