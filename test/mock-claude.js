'use strict';
// Nacte se pred skriptem nastroje (node -r, viz runMocked): dotaz na claude.ai skonci na
// mistnim serveru z testu a zadny jiny pozadavek ven neprojde.
const http = require('http');
const https = require('https');

https.get = (url, opts, cb) => http.get(`http://127.0.0.1:${process.env.MOCK_PORT}${new URL(url).pathname}`, opts, cb);
https.request = () => { throw new Error('test nesmi na sit'); };
