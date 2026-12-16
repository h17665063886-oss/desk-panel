import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFile } from 'node:child_process';

/**
 * 酷狗音乐（macOS）本地控制桥。
 *
 * 酷狗主程序带一个隐藏的本地 HTTP 控制服务：
 *   open -g -n -a '/Applications/酷狗音乐.app' --args --runserver
 * 启动后会把端口与 token 写到容器里的 kugou_workbuddy.json。
 * 它控制的就是主 App 的同一个播放器（播放队列/进度会同步到 plist）。
 */

const APP = '/Applications/酷狗音乐.app';
const BIN = path.join(APP, 'Contents', 'MacOS', '酷狗音乐');
const CONF = path.join(os.homedir(), 'Library', 'Containers', 'com.kugou.mac.Music', 'Data', 'kugou_workbuddy.json');
const COVER_DB = path.join(os.homedir(), 'Library', 'Containers', 'com.kugou.mac.Music', 'Data',
  'Library', 'Application Support', 'com.kugou.mac.Music', 'kg_cover.sqlite');
// LaunchAgent 下的 node 被 macOS TCC 拦住，读不到 ~/Library/Containers；
// 由 DSH 权限下运行的 tools/kugou-mirror.mjs 把这两个文件镜像到 /tmp。
const MIRROR_CONF = '/tmp/deskpanel-kugou.json';
const MIRROR_COVER = '/tmp/deskpanel-kugou-cover.sqlite';

let cfgCache = { at: 0, cfg: null };
let lastLaunchAt = 0;
let launching = null;

// 最近一次失败原因：给服务端日志用（LaunchAgent 下 fetch 被系统拦时会用得上）
let lastError = '';
export const error = () => lastError;

function alive(pid) {
  try { process.kill(pid, 0); return true; } catch { return false; }
}

function execFileP(file, args, timeout = 3000) {
  return new Promise((resolve) => {
    execFile(file, args, { timeout, maxBuffer: 4 * 1024 * 1024 }, (err, stdout) => {
      resolve(err ? '' : String(stdout || ''));
    });
  });
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function parseCfg(file) {
  try {
    const j = JSON.parse(fs.readFileSync(file, 'utf8'));
    if (j && j.token && j.port) return { token: String(j.token), port: Number(j.port), pid: Number(j.pid) || 0 };
    lastError = 'conf-shape:' + file;
  } catch (e) {
    lastError = 'conf-read:' + (e && e.code ? e.code : (e && e.message ? e.message : 'error')) + ':' + file;
  }
  return null;
}

export function readConfig(force = false) {
  const now = Date.now();
  if (!force && cfgCache.cfg && now - cfgCache.at < 3000) return cfgCache.cfg;
  cfgCache.at = now;
  // 1) 直接读酷狗容器（DSH 权限下可用，LaunchAgent 下通常 EPERM）
  let cfg = parseCfg(CONF);
  // 2) 回退到镜像文件（LaunchAgent 可读 /tmp）
  if (!cfg) cfg = parseCfg(MIRROR_CONF);
  cfgCache.cfg = cfg;
  return cfg;
}

async function ensureServer() {
  if (Date.now() - lastLaunchAt < 120000) return null;
  if (launching) return launching;
  lastLaunchAt = Date.now();
  launching = (async () => {
    const ps = await execFileP('/bin/ps', ['-A', '-o', 'command='], 5000);
    if (!ps.includes(BIN)) return null;              // 酷狗没开，不用拉起控制服务
    await execFileP('/usr/bin/open', ['-g', '-n', '-a', APP, '--args', '--runserver'], 5000);
    for (let i = 0; i < 12; i++) {
      await sleep(400);
      const cfg = readConfig(true);
      if (cfg && alive(cfg.pid)) return cfg;
    }
    return null;
  })();
  try { return await launching; } finally { launching = null; }
}

async function request(cfg, method, p, body) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), 1800);
  try {
    const res = await fetch(`http://127.0.0.1:${cfg.port}${p}`, {
      method,
      headers: {
        'X-Kugou-Token': cfg.token,
        ...(body ? { 'Content-Type': 'application/json' } : {}),
      },
      body: body ? JSON.stringify(body) : undefined,
      signal: ctrl.signal,
    });
    if (!res.ok) { lastError = 'http-' + res.status; return null; }
    return await res.json();
  } catch (e) {
    lastError = 'request:' + (e && e.name ? e.name : 'Error') + ':' + (e && e.message ? e.message : '');
    return null;
  } finally {
    clearTimeout(timer);
  }
}

/** 读取当前播放；没装/没开酷狗或控制服务没起来时返回 null。 */
export async function current() {
  lastError = '';
  let cfg = readConfig();
  if (!cfg || (cfg.pid && !alive(cfg.pid))) cfg = await ensureServer();
  if (!cfg) { lastError = lastError || ('no-config:' + CONF + ':home=' + os.homedir()); return null; }
  let j = await request(cfg, 'GET', '/v1/player/current');
  if (!j) {
    // 镜像文件可能比酷狗写 config 晚一两秒；重读一次再试，避免换 headless 后整段空白
    await sleep(500);
    const cfg2 = readConfig(true);
    if (cfg2) j = await request(cfg2, 'GET', '/v1/player/current');
  }
  if (!j) { lastError = lastError || 'empty-response'; return null; }
  if (j.code !== 0 || !j.data) { lastError = 'code-' + j.code; return null; }
  const d = j.data;
  if (!d.has_song || !d.song) { lastError = 'no-song'; return null; }
  const s = d.song;
  const dur = (Number(d.duration_ms) || Number(s.duration) || 0) / 1000;
  const pos = (Number(d.position_ms) || 0) / 1000;
  return {
    hasSong: true,
    playing: !d.stopped,
    stopped: !!d.stopped,
    title: String(s.song_name || s.filename || '').trim(),
    artist: String(s.singer_name || '').trim(),
    album: String(s.album_name || '').trim(),
    dur,
    pos,
    volume: Number(d.volume) || 0,
    muted: !!d.muted,
    mixId: String(s.mixsongid || s.song_id || ''),
    hash: String(s.hash || ''),
  };
}

/** 控制播放；返回是否成功。 */
export async function control(cmd) {
  let cfg = readConfig();
  if (!cfg || (cfg.pid && !alive(cfg.pid))) cfg = await ensureServer();
  if (!cfg) return false;
  if (cmd === 'restart') {
    const j = await request(cfg, 'POST', '/v1/player/seek', { action: 'seek', position_ms: 0 });
    return !!(j && j.code === 0);
  }
  const map = { play: 'play', pause: 'pause', toggle: 'toggle', playpause: 'toggle', next: 'next', prev: 'prev' };
  const action = map[cmd];
  if (!action) return false;
  const j = await request(cfg, 'POST', '/v1/player/control', { action });
  return !!(j && j.code === 0);
}

/** 用酷狗本地封面库把 mixId 映射成图片 URL（模板里的 {size} 待替换）。 */
export async function coverUrl(mixId) {
  const id = String(mixId || '').replace(/[^0-9]/g, '');
  if (!id) return '';
  const sql = `select src from MusicCover where mixId='${id}' limit 1;`;
  let db = COVER_DB;
  try { fs.accessSync(COVER_DB, fs.constants.R_OK); } catch { db = MIRROR_COVER; }
  let out = (await execFileP('/usr/bin/sqlite3', [db, sql], 3000)).trim().split(/\r?\n/)[0] || '';
  if (!out && db !== MIRROR_COVER) {
    out = (await execFileP('/usr/bin/sqlite3', [MIRROR_COVER, sql], 3000)).trim().split(/\r?\n/)[0] || '';
  }
  return /^https?:\/\//.test(out) ? out : '';
}
