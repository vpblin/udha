// DELETE /account (and POST /account/delete): the in-app account deletion the
// App Store requires. Drives the real server.js with AUTH_MODE=insecure-dev, so
// a token "alice" is the account "insecure:alice". No AUTH0_MGMT_* vars are set,
// so the relay half is done and the Auth0 half is queued: 202 + a jsonl line.
const fs = require('fs');
const path = require('path');
const WebSocket = require('ws');
const BASE = process.env.RELAY_TEST_URL || 'ws://127.0.0.1:8099';
const HTTP = BASE.replace(/^ws/, 'http');
const DATA_DIR = process.env.RELAY_TEST_DATA_DIR;

let fails = 0, n = 0;
const check = (name, ok, d = '') => { n++; console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${d ? '  — ' + d : ''}`); if (!ok) fails++; };
const wait = ms => new Promise(r => setTimeout(r, ms));

function open(p) {
  return new Promise((res, rej) => {
    const ws = new WebSocket(BASE + p);
    ws.inbox = [];
    ws.closeCode = null;
    ws.on('message', d => { try { ws.inbox.push(JSON.parse(d.toString())); } catch {} });
    ws.on('close', code => { ws.closeCode = code; });
    ws.on('open', () => res(ws)); ws.on('error', rej);
  });
}

async function pair(home, client, instanceId) {
  client.send(JSON.stringify({ type: 'pair_request', instanceId, pairingToken: 'x' }));
  await wait(300);
  const validate = home.inbox.find(m => m.type === 'validate_pairing');
  home.send(JSON.stringify({ type: 'pairing_valid', requestId: validate.requestId, valid: true,
                             metadata: { instanceId, name: instanceId } }));
  await wait(300);
  return client.inbox.some(m => m.type === 'pair_success');
}

function readPaired() {
  try { return JSON.parse(fs.readFileSync(path.join(DATA_DIR, 'paired-instances.json'), 'utf8')); }
  catch { return {}; }
}

(async () => {
  // Two accounts, each with a paired machine and a connected phone.
  const aliceHome = await open('/home?token=alice&instanceId=alice-box');
  const alicePhone = await open('/client?token=alice');
  const bobHome = await open('/home?token=bob&instanceId=bob-box');
  const bobPhone = await open('/client?token=bob');
  await wait(300);
  check('alice pairs', await pair(aliceHome, alicePhone, 'alice-box'));
  check('bob pairs', await pair(bobHome, bobPhone, 'bob-box'));
  alicePhone.send(JSON.stringify({ type: 'register_device', deviceToken: 'alice-device-token' }));
  await wait(200);
  check('alice is on disk before deletion', !!readPaired()['insecure:alice']);

  // --- auth -------------------------------------------------------------
  let r = await fetch(`${HTTP}/account`, { method: 'DELETE' });
  check('no Authorization header → 401', r.status === 401, `got ${r.status}`);
  r = await fetch(`${HTTP}/account`, { method: 'DELETE', headers: { Authorization: 'Basic abc' } });
  check('non-Bearer Authorization → 401', r.status === 401, `got ${r.status}`);
  r = await fetch(`${HTTP}/account`, { method: 'GET' });
  check('GET /account → 405', r.status === 405, `got ${r.status}`);
  check('nothing was deleted by the rejected calls', !!readPaired()['insecure:alice']);

  // --- delete alice -----------------------------------------------------
  r = await fetch(`${HTTP}/account`, { method: 'DELETE', headers: { Authorization: 'Bearer alice' } });
  const body = await r.json().catch(() => null);
  check('DELETE /account without mgmt creds → 202', r.status === 202, `got ${r.status}`);
  check('body says relay deleted, identity pending',
        body?.deleted === 'relay' && body?.identity === 'pending', JSON.stringify(body));
  await wait(400);

  check("alice's host socket closed with 4003", aliceHome.closeCode === 4003, `code=${aliceHome.closeCode}`);
  check("alice's phone socket closed with 4003", alicePhone.closeCode === 4003, `code=${alicePhone.closeCode}`);
  const onDisk = readPaired();
  check("alice's pairings removed from paired-instances.json", !onDisk['insecure:alice'], JSON.stringify(onDisk));
  check("bob's pairings untouched on disk", !!onDisk['insecure:bob']?.['bob-box']);

  const queueFile = path.join(DATA_DIR, 'deletion-requests.jsonl');
  const lines = fs.existsSync(queueFile)
    ? fs.readFileSync(queueFile, 'utf8').trim().split('\n').map(l => JSON.parse(l)) : [];
  check('pending Auth0 deletion recorded in deletion-requests.jsonl',
        lines.some(l => l.sub === 'insecure:alice' && l.requestedAt), JSON.stringify(lines));

  // Bob is unaffected and still routes.
  check("bob's sockets stay open", bobHome.readyState === WebSocket.OPEN && bobPhone.readyState === WebSocket.OPEN);
  bobPhone.send(JSON.stringify({ type: 'set_active_instance', instanceId: 'bob-box' }));
  await wait(200);
  bobHome.inbox = [];
  bobPhone.send(JSON.stringify({ type: 'relay', instanceId: 'bob-box', payload: { type: 'hello' } }));
  await wait(300);
  check("bob's relay still works", bobHome.inbox.some(m => m.type === 'relay'));

  // A fresh connection under alice's account starts from nothing.
  const alicePhone2 = await open('/client?token=alice');
  await wait(300);
  const list = alicePhone2.inbox.find(m => m.type === 'paired_instances');
  check('alice reconnecting sees no machines', Array.isArray(list?.instances) && list.instances.length === 0,
        JSON.stringify(list));
  alicePhone2.close();

  // --- POST alias -------------------------------------------------------
  r = await fetch(`${HTTP}/account/delete`, { method: 'POST', headers: { Authorization: 'Bearer carol' } });
  check('POST /account/delete → 202', r.status === 202, `got ${r.status}`);

  [bobHome, bobPhone].forEach(w => w.close());
  await wait(200);
  console.log(`\n${n - fails}/${n} passed`);
  process.exit(fails ? 1 : 0);
})().catch(e => { console.error('harness error:', e.message); process.exit(2); });
