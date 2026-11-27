// Simulated traffic for Acme Invoices: users open the page and export, the way the page tells them to.
// Every 5th user is an enterprise account ("ent-").  Run: node traffic.js [requestsPerSecond]
const BASE = process.env.APP_URL || 'http://localhost:3000';
const RPS = Number(process.argv[2] || 10);

const users = Array.from({ length: 200 }, (_, i) => (i % 5 === 0 ? `ent-${i}` : `user-${i}`));
const pick = () => users[Math.floor(Math.random() * users.length)];

async function visit() {
  const user = pick();
  try {
    const page = await (await fetch(`${BASE}/?user=${user}`)).text();
    const link = page.match(/href="([^"]+)"/)?.[1];
    if (link) await fetch(`${BASE}${link}`);
  } catch { /* app restarting */ }
}

setInterval(() => { for (let i = 0; i < RPS; i++) visit(); }, 1000);
console.log(`traffic: ${RPS} visits/s against ${BASE}`);
