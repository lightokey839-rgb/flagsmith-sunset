// Acme Invoices: a tiny demo app with a feature to retire.
// "classic-export" is the old CSV export. The new export replaces it.
// Run: FLAGSMITH_ENVIRONMENT_KEY=<env key> node app.js
const http = require('node:http');
const { URL } = require('node:url');
const sdk = require('flagsmith-nodejs');
const Flagsmith = sdk.Flagsmith || sdk.default || sdk;

const PORT = Number(process.env.PORT || 3000);
const flagsmith = new Flagsmith({
  environmentKey: process.env.FLAGSMITH_ENVIRONMENT_KEY,
  apiUrl: process.env.FLAGSMITH_SDK_URL || 'http://localhost:8000/api/v1/',
});

// Rolling one-minute counters for the guardrail.
const WINDOW_MS = 60_000;
const events = []; // { at, kind }
function count(kind) { events.push({ at: Date.now(), kind }); }
function metrics() {
  const since = Date.now() - WINDOW_MS;
  while (events.length && events[0].at < since) events.shift();
  const n = (k) => events.filter((e) => e.kind === k).length;
  const newOk = n('new_ok'), newErr = n('new_error');
  return {
    window_s: WINDOW_MS / 1000,
    classic_used: n('classic_used'),
    classic_gone: n('classic_gone'),
    new_ok: newOk,
    new_error: newErr,
    new_export_error_rate: newOk + newErr ? +(newErr / (newOk + newErr)).toFixed(3) : 0,
  };
}

const invoices = (user) => Array.from({ length: 3 }, (_, i) => ({ id: `${user}-${i + 1}`, amount: 100 * (i + 1) }));

function classicExport(user) {
  // The old export path. It goes away once classic-export is retired.
  return 'id,amount\n' + invoices(user).map((r) => `${r.id},${r.amount}`).join('\n');
}

function newExport(user) {
  // DEMO_BUG=1 simulates a regression in the replacement: it fails for enterprise accounts.
  if (process.env.DEMO_BUG === '1' && user.startsWith('ent-')) throw new Error('new export failed');
  return JSON.stringify(invoices(user));
}

async function hasClassic(user) {
  const flags = await flagsmith.getIdentityFlags(user);
  return flags.isFeatureEnabled('classic-export');
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, `http://${req.headers.host}`);
  const user = url.searchParams.get('user') || 'guest';
  try {
    if (url.pathname === '/metrics') {
      res.writeHead(200, { 'content-type': 'application/json' });
      return res.end(JSON.stringify(metrics()));
    }
    if (url.pathname === '/export/classic') {
      if (!(await hasClassic(user))) { count('classic_gone'); res.writeHead(410); return res.end('Classic export has been retired. Use /export/new'); }
      count('classic_used');
      res.writeHead(200, { 'content-type': 'text/csv' });
      return res.end(classicExport(user));
    }
    if (url.pathname === '/export/new') {
      try { const body = newExport(user); count('new_ok'); res.writeHead(200, { 'content-type': 'application/json' }); return res.end(body); }
      catch { count('new_error'); res.writeHead(500); return res.end('export failed'); }
    }
    if (url.pathname === '/') {
      const classic = await hasClassic(user);
      res.writeHead(200, { 'content-type': 'text/html' });
      return res.end(`<!doctype html><title>Acme Invoices</title><h1>Invoices for ${user}</h1>
<ul>${invoices(user).map((r) => `<li>${r.id}: $${r.amount}</li>`).join('')}</ul>
${classic ? `<a href="/export/classic?user=${user}">Export CSV (classic)</a>` : `<a href="/export/new?user=${user}">Export</a>`}`);
    }
    res.writeHead(404); res.end('not found');
  } catch (err) {
    res.writeHead(502); res.end(`flag lookup failed: ${err.message}`);
  }
});

server.listen(PORT, () => console.log(`Acme Invoices on http://localhost:${PORT}`));
