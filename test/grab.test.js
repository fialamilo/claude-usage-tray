'use strict';
// Cela cesta cookie: databaze aplikace -> odber -> Credential Manager -> tray. Polozka
// v Credential Manageru ma pri testu vlastni nazev (skutecne cookie se test nedotkne)
// a po nem se smaze.
const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const { DatabaseSync } = require('node:sqlite');
const { makeHome, copyTool, run, runMocked, encryptCookie, write, readJson } = require('./helpers');

const OLD = '11111111-1111-4111-8111-111111111111';
const ORG = '22222222-2222-4222-8222-222222222222';

async function powershell(script) {
  const r = await run('powershell.exe', ['-NoProfile', '-Command', script]);
  assert.equal(r.status, 0, r.stderr);
  return r.stdout.trim();
}

test('odber ulozi cookie tak, jak ji pak precte tray', async (t) => {
  const h = makeHome(t); copyTool(h);
  const target = `claude-usage-tray/test-${crypto.randomUUID()}`;
  for (const f of ['usage-lib.js', 'usage-tray.ps1']) {
    const parts = fs.readFileSync(path.join(h.dir, f), 'utf8').split("'claude-usage-tray/claude.ai-cookie'");
    assert.equal(parts.length, 2, `nazev polozky v ${f}`);
    fs.writeFileSync(path.join(h.dir, f), parts.join(`'${target}'`));
  }
  t.after(() => run('cmdkey.exe', ['/delete:' + target]));

  // Data aplikace: klic chraneny DPAPI, databaze cookies a organizace (prvni uz k uctu nepatri).
  const app = h.p('AppData', 'Local', 'Claude-Data', 'claude_x');
  const key = crypto.randomBytes(32);
  const locked = await powershell('Add-Type -AssemblyName System.Security; [Convert]::ToBase64String(' +
    `[Security.Cryptography.ProtectedData]::Protect([Convert]::FromBase64String('${key.toString('base64')}'), $null, 'CurrentUser'))`);
  write(path.join(app, 'Local State'),
    { os_crypt: { encrypted_key: Buffer.concat([Buffer.from('DPAPI'), Buffer.from(locked, 'base64')]).toString('base64') } });
  write(path.join(app, 'config.json'), { [`dxt:allowlistEnabled:${OLD}`]: 1, [`dxt:allowlistEnabled:${ORG}`]: 1 });
  fs.mkdirSync(path.join(app, 'Network'));
  const db = new DatabaseSync(path.join(app, 'Network', 'Cookies'));
  const value = 'zkouska-' + crypto.randomBytes(90).toString('base64');
  db.exec('CREATE TABLE cookies (host_key TEXT, name TEXT, encrypted_value BLOB)');
  db.prepare('INSERT INTO cookies VALUES (?, ?, ?)').run('.claude.ai', 'sessionKey', encryptCookie(key, value));
  db.close();

  const r = await runMocked(t, h, 'usage-cookie-grab.js', (req, res) => {
    res.writeHead(req.url.includes(ORG) ? 200 : 404).end('{"five_hour":{"utilization":7,"resets_at":null}}');
  });
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.match(r.stdout, /5h +=  ?7 %/);
  assert.ok(!(r.stdout + r.stderr).includes(value), 'cookie se nevypisuje');
  assert.deepEqual(r.requests.map((q) => q.headers.cookie), Array(2).fill('sessionKey=' + value));
  assert.deepEqual(readJson(path.join(h.dir, 'usage-org.json')), { org: ORG });

  // Trida Native primo z kodu tray (cele by ukazalo ikonu).
  assert.equal(await powershell(`$tray = [IO.File]::ReadAllText('${path.join(h.dir, 'usage-tray.ps1')}')
    $cs = [regex]::Match($tray, "(?s)-TypeDefinition @'\\r?\\n(.+?)\\r?\\n'@").Groups[1].Value
    Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition $cs
    $pipe = [IO.MemoryStream]::new()
    [Native]::SendCookie('${target}', $pipe)
    [Text.Encoding]::UTF8.GetString($pipe.ToArray())`), 'sessionKey=' + value);
});
