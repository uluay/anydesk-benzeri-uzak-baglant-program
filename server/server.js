// Sinyal sunucusu: cihazlara ID verir ve iki cihazın birbirini bulmasını sağlar.
// Ekran, klavye ve dosya verisi buradan GEÇMEZ (WebRTC ile uçtan uca gider).
import { createHmac, randomBytes, randomUUID } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import { WebSocketServer } from 'ws';

const STUN = { urls: 'stun:stun.l.google.com:19302' };

export function startServer({ port = 8080, idKey = randomBytes(32), turnUrl, turnSecret, maxConnectsPerMinute = 10 } = {}) {
  const wss = new WebSocketServer({ port, maxPayload: 64 * 1024 });
  const devices = new Map(); // id -> socket
  const sessions = new Map(); // sid -> { host, controller }
  const attempts = new Map(); // ip -> zaman damgaları

  // ID, cihazın gizli anahtarından türetilir: kalıcıdır ve başkası tarafından alınamaz.
  const idFor = (secret) => {
    const n = createHmac('sha256', idKey).update(secret).digest().readUIntBE(0, 6);
    return String(100_000_000 + (n % 900_000_000));
  };

  const iceServers = () => {
    if (!turnUrl || !turnSecret) return [STUN];
    // coturn "use-auth-secret" kipi için 1 saatlik geçici kimlik.
    const username = String(Math.floor(Date.now() / 1000) + 3600);
    const credential = createHmac('sha1', turnSecret).update(username).digest('base64');
    return [STUN, { urls: turnUrl, username, credential }];
  };

  const send = (ws, msg) => ws.readyState === ws.OPEN && ws.send(JSON.stringify(msg));

  const endSession = (sid, leaving) => {
    const s = sessions.get(sid);
    if (!s || (leaving !== s.host && leaving !== s.controller)) return;
    sessions.delete(sid);
    send(leaving === s.host ? s.controller : s.host, { type: 'bye', sid });
  };

  const tooMany = (ip) => {
    const now = Date.now();
    const recent = (attempts.get(ip) ?? []).filter((t) => now - t < 60_000);
    recent.push(now);
    attempts.set(ip, recent);
    return recent.length > maxConnectsPerMinute;
  };

  wss.on('connection', (ws, req) => {
    const ip = req.socket.remoteAddress;
    ws.isAlive = true;
    ws.on('pong', () => (ws.isAlive = true));
    ws.on('error', () => {});

    ws.on('message', (raw) => {
      let msg;
      try {
        msg = JSON.parse(raw);
      } catch {
        return;
      }
      if (!msg || typeof msg !== 'object') return;

      if (msg.type === 'register') {
        if (ws.deviceId || typeof msg.secret !== 'string' || msg.secret.length < 32) return;
        ws.deviceId = idFor(msg.secret);
        devices.get(ws.deviceId)?.close(4000, 'replaced');
        devices.set(ws.deviceId, ws);
        return send(ws, { type: 'registered', id: ws.deviceId, iceServers: iceServers() });
      }
      if (!ws.deviceId) return;

      if (msg.type === 'connect') {
        if (tooMany(ip)) return send(ws, { type: 'error', code: 'rate-limit' });
        const host = devices.get(String(msg.to));
        if (!host || host === ws) return send(ws, { type: 'error', code: 'offline' });
        const sid = randomUUID();
        sessions.set(sid, { host, controller: ws });
        send(host, { type: 'incoming', sid, from: ws.deviceId, iceServers: iceServers() });
        return send(ws, { type: 'connected', sid, iceServers: iceServers() });
      }

      const s = sessions.get(msg.sid);
      if (!s || (ws !== s.host && ws !== s.controller)) return;
      if (msg.type === 'signal') {
        send(ws === s.host ? s.controller : s.host, { type: 'signal', sid: msg.sid, data: msg.data });
      } else if (msg.type === 'bye') {
        endSession(msg.sid, ws);
      }
    });

    ws.on('close', () => {
      if (devices.get(ws.deviceId) === ws) devices.delete(ws.deviceId);
      for (const sid of [...sessions.keys()]) endSession(sid, ws);
    });
  });

  const heartbeat = setInterval(() => {
    for (const ws of wss.clients) {
      if (!ws.isAlive) ws.terminate();
      else {
        ws.isAlive = false;
        ws.ping();
      }
    }
    attempts.clear();
  }, 60_000);
  wss.on('close', () => clearInterval(heartbeat));
  return wss;
}

function loadIdKey(path) {
  try {
    return readFileSync(path);
  } catch (e) {
    if (e.code !== 'ENOENT') throw e;
    const key = randomBytes(32);
    writeFileSync(path, key, { mode: 0o600 });
    return key;
  }
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  const port = Number(process.env.PORT ?? 8080);
  startServer({
    port,
    idKey: loadIdKey(process.env.ID_KEY_FILE ?? 'id.key'),
    turnUrl: process.env.TURN_URL,
    turnSecret: process.env.TURN_SECRET,
  });
  console.log(`Sinyal sunucusu ${port} portunda çalışıyor`);
}
