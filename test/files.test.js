'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const { ROOT, run } = require('./helpers');

const files = (ext) => ['', 'src', 'scripts', 'templates'].flatMap((d) =>
  fs.readdirSync(path.join(ROOT, d)).filter((f) => f.endsWith(ext)).map((f) => path.join(ROOT, d, f)));

test('.ps1 s diakritikou maji BOM (PowerShell 5.1 by ji jinak rozsypal)', () => {
  for (const f of files('.ps1')) {
    const b = fs.readFileSync(f);
    const bom = b.subarray(0, 3).equals(Buffer.from([0xef, 0xbb, 0xbf]));
    assert.ok(bom || b.every((x) => x < 0x80), f);
  }
});

test('.ps1 projdou parserem Windows PowerShellu', async () => {
  const list = files('.ps1').map((f) => `'${f}'`).join(',');
  const cmd = `foreach($f in ${list}){$e=$null;$t=$null;[void][Management.Automation.Language.Parser]::ParseFile($f,[ref]$t,[ref]$e);$e|%{"$f $($_.Extent.StartLineNumber): $($_.Message)"}}`;
  assert.equal((await run('powershell.exe', ['-NoProfile', '-Command', cmd])).stdout.trim(), '');
});
