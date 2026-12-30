'use strict';
// Jednorazovy odber session cookie. SPUSTET PRI ZAVRENE APLIKACI Claude
// (jinak je cookie DB zamcena). Cookie desifruje, ulozi do Credential Manageru
// a rovnou overi endpoint. Samotnou cookie nikdy nevypise.
//
//   node usage-cookie-grab.js
//
const lib = require('./usage-lib');

// Vypise chybove radky a skonci s kodem 1.
function fail(...lines) {
  for (const l of lines) console.error(l);
  process.exit(1);
}

const DB_ERRORS = {
  LOCKED: 'CHYBA: cookie databaze je zamcena - nejdriv ZAVRI aplikaci Claude a spust znovu.',
  NOCOOKIE: 'CHYBA: cookie "' + lib.COOKIE_NAME + '" nenalezena - jsi v aplikaci prihlasen?',
  NOSQLITE: 'CHYBA: tento Node neumi node:sqlite. Potrebujes Node 22+; zkus "nvm use 24" a spust znovu.',
};

// Organizace prihlaseni v aplikaci podle cookie lastActiveOrg (neni tajna), nebo null.
function lastActiveOrg() {
  try {
    const v = decodeURIComponent(lib.readCookieFromDb('lastActiveOrg')).trim();
    return lib.UUID_RE.test(v) ? v.toLowerCase() : null;
  } catch { return null; }
}

(async () => {
  let cookie;
  try { cookie = lib.readCookieFromDb(); }
  catch (e) { fail(DB_ERRORS[e.code] || 'CHYBA pri cteni cookie: ' + e.message); }
  console.log('cookie prectena a desifrovana: OK (delka ' + cookie.length + ', hodnota se nevypisuje)');

  // Kandidati na organizaci v poradi: argument, posledni aktivni v aplikaci,
  // drive overena, vsechny z config.json. Aplikace si pamatuje i organizace
  // drivejsich prihlaseni a k tem uz cookie pristup nema (HTTP 404) - preskocit.
  const candidates = [...new Set([process.argv[2], lastActiveOrg(), lib.readSavedOrg(), ...lib.findOrgs()]
    .filter((o) => o && lib.UUID_RE.test(o)).map((o) => o.toLowerCase()))];
  if (!candidates.length) fail('CHYBA: nepodarilo se zjistit org UUID; predej ho argumentem.');

  // Nejdriv zkusime samotny sessionKey (minimum tajemstvi). Kdyz endpoint
  // nepusti, jako pojistku posleme cely balik cookies (jsme uz u zavrene app).
  const sessionOnly = lib.COOKIE_NAME + '=' + cookie;
  let header = sessionOnly;
  let org, r;
  for (org of candidates) {
    r = await lib.fetchUsage(header, org);
    if (r.status !== 404) break;
    console.log('org ' + org + ': HTTP 404 (k teto organizaci prihlaseni nepatri)');
  }
  console.log('org: ' + org);
  if ((r.status === 401 || r.status === 403) && !r.challenged) {
    console.log('samotny sessionKey nestacil (HTTP ' + r.status + '), zkousim cely balik cookies...');
    const full = lib.readAllCookies();
    r = await lib.fetchUsage(full, org);
    if (r.status === 200) header = full;
  }

  const NOT_SAVED = 'cookie NEBYLA ulozena.';
  if (r.challenged) {
    fail('CHYBA: claude.ai docasne blokuje automaticke dotazy (ochrana Cloudflare).',
      'Cookie je nejspis v poradku - zkus odber znovu za chvili (treba za hodinu).', NOT_SAVED);
  }
  if (r.status !== 200) {
    fail('CHYBA: endpoint vratil HTTP ' + r.status + (r.error ? ' (' + r.error + ')' : ''),
      ...(r.body ? ['telo: ' + String(r.body).slice(0, 200).replace(/\s+/g, ' ')] : []), NOT_SAVED);
  }
  const limits = [['5h   ', r.data?.five_hour], ['tyden', r.data?.seven_day]].filter(([, w]) => w);
  if (!limits.length) {
    fail('CHYBA: endpoint odpovedel 200, ale bez ocekavanych poli. ' +
      (r.error || 'Klice: ' + r.rawKeys.join(', ')), NOT_SAVED);
  }

  lib.credWrite(header);
  lib.saveOrg(org);   // poller se pak pta teto (overene) organizace
  console.log('ulozeno do Credential Manageru pod "' + lib.CRED_TARGET + '" (' +
    (header === sessionOnly ? 'jen sessionKey' : 'cely balik cookies') + ')');
  console.log('organizace ulozena do usage-org.json');
  console.log('overeni endpointu: HTTP 200');
  for (const [label, w] of limits) {
    const reset = w.resets_at ? ' (reset ' + new Date(w.resets_at * 1000).toLocaleString('cs-CZ') + ')' : '';
    console.log('  ' + label + ' = ' + w.used_percentage + ' %' + reset);
  }
  console.log('\nHotovo. Muzes aplikaci zase spustit; ikona uz si cookie bere z Credential Manageru.');
})();
