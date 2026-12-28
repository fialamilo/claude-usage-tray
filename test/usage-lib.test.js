'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('crypto');
const path = require('path');
const { makeHome, copyTool, run, write, readJson, ROOT } = require('./helpers');

const OLD = '11111111-1111-4111-8111-111111111111';
const NEW = '22222222-2222-4222-8222-222222222222';

// Vyraz nad knihovnou v novem procesu (cesty se urcuji pri nacteni podle domova).
function evalLib(h, expr) {
  const r = run(process.execPath, ['-e', `const lib=require('./usage-lib');console.log(JSON.stringify(${expr}))`], { env: h.env, cwd: h.dir });
  assert.equal(r.status, 0, r.stderr);
  return JSON.parse(r.stdout);
}

test('desifruje cookie v10 s prefixem domeny i bez nej', () => {
  const { decryptCookieValue } = require(path.join(ROOT, 'src', 'usage-lib'));
  const key = crypto.randomBytes(32);
  const encrypt = (plain) => {
    const iv = crypto.randomBytes(12);
    const c = crypto.createCipheriv('aes-256-gcm', key, iv);
    return Buffer.concat([Buffer.from('v10'), iv, c.update(plain), c.final(), c.getAuthTag()]);
  };
  const value = 'testovaci-hodnota-delsi-nez-tricet-dva-znaku-0123456789';
  const domainHash = crypto.createHash('sha256').update('.claude.ai').digest();
  assert.equal(decryptCookieValue(encrypt(Buffer.from(value)), key), value);
  assert.equal(decryptCookieValue(encrypt(Buffer.concat([domainHash, Buffer.from(value)])), key), value);
});

test('organizace: vsechny z konfigurace bez duplicit, overena ma prednost', (t) => {
  const h = makeHome(t); copyTool(h);
  write(h.p('AppData', 'Local', 'Claude-Data', 'claude_x', 'config.json'),
    { [`dxt:allowlistEnabled:${OLD}`]: 1, [`dxt:allowlistLastUpdated:${OLD}`]: 1, [`dxt:allowlistEnabled:${NEW}`]: 1 });
  assert.deepEqual(evalLib(h, 'lib.findOrgs()'), [OLD, NEW]);
  assert.equal(evalLib(h, 'lib.findOrg()'), OLD);
  write(path.join(h.dir, 'usage-org.json'), { org: NEW });
  assert.equal(evalLib(h, 'lib.findOrg()'), NEW);
});

test('datova slozka aplikace: nove umisteni pred starym, prazdne se preskoci', (t) => {
  const h = makeHome(t); copyTool(h);
  const legacy = h.p('AppData', 'Local', 'Packages', 'Claude_x', 'LocalCache', 'Roaming', 'Claude');
  const current = h.p('AppData', 'Local', 'Claude-Data', 'claude_x');
  write(path.join(legacy, 'config.json'), {});
  write(path.join(current, 'jen-znacka'), '');
  assert.equal(evalLib(h, 'lib.resolveDataDir()'), legacy);
  write(path.join(current, 'config.json'), {});
  assert.equal(evalLib(h, 'lib.resolveDataDir()'), current);
});

test('poller bez desktopove aplikace skonci stavem no-org', (t) => {
  const h = makeHome(t); copyTool(h);
  const r = run(process.execPath, [path.join(h.dir, 'usage-poller.js')], { env: h.env });
  assert.equal(r.status, 5);
  assert.equal(readJson(path.join(h.dir, 'usage-cookie-status.json')).reason, 'no-org');
});
