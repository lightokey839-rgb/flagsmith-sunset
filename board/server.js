// Sunset Board: a read-only dashboard for feature retirements on (self-hosted) Flagsmith.
// It shows every plan in .sunset/, refreshed from Flagsmith through `sunset.sh status`.
// It never writes: changes go through the skill, with approval codes.
// Run from the repo root: node board/server.js   (PORT defaults to 4000)
const http = require('node:http');
const fs = require('node:fs');
const path = require('node:path');
const { execFile } = require('node:child_process');

const ROOT = process.cwd();
const STATE_DIR = path.join(ROOT, process.env.SUNSET_STATE_DIR || '.sunset');
const SCRIPT = path.join(__dirname, '..', 'skills', 'sunset-feature', 'scripts', 'sunset.sh');
const PORT = Number(process.env.PORT || 4000);
const TTL_MS = 15_000;
let cache = { at: 0, data: null, pending: null };

function status(feature, env) {
  return new Promise((resolve) => {
    execFile('bash', [SCRIPT, 'status', feature, '--env', env], { cwd: ROOT, timeout: 60_000 }, (err, stdout) => {
      try { resolve(JSON.parse(stdout.trim().split('\n').pop())); }
      catch { resolve({ error: (err && err.message) || 'status failed' }); }
    });
  });
}

async function collect() {
  if (!fs.existsSync(STATE_DIR)) return [];
  const plans = fs.readdirSync(STATE_DIR).filter((f) => f.endsWith('.json'))
    .map((f) => JSON.parse(fs.readFileSync(path.join(STATE_DIR, f), 'utf8')));
  const out = [];
  for (const p of plans) { // one at a time: each status already runs parallel evaluations
    out.push({ feature: p.feature, env: p.env, steps: p.steps, next: p.next, guard: p.guard,
      baseline: p.baseline, history: p.history, live: await status(p.feature, p.env) });
  }
  return out;
}

// Refresh in the background; requests always get the latest snapshot immediately.
async function refresh() {
  if (cache.pending) return;
  cache.pending = true;
  try { cache = { at: Date.now(), data: await collect(), pending: null }; }
  catch { cache.pending = null; }
}
refresh(); setInterval(refresh, TTL_MS);
async function state() { return cache.data || []; }

const page = fs.readFileSync(path.join(__dirname, 'index.html'));
http.createServer(async (req, res) => {
  if (req.url === '/api/state') {
    const data = await state();
    res.writeHead(200, { 'content-type': 'application/json' });
    return res.end(JSON.stringify({ at: cache.at ? new Date(cache.at).toISOString() : null, refreshing: !!cache.pending, retirements: data }));
  }
  res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' });
  res.end(page);
}).listen(PORT, () => console.log(`Sunset Board on http://localhost:${PORT}`));
