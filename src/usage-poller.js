'use strict';
// Jednorazovy dotaz na usage endpoint pomoci cookie z Credential Manageru.
// Zapise vysledek do usage-cache.json (format cte tray) a stav dotazu do
// usage-cookie-status.json. Spousti ho tray pri najeti mysi na ikonu, pri
// hoveru periodicky a zalozne kazdych 15 min. Cookie se nikdy nevypisuje.
//
// Navratove kody: 0 = data zapsana, 3 = neni cookie, 4 = auth selhala
// (cookie vyprsela), 5 = jina chyba site/endpointu, 6 = claude.ai docasne
// blokuje dotazy (Cloudflare challenge; cookie je v poradku).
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

// Zapise stav (best-effort) a ukonci proces s danym kodem.
function finish(code, status) {
  try { writeJsonAtomic(lib.STATUS, { ...status, at: Math.floor(Date.now() / 1000) }); } catch { /* ignore */ }
  process.exit(code);
}

(async () => {
  const org = lib.findOrg();
  if (!org) finish(5, { ok: false, reason: 'no-org' });

  let cookie;
  try { cookie = lib.credRead(); }
  catch { finish(5, { ok: false, reason: 'cred-error' }); }
  if (!cookie) finish(3, { ok: false, reason: 'no-cookie' });

  const r = await lib.fetchUsage(cookie, org);
  if (r.challenged) finish(6, { ok: false, reason: 'blocked', status: r.status });
  if (r.status === 401 || r.status === 403) finish(4, { ok: false, reason: 'auth', status: r.status });
  if (r.status !== 200 || !r.data) finish(5, { ok: false, reason: 'http', status: r.status });

  try { writeJsonAtomic(lib.CACHE, r.data); }
  catch { finish(5, { ok: false, reason: 'write' }); }
  finish(0, { ok: true, status: 200 });
})();
