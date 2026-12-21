#!/usr/bin/env node
/**
 * usb-sync.mjs —— 桌面面板（AXIOM）的数据线同步桥。
 *
 * 三个方向，全程不联网：
 *   反向 优先  ：Documents/cmd.json → POST 127.0.0.1:8787/cmd（按钮点击，每轮先收）
 *   正向 每轮  ：GET 127.0.0.1:8787/api/stats  → Documents/state.json
 *   正向 按需  ：GET 127.0.0.1:8787/api/media  → Documents/media.json（换歌/暂停才推）
 *
 * 从 2026-12-06 起它不再单独跑：server.mjs 通过 startSync() 把它拉起来，
 * 这样只占一个 node 进程（省内存，也少一个 LaunchAgent）。
 *
 *   node server.mjs                     ← 正式用法（面板 + 同步同一个进程）
 *   node tools/usb-sync.mjs             ← 调试用，单独跑同步桥（需要 server 已在跑）
 */
import { spawn, execSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { StringDecoder } from 'node:string_decoder';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { listDevices, connectStream } from './usbmux.mjs';

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const stamp = () => new Date().toLocaleTimeString('zh-CN', { hour12: false });
const ROOT_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
// 安装包版本里应用目录由 root 拥有，配置放在用户可写的 Application Support 下。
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

export function startSync(opts = {}) {
  const UDID = opts.udid || process.env.UDID || readLocalUdId();
  if (!UDID) {
    console.log('[' + stamp() + '] 未配置 iPhone UDID，同步桥暂不启动。写入 ~/Library/Application Support/deskpanel/.udid（或项目根目录 .udid）后重启服务。');
    return;
  }
  const BUNDLE = opts.bundle || process.env.BUNDLE || 'com.juzhi.deskpanel';
  const BASE = opts.base || process.env.BASE || 'http://127.0.0.1:8787';
  // server 设置了 PANEL_TOKEN 时，同步桥自己的本机请求也要带令牌
  const TOKEN = String(opts.token != null ? opts.token : (process.env.PANEL_TOKEN || ''));
  const withToken = (u) => TOKEN ? u + (u.includes('?') ? '&' : '?') + 'token=' + encodeURIComponent(TOKEN) : u;
  // 节奏：1 秒一次（原来是 0.9 秒，还额外每轮两次 devicectl，太重）。
  const INTERVAL = Math.max(300, Number(opts.interval || process.env.INTERVAL || 1000));

  // devicectl 自己的 --timeout 必须**小于**看门狗，让它自己干净地退出。
  // 早前 --timeout 7 > 看门狗 5 秒，每次慢拷贝都被我们 SIGKILL，
  // 留下悬挂的端点会话 —— 那正是几小时后就整条通道卡死的元凶。
  const COPY_TIMEOUT = '10';      // devicectl 自己退出，尽量别用 SIGKILL（强杀会留下悬挂会话）
  const HARD_TIMEOUT = 14000;     // 看门狗只兜底（必须大于 devicectl 自己的超时）
  const SWEEP_EVERY = 5000;       // ps -A 也要钱，最多 5 秒一次

  const STATE_TMP = path.join(os.tmpdir(), 'deskpanel-state.json');
  const MEDIA_TMP = path.join(os.tmpdir(), 'deskpanel-media.json');
  const CMD_TMP = path.join(os.tmpdir(), 'deskpanel-cmd.json');
  const PL_TMP = path.join(os.tmpdir(), 'deskpanel-playlist.json');
  const APPS_TMP = path.join(os.tmpdir(), 'deskpanel-apps.json');
  const ICONS_TMP = path.join(os.tmpdir(), 'deskpanel-icons.json');
  const CTRL_TMP = path.join(os.tmpdir(), 'deskpanel-controls.json');
  const COVERS_TMP = path.join(os.tmpdir(), 'deskpanel-covers.json');
  const DEVICE_TMP = path.join(os.tmpdir(), 'deskpanel-device.json');
  const PROC_TMP = path.join(os.tmpdir(), 'deskpanel-processes.json');
  let lastPlRev = -1, lastAppsRev = -1, lastIconsRev = -1, lastCtrlRev = -1, lastCoversRev = -1;
  let lastProcsRev = -1, lastProcsPushAt = 0;
  let lastCtrlPushAt = 0;
  const DEVICE_EVERY = Math.max(3000, Number(opts.deviceEvery || process.env.DEVICE_PULL_MS || 15000));
  let lastDeviceAt = 0;
  let lastDeviceLog = '';

  let lastSweepAt = 0;
  let coolUntil = 0;          // 连续卡死后进入冷却，避免把设备端 DeviceFS 打得更死
  let hardTimeouts = 0;
  let lastOkAt = Date.now();  // 最近一次成功推送，用来判断「卡了多久」
  let rebooting = false;
  let lastRebootAt = 0;
  let offlineFails = 0;       // 设备根本不在线（拔线 / 锁屏）的次数
  const AUTO_REBOOT = (opts.autoReboot === false || process.env.AUTO_REBOOT === '0') ? false : true;

  // 所有 devicectl 调用串行化，避免 CoreDevice 并发卡住
  let chain = Promise.resolve();
  function serial(fn) {
    const p = chain.then(fn, fn);
    chain = p.then(() => {}, () => {});
    return p;
  }

  // 清掉「已经不该活着」的 devicectl 进程：看门狗有时杀不掉 detached 子进程组，
  // 残留的进程会一直占着设备端点，导致之后每次 copy 都超时（实测一次卡 583 秒）。
  function sweep(force) {
    if (!force && Date.now() - lastSweepAt < SWEEP_EVERY) return;
    lastSweepAt = Date.now();
    try {
      const out = execSync('ps -A -o pid=,etime=,command=', { encoding: 'utf8' });
      for (const line of out.split('\n')) {
        if (!line.includes('devicectl device copy')) continue;
        const m = line.trim().match(/^(\d+)\s+(\S+)/);
        if (!m) continue;
        const et = m[2];
        if (et.includes('-')) continue;
        const parts = et.split(':').map(Number);
        const sec = parts.length === 3 ? parts[0] * 3600 + parts[1] * 60 + parts[2]
          : parts.length === 2 ? parts[0] * 60 + parts[1] : parts[0];
        // 正常一次 copy 只要 0.2–0.5 秒；超过 15 秒的一定是卡死的僵尸。
        if (sec > 25) { try { process.kill(Number(m[1]), 'SIGKILL'); } catch (e) {} }
      }
    } catch (e) {}
  }

  function dev(args, timeout, dcTimeout) {
    const LIMIT = timeout || HARD_TIMEOUT;
    const DC = String(dcTimeout || COPY_TIMEOUT);   // devicectl 自己的超时必须小于看门狗
    return new Promise((resolve) => {
      const p = spawn('xcrun', ['devicectl', '--timeout', DC, 'device', 'copy', ...args], {
        stdio: ['ignore', 'pipe', 'pipe'],
        detached: true
      });
      let err = '';
      let done = false;
      const finish = (code, e) => {
        if (done) return;
        done = true;
        clearTimeout(timer);
        resolve({ code, err: err || e || '' });
      };
      const timer = setTimeout(() => {
        try { process.kill(-p.pid, 'SIGKILL'); } catch (e) { try { p.kill('SIGKILL'); } catch (e2) {} }
        finish(-2, '看门狗超时（' + LIMIT + 'ms）已中止');
      }, LIMIT);
      p.stderr.on('data', (d) => { err += d.toString(); });
      p.on('error', (e) => finish(-1, String(e.message || e)));
      p.on('exit', (code) => finish(code));
    });
  }

  // 注意：--timeout 是 devicectl 的全局参数，必须放在 device 子命令之前
  const putArgs = (src, dest) => ['to', '--device', UDID, '--domain-type', 'appDataContainer',
    '--domain-identifier', BUNDLE, '--source', src, '--destination', dest];

  const getArgs = (src, dest) => ['from', '--device', UDID, '--domain-type', 'appDataContainer',
    '--domain-identifier', BUNDLE, '--source', src, '--destination', dest];

  async function getJSON(url) {
    const res = await fetch(withToken(url), {
      signal: AbortSignal.timeout(2000),
      cache: 'no-store',
      headers: TOKEN ? { 'x-axiom-token': TOKEN } : undefined,
    });
    if (!res.ok) throw new Error('接口 ' + new URL(url).pathname + ' 返回 ' + res.status);
    return await res.json();
  }

  function tail(r) {
    return r.err.split('\n').map((x) => x.trim()).filter(Boolean).slice(-2).join(' | ') || ('exit ' + r.code);
  }
  // 设备根本没连上（拔线 / 关屏 / 刚重启）时 devicectl 会秒失败，这类错误不该算进
  // 「通道卡死」的计数，否则会误触发自动重启。
  function looksOffline(msg) {
    if (/Command timeout/i.test(msg || '')) return false;   // 超时 = 拥堵，不是离线
    return /CurrentlyAssertableStates|Unable to find|not found|No device|no devices|Unavailable|unavailable|not connected|not currently reachable|CoreDeviceError error 1011/i.test(msg || '');
  }

  // 只允许一个同步循环。历史上遗留的独立 usb-sync 进程会和主进程抢同一个
  // 设备端点，表现就是「绿灯两秒又红、每轮 copy 都超时」。启动时顺手清掉。
  function killStrays() {
    try {
      const out = execSync('ps -A -o pid=,command=', { encoding: 'utf8' });
      let n = 0;
      for (const line of out.split(String.fromCharCode(10))) {
        if (!line.includes('usb-sync.mjs')) continue;
        const m = line.trim().match(/^(\d+)\s+(.*)$/);
        if (!m) continue;
        const pid = Number(m[1]);
        if (pid === process.pid) continue;
        if (!/(?:^|\s)(?:\S*\/)?node\s+(?:\S*\/)?usb-sync\.mjs\s*$/.test(m[2])) continue;
        try { process.kill(pid, 'SIGKILL'); n++; } catch (e) {}
      }
      if (n) console.log('[' + stamp() + '] 清掉 ' + n + ' 个残留的同步进程（会抢数据线通道）');
    } catch (e) {}
  }

  // ---------- 正向：监控数据 ----------
  let fails = 0;
  let lastSig = null;
  let lastPushed = null;   // {pos, at} 用来识别「用户拖了进度条」

  async function pushState(timeout, dcTimeout) {
    const json = await getJSON(BASE + '/api/stats');
    fs.writeFileSync(STATE_TMP, JSON.stringify(json));
    const r = await dev(putArgs(STATE_TMP, 'Documents/state.json'), timeout, dcTimeout);
    if (r.code !== 0) { const e = new Error(tail(r)); e.code = r.code; throw e; }
    if (fails) { console.log('[' + stamp() + '] 已恢复（之前失败 ' + fails + ' 次）'); fails = 0; }
    if (offlineFails) { console.log('[' + stamp() + '] 手机重新上线'); offlineFails = 0; }
    hardTimeouts = 0;
    lastOkAt = Date.now();
    return json;
  }

  async function pushMedia() {
    const m = await getJSON(BASE + '/api/media');
    fs.writeFileSync(MEDIA_TMP, JSON.stringify(m));
    const r = await dev(putArgs(MEDIA_TMP, 'Documents/media.json'));
    if (r.code !== 0) throw new Error(tail(r));
  }

  async function pushBlob(file, obj, tmp) {
    fs.writeFileSync(tmp, JSON.stringify(obj));
    const r = await dev(putArgs(tmp, 'Documents/' + file));
    if (r.code !== 0) throw new Error(tail(r));
  }

  // 播放列表 / 应用列表 / 图标 / 控件：只在 rev 变化时推，避免占用每轮 1 秒的通道
  async function syncExtras() {
    const pl = await getJSON(BASE + '/api/playlist');
    if (pl.rev !== lastPlRev) {
      await pushBlob('playlist.json', pl, PL_TMP);
      lastPlRev = pl.rev;
      console.log('[' + stamp() + '] 播放列表已同步：' + (pl.list || '—') + ' · ' + (pl.tracks ? pl.tracks.length : 0) + ' 首');
    }
    const ap = await getJSON(BASE + '/api/apps');
    if (ap.rev !== lastAppsRev) {
      await pushBlob('apps.json', ap, APPS_TMP);
      lastAppsRev = ap.rev;
      console.log('[' + stamp() + '] 应用列表已同步：' + (ap.apps ? ap.apps.length : 0) + ' 个');
    }
    const ic = await getJSON(BASE + '/api/icons');
    if (ic.rev !== lastIconsRev && ic.rev > 0) {
      await pushBlob('icons.json', ic, ICONS_TMP);
      lastIconsRev = ic.rev;
      console.log('[' + stamp() + '] 应用图标已同步：' + Object.keys(ic.icons || {}).length + ' 个');
    }
    const ct = await getJSON(BASE + '/api/controls');
    // 音量/静音/亮度至少每 2 秒强制同步一次，即使 rev 没变；
    // 手在滑杆上拖动时靠状态里的实时值跟手，松手后由这里兜底对齐系统真实状态。
    if (ct.rev !== lastCtrlRev || Date.now() - lastCtrlPushAt >= 2000) {
      await pushBlob('controls.json', ct, CTRL_TMP);
      lastCtrlRev = ct.rev;
      lastCtrlPushAt = Date.now();
    }
    if (Date.now() - lastProcsPushAt >= 5000) {
      const pr = await getJSON(BASE + '/api/processes');
      if (pr.rev !== lastProcsRev || Date.now() - lastProcsPushAt >= 5000) {
        await pushBlob('processes.json', pr, PROC_TMP);
        lastProcsRev = pr.rev;
        lastProcsPushAt = Date.now();
      }
    }
  }

  // 封面缓存：rev 变了才推（预缓存上下首，切歌时封面不闪）
  async function syncCovers() {
    const cv = await getJSON(BASE + '/api/covers');
    if (cv.rev !== lastCoversRev && cv.rev > 0) {
      await pushBlob('covers.json', cv, COVERS_TMP);
      lastCoversRev = cv.rev;
      console.log('[' + stamp() + '] 封面缓存已同步：' + Object.keys(cv.covers || {}).length + ' 首');
    }
  }

  // 设备信息：App 只在 USB 模式写 Documents/device.json；每 15 秒（及启动时）
  // 从手机拉一次并登记到服务端 /api/device，这样 Mac 页面能显示手机型号。
  async function pullDevice(force) {
    if (!force && Date.now() - lastDeviceAt < DEVICE_EVERY) return;
    lastDeviceAt = Date.now();
    try { fs.unlinkSync(DEVICE_TMP); } catch (e) {}
    const r = await dev(getArgs('Documents/device.json', DEVICE_TMP));
    if (r.code !== 0) return;   // 文件尚未生成（旧版 App / 手机处于 LAN 模式）时静默跳过
    let j;
    try { j = JSON.parse(fs.readFileSync(DEVICE_TMP, 'utf8')); } catch (e) { return; }
    if (!j || typeof j !== 'object') return;
    const payload = JSON.stringify({
      model: j.model, identifier: j.identifier, name: j.name, os: j.os, ts: j.ts,
    });
    const res = await fetch(withToken(BASE + '/api/device'), {
      method: 'POST',
      headers: Object.assign({ 'content-type': 'application/json' }, TOKEN ? { 'x-axiom-token': TOKEN } : {}),
      body: payload,
      signal: AbortSignal.timeout(3000),
    });
    const label = String(j.model || j.identifier || '?');
    if (res.ok && label !== lastDeviceLog) {
      lastDeviceLog = label;
      console.log('[' + stamp() + '] 手机型号已登记：' + label + (j.identifier ? ' (' + j.identifier + ')' : ''));
    }
  }

  // ---------- 反向：播放控制 ----------
  let lastSeq = 0;
  let fastUntil = 0;
  let baselineDone = false;
  let pullFails = 0;

  async function pullCmd() {
    try { fs.unlinkSync(CMD_TMP); } catch (e) {}
    const r = await dev(getArgs('Documents/cmd.json', CMD_TMP));
    if (r.code !== 0) {
      pullFails++;
      if (pullFails === 1) console.log('[' + stamp() + '] 控制通道待命（cmd.json 尚未生成）');
      return;
    }
    let j;
    try { j = JSON.parse(fs.readFileSync(CMD_TMP, 'utf8')); } catch (e) { return; }
    const seq = Number(j.seq || 0);
    if (!seq) return;
    const cmd = String(j.cmd || '');
    const kind = String(j.t || '');
    if (!cmd && !kind) return;

    if (!baselineDone) { baselineDone = true; lastSeq = seq; return; }
    if (seq <= lastSeq) return;
    lastSeq = seq;

    const res = await fetch(withToken(BASE + '/cmd'), {
      method: 'POST',
      headers: Object.assign({ 'content-type': 'application/json' }, TOKEN ? { 'x-axiom-token': TOKEN } : {}),
      body: JSON.stringify(j),
      signal: AbortSignal.timeout(3000)
    });
    const label = cmd || (kind === 'ctl' ? 'ctl:' + j.id + '=' + j.v : kind === 'app' ? 'app:' + j.bid : kind);
    if (res.ok) console.log('[' + stamp() + '] 指令 ' + label + ' 已执行');
    else console.log('[' + stamp() + '] 指令 ' + label + ' 被拒（' + res.status + '）');
    if (kind === 'ctl') fastUntil = Date.now() + 2200;   // 手还在滑：接下来连续收指令
    return true;
  }

  // ---------- 低延迟 USB TCP 直连（usbmuxd → App 内 127.0.0.1:8788） ----------
  const BRIDGE_PORT = Math.max(1, Number(opts.bridgePort || process.env.BRIDGE_PORT || 8788));
  const BRIDGE_POLL_MS = 5;
  const BRIDGE_DEBUG = process.env.BRIDGE_DEBUG === '1';
  let bridge = null;
  let bridgeTriedAt = 0;
  let bridgeConnecting = false;
  let bridgeUnavailableLogged = false;

  function bridgeSend(b, obj) {
    if (!b || !b.alive || b.sock.destroyed || !b.sock.writable) return false;
    try {
      b.sock.write(JSON.stringify(obj) + '\n');
      return true;
    } catch (e) {
      return false;
    }
  }

  function dropBridge(b, why) {
    if (!b || !b.alive) return;
    b.alive = false;
    try { b.sock.destroy(); } catch (e) {}
    if (bridge === b) bridge = null;
    if (b.resolveHello) { b.resolveHello(false); b.resolveHello = null; }
    if (b.hello && why) {
      console.log('[' + stamp() + '] 数据线直连断开（' + why + '），回退文件桥并自动重连');
    }
  }

  async function postPhoneCmd(obj, waitForApply = false) {
    try {
      const payload = waitForApply ? Object.assign({}, obj, { wait: 1 }) : obj;
      const res = await fetch(withToken(BASE + '/cmd'), {
        method: 'POST',
        headers: Object.assign({ 'content-type': 'application/json' }, TOKEN ? { 'x-axiom-token': TOKEN } : {}),
        body: JSON.stringify(payload),
        signal: AbortSignal.timeout(2000),
      });
      if (!res.ok) return null;
      try { return await res.json(); } catch (e) { return { ok: true }; }
    } catch (e) {
      return null;
    }
  }

  async function postPhoneDevice(dev) {
    if (!dev || typeof dev !== 'object') return;
    try {
      const res = await fetch(withToken(BASE + '/api/device'), {
        method: 'POST',
        headers: Object.assign({ 'content-type': 'application/json' }, TOKEN ? { 'x-axiom-token': TOKEN } : {}),
        body: JSON.stringify({
          model: dev.model, identifier: dev.identifier, name: dev.name, os: dev.os,
          ts: dev.ts || Math.floor(Date.now() / 1000),
        }),
        signal: AbortSignal.timeout(2000),
      });
      const label = String(dev.model || dev.identifier || '?');
      if (res.ok && label !== lastDeviceLog) {
        lastDeviceLog = label;
        console.log('[' + stamp() + '] 手机型号已登记：' + label + (dev.identifier ? ' (' + dev.identifier + ')' : ''));
      }
    } catch (e) {}
  }

  function handleBridgeLine(b, line) {
    let j;
    try { j = JSON.parse(line); } catch (e) { return; }
    if (!j || typeof j !== 'object') return;
    b.lastRxAt = Date.now();
    const kind = String(j.t || '');
    if (kind === 'hello') {
      if (!b.hello) {
        b.hello = true;
        bridgeUnavailableLogged = false;
        console.log('[' + stamp() + '] 数据线直连已就绪：TCP :' + BRIDGE_PORT + '（命令 / 状态直达，跳过文件轮询）');
      }
      postPhoneDevice(j.device);
      if (b.resolveHello) { b.resolveHello(true); b.resolveHello = null; }
      return;
    }
    if (kind === 'pong') {
      if (j.at) {
        const rtt = Date.now() - Number(j.at);
        if (b.pendingPing && Number(j.id) === b.pendingPing) b.pendingPing = 0;
        if (!b.rttLogged) {
          b.rttLogged = true;
          console.log('[' + stamp() + '] 数据线直连往返：' + rtt + 'ms（ping / pong）');
        }
      }
      return;
    }
    if (kind === 'ping') {
      bridgeSend(b, { t: 'pong', id: j.id, at: j.at, phoneAt: Date.now() });
      return;
    }
    if (!j.cmd && !kind) return;

    // 手机发来的控制指令：按 seq 去重，经 promise 链保序送给本机 server。
    const seq = Number(j.seq || 0);
    if (seq && seq <= lastSeq) return;
    if (seq) lastSeq = seq;
    const label = kind === 'ctl' ? 'ctl:' + j.id + '=' + j.v : (j.cmd || kind || '?');
    const rxAt = kind === 'ctl' && BRIDGE_DEBUG ? Date.now() : 0;
    if (kind === 'ctl' && BRIDGE_DEBUG) console.log('[bridge-dbg] rx ' + label + ' seq=' + seq + ' at=' + rxAt);
    b.cmdChain = b.cmdChain.then(async () => {
      const tPost = Date.now();
      const resp = await postPhoneCmd(j, kind === 'ctl');
      if (resp) {
        if (kind === 'ctl' && resp.rev && resp.vals) {
          const d = { rev: resp.rev, vals: resp.vals, at: Date.now() };
          if (resp.items) d.items = resp.items;
          bridgeSend(b, { t: 'ctl', d });
          if (BRIDGE_DEBUG) console.log('[bridge-dbg] ctl sent direct afterpost=' + (Date.now() - tPost) + 'ms rxdt=' + (Date.now() - rxAt) + 'ms rev=' + resp.rev);
          b.lastCtrlRev = resp.rev;
          b.lastCtrlSentAt = Date.now();
        }
        if (kind !== 'ctl') console.log('[' + stamp() + '] 指令 ' + label + ' 已执行');
      }
    }).catch(() => {});
  }

  function onBridgeData(b, chunk) {
    b.lastRxAt = Date.now();
    b.buf += b.decoder.write(chunk);
    if (b.buf.length > 1024 * 1024) { dropBridge(b, '手机端指令帧过大'); return; }
    let i;
    while ((i = b.buf.indexOf('\n')) >= 0) {
      const line = b.buf.slice(0, i).trim();
      b.buf = b.buf.slice(i + 1);
      if (line) handleBridgeLine(b, line);
    }
  }

  async function bridgeCtlPump(b) {
    while (b.alive && bridge === b) {
      try {
        const ct = await getJSON(BASE + '/api/controls');
        if (!b.alive || bridge !== b) return;
        const now = Date.now();
        if (ct.rev !== b.lastCtrlRev || now - b.lastCtrlSentAt >= 2000) {
          bridgeSend(b, { t: 'ctl', d: ct });
          b.lastCtrlRev = ct.rev;
          b.lastCtrlSentAt = now;
        }
      } catch (e) {}
      await sleep(BRIDGE_POLL_MS);
    }
  }

  async function bridgeStep(b) {
    if (!b || !b.alive) return false;
    const now = Date.now();
    // 心跳：每秒 ping，4 秒收不到 pong 判死并回退文件桥。
    if (b.pendingPing && now - b.pingSentAt > 4000) {
      dropBridge(b, '心跳超时');
      return false;
    }
    if (!b.pendingPing && now - b.lastPingAt >= 1000) {
      b.pingSeq++;
      b.pendingPing = b.pingSeq;
      b.pingSentAt = now;
      b.lastPingAt = now;
      bridgeSend(b, { t: 'ping', id: b.pingSeq, at: now });
    }

    if (now - b.lastStatsAt >= 800) {
      try {
        const stats = await getJSON(BASE + '/api/stats');
        if (!b.alive) return false;
        lastOkAt = Date.now();
        const md = stats.media || null;
        let sig = md ? [md.rev, md.playing ? 1 : 0, md.title, md.artist, md.dur, md.album, md.src, md.pname || ''].join('|') : 'none';
        if (md && md.playing && b.lastPushed && md.title) {
          const expect = b.lastPushed.pos + (Date.now() - b.lastPushed.at) / 1000;
          if (Math.abs((md.pos || 0) - expect) > 3) sig += '|seek' + Math.round(md.pos || 0);
        }
        const slim = Object.assign({}, stats);
        if (slim.media && typeof slim.media === 'object') {
          slim.media = Object.assign({}, slim.media);
          delete slim.media.art;
          delete slim.media.lyrics;
        }
        bridgeSend(b, { t: 'stats', d: slim });
        b.lastStatsAt = Date.now();
        if (sig !== b.lastSig) {
          try {
            const media = await getJSON(BASE + '/api/media');
            if (!b.alive) return false;
            bridgeSend(b, { t: 'media', d: media });
            b.lastSig = sig;
            b.lastPushed = md ? { pos: md.pos || 0, at: Date.now() } : null;
          } catch (e) {}
        }
      } catch (e) {}
    }

    if (now - b.lastExtrasAt >= 1000) {
      b.lastExtrasAt = now;
      try {
        const pl = await getJSON(BASE + '/api/playlist');
        if (b.alive && pl.rev !== b.lastPlRev) { bridgeSend(b, { t: 'playlist', d: pl }); b.lastPlRev = pl.rev; }
      } catch (e) {}
      try {
        const ap = await getJSON(BASE + '/api/apps');
        if (b.alive && ap.rev !== b.lastAppsRev) { bridgeSend(b, { t: 'apps', d: ap }); b.lastAppsRev = ap.rev; }
      } catch (e) {}
      try {
        const ic = await getJSON(BASE + '/api/icons');
        if (b.alive && ic.rev !== b.lastIconsRev && ic.rev > 0) { bridgeSend(b, { t: 'icons', d: ic }); b.lastIconsRev = ic.rev; }
      } catch (e) {}
      try {
        const cv = await getJSON(BASE + '/api/covers');
        if (b.alive && cv.rev !== b.lastCoversRev && cv.rev > 0) { bridgeSend(b, { t: 'covers', d: cv }); b.lastCoversRev = cv.rev; }
      } catch (e) {}
      if (now - (b.lastProcsAt || 0) >= 2500) {
        b.lastProcsAt = now;
        try {
          const pr = await getJSON(BASE + '/api/processes');
          if (b.alive && pr.rev !== b.lastProcsRev) {
            bridgeSend(b, { t: 'processes', d: pr });
            b.lastProcsRev = pr.rev;
          }
        } catch (e) {}
      }
    }
    return b.alive;
  }

  async function tryBridgeConnect() {
    if (bridge && bridge.alive) return true;
    if (bridgeConnecting || Date.now() - bridgeTriedAt < 1000) return false;
    bridgeConnecting = true;
    bridgeTriedAt = Date.now();
    let sock = null;
    try {
      const devs = await listDevices();
      const dev = devs.find((x) => x.conn !== 'Network' &&
        (x.udid === UDID || (x.udid || '').startsWith(UDID) || UDID.startsWith(x.udid || '')));
      if (!dev) return false;
      const cs = await connectStream(dev.id, BRIDGE_PORT, 1500);
      sock = cs.sock;
      const b = {
        sock, buf: '', decoder: new StringDecoder('utf8'), alive: true, hello: false,
        lastRxAt: Date.now(), lastPingAt: 0, pingSeq: 0, pendingPing: 0, pingSentAt: 0,
        lastCtrlRev: -1, lastCtrlSentAt: 0, lastStatsAt: 0, lastExtrasAt: 0,
        lastProcsRev: -1, lastProcsAt: 0,
        lastSig: null, lastPushed: null,
        lastPlRev: -1, lastAppsRev: -1, lastIconsRev: -1, lastCoversRev: -1,
        cmdChain: Promise.resolve(), resolveHello: null, rttLogged: false,
      };
      bridge = b;
      const helloPromise = new Promise((resolve) => { b.resolveHello = resolve; });
      sock.setNoDelay(true);
      sock.on('data', (d) => onBridgeData(b, d));
      sock.on('error', () => dropBridge(b, 'socket error'));
      sock.on('close', () => dropBridge(b, 'socket closed'));
      if (cs.leftover && cs.leftover.length) onBridgeData(b, cs.leftover);
      sock.resume();
      const helloOk = await Promise.race([helloPromise, sleep(1500).then(() => false)]);
      if (!helloOk) {
        dropBridge(b, 'hello 超时');
        return false;
      }
      b.hello = true;
      lastOkAt = Date.now();
      fails = 0;
      offlineFails = 0;
      hardTimeouts = 0;
      bridgeCtlPump(b);
      return true;
    } catch (e) {
      if (sock) { try { sock.destroy(); } catch (e2) {} }
      if (bridge && !bridge.alive) bridge = null;
      if (!bridgeUnavailableLogged) {
        bridgeUnavailableLogged = true;
        console.log('[' + stamp() + '] 手机端直连未就绪（' + (e && e.message || e) + '），继续使用文件桥');
      }
      return false;
    } finally {
      bridgeConnecting = false;
    }
  }

  // ---------- 终极自愈：重启旧手机 ----------
  function shQuiet(cmd, timeout) {
    try {
      return execSync(cmd, { encoding: 'utf8', timeout: timeout || 25000, stdio: ['ignore', 'pipe', 'ignore'] }) || '';
    } catch (e) { return (e && e.stdout) || ''; }
  }

  // 「手机还在线吗」：用 info details 探，而不是 list devices。
  // 文件服务卡死时 list devices 会报 unavailable（假阴性），但 details 照样 0.9 秒返回。
  function devicePresent() {
    try {
      execSync('xcrun devicectl device info details --device ' + UDID,
        { encoding: 'utf8', timeout: 20000, stdio: ['ignore', 'ignore', 'ignore'] });
      return true;
    } catch (e) { return false; }
  }

  async function rebootDevice() {
    if (rebooting) return;
    rebooting = true;
    lastRebootAt = Date.now();
    try { execSync("pkill -9 -f 'devicectl device copy'"); } catch (e) {}
    if (!devicePresent()) {
      console.log('[' + stamp() + '] 手机没有连上（数据线松了 / 屏幕没解锁），跳过自动重启');
      rebooting = false;
      return;
    }
    console.log('[' + stamp() + '] 通道已卡死超过 90 秒，自动重启旧手机来恢复文件服务（约 1 分钟）');
    shQuiet('xcrun devicectl device reboot --device ' + UDID, 40000);
    await sleep(20000);
    let up = false;
    for (let i = 0; i < 36; i++) {
      if (devicePresent()) { up = true; break; }
      await sleep(5000);
    }
    if (!up) {
      console.log('[' + stamp() + '] 重启后 3 分钟仍未连上，等系统自己恢复');
      rebooting = false;
      return;
    }
    await sleep(12000);
    shQuiet('xcrun devicectl device process launch --device ' + UDID + ' ' + BUNDLE, 40000);
    await sleep(6000);
    fails = 0;
    hardTimeouts = 0;
    offlineFails = 0;
    coolUntil = 0;
    lastOkAt = Date.now();
    rebooting = false;
    console.log('[' + stamp() + '] 自动重启完成，继续推送');
  }

  // ---------- 主循环：先收指令，再推数据（点击优先，跟手） ----------
  async function loop() {
    console.log('[' + stamp() + '] 数据线同步已启动 → ' + BUNDLE + '，节奏 ' + INTERVAL + 'ms（指令优先，devicectl 超时 ' + COPY_TIMEOUT + 's / 看门狗 ' + HARD_TIMEOUT + 'ms）');
    killStrays();
    const directReady = await tryBridgeConnect();
    if (directReady) {
      console.log('[' + stamp() + '] 数据线同步使用 TCP 直连模式（毫秒级控制）');
    } else {
      let warmOk = false;
      try {
        await serial(() => pushState(30000, 25));   // 冷启动第一次 copy 常要 10 秒以上
        console.log('[' + stamp() + '] 通道预热完成');
        warmOk = true;
      } catch (e) {
        console.log('[' + stamp() + '] 预热未成功（' + e.message + '），进入常规重试');
      }
      try { await serial(syncExtras); } catch (e) { /* 首次同步失败不阻塞主循环 */ }
      // 只有通道预热成功才在启动时拉 device.json；离线时等主循环首次推送成功后再拉，避免额外阻塞
      if (warmOk) { try { await serial(() => pullDevice(true)); } catch (e) { /* 设备信息首次拉取失败不影响主循环 */ } }
    }
    let lastLoopAt = Date.now();
    let lastExtraAt = 0;
    let lastPushOkAt = Date.now();
    while (true) {
      const t0 = Date.now();
      // 系统休眠会把正在跑的 copy 冻在半路，醒来后它就是僵尸，
      // 而 devicectl 自己的 --timeout 有时不触发 —— 只能靠「停顿检测」在醒来第一时间清掉。
      const gapMs = t0 - lastLoopAt;
      lastLoopAt = t0;
      if (gapMs > 15000) {
        console.log('[' + stamp() + '] 检测到 ' + Math.round(gapMs / 1000) + ' 秒停顿（可能系统休眠过），清理残留连接');
        if (bridge && bridge.alive) dropBridge(bridge, '系统停顿后重建');
        try { execSync("pkill -9 -f 'devicectl device copy'"); } catch (e) {}
        sweep(true);
        await sleep(2000);
      }
      if (bridge && bridge.alive) {
        if (await bridgeStep(bridge)) {
          await sleep(BRIDGE_POLL_MS);
          continue;
        }
      } else if (await tryBridgeConnect()) {
        continue;
      }
      if (Date.now() < coolUntil) { await sleep(400); continue; }
      // 手机不在线时别空转：每 2 秒试一次，只偶尔打日志
      if (offlineFails > 0) {
        sweep();
        try {
          await serial(() => pushState());
          continue;
        } catch (e) {
          offlineFails++;
          if (offlineFails === 3 || offlineFails % 60 === 0) {
            console.log('[' + stamp() + '] 手机未连接（数据线松了 / 屏幕没解锁？），已等待 ' + offlineFails + ' 轮');
          }
          await sleep(2000);
          continue;
        }
      }
      sweep();
      // 正在拖音量/亮度：暂停正向推送，把整条 USB 往返让给反向指令，
      // 持续拖动时约 3 次/秒，Mac 侧 0.4 秒级跟手。
      if (Date.now() < fastUntil) {
        // 长时间拖动时也别让正向数据断流（App 12 秒收不到会显示未连接），每 1.8 秒补推一次
        if (Date.now() - lastPushOkAt > 1800) {
          try {
            const st = await serial(() => pushState(3000, 5));
            if (st) lastPushOkAt = Date.now();
          } catch (e) { /* 拖动期间推送失败不改变快速轮询 */ }
        }
        let got = false;
        try { got = await serial(pullCmd); } catch (e) {
          if (pullFails++ === 0) console.log('[' + stamp() + '] 控制通道异常：' + e.message);
        }
        if (!got) await sleep(40);
        continue;
      }
      let hadCmd = false;
      try { hadCmd = await serial(pullCmd); } catch (e) {
        if (pullFails++ === 0) console.log('[' + stamp() + '] 控制通道异常：' + e.message);
      }
      // 拖滑杆会连续产生指令：紧跟两次快速回合，把「手在动 → Mac 跟着动」的延迟压到 0.2s 级
      for (let i = 0; i < 2 && hadCmd; i++) {
        await sleep(120);
        try { hadCmd = await serial(pullCmd); } catch (e) { hadCmd = false; }
      }
      // 正在拖滑杆：连续往返取指令（copy 一次约 0.3s），把 Mac 的响应压到 ~0.4 秒
      for (let i = 0; i < 4 && Date.now() < fastUntil; i++) {
        let got = false;
        try { got = await serial(pullCmd); } catch (e) { break; }
        if (!got) break;
      }
      let s = null;
      // 卡在冷路径时，每 6 次失败放一次长超时尝试，让它有机会走完
      const longTry = fails >= 3 && fails % 6 === 0 ? 25000 : undefined;
      try {
        s = await serial(() => pushState(longTry, longTry ? 20 : undefined));
      } catch (e) {
        if (looksOffline(e.message)) {
          offlineFails = 1;
          console.log('[' + stamp() + '] 手机未连接（数据线松了 / 屏幕没解锁？），等它回来再推');
          sweep(true);
          await sleep(2000);
          continue;
        }
        fails++;
        if (e.code === -2) hardTimeouts++;
        if (fails === 1 || fails % 30 === 0) console.log('[' + stamp() + '] ' + e.message + '（连续 ' + fails + ' 次）');
        if (fails > 0 && fails % 60 === 0) {
          console.log('[' + stamp() + '] 已连续失败 ' + fails + ' 次：设备端文件服务可能真的坏了，可尝试拔插数据线或重启手机');
        }
        if (hardTimeouts >= 3) {
          hardTimeouts = 0;
          coolUntil = Date.now() + 3000;
          console.log('[' + stamp() + '] 连续超时，清掉卡住的传输进程后重试');
        }
        sweep(true);   // 失败立刻清僵尸
        if (AUTO_REBOOT && !rebooting && Date.now() - lastOkAt > 90000 && Date.now() - lastRebootAt > 600000) {
          await rebootDevice();
        }
      }
      if (s) {
        lastPushOkAt = Date.now();
        const md = s.media || null;
        let sig = md ? [md.rev, md.playing ? 1 : 0, md.title, md.artist, md.dur].join('|') : 'none';
        if (md && md.playing && lastPushed && md.title) {
          const expect = lastPushed.pos + (Date.now() - lastPushed.at) / 1000;
          if (Math.abs((md.pos || 0) - expect) > 3) sig += '|seek' + Math.round(md.pos || 0);
        }
        if (sig !== lastSig) {
          try {
            await serial(pushMedia);
            lastSig = sig;
            lastPushed = md ? { pos: md.pos || 0, at: Date.now() } : null;
          } catch (e) {
            console.log('[' + stamp() + '] 媒体推送失败：' + e.message);
          }
        }
      }
      if (s) {
        try { await serial(syncCovers); } catch (e) { /* 下一轮再试 */ }
      }
      if (s && Date.now() - lastDeviceAt >= DEVICE_EVERY) {
        try { await serial(pullDevice); } catch (e) { /* 下一轮再试，不打断状态推送 */ }
      }
      if (s && Date.now() - lastExtraAt > 1000) {
        lastExtraAt = Date.now();
        try { await serial(syncExtras); } catch (e) { /* 下一轮再试，不打断状态推送 */ }
      }
      const back = fails ? Math.min(2000, 250 * fails) : 0;
      const wait = INTERVAL + back - (Date.now() - t0);
      await sleep(wait > 0 ? wait : 0);
    }
  }

  loop().catch((e) => console.log('[' + stamp() + '] 同步桥异常退出：' + (e && e.message)));
}

// 允许单独跑（调试用）：node tools/usb-sync.mjs
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) startSync();
