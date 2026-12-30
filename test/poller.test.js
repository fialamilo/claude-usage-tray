'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const { makeHome, copyTool, parallel, runMocked, write, readJson } = require('./helpers');

const ORG = '11111111-1111-4111-8111-111111111111';

// Spusti poller; claude.ai nahrazuje answer(req, res). Vrati stav, zapsanou cache a pozadavky.
async function poll(t, answer, { cookie = 'sessionKey=tajne', org = ORG } = {}) {
  const h = makeHome(t); copyTool(h);
  if (org) write(path.join(h.dir, 'usage-org.json'), { org });
  const r = await runMocked(t, h, 'usage-poller.js', answer, cookie);
  assert.equal(r.stdout + r.stderr, '', 'poller nic nevypisuje');
  const { at, ...status } = readJson(path.join(h.dir, 'usage-cookie-status.json'));
  assert.ok(at > 0);
  const cache = path.join(h.dir, 'usage-cache.json');
  return { status, requests: r.requests, cache: fs.existsSync(cache) ? readJson(cache) : null };
}
const reply = (code, body, headers = {}) => (req, res) => { res.writeHead(code, headers); res.end(body); };

parallel('poller', () => {
  test('ulozi limity a posle jen cookie ze vstupu', async (t) => {
    const body = { five_hour: { utilization: 12.5, resets_at: '2030-01-01T00:00:00Z' }, seven_day: { utilization: 0, resets_at: null }, jine: 1 };
    const r = await poll(t, reply(200, JSON.stringify(body)));
    assert.deepEqual(r.status, { ok: true, status: 200 });
    assert.deepEqual({ ...r.cache, updated_at: 0 }, {
      updated_at: 0,
      five_hour: { used_percentage: 12.5, resets_at: Date.UTC(2030, 0, 1) / 1000 },
      seven_day: { used_percentage: 0, resets_at: null },
    });
    assert.equal(r.requests.length, 1);
    assert.equal(r.requests[0].url, `/api/organizations/${ORG}/usage`);
    assert.equal(r.requests[0].headers.cookie, 'sessionKey=tajne');
  });

  const failures = {
    'blokace neni vyprsela cookie': [reply(403, '<html>', { 'cf-mitigated': 'challenge' }), { reason: 'blocked', status: 403 }],
    'vyprsela cookie': [reply(403, '{"error":{}}'), { reason: 'auth', status: 403 }],
    'chyba serveru': [reply(500, 'x'), { reason: 'http', status: 500 }],
    'odpoved neni JSON': [reply(200, '<html>'), { reason: 'http', status: 200 }],
    'spojeni spadne uprostred odpovedi': [(req, res) => { res.writeHead(200, { 'content-length': 100 }); res.write('{'); setTimeout(() => res.destroy(), 50); }, { reason: 'http', status: 0 }],
  };
  for (const [name, [answer, status]] of Object.entries(failures)) {
    test(name, async (t) => {
      const r = await poll(t, answer);
      assert.deepEqual(r.status, { ok: false, ...status });
      assert.equal(r.cache, null, 'posledni znama data nechava byt');
    });
  }

  test('bez cookie nebo bez aplikace se na nic nepta', async (t) => {
    const noCookie = await poll(t, reply(200, '{}'), { cookie: '' });
    assert.deepEqual(noCookie.status, { ok: false, reason: 'no-cookie' });
    const noOrg = await poll(t, reply(200, '{}'), { org: null });
    assert.deepEqual(noOrg.status, { ok: false, reason: 'no-org' });
    assert.equal(noCookie.requests.length + noOrg.requests.length, 0);
  });
});
