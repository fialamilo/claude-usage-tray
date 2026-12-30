'use strict';
// Jednorazovy dotaz na usage endpoint. Vysledek zapise do usage-cache.json (cte ho
// tray) a stav dotazu do usage-cookie-status.json. Spousti ho tray po svem startu, pri
// najeti mysi na ikonu, pri hoveru periodicky a zalozne kazdych 15 min; ulozenou cookie
// mu posle na standardni vstup. Cookie se nikdy nevypisuje.
//
// Stav je { ok: true } nebo { ok: false, reason }:
//   no-org     chybi data desktopove aplikace
//   no-cookie  cookie neni ulozena
//   auth       cookie vyprsela
//   blocked    claude.ai docasne blokuje dotazy (Cloudflare challenge; cookie je v poradku)
//   http       jina chyba site nebo endpointu (status 0 = zadna odpoved)
//   write      cache nejde zapsat
const fs = require('fs');
const lib = require('./usage-lib');

// Atomicky zapis, aby tray nikdy neprecetl rozepsany soubor (PID v nazvu kvuli
// soubeznym procesum). Windows nahrazeni odmitnou, kdyz ma cil zrovna nekdo
// otevreny; proto par pokusu a pri neuspechu po sobe uklidit.
function writeJsonAtomic(file, obj) {
  const tmp = `${file}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(obj));
  for (let left = 5; ; left--) {
    try { return fs.renameSync(tmp, file); }
    catch (e) {
      if (!left) { fs.rmSync(tmp, { force: true }); throw e; }
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 20);   // 20 ms
    }
  }
}

// Zapise stav (best-effort) a ukonci proces.
function finish(status) {
  try { writeJsonAtomic(lib.STATUS, { ...status, at: Math.floor(Date.now() / 1000) }); } catch { /* ignore */ }
  process.exit(status.ok ? 0 : 1);
}
const fail = (reason, status) => finish({ ok: false, reason, status });

(async () => {
  const org = lib.findOrg();
  if (!org) fail('no-org');

  let cookie = '';
  for await (const chunk of process.stdin) cookie += chunk;
  if (!cookie) fail('no-cookie');

  const r = await lib.fetchUsage(cookie, org);
  if (r.challenged) fail('blocked', r.status);
  if (r.status === 401 || r.status === 403) fail('auth', r.status);
  if (!r.data) fail('http', r.status);

  try { writeJsonAtomic(lib.CACHE, r.data); }
  catch { fail('write'); }
  finish({ ok: true, status: r.status });
})();
