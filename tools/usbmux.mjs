import net from 'node:net';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const ROOT_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const APP_SUPPORT_UDID = path.join(os.homedir(), 'Library', 'Application Support', 'deskpanel', '.udid');
function readLocalUdId() {
  for (const file of [path.join(ROOT_DIR, '.udid'), APP_SUPPORT_UDID]) {
    try {
      const value = fs.readFileSync(file, 'utf8').trim();
      if (value) return value;
    } catch { /* 尝试下一个位置 */ }
  }
  return '';
}

const SOCK = '/var/run/usbmuxd';
const HDR = 16;

function encPlist(obj) {
  // tiny XML plist for flat string/number maps
  const body = Object.entries(obj).map(([k, v]) =>
    typeof v === 'number'
      ? `<key>${k}</key><integer>${v}</integer>`
      : `<key>${k}</key><string>${String(v)}</string>`
  ).join('');
  const xml = `<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<plist version="1.0"><dict>${body}</dict></plist>`;
  return Buffer.from(xml, 'utf8');
}

function bufferedReader(sock) {
  let buf = Buffer.alloc(0);
  let waiter = null;
  let closed = false;
  sock.on('data', (d) => { buf = Buffer.concat([buf, d]); pump(); });
  sock.on('close', () => { closed = true; pump(); });
  sock.on('error', () => { closed = true; pump(); });
  function pump() {
    if (!waiter) return;
    if (buf.length >= waiter.n) {
      const out = buf.subarray(0, waiter.n);
      buf = buf.subarray(waiter.n);
      const w = waiter; waiter = null; w.resolve(out);
    } else if (closed) {
      const w = waiter; waiter = null; w.reject(new Error('socket closed'));
    }
  }
  return (n) => new Promise((resolve, reject) => { waiter = { n, resolve, reject }; pump(); });
}

function parsePlist(xml) {
  const out = {};
  const re = /<key>([^<]+)<\/key>\s*(?:<string>([\s\S]*?)<\/string>|<integer>([^<]*)<\/integer>)/g;
  let m;
  while ((m = re.exec(xml))) out[m[1]] = m[2] !== undefined ? m[2] : Number(m[3]);
  return out;
}

async function sendPlist(sock, obj, tag = 1) {
  const payload = encPlist(obj);
  const hdr = Buffer.alloc(HDR);
  hdr.writeUInt32LE(HDR + payload.length, 0);
  hdr.writeUInt32LE(1, 4);
  hdr.writeUInt32LE(8, 8);   // Plist
  hdr.writeUInt32LE(tag, 12);
  sock.write(Buffer.concat([hdr, payload]));
}

async function readFrame(sock) {
  const read = sock.__read || (sock.__read = bufferedReader(sock));
  const hdr = await read(HDR);
  const len = hdr.readUInt32LE(0);
  const msg = hdr.readUInt32LE(8);
  const rest = len > HDR ? await read(len - HDR) : Buffer.alloc(0);
  return { msg, rest };
}

export async function listDevices() {
  const sock = net.createConnection(SOCK);
  await new Promise((res, rej) => { sock.once('connect', res); sock.once('error', rej); });
  await sendPlist(sock, { MessageType: 'ListDevices' });
  const { rest } = await readFrame(sock);
  sock.end();
  const xml = rest.toString('utf8');
  const out = [];
  for (const b of xml.split('MessageType').slice(1)) {
    const udid = /<key>SerialNumber<\/key>\s*<string>([^<]+)<\/string>/.exec(b);
    const id = /<key>DeviceID<\/key>\s*<integer>(\d+)<\/integer>/.exec(b);
    const ct = /<key>ConnectionType<\/key>\s*<string>([^<]+)<\/string>/.exec(b);
    if (udid && id) out.push({ udid: udid[1], id: Number(id[1]), conn: ct ? ct[1] : '?' });
  }
  return out;
}

export async function connect(deviceId, port) {
  const sock = net.createConnection(SOCK);
  await new Promise((res, rej) => { sock.once('connect', res); sock.once('error', rej); });
  const payload = encPlist({ MessageType: 'Connect', DeviceID: deviceId, PortNumber: port });
  const hdr = Buffer.alloc(HDR);
  hdr.writeUInt32LE(HDR + payload.length, 0);
  hdr.writeUInt32LE(1, 4);
  hdr.writeUInt32LE(8, 8);
  hdr.writeUInt32LE(2, 12);
  sock.write(Buffer.concat([hdr, payload]));
  const { msg, rest } = await readFrame(sock);
  let code = 0;
  if (msg === 1) {
    code = rest.readUInt32LE(0);
  } else if (msg === 8) {
    const p = parsePlist(rest.toString('utf8'));
    code = Number(p.Number ?? 1);
  } else {
    sock.destroy(); throw new Error('unexpected frame ' + msg);
  }
  if (code !== 0) { sock.destroy(); throw new Error('connect failed code ' + code); }
  return sock;
}

// CLI
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const cmd = process.argv[2];
  if (cmd === 'list') {
    console.log(JSON.stringify(await listDevices()));
  } else if (cmd === 'probe') {
    const devs = await listDevices();
    const want = process.env.UDID || readLocalUdId();
    const d = want ? devs.find(x => x.udid.startsWith(want)) : devs[0];
    if (!d) { console.log(JSON.stringify({ ok: false, err: 'device not in usbmux', devs })); process.exit(1); }
    try {
      const s = await connect(d.id, Number(process.argv[3] || 62078));
      s.write(Buffer.from('GET /?plist'));
      const first = await new Promise((res) => {
        const t = setTimeout(() => res(null), 2500);
        s.once('data', (b) => { clearTimeout(t); res(b); });
        s.once('close', () => { clearTimeout(t); res(null); });
      });
      console.log(JSON.stringify({ ok: true, dev: d, got: first ? first.subarray(0, 40).toString('utf8') : null }));
      s.end();
    } catch (e) {
      console.log(JSON.stringify({ ok: false, err: String(e.message), dev: d }));
    }
  }
}
