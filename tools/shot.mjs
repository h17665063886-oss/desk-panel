import { spawn } from 'node:child_process';
import fs from 'node:fs';

const EDGE = '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge';
const PORT = 9333;

// 服务只监听 127.0.0.1，预览也走本机回环，不经过局域网。
const URL_APP = 'http://' + (process.env.PANEL_HOST || '127.0.0.1') + ':8787/?t=' + Date.now();

const proc = spawn(EDGE, [
  '--headless=new', '--no-sandbox', '--disable-gpu', '--hide-scrollbars',
  '--remote-debugging-port=' + PORT, '--user-data-dir=/tmp/edge-cdp',
  '--no-first-run', '--no-default-browser-check', 'about:blank'
], { stdio: 'ignore' });

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function waitCdp() {
  for (let i = 0; i < 80; i++) {
    try {
      const r = await fetch('http://127.0.0.1:' + PORT + '/json/version');
      if (r.ok) return;
    } catch {}
    await sleep(250);
  }
  throw new Error('cdp not ready');
}

await waitCdp();
const target = await (await fetch('http://127.0.0.1:' + PORT + '/json/new?' + encodeURIComponent('about:blank'), { method: 'PUT' })).json();
const ws = new WebSocket(target.webSocketDebuggerUrl);
await new Promise((res, rej) => { ws.onopen = res; ws.onerror = rej; });

let seq = 0;
const pending = new Map();
ws.onmessage = (ev) => {
  const m = JSON.parse(ev.data);
  if (m.id && pending.has(m.id)) { pending.get(m.id)(m); pending.delete(m.id); }
};
const send = (method, params = {}) => new Promise((resolve) => {
  const id = ++seq;
  pending.set(id, resolve);
  ws.send(JSON.stringify({ id, method, params }));
});

await send('Page.enable');
await send('Runtime.enable');

async function shot(w, h, dpr, name, orientation) {
  await send('Emulation.setDeviceMetricsOverride', {
    width: w, height: h, deviceScaleFactor: dpr, mobile: true,
    screenOrientation: { type: orientation, angle: orientation === 'portraitPrimary' ? 0 : 90 }
  });
  await send('Page.navigate', { url: URL_APP + '&r=' + Math.random() });
  await sleep(3800);
  const m = await send('Runtime.evaluate', {
    expression: 'JSON.stringify({iw:innerWidth,ih:innerHeight,dpr:devicePixelRatio,sw:document.documentElement.scrollWidth,sh:document.documentElement.scrollHeight,stage:Math.round(document.getElementById("stage").getBoundingClientRect().width),grid:Math.round(document.querySelector(".grid").getBoundingClientRect().width),cards:[...document.querySelectorAll(".card")].map(c=>Math.round(c.getBoundingClientRect().width))})',
    returnByValue: true
  });
  console.log(name, m.result && m.result.result && m.result.result.value);
  const s = await send('Page.captureScreenshot', { format: 'png' });
  fs.writeFileSync('/tmp/' + name + '.png', Buffer.from(s.result.data, 'base64'));
}

await shot(390, 844, 3, 'panel-390', 'portraitPrimary');
await shot(844, 390, 3, 'panel-844', 'landscapePrimary');

ws.close();
proc.kill('SIGTERM');
await sleep(500);
process.exit(0);
