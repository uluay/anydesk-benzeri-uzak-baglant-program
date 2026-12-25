import test from 'node:test';
import assert from 'node:assert/strict';
import { once } from 'node:events';
import WebSocket from 'ws';
import { startServer } from './server.js';

async function client(port, secret) {
  const ws = new WebSocket(`ws://localhost:${port}`);
  const queue = [], waiting = [];
  ws.on('message', (raw) => {
    const m = JSON.parse(raw);
    waiting.length ? waiting.shift()(m) : queue.push(m);
  });
  await once(ws, 'open');
  const c = {
    ws,
    send: (m) => ws.send(JSON.stringify(m)),
    next: () => (queue.length ? Promise.resolve(queue.shift()) : new Promise((r) => waiting.push(r))),
  };
  if (secret) {
    c.send({ type: 'register', secret });
    c.id = (await c.next()).id;
  }
  return c;
}

test('kayıt, eşleştirme, iletim ve yetkisiz erişim', async () => {
  const server = startServer({ port: 0, maxConnectsPerMinute: 3 });
  await once(server, 'listening');
  const { port } = server.address();
  const a = await client(port, 'a'.repeat(32));
  const b = await client(port, 'b'.repeat(32));
  const evil = await client(port, 'c'.repeat(32));
  assert.match(a.id, /^\d{9}$/);
  assert.notEqual(a.id, b.id);

  b.send({ type: 'connect', to: a.id });
  const incoming = await a.next();
  const connected = await b.next();
  assert.equal(incoming.from, b.id);
  assert.equal(incoming.sid, connected.sid);

  // Oturuma dahil olmayan biri araya mesaj sokamaz.
  evil.send({ type: 'signal', sid: connected.sid, data: 'x' });
  b.send({ type: 'signal', sid: connected.sid, data: 'offer' });
  assert.equal((await a.next()).data, 'offer');

  b.ws.close();
  assert.equal((await a.next()).type, 'bye');

  evil.send({ type: 'connect', to: '000000000' });
  assert.equal((await evil.next()).code, 'offline');

  // Deneme sınırı IP başınadır (yukarıda 2 deneme yapıldı).
  evil.send({ type: 'connect', to: a.id });
  await evil.next();
  evil.send({ type: 'connect', to: a.id });
  assert.equal((await evil.next()).code, 'rate-limit');

  // Aynı gizli anahtar aynı ID'yi verir.
  const again = await client(port, 'a'.repeat(32));
  assert.equal(again.id, a.id);

  for (const ws of server.clients) ws.terminate();
  server.close();
});
