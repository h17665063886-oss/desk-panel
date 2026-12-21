import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { exec, execFile, execSync, spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { startSync } from './tools/usb-sync.mjs';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const PORT = Number(process.env.PANEL_PORT || 8787);
// 默认只绑定本机（安全默认）；同一 Wi-Fi 直连时显式设 PANEL_BIND=0.0.0.0，
// 并强烈建议同时设置 PANEL_TOKEN（设置后除 /healthz 外所有请求都要带令牌）。
const BIND = String(process.env.PANEL_BIND || '127.0.0.1').trim() || '127.0.0.1';
const TOKEN = String(process.env.PANEL_TOKEN || '');
const IS_LOOPBACK = BIND === '127.0.0.1' || BIND === 'localhost' || BIND === '::1';

const state = {
  cpu: null, cpuHist: [],
  mem: null,
  disk: null,
  net: null, netHist: [],
  battery: null,
  media: null,
  chip: '—',
  load: [0, 0, 0],
  macModel: '',
  macModelName: '',
  lanIp: null,
  phone: null,
};

let hits = 0;

const run = (cmd, timeout = 5000) => new Promise((resolve) => {
  exec(cmd, { timeout, maxBuffer: 4 * 1024 * 1024, env: { ...process.env, LANG: 'C' } }, (err, stdout) => {
    resolve(err ? '' : String(stdout || ''));
  });
});

const runFile = (file, args, timeout = 4000) => new Promise((resolve) => {
  execFile(file, args, { timeout, maxBuffer: 8 * 1024 * 1024, env: { ...process.env, LANG: 'C' } },
    (err, stdout) => resolve(err ? '' : String(stdout || '')));
});

const runFileStatus = (file, args, timeout = 4000) => new Promise((resolve) => {
  execFile(file, args, { timeout, maxBuffer: 16 * 1024 * 1024, env: { ...process.env, LANG: 'C' } },
    (err, stdout, stderr) => resolve({
      ok: !err,
      code: err && typeof err.code === 'number' ? err.code : (err ? -1 : 0),
      stdout: String(stdout || ''),
      stderr: String(stderr || ''),
    }));
});

/* ---------- CPU via os.cpus() deltas (no subprocess) ---------- */
let prevTimes = os.cpus().map((c) => ({ ...c.times }));
function sampleCpu() {
  const now = os.cpus();
  let idle = 0;
  let total = 0;
  now.forEach((c, i) => {
    const a = prevTimes[i] || { user: 0, nice: 0, sys: 0, idle: 0, irq: 0 };
    const b = c.times;
    total += (b.user - a.user) + (b.nice - a.nice) + (b.sys - a.sys) + (b.idle - a.idle) + (b.irq - a.irq);
    idle += (b.idle - a.idle);
  });
  prevTimes = now.map((c) => ({ ...c.times }));
  if (total <= 0) return;
  const pct = Math.max(0, Math.min(100, (1 - idle / total) * 100));
  state.cpu = Math.round(pct * 10) / 10;
  state.cpuHist.push(state.cpu);
  if (state.cpuHist.length > 60) state.cpuHist.shift();
}

/* ---------- memory via vm_stat ---------- */
async function sampleMem() {
  const out = await run('vm_stat');
  if (!out) return;
  const pageSize = Number((out.match(/page size of (\d+) bytes/) || [])[1] || 16384);
  const pick = (key) => {
    const re = new RegExp(key.replace(/ /g, '\\s+') + ':\\s+(\\d+)');
    const m = out.match(re);
    return m ? Number(m[1]) : 0;
  };
  const used = (pick('Pages active') + pick('Pages wired down') + pick('Pages occupied by compressor')) * pageSize;
  const total = os.totalmem();
  state.mem = { used, total, pct: Math.round((used / total) * 1000) / 10 };
}

/* ---------- disk (whole APFS container, not the sealed system volume) ---------- */
async function sampleDisk() {
  let out = await run('df -k /System/Volumes/Data');
  if (!out.trim()) out = await run('df -k /');
  const line = out.trim().split('\n').filter(Boolean).pop() || '';
  const p = line.split(/\s+/);
  if (p.length < 6) return;
  const total = Number(p[1]) * 1024;
  const avail = Number(p[3]) * 1024;
  const used = Math.max(0, total - avail);
  const pct = total > 0 ? Math.round((used / total) * 100) : 0;
  state.disk = { total, used, avail, pct };
}

/* ---------- network via netstat deltas ---------- */
let netPrev = null;
let netIface = null;
let netIfaceAt = 0;
async function primaryIface() {
  if (netIface && Date.now() - netIfaceAt < 60000) return netIface;
  const out = await run("/sbin/route -n get default | awk '/interface:/{print $2; exit}'");
  const name = (out || '').trim().split(/\s+/)[0] || '';
  netIface = /^en\d+$/.test(name) ? name : 'en0';
  netIfaceAt = Date.now();
  return netIface;
}
async function sampleNet() {
  const out = await run('netstat -ib');
  if (!out) return;
  const iface = await primaryIface();
  const seen = new Set();
  let rx = 0;
  let tx = 0;
  for (const raw of out.split('\n')) {
    const p = raw.trim().split(/\s+/);
    if (p.length < 10) continue;
    // 只统计默认路由网卡（Wi-Fi / 有线），排除 iPhone 的 USB 网卡：
    // 否则每一次数据线传文件都会被算进「网络」，曲线全是同步造成的假尖峰。
    if (p[0] !== iface || seen.has(p[0])) continue;
    const ib = Number(p[6]);
    const ob = Number(p[9]);
    if (!Number.isFinite(ib) || !Number.isFinite(ob)) continue;
    seen.add(p[0]);
    rx += ib;
    tx += ob;
  }
  const now = Date.now();
  if (netPrev) {
    const dt = Math.max(1, (now - netPrev.t) / 1000);
    state.net = {
      rx: Math.max(0, (rx - netPrev.rx) / dt),
      tx: Math.max(0, (tx - netPrev.tx) / dt),
    };
    state.netHist.push(state.net.rx + state.net.tx);
    if (state.netHist.length > 60) state.netHist.shift();
  }
  netPrev = { rx, tx, t: now };
}

/* ---------- battery ---------- */
async function sampleBatt() {
  const out = await run('pmset -g batt');
  if (!out || !/InternalBattery/.test(out)) { state.battery = null; return; }
  const m = out.match(/(\d+)%;\s*([^;]+)/);
  if (!m) return;
  const status = m[2].trim();
  state.battery = {
    pct: Number(m[1]),
    status,
    ac: /AC Power/.test(out),
  };
}

/* ---------- 分项占用列表（详情页使用） ---------- */
const PROC_KINDS = ['cpu', 'memory', 'disk', 'network', 'battery', 'chip'];
const PROCINFO = path.join(__dirname, 'tools', 'procinfo');
let procCache = { at: 0, data: null, pending: null };
let procPrev = new Map();
let procPrevAt = 0;

function topGrouped(rows, max = 8) {
  const map = new Map();
  for (const r of rows) {
    if (!r.name) continue;
    map.set(r.name, (map.get(r.name) || 0) + r.value);
  }
  return Array.from(map, ([name, value]) => ({ name, value: Math.round(value * 10) / 10 }))
    .filter((x) => x.value > 0)
    .sort((a, b) => b.value - a.value)
    .slice(0, max)
    .map((x) => ({ id: x.name, name: x.name, value: x.value }));
}

async function sampleProcesses() {
  const [infoOut, netOut] = await Promise.all([
    runFile(PROCINFO, [], 4000),
    runFile('/usr/bin/nettop', ['-P', '-L', '1', '-x', '-n', '-J', 'bytes_in,bytes_out'], 3500),
  ]);
  const at = Date.now();
  const dt = procPrevAt > 0 ? (at - procPrevAt) / 1000 : 0;

  // procinfo 直接读取 libproc 的 proc_pid_rusage（与活动监视器同源）：
  // pid, name, cpu_ns, phys_footprint_bytes, disk_read_bytes, disk_write_bytes, energy_nj, billed_energy, instructions
  const nowMap = new Map();
  for (const line of String(infoOut || '').split('\n')) {
    const f = line.split('\t');
    if (f.length < 8) continue;
    const pid = Number(f[0]);
    if (!Number.isFinite(pid) || pid <= 0) continue;
    nowMap.set(pid, {
      name: f[1] || ('pid ' + pid),
      cpuNs: Number(f[2]) || 0,
      memBytes: Number(f[3]) || 0,
      diskR: Number(f[4]) || 0,
      diskW: Number(f[5]) || 0,
      energy: Number(f[6]) || 0,
      net: { rx: 0, tx: 0 },
    });
  }
  if (!nowMap.size) throw new Error('procinfo unavailable');
  for (const line of String(netOut || '').split('\n')) {
    const p = line.trim().split(',');
    if (p.length < 3 || !p[0]) continue;
    const m = p[0].match(/^(.*)\.(\d+)$/);
    if (!m) continue;
    const row = nowMap.get(Number(m[2]));
    if (!row) continue;
    row.net.rx = Number(p[1]) || 0;
    row.net.tx = Number(p[2]) || 0;
  }

  const baseline = procPrevAt === 0 || dt < 0.2;
  const rates = [];
  for (const [pid, row] of nowMap) {
    const prev = procPrev.get(pid);
    let cpu = 0, disk = 0, net = 0, energy = 0;
    if (!baseline && prev) {
      const dCpu = Math.max(0, row.cpuNs - prev.cpuNs);
      const dDisk = Math.max(0, row.diskR - prev.diskR) + Math.max(0, row.diskW - prev.diskW);
      const dNet = Math.max(0, row.net.rx - prev.net.rx) + Math.max(0, row.net.tx - prev.net.tx);
      const dEnergy = Math.max(0, row.energy - prev.energy);
      cpu = dCpu / 1e9 / dt * 100;          // %CPU（多核可超过 100）
      disk = dDisk / 1024 / dt;             // KB/s（读 + 写）
      net = dNet / 1024 / dt;               // KB/s（收 + 发）
      energy = dEnergy / 1e6 / dt;          // mW（nJ/s ÷ 1e6）
    }
    rates.push({ name: row.name, memory: row.memBytes / 1048576, cpu, disk, net, energy });
  }
  procPrev = nowMap;
  procPrevAt = at;

  const cpuItems = baseline ? [] : topGrouped(rates.map((p) => ({ name: p.name, value: p.cpu })));
  const memItems = topGrouped(rates.map((p) => ({ name: p.name, value: p.memory })));
  const diskItems = baseline ? [] : topGrouped(rates.map((p) => ({ name: p.name, value: p.disk })));
  const netItems = baseline ? [] : topGrouped(rates.map((p) => ({ name: p.name, value: p.net })));
  const battItems = baseline ? [] : topGrouped(rates.map((p) => ({ name: p.name, value: p.energy })));
  const waitReason = '正在采集活动监视器实时数据…';

  const mk = (title, unit, note, items, available = true, reason = '') => ({
    title, unit, note, items, available, reason, updatedAt: at,
  });
  return {
    rev: at,
    at,
    kinds: {
      cpu: mk('占用 CPU 的程序', '%', '活动监视器同源数据：proc_pid_rusage 的实时 CPU 使用率', cpuItems, !baseline, baseline ? waitReason : ''),
      memory: mk('占用内存的程序', 'MB', '活动监视器同源数据：phys_footprint 实时内存占用', memItems, memItems.length > 0 || !baseline, memItems.length ? '' : (baseline ? waitReason : '当前没有读到进程内存占用')),
      disk: mk('占用磁盘 I/O 的程序', 'KB/s', '活动监视器同源数据：proc_pid_rusage 实时读写速率（读 + 写）', diskItems, !baseline, baseline ? waitReason : ''),
      network: mk('占用网络的程序', 'KB/s', '活动监视器同源数据：nettop 进程收发速率（收 + 发）', netItems, !baseline, baseline ? waitReason : ''),
      battery: mk('影响电池续航的程序（实时能耗）', 'mW', '活动监视器同源数据：proc_pid_rusage 实时能耗', battItems, !baseline, baseline ? waitReason : ''),
      chip: mk('芯片负载占用（按 CPU 使用率）', '%', '活动监视器同源数据：按进程 CPU 使用率观察芯片负载', cpuItems, !baseline, baseline ? waitReason : ''),
    },
  };
}

function getProcesses() {
  if (procCache.data && Date.now() - procCache.at < 1500) return Promise.resolve(procCache.data);
  if (procCache.pending) return procCache.pending;
  procCache.pending = sampleProcesses()
    .then((data) => {
      procCache = { at: Date.now(), data, pending: null };
      return data;
    })
    .catch(() => {
      procCache.pending = null;
      const at = Date.now();
      const empty = Object.fromEntries(PROC_KINDS.map((k) => [k, {
        title: '占用程序', unit: '', note: '', items: [], available: false,
        reason: '暂时无法读取占用程序列表', updatedAt: at,
      }]));
      return { rev: at, at, kinds: empty };
    });
  return procCache.pending;
}

/* ---------- media (MediaRemote bridge over the same local socket) ---------- */
const NP = path.join(__dirname, 'tools', 'nowplaying');
const ART_DIR = path.join(os.tmpdir(), 'deskpanel-art');
let mediaRev = 0;
let mediaKey = '';
let artHashDone = '';
let artDataUri = '';
let artBlurUri = '';   // 主界面用的「模糊封面」小图：在 Mac 侧就压成 128px 并上高斯模糊，
                       // 手机只负责拉伸，省掉 iOS 上全屏 blur 滤镜的开销（A14 顶不住）。
const lyricsCache = { key: '', text: '', lines: [], kind: 'none' };
const OSA = '/usr/bin/osascript';
const SIPS = '/usr/bin/sips';
const FFMPEG = process.env.FFMPEG
  || ['/opt/homebrew/bin/ffmpeg', '/usr/local/bin/ffmpeg'].find((p) => fs.existsSync(p))
  || 'ffmpeg';
let musicArtKey = '';
let musicDbg = '';
let lastCmdAt = 0;
// macOS 26+ 下无签名进程直接 dlopen MediaRemote 读不到数据；
// 由系统已授权的 /usr/bin/perl 加载 vendored 的 MediaRemoteAdapter.framework。
const MRA_DIR = path.join(__dirname, 'tools', 'mediaremote-adapter');
const MRA_SCRIPT = path.join(MRA_DIR, 'mediaremote-adapter.pl');
const MRA_FWK = path.join(MRA_DIR, 'MediaRemoteAdapter.framework');
const MRA_PERL = '/usr/bin/perl';
let mraWarned = '';
let mraArtKey = '';
let mraArtTries = 0;
let mraArtNextAt = 0;

// Apple Music 走 AppleScript：macOS 26 之后 MediaRemote 对无签名的第三方进程返回
// "Operation not permitted"，读不到任何 now-playing 数据，只有 AppleScript 这条路还能用。
// AppleScript 用文件方式执行（-e 传多行脚本会被解析坏），字段用 \x1e 分隔，歌词放最后一段。
const MUSIC_INFO = [
  'set D to (ASCII character 30)',
  'tell application "Music"',
  '  if (player state as string) is "stopped" then',
  '    return "stopped"',
  '  end if',
  '  set t to current track',
  '  set nm to (name of t) as text',
  '  set ar to (artist of t) as text',
  '  set al to (album of t) as text',
  '  set du to (duration of t) as integer',
  '  set po to (player position) as real',
  '  set lo to ""',
  '  try',
  '    set lo to POSIX path of (location of t)',
  '  on error',
  '    set lo to ""',
  '  end try',
  '  return ((player state as string) & D & nm & D & ar & D & al & D & du & D & po & D & lo)',
  'end tell',
].join('\n');
const MUSIC_SCRIPT = path.join(os.tmpdir(), 'deskpanel-music.applescript');
try { fs.writeFileSync(MUSIC_SCRIPT, MUSIC_INFO); } catch (e) { console.log('[music] 写脚本失败：' + e.message); }

// 流媒体曲目没有本地文件（location 为空），但 AppleScript 能直接拿到 artwork 数据，
// 用 open for access + write 落成文件，再交给 sips 压小。
const MUSIC_ART = [
  'on run argv',
  '  set outPath to item 1 of argv',
  '  try',
  '    tell application "Music"',
  '      set t to current track',
  '      if (count of artworks of t) is 0 then return "no-art"',
  '      set d to data of artwork 1 of t',
  '    end tell',
  '  on error errm',
  '    return "err1:" & errm',
  '  end try',
  '  try',
  '    set f to open for access (POSIX file outPath) with write permission',
  '  on error errm',
  '    return "err2:" & errm',
  '  end try',
  '  try',
  '    set eof f to 0',
  '    write d to f',
  '    close access f',
  '    return "ok"',
  '  on error errm',
  '    try',
  '      close access f',
  '    end try',
  '    return "err3:" & errm',
  '  end try',
  'end run',
].join('\n');
const MUSIC_ART_SCRIPT = path.join(os.tmpdir(), 'deskpanel-art.applescript');
try { fs.writeFileSync(MUSIC_ART_SCRIPT, MUSIC_ART); } catch (e) { console.log('[art] 写脚本失败：' + e.message); }


function sniffImage(buf) {
  if (!buf || buf.length < 12) return null;
  if (buf[0] === 0xff && buf[1] === 0xd8) return { ext: 'jpg', mime: 'image/jpeg' };
  if (buf[0] === 0x89 && buf[1] === 0x50) return { ext: 'png', mime: 'image/png' };
  if (buf.slice(0, 4).toString() === 'RIFF' && buf.slice(8, 12).toString() === 'WEBP') return { ext: 'webp', mime: 'image/webp' };
  if (buf.slice(4, 8).toString() === 'ftyp') return { ext: 'heic', mime: 'image/heic' };
  if (buf[0] === 0x47 && buf[1] === 0x49) return { ext: 'gif', mime: 'image/gif' };
  return null;
}

async function makeBlur(srcJpg) {
  artBlurUri = '';
  if (!srcJpg || !fs.existsSync(srcJpg)) return;
  const out = path.join(ART_DIR, 'blur.jpg');
  try {
    await runFile(FFMPEG, ['-v', 'error', '-y', '-i', srcJpg,
      '-vf', 'scale=128:-2,gblur=sigma=9,eq=saturation=0.9:brightness=-0.16',
      '-q:v', '9', '-frames:v', '1', out], 8000);
    if (!fs.existsSync(out)) return;
    const buf = fs.readFileSync(out);
    if (buf.length > 100) {
      artBlurUri = 'data:image/jpeg;base64,' + buf.toString('base64');
      console.log('[art] 模糊背景 ' + Math.round(buf.length / 1024) + 'KB');
    }
  } catch (e) {}
}
// 封面缓存：MediaRemote 给的是原始解码数据（没有扩展名），先按魔数判类型，
// 再用 sips 压成 260px 的小图；成功才记 hash，失败下轮重试。
async function artToDataUri(hash) {
  if (!hash) { artDataUri = ''; artHashDone = ''; artBlurUri = ''; return; }
  if (hash === artHashDone) return;
  const src = path.join(ART_DIR, hash + '.img');
  let raw;
  try { raw = fs.readFileSync(src); } catch { return; }
  const info = sniffImage(raw);
  if (!info || raw.length < 64) return;

  const typed = path.join(ART_DIR, hash + '.src.' + info.ext);
  const small = path.join(ART_DIR, hash + '.small.jpg');
  try {
    if (!fs.existsSync(typed)) fs.writeFileSync(typed, raw);
    await runFile('sips', ['-Z', '640', '-s', 'format', 'jpeg', '-s', 'formatOptions', '70', typed, '--out', small], 6000);
    const buf = fs.readFileSync(small);
    if (buf && buf.length > 200) {
      artDataUri = 'data:image/jpeg;base64,' + buf.toString('base64');
      artHashDone = hash;
      console.log('[art] 已转换 ' + hash + ' → ' + Math.round(buf.length / 1024) + 'KB');
      await makeBlur(small);
      return;
    }
  } catch (e) {
    console.log('[art] sips 失败：' + e.message);
  }
  if (raw.length <= 700 * 1024) {
    artDataUri = 'data:' + info.mime + ';base64,' + raw.toString('base64');
    artHashDone = hash;
  }
}

// 歌词：优先读 desk-panel/lyrics/*.lrc（时间轴精确），没有再用 Apple Music 的纯文本
// 按字数比例铺时间轴（近似同步）。两个来源都拿不到就返回空数组，手机端不占位。
const LYRICS_DIR = path.join(__dirname, 'lyrics');
try { fs.mkdirSync(LYRICS_DIR, { recursive: true }); } catch (e) { /* ignore */ }

const normName = (s) => String(s || '').toLowerCase()
  .replace(/\s+/g, '')
  .replace(/[（）()\[\]【】·・,，.。!！?？'"“”‘’\-_~]/g, '');

const lrcIndex = { at: 0, files: [] };
function lrcFiles() {
  if (Date.now() - lrcIndex.at < 5000) return lrcIndex.files;
  lrcIndex.at = Date.now();
  try { lrcIndex.files = fs.readdirSync(LYRICS_DIR).filter((f) => /\.lrc$/i.test(f)); } catch (e) { lrcIndex.files = []; }
  return lrcIndex.files;
}

function parseLrc(text) {
  const re = /\[(\d{1,2}):(\d{1,2})(?:[.:](\d{1,3}))?\]/g;
  const out = [];
  for (const raw of String(text).split(/\r?\n/)) {
    const line = raw.trim();
    if (!line) continue;
    const stamps = Array.from(line.matchAll(re));
    if (!stamps.length) continue;
    const body = line.replace(re, '').trim();
    if (!body) continue;
    for (const m of stamps) {
      const frac = m[3] ? Number('0.' + m[3]) : 0;
      out.push({ t: Number(m[1]) * 60 + Number(m[2]) + frac, text: body });
    }
  }
  out.sort((a, b) => a.t - b.t);
  const seen = new Set();
  return out.filter((x) => {
    const k = x.t.toFixed(2) + '|' + x.text;
    if (seen.has(k)) return false;
    seen.add(k);
    return true;
  }).slice(0, 200);
}

function pickLrc(title, artist) {
  const files = lrcFiles();
  const nt = normName(title);
  if (!files.length || !nt) return null;
  let best = null;
  for (const f of files) {
    const base = normName(f.replace(/\.lrc$/i, ''));
    let score = 0;
    if (base === nt) score = 100;
    else if (base === nt + normName(artist)) score = 98;
    else if (base.startsWith(nt) || nt.startsWith(base)) score = 80;
    else if (base.includes(nt)) score = 60;
    if (score && (!best || score > best.score)) best = { f, score };
  }
  return best ? best.f : null;
}

function plainToLines(text, duration) {
  const rows = String(text || '').split(/\r?\n/).map((s) => s.trim()).filter(Boolean).slice(0, 80);
  if (!rows.length) return [];
  const dur = Number(duration) > 20 ? Number(duration) : rows.length * 5;
  const weights = rows.map((r) => r.length + 2);
  const total = weights.reduce((a, b) => a + b, 0) || 1;
  let acc = 0;
  return rows.map((r, i) => {
    const t = dur * 0.94 * acc / total;
    acc += weights[i];
    return { t: Math.round(t * 100) / 100, text: r };
  });
}

async function loadLyrics(key, title, artist, duration, appleText, useApple = true) {
  lyricsCache.key = key;
  lyricsCache.text = '';
  lyricsCache.lines = [];
  lyricsCache.kind = 'none';

  const file = pickLrc(title, artist);
  if (file) {
    try {
      const lines = parseLrc(fs.readFileSync(path.join(LYRICS_DIR, file), 'utf8'));
      if (lines.length) {
        lyricsCache.lines = lines;
        lyricsCache.text = lines.map((l) => l.text).join('\n');
        lyricsCache.kind = 'lrc';
        console.log('[lyric] LRC 命中 ' + file + '（' + lines.length + ' 行）');
        return;
      }
    } catch (e) { /* fall through */ }
  }

  let text = String(appleText || '').trim();
  if (!text && useApple) {
    const running = (await run('pgrep -x Music')).trim();
    if (!running) return;
    const script = 'tell application "Music"\n' +
    'if it is running then\n' +
    'try\n' +
    'set t to lyrics of current track\n' +
    'if t is missing value then return ""\n' +
    'return t as text\n' +
    'on error\n' +
    'return ""\n' +
    'end try\n' +
    'end if\n' +
    'return ""\n' +
    'end tell';
    text = String(await runFile(OSA, ['-e', script], 3000) || '').trim();
  }
  if (text) {
    lyricsCache.text = text.slice(0, 4000);
    lyricsCache.lines = plainToLines(lyricsCache.text, duration);
    lyricsCache.kind = 'apple';
    console.log('[lyric] Apple Music 纯文本 ' + lyricsCache.lines.length + ' 行（按字数铺时间轴）');
  }
}

// 从音频文件里抽内嵌封面（m4a/mp3 的 covr / APIC），再压成 300px 小图
async function artFromTrack(key, file) {
  if (musicArtKey === key) return;
  musicArtKey = key;
  artDataUri = '';
  if (!file || !fs.existsSync(file)) return;
  try { fs.mkdirSync(ART_DIR, { recursive: true }); } catch { /* ignore */ }
  const full = path.join(ART_DIR, 'cover.jpg');
  const small = path.join(ART_DIR, 'cover-small.jpg');
  try { fs.unlinkSync(full); } catch { /* ignore */ }
  await runFile(FFMPEG, ['-v', 'error', '-y', '-i', file, '-map', '0:v:0', '-c', 'copy', '-f', 'image2', full], 8000);
  if (!fs.existsSync(full)) return;
  await runFile(SIPS, ['-Z', '300', '-s', 'format', 'jpeg', '-s', 'formatOptions', '72', full, '--out', small], 6000);
  try {
    const buf = fs.readFileSync(small);
    if (buf && buf.length > 200) {
      artDataUri = 'data:image/jpeg;base64,' + buf.toString('base64');
      console.log('[art] 已从文件抽出封面 ' + Math.round(buf.length / 1024) + 'KB');
      await makeBlur(small);
    }
  } catch { /* ignore */ }
}

// 流媒体曲目：直接让 Music 把 artwork 数据写到临时文件
async function artFromAppleScript(key) {
  if (musicArtKey === key) return;
  musicArtKey = key;
  artDataUri = '';
  try { fs.mkdirSync(ART_DIR, { recursive: true }); } catch { /* ignore */ }
  const full = path.join(ART_DIR, 'cover-as.bin');
  const small = path.join(ART_DIR, 'cover-as-small.jpg');
  try { fs.unlinkSync(full); } catch { /* ignore */ }
  const out = String(await runFile(OSA, [MUSIC_ART_SCRIPT, full], 12000) || '');
  if (!fs.existsSync(full)) {
    console.log('[art] AppleScript 没写出封面：' + (out.split('\n')[0] || '').slice(0, 80));
    return;
  }
  await runFile(SIPS, ['-Z', '640', '-s', 'format', 'jpeg', '-s', 'formatOptions', '70', full, '--out', small], 8000);
  try {
    const buf = fs.readFileSync(fs.existsSync(small) ? small : full);
    if (buf && buf.length > 200) {
      const mime = buf[0] === 0xff ? 'image/jpeg' : 'image/png';
      artDataUri = 'data:' + mime + ';base64,' + buf.toString('base64');
      console.log('[art] AppleScript 封面已就绪 ' + Math.round(buf.length / 1024) + 'KB');
      await makeBlur(fs.existsSync(small) ? small : full);
    }
  } catch { /* ignore */ }
}


function clearMediaState() {
  const had = !!state.media || !!artDataUri || !!artBlurUri || !!artHashDone;
  state.media = null;
  mediaKey = '';
  mraArtKey = ''; mraArtTries = 0; mraArtNextAt = 0;
  artDataUri = ''; artBlurUri = ''; artHashDone = ''; musicArtKey = '';
  lyricsCache.key = ''; lyricsCache.text = ''; lyricsCache.lines = []; lyricsCache.kind = 'none';
  if (had) mediaRev += 1;
  if (observedPlaylist.tracks.length) {
    observedPlaylist.tracks = [];
    observedPlaylist.cur = null;
    observedPlaylist.name = '';
    observedPlaylist.at = Date.now();
    observedPlaylist.rev += 1;
  }
}

function playerNameFor(bid, parent) {
  const ids = new Set([bid, parent].filter(Boolean));
  if (ids.has('com.apple.Music')) return 'Apple Music';
  if (Array.isArray(apps.list)) {
    const hit = apps.list.find((a) => ids.has(a.bid));
    if (hit && hit.name) return hit.name;
  }
  const raw = parent || bid || '';
  if (!raw) return '系统播放器';
  return raw.split('.').pop().replace(/^./, (c) => c.toUpperCase());
}

function mraReady() {
  try {
    return fs.existsSync(MRA_SCRIPT) && fs.existsSync(path.join(MRA_FWK, 'MediaRemoteAdapter'));
  } catch { return false; }
}

async function mraExec(args, timeout = 2500) {
  if (!mraReady()) return null;
  return await runFileStatus(MRA_PERL, [MRA_SCRIPT, MRA_FWK, ...args], timeout);
}

function mraParse(r) {
  if (!r) return null;
  if (!r.ok) {
    const err = String(r.stderr || '').trim().split('\n')[0].slice(0, 160);
    if (err && err !== mraWarned) {
      mraWarned = err;
      console.log('[media] MediaRemote 适配器：' + err);
    }
    return null;
  }
  const raw = String(r.stdout || '').trim();
  if (!raw) return null;
  let j;
  try { j = JSON.parse(raw); } catch { return null; }
  if (Array.isArray(j)) return j.find((x) => x && x.title) || j[0] || null;
  return j && typeof j === 'object' ? j : null;
}

async function mraGet(artwork = false, bundleId = '') {
  const args = ['get', '--now'];
  if (!artwork) args.push('--no-artwork');
  if (bundleId) args.push('--bundle-id=' + bundleId);
  return mraParse(await mraExec(args, artwork ? 4500 : 2500));
}

async function mraCommand(cmd) {
  if (cmd === 'restart') {
    const r = await mraExec(['seek', '0'], 3000);
    return !!(r && r.ok);
  }
  const id = { play: 0, pause: 1, toggle: 2, playpause: 2, next: 4, prev: 5 }[cmd];
  if (id === undefined) return false;
  const r = await mraExec(['send', String(id)], 3000);
  return !!(r && r.ok);
}

async function mraArtHash(d) {
  if (!d || !d.artworkData) return '';
  let buf;
  try { buf = Buffer.from(String(d.artworkData), 'base64'); } catch { return ''; }
  if (!buf || buf.length < 64 || !sniffImage(buf)) return '';
  try { fs.mkdirSync(ART_DIR, { recursive: true }); } catch { /* ignore */ }
  const hash = fnv(buf.subarray(0, Math.min(buf.length, 16384)).toString('base64') + '|' + buf.length);
  const file = path.join(ART_DIR, hash + '.img');
  try { if (!fs.existsSync(file)) fs.writeFileSync(file, buf); } catch { return ''; }
  return hash;
}

async function sampleMra(startedAt) {
  const d = await mraGet(false);
  if (!d || !String(d.title || '').trim()) return false;
  if (startedAt < lastCmdAt) return true; // 指令之前发起的旧采样，直接丢弃
  const title = String(d.title || '').trim();
  const artist = String(d.artist || '');
  const album = String(d.album || '');
  const bundle = String(d.bundleIdentifier || '');
  const parent = String(d.parentApplicationBundleIdentifier || '');
  const isMusic = bundle === 'com.apple.Music' || parent === 'com.apple.Music';
  const pname = playerNameFor(bundle, parent);
  const key = ['mra', parent || bundle, title, artist, album].join('|');
  const dur = Number(d.duration) || 0;
  const pos = Number(d.elapsedTimeNow ?? d.elapsedTime ?? 0) || 0;
  const rate = Number(d.playbackRate) || 0;
  // 少数播放器在暂停后仍把系统播放态报为 playing，但会把 playbackRate 归零。
  const playing = !!d.playing && !(rate === 0 && Object.prototype.hasOwnProperty.call(d, 'playbackRate'));
  let newTrack = false;

  if (key !== mediaKey) {
    mediaKey = key;
    mediaRev += 1;
    newTrack = true;
    mraArtKey = ''; mraArtTries = 0; mraArtNextAt = 0;
    artHashDone = ''; artDataUri = ''; artBlurUri = '';
    lyricsCache.key = key; lyricsCache.text = ''; lyricsCache.lines = []; lyricsCache.kind = 'none';
  }

  // 封面只在换歌时取一次（带 artwork 的调用会多传几百 KB）；失败最多重试两次。
  if (mraArtKey !== key && mraArtTries < 2 && Date.now() >= mraArtNextAt) {
    const rich = await mraGet(true, parent || bundle);
    const hash = await mraArtHash(rich);
    if (hash) {
      await artToDataUri(hash);
      if (artHashDone === hash) {
        mraArtKey = key;
        mraArtTries = 0;
        mediaRev += 1;
      } else {
        mraArtTries += 1;
        mraArtNextAt = Date.now() + 8000;
      }
    } else {
      mraArtTries += 1;
      mraArtNextAt = Date.now() + 8000;
      if (!artHashDone) { artDataUri = ''; artBlurUri = ''; }
    }
  }

  state.media = {
    playing, title, artist, album, dur, pos,
    rate: playing ? (rate || 1) : rate,
    rev: mediaRev,
    ts: Date.now(),
    src: isMusic ? 'music' : 'mediaremote',
    pname,
    bid: bundle,
    parentBid: parent,
  };
  if (!isMusic) observedTrack(d);
  if (newTrack) setTimeout(() => { prefetchCovers().catch(() => {}); }, 1200);
  return true;
}

async function sampleMedia() {
  const startedAt = Date.now();
  // 1) 通用系统 Now Playing 通道：任何向 macOS 上报 Now Playing 的播放器都可读。
  if (mraReady() && await sampleMra(startedAt)) return;

  // 2) Apple Music 兼容回退：适配器不可用或读不到时仍走 AppleScript。
  const musicPid = (await run('pgrep -x Music')).trim();
  if (!musicPid && musicDbg !== 'nopid') { musicDbg = 'nopid'; console.log('[music] pgrep 找不到 Music 进程'); }
  if (musicPid) {
    const rawMusic = String(await runFile(OSA, [MUSIC_SCRIPT], 4000) || '');
    const t = rawMusic.trim();
    if (!t && musicDbg !== 'empty') { musicDbg = 'empty'; console.log('[music] AppleScript 返回空（脚本 ' + MUSIC_SCRIPT + '）'); }
    if (t && musicDbg !== 'ok') { musicDbg = 'ok'; console.log('[music] AppleScript 通道正常：' + t.split('\x1e')[0]); }
    if (t && t !== 'stopped') {
      if (startedAt < lastCmdAt) return;
      const p = t.split('\x1e');
      const st = (p[0] || '').trim();
      const title = (p[1] || '').trim();
      const artist = (p[2] || '').trim();
      const album = (p[3] || '').trim();
      const dur = Number(p[4]) || 0;
      const pos = Number(p[5]) || 0;
      const file = (p[6] || '').trim();
      const key = ['music', title, artist, album].join('|');
      if (key !== mediaKey) {
        mediaKey = key;
        artBlurUri = ''; artDataUri = ''; artHashDone = '';
        lyricsCache.key = key; lyricsCache.text = ''; lyricsCache.lines = []; lyricsCache.kind = 'none';
        if (file) await artFromTrack(key, file);
        else await artFromAppleScript(key);
        mediaRev += 1;
        setTimeout(() => { prefetchCovers().catch(() => {}); }, 1200);
      }
      const playing = /playing/i.test(st);
      state.media = {
        playing,
        title, artist, album, dur, pos,
        rate: playing ? 1 : 0,
        rev: mediaRev,
        ts: Date.now(),
        src: 'music',
        pname: 'Apple Music',
        bid: 'com.apple.Music',
      };
      return;
    }
  }

  // 3) 旧 nowplaying 二进制回退（老系统 / 适配器不可用时）。
  const raw = await runFile(NP, ['info', ART_DIR]);
  if (raw) {
    let d;
    try { d = JSON.parse(raw); } catch { d = null; }
    if (d && d.ok && d.title) {
      if (startedAt < lastCmdAt) return;
      const title = String(d.title || '');
      const artist = String(d.artist || '');
      const album = String(d.album || '');
      const key = ['nowplaying', d.bundleId || d.appName || '', title, artist, album].join('|');
      if (key !== mediaKey) {
        mediaKey = key;
        artBlurUri = ''; artDataUri = ''; artHashDone = '';
        lyricsCache.key = key; lyricsCache.text = ''; lyricsCache.lines = []; lyricsCache.kind = 'none';
        await artToDataUri(d.art || '');
        mediaRev += 1;
      } else if (d.art && d.art !== artHashDone) {
        await artToDataUri(d.art);
        mediaRev += 1;
      }
      const isMusic = d.bundleId === 'com.apple.Music';
      let pn = playerNameFor(d.bundleId || '', '');
      if (d.appName) pn = d.appName;
      state.media = {
        playing: !!d.playing,
        title, artist, album,
        dur: d.duration || 0,
        pos: d.elapsed || 0,
        rate: d.rate || 0,
        rev: mediaRev,
        ts: Date.now(),
        src: isMusic ? 'music' : 'mediaremote',
        pname: pn,
      };
      if (!isMusic) observedTrack({
        uniqueIdentifier: d.uniqueId,
        totalQueueCount: d.queueCount || 0,
        queueIndex: d.queueIndex || 0,
      });
      return;
    }
  }
  if (startedAt < lastCmdAt) return;
  clearMediaState();
}

async function sampleChip() {
  const out = await run('sysctl -n machdep.cpu.brand_string');
  if (out.trim()) state.chip = out.trim();
}

async function sampleOs() {
  const out = await run('sw_vers -productVersion');
  if (out.trim()) state.osver = out.trim();
}

/* ---------- Mac 型号 / 局域网 IP（异步探测 + 缓存，不阻塞请求） ---------- */
function parseHardware(out) {
  const pick = (label) => {
    const m = String(out || '').match(new RegExp('^\\s*' + label + ':\\s*(.+)$', 'm'));
    return m ? m[1].trim() : '';
  };
  return { id: pick('Model Identifier'), name: pick('Model Name') };
}

async function detectMacModel() {
  try {
    const out = await run('system_profiler SPHardwareDataType 2>/dev/null', 10000);
    const p = parseHardware(out);
    let id = p.id;
    if (!id) id = (await run('sysctl -n hw.model 2>/dev/null', 3000)).trim();
    if (id) {
      state.macModel = id;
      state.macModelName = p.name || '';
      console.log('[desk-panel] Mac 型号：' + (p.name ? p.name + ' / ' : '') + id);
    }
  } catch (e) { /* 保留空字符串，页面自行隐藏 */ }
}

function isIPv4(s) {
  return /^(25[0-5]|2[0-4]\d|1?\d?\d)(\.(25[0-5]|2[0-4]\d|1?\d?\d)){3}$/.test(String(s || '').trim());
}

let lanIpDetecting = false;
async function detectLanIp() {
  if (lanIpDetecting) return;
  lanIpDetecting = true;
  try {
    let ip = '';
    for (const iface of ['en0', 'en1']) {
      const v = (await run('/usr/sbin/ipconfig getifaddr ' + iface + ' 2>/dev/null', 2500)).trim();
      if (isIPv4(v)) { ip = v; break; }
    }
    if (!ip) {
      // Wi-Fi 关掉 / 用有线 / 默认路由走别的网卡时，跟随默认路由的接口
      const route = await run('/sbin/route -n get default 2>/dev/null', 2500);
      const m = route.match(/^\s*interface:\s*(\S+)/m);
      if (m && /^en\d+$/.test(m[1]) && m[1] !== 'en0' && m[1] !== 'en1') {
        const v = (await run('/usr/sbin/ipconfig getifaddr ' + m[1] + ' 2>/dev/null', 2500)).trim();
        if (isIPv4(v)) ip = v;
      }
    }
    const next = ip || null;
    if (next !== state.lanIp) {
      state.lanIp = next;
      console.log('[desk-panel] 局域网 IP：' + (next || '未检测到'));
    }
  } catch (e) {
    state.lanIp = state.lanIp || null;
  } finally {
    lanIpDetecting = false;
  }
}

/* ---------- 手机设备登记（USB 同步桥或 LAN 手机 POST /api/device 都会写这里） ---------- */
function cleanDeviceText(v, max) {
  return String(v == null ? '' : v).replace(/[\u0000-\u001f\u007f]/g, '').trim().slice(0, max);
}
function registerDevice(obj) {
  const prev = state.phone || {};
  const model = cleanDeviceText(obj.model, 80);
  const identifier = cleanDeviceText(obj.identifier, 80);
  const name = cleanDeviceText(obj.name, 120);
  const os = cleanDeviceText(obj.os, 60);
  if (!model && !identifier) return null;
  state.phone = {
    model: model || prev.model || '',
    identifier: identifier || prev.identifier || '',
    name: name || prev.name || '',
    os: os || prev.os || '',
    at: Date.now(),
  };
  return state.phone;
}

/* ============================================================
   播放列表缓存（对应需求 3）
   ------------------------------------------------------------
   AppleScript 是这台机器上唯一能读到 Music 曲库的通道；
   "user playlist" 的每首曲目都能拿到 persistent ID，用它做键，
   同名/重名曲目不会串。整表批量取比逐首快两个数量级：
   153 首 0.24 秒（实测）。
   ============================================================ */
const PL_META_SCRIPT = path.join(os.tmpdir(), 'deskpanel-pl-meta.applescript');
const PL_LIST_SCRIPT = path.join(os.tmpdir(), 'deskpanel-pl-list.applescript');

const PL_META_AS = [
  'on run',
  '  set D1 to (ASCII character 30)',
  '  set D2 to (ASCII character 29)',
  '  set out to ""',
  '  tell application "Music"',
  '    repeat with p in user playlists',
  '      set out to out & (name of p) & D1 & ((count of tracks of p) as integer) & D2',
  '    end repeat',
  '  end tell',
  '  return out',
  'end run',
].join('\n');

const PL_LIST_AS = [
  'on run argv',
  '  set D1 to (ASCII character 30)',
  '  set D2 to (ASCII character 29)',
  '  set plName to item 1 of argv',
  '  tell application "Music"',
  '    try',
  '      set pl to user playlist plName',
  '    on error',
  '      return "ERR"',
  '    end try',
  '    set ns to name of every track of pl',
  '    if (count of ns) is 0 then return ""',
  '    set ars to artist of every track of pl',
  '    set als to album of every track of pl',
  '    set ds to duration of every track of pl',
  '    set ps to persistent ID of every track of pl',
  '    set out to ""',
  '    repeat with i from 1 to (count of ns)',
  '      set out to out & (item i of ns) & D1 & (item i of ars) & D1 & (item i of als) & D1 & ((item i of ds) as integer) & D1 & (item i of ps) & D2',
  '    end repeat',
  '    return out',
  '  end tell',
  'end run',
].join('\n');

// 当前正在播放的列表（Apple Music 的「当前列表」才是上一首/下一首的真实顺序）
const PL_CUR_SCRIPT = path.join(os.tmpdir(), 'deskpanel-pl-cur.applescript');
const PL_CUR_AS = [
  'on run',
  '  set D1 to (ASCII character 30)',
  '  tell application "Music"',
  '    try',
  '      set cp to current playlist',
  '      set nm to name of cp',
  '      set idx to index of current track',
  '      set cnt to count of tracks of cp',
  '      set sh to (shuffle enabled) as boolean',
  '      set rp to (song repeat) as text',
  '      return nm & D1 & (idx as integer) & D1 & (cnt as integer) & D1 & sh & D1 & rp',
  '    on error errm',
  '      return "ERR" & D1 & errm',
  '    end try',
  '  end tell',
  'end run',
].join('\n');

fs.writeFileSync(PL_META_SCRIPT, PL_META_AS);
fs.writeFileSync(PL_LIST_SCRIPT, PL_LIST_AS);
fs.writeFileSync(PL_CUR_SCRIPT, PL_CUR_AS);

async function plCurrent() {
  try {
    const raw = String(await runFile(OSA, [PL_CUR_SCRIPT], 4000) || '').trim();
    const p = raw.split('\x1e');
    if (!p[0] || p[0] === 'ERR') return null;
    return {
      name: p[0].trim(),
      index: Number(p[1]) || 0,
      count: Number(p[2]) || 0,
      shuffle: p[3] === 'true',
      repeat: (p[4] || 'off').trim(),
    };
  } catch (e) {
    return null;
  }
}

// 按 persistent ID 抽某一首的封面（预缓存上下首，切歌时封面能立刻出来）
const PL_ART_SCRIPT = path.join(os.tmpdir(), 'deskpanel-pl-art.applescript');
const PL_ART_AS = [
  'on run argv',
  '  set plName to item 1 of argv',
  '  set pid to item 2 of argv',
  '  set outPath to item 3 of argv',
  '  tell application "Music"',
  '    set pl to user playlist plName',
  '    try',
  '      set t to (first track of pl whose persistent ID is pid)',
  '    on error',
  '      return "NOTRACK"',
  '    end try',
  '    if (count of artworks of t) is 0 then return "NOART"',
  '    set d to data of artwork 1 of t',
  '  end tell',
  '  set f to open for access (POSIX file outPath) with write permission',
  '  set eof f to 0',
  '  write d to f',
  '  close access f',
  '  return "OK"',
  'end run',
].join('\n');
fs.writeFileSync(PL_ART_SCRIPT, PL_ART_AS);

const coverCache = { rev: 0, map: {} };
const coverPending = new Set();
let coverPrefetching = false;
let coverBatch = false;      // 批量预取时只在最后 bump 一次 rev，避免频繁推整包
let coverBatchDirty = false;

async function coverForPid(plName, pid) {
  if (!plName || !pid) return false;
  if (coverCache.map[pid]) return true;
  if (coverPending.has(pid)) return false;
  coverPending.add(pid);
  try {
    try { fs.mkdirSync(ART_DIR, { recursive: true }); } catch { /* ignore */ }
    const full = path.join(ART_DIR, 'pc-' + pid + '.bin');
    const small = path.join(ART_DIR, 'pc-' + pid + '.jpg');
    try { fs.unlinkSync(full); } catch { /* ignore */ }
    const out = String(await runFile(OSA, [PL_ART_SCRIPT, plName, pid, full], 9000) || '').trim();
    if (out !== 'OK' || !fs.existsSync(full)) return false;
    await runFile(SIPS, ['-Z', '600', '-s', 'format', 'jpeg', '-s', 'formatOptions', '70', full, '--out', small], 8000);
    const buf = fs.readFileSync(fs.existsSync(small) ? small : full);
    if (!buf || buf.length < 200) return false;
    coverCache.map[pid] = 'data:image/jpeg;base64,' + buf.toString('base64');
    const keys = Object.keys(coverCache.map);
    // 只留最近 12 首，避免 covers.json 越来越大
    while (keys.length > 8) delete coverCache.map[keys.shift()];
    if (coverBatch) coverBatchDirty = true;
    else coverCache.rev += 1;
    console.log('[cover] 已缓存封面 ' + Math.round(buf.length / 1024) + 'KB（pid ' + pid.slice(0, 8) + '）');
    return true;
  } catch (e) {
    return false;
  } finally {
    coverPending.delete(pid);
  }
}

async function prefetchCovers() {
  if (coverPrefetching) return;
  if (!playlist.name || !playlist.tracks.length) return;
  coverPrefetching = true;
  coverBatch = true;
  coverBatchDirty = false;
  try {
    // 当前曲优先，再取上下首；单首失败不打断整批
    const cur = playlist.cur?.index ?? 0;
    const idxs = [cur, cur + 1, cur - 1, cur + 2, cur - 2]
      .filter((i, k, arr) => i >= 0 && i < playlist.tracks.length && arr.indexOf(i) === k);
    for (const i of idxs) {
      if (coverCache.map[playlist.tracks[i].pid]) continue;
      try { await coverForPid(playlist.name, playlist.tracks[i].pid); } catch (e) { /* 下一首 */ }
    }
  } finally {
    coverBatch = false;
    if (coverBatchDirty) coverCache.rev += 1;
    coverPrefetching = false;
  }
}

const AUTO_PLAYLISTS = ['喜爱歌曲', '音乐视频', '最近添加', '已下载', '已喜爱'];
const playlist = { rev: 0, name: '', tracks: [], cur: null, shuffle: false, repeat: 'off', at: 0 };
let plSig = '';
let plTarget = '';
let plNames = [];
let plScanning = false;

// 除 Apple Music 外，系统不公开其他播放器的私有播放队列。
// 对这类播放器保留当前会话里观察到的曲目顺序，作为「播放列表」的降级数据。
const observedPlaylist = { rev: 0, name: '', tracks: [], cur: null, shuffle: false, repeat: 'off', at: 0 };
let observedOwner = '';
let plOutRev = 0;
let plOutSig = null;

function observedTrack(raw) {
  const md = state.media;
  if (!md || !md.title) return;
  const owner = [md.parentBid || md.bid || '', md.pname || ''].join('|');
  const pid = String(raw.uniqueIdentifier || raw.contentItemIdentifier
    || fnv([md.title, md.artist, md.album].join('|')));
  const track = {
    pid,
    name: md.title || '',
    artist: md.artist || '',
    album: md.album || '',
    dur: Number(md.dur) || 0,
  };
  if (owner !== observedOwner) {
    observedOwner = owner;
    observedPlaylist.tracks = [];
    observedPlaylist.rev += 1;
  }
  let idx = observedPlaylist.tracks.findIndex((t) => t.pid === pid);
  if (idx < 0) {
    // 部分播放器暂停/继续时会给同一首歌换一个新的内容标识，按元数据复用旧记录。
    idx = observedPlaylist.tracks.findIndex((t) =>
      t.name === track.name && (t.artist || '') === track.artist && (t.album || '') === track.album);
  }
  if (idx < 0) {
    observedPlaylist.tracks.push(track);
    if (observedPlaylist.tracks.length > 100) observedPlaylist.tracks.shift();
    idx = observedPlaylist.tracks.length - 1;
  } else {
    observedPlaylist.tracks[idx] = track;
  }
  observedPlaylist.name = (md.pname ? md.pname + ' · ' : '') + '播放记录';
  observedPlaylist.cur = { pid, index: idx };
  observedPlaylist.at = Date.now();
  observedPlaylist.rev += 1;
}

function playlistPayload() {
  const md = state.media;
  let view = null;
  if (md && md.title) {
    if (md.src === 'music') view = playlist.tracks.length ? playlist : null;
    else if (observedPlaylist.tracks.length) view = observedPlaylist;
  }
  if (!view) view = { name: '', tracks: [], cur: null, shuffle: false, repeat: 'off', at: 0 };
  const sig = [
    view.name || '',
    view.cur && view.cur.index !== undefined ? view.cur.index : -1,
    view.shuffle ? 1 : 0,
    view.repeat || 'off',
    (view.tracks || []).map((t) => [t.pid, t.name, t.artist || ''].join('\x1f')).join('\x1e'),
  ].join('|');
  if (sig !== plOutSig) {
    plOutSig = sig;
    plOutRev += 1;
  }
  return {
    rev: plOutRev,
    list: view.name || '',
    at: view.at || 0,
    cur: view.cur,
    shuffle: !!view.shuffle,
    repeat: view.repeat || 'off',
    tracks: view.tracks || [],
  };
}

const normKey = (s) => String(s || '').toLowerCase()
  .replace(/[\s\u3000]+/g, '')
  .replace(/[（）()\[\]【】「」『』《》<>·・.。,，!！?？'"“”‘’\-—_~～:：;；\/\\|]/g, '');
const fnv = (str) => {
  let h = 0xcbf29ce484222325n;
  for (let i = 0; i < str.length; i++) { h ^= BigInt(str.charCodeAt(i)); h = (h * 0x100000001b3n) & 0xffffffffffffffffn; }
  return h.toString(16);
};

async function plMeta() {
  const raw = await runFile(OSA, [PL_META_SCRIPT], 6000);
  if (!raw) return [];
  return raw.split('\x1d').map((x) => x.trim()).filter(Boolean).map((x) => {
    const p = x.split('\x1e');
    return { name: (p[0] || '').trim(), count: Number(p[1]) || 0 };
  }).filter((x) => x.name);
}

function pickTarget(meta) {
  const names = meta.map((x) => x.name);
  const byName = Object.fromEntries(meta.map((x) => [x.name, x.count]));
  // 1) 新出现的播放列表优先（用户说「电脑新建一个播放列表」→ 自动切过去抓）
  const fresh = names.filter((n) => !plNames.includes(n) && !AUTO_PLAYLISTS.includes(n) && byName[n] > 0);
  plNames = names;
  // 2) 原目标还在就保持不变
  if (!fresh.length && plTarget && byName[plTarget] > 0) return plTarget;
  // 3) 退回到第一个有曲目的用户列表
  const cands = names.filter((n) => byName[n] > 0 && !AUTO_PLAYLISTS.includes(n));
  return (fresh[0] || cands[0] || names.find((n) => byName[n] > 0) || '');
}

async function scanPlaylists(force) {
  if (plScanning) return;
  plScanning = true;
  try {
    const musicPid = (await run('pgrep -x Music')).trim();
    if (!musicPid) return;
    const meta = await plMeta();
    if (!meta.length) return;
    // 先问 Music 当前在放哪个列表；拿不到才退回「新列表/原目标」的启发式
    const st = await plCurrent();
    const target = (st && st.name) ? st.name : pickTarget(meta);
    if (!target) return;
    const raw = await runFile(OSA, [PL_LIST_SCRIPT, target], 12000);
    if (!raw || raw.trim() === 'ERR') return;
    const tracks = raw.split('\x1d').map((x) => x.trim()).filter(Boolean).map((x) => {
      const p = x.split('\x1e');
      return {
        pid: (p[4] || '').trim(),
        name: (p[0] || '').trim(),
        artist: (p[1] || '').trim(),
        album: (p[2] || '').trim(),
        dur: Number(p[3]) || 0,
      };
    }).filter((t) => t.pid && t.name);
    if (!tracks.length) return;
    // 当前曲目 → 列表里的位置（供手机端做「上一首/下一首」的模拟）
    let cur = null;
    if (st && st.name === target && st.index >= 1 && tracks[st.index - 1]) {
      cur = { pid: tracks[st.index - 1].pid, index: st.index - 1 };
    } else {
      const md = state.media;
      if (md && md.title) {
        const i = tracks.findIndex((t) => normKey(t.name) === normKey(md.title) && normKey(t.artist) === normKey(md.artist));
        if (i >= 0) cur = { pid: tracks[i].pid, index: i };
      }
    }
    playlist.shuffle = !!(st && st.shuffle);
    playlist.repeat = (st && st.repeat) || 'off';
    const sig = target + '|' + tracks.length + '|' + tracks.slice(0, 30).map((t) => t.pid).join(',')
      + '|' + tracks.slice(-10).map((t) => t.pid).join(',') + '|' + fnv(tracks.map((t) => t.pid).join('.'))
      + '|' + (st ? st.shuffle : '') + '|' + (st ? st.repeat : '');
    if (force || sig !== plSig) {
      plSig = sig;
      plTarget = target;
      playlist.name = target;
      playlist.tracks = tracks;
      playlist.rev += 1;
      playlist.at = Date.now();
      console.log('[playlist] ' + target + ' · ' + tracks.length + ' 首（rev ' + playlist.rev + '）');
    }
    playlist.cur = cur;
    setTimeout(() => { prefetchCovers().catch(() => {}); }, 800);
  } catch (e) {
    /* 忽略单次失败 */
  } finally {
    plScanning = false;
  }
}

/* ============================================================
   系统控制（对应需求 4）
   ============================================================ */
const BRIGHT = path.join(__dirname, 'tools', 'brightness');
const CTRL = { volume: 38, muted: false, brightness: null, ok: true };
const CONTROLS = [
  { id: 'volume', type: 'slider', label: '音量', min: 0, max: 100, step: 1, unit: '%', group: '声音' },
  { id: 'brightness', type: 'slider', label: '屏幕亮度', min: 0, max: 100, step: 1, unit: '%', group: '屏幕' },
  { id: 'mute', type: 'toggle', label: '静音', group: '声音' },
];
// 用启动时间做初值，保证服务重启后控制版本号仍高于手机缓存的旧版本
let ctrlRev = Date.now();
function setCtrl(key, val) {
  if (CTRL[key] !== val) { CTRL[key] = val; ctrlRev += 1; }
}

async function readVolume() {
  const out = await runFile(OSA, ['-e', 'get volume settings'], 3000);
  const v = /output volume:(\d+)/.exec(out);
  const m = /output muted:(true|false)/.exec(out);
  if (v) setCtrl('volume', Number(v[1]));
  if (m) setCtrl('muted', m[1] === 'true');
}
async function readBrightness() {
  const out = await runFile(BRIGHT, ['get'], 2500);
  const v = parseFloat(String(out).trim());
  if (!Number.isNaN(v) && v >= 0 && v <= 1) { setCtrl('brightness', Math.round(v * 100)); return true; }
  return false;
}

// 常驻原生 helper：音量 / 静音 / 亮度都走 CoreAudio + DisplayServices，
// 避免每次调节都启动一次 osascript 或命令行进程（那一步就要 50–200ms）。
const MEDIACTL = path.join(__dirname, 'tools', 'mediactl');
let ctlHelper = null;
let ctlHelperSeq = 0;
let ctlHelperWaiters = new Map();
let ctlHelperStarting = false;
let ctlHelperDisabled = false;
let ctlHelperLogSaid = false;
function syncCTL(obj) {
  if (!obj) return;
  if (typeof obj.volume === 'number') setCtrl('volume', Math.round(obj.volume));
  if (typeof obj.muted === 'boolean') setCtrl('muted', obj.muted);
  if (typeof obj.brightness === 'number') setCtrl('brightness', Math.round(obj.brightness));
}
function startCtlHelper() {
  if (ctlHelper || ctlHelperStarting || ctlHelperDisabled) return;
  if (!fs.existsSync(MEDIACTL)) return;
  ctlHelperStarting = true;
  let p;
  try {
    p = spawn(MEDIACTL, [], { stdio: ['pipe', 'pipe', 'ignore'], env: { ...process.env, LANG: 'C' } });
  } catch (e) {
    ctlHelperStarting = false;
    ctlHelperDisabled = true;
    return;
  }
  ctlHelper = p;
  if (!ctlHelperLogSaid) { ctlHelperLogSaid = true; console.log('[ctl] 原生控制通道已启用（CoreAudio / DisplayServices）'); }
  let buf = '';
  let alive = true;
  p.stdout.setEncoding('utf8');
  p.stdout.on('data', (chunk) => {
    buf += chunk;
    let i;
    while ((i = buf.indexOf('\n')) >= 0) {
      const line = buf.slice(0, i);
      buf = buf.slice(i + 1);
      let obj;
      try { obj = JSON.parse(line); } catch { continue; }
      const id = Number(obj.id || 0);
      if (id && ctlHelperWaiters.has(id)) {
        const w = ctlHelperWaiters.get(id);
        ctlHelperWaiters.delete(id);
        clearTimeout(w.timer);
        w.resolve(obj);
      }
      syncCTL(obj);
    }
  });
  const fail = () => {
    if (!alive) return;
    alive = false;
    if (ctlHelper === p) ctlHelper = null;
    ctlHelperStarting = false;
    for (const [, w] of ctlHelperWaiters) { clearTimeout(w.timer); w.resolve(null); }
    ctlHelperWaiters.clear();
    if (!ctlHelperDisabled) setTimeout(startCtlHelper, 1000).unref?.();
  };
  p.on('error', fail);
  p.on('exit', fail);
  ctlHelperStarting = false;
  ctlCall('GET').then(syncCTL).catch(() => {});
}
function ctlCall(cmd, timeout = 1000) {
  startCtlHelper();
  if (!ctlHelper || !ctlHelper.stdin || !ctlHelper.stdin.writable) return Promise.resolve(null);
  const id = ++ctlHelperSeq;
  return new Promise((resolve) => {
    const timer = setTimeout(() => {
      ctlHelperWaiters.delete(id);
      resolve(null);
    }, timeout);
    ctlHelperWaiters.set(id, { resolve, timer });
    try {
      ctlHelper.stdin.write(id + ' ' + cmd + '\n');
    } catch (e) {
      clearTimeout(timer);
      ctlHelperWaiters.delete(id);
      resolve(null);
    }
  });
}
// 串行 + 只保留最新值：拖动滑杆时 20 次/秒的请求不会堆成一串 osascript
const ctlPending = new Map();
let ctlRunning = false;
function queueControl(id, v) {
  let ent = ctlPending.get(id);
  if (!ent) { ent = { v, resolvers: [] }; ctlPending.set(id, ent); }
  else { ent.v = v; }
  let resolveFn;
  const promise = new Promise((resolve) => { resolveFn = resolve; });
  ent.resolvers.push(resolveFn);
  if (!ctlRunning) {
    ctlRunning = true;
    (async () => {
      while (ctlPending.size) {
        const [k, item] = ctlPending.entries().next().value;
        ctlPending.delete(k);
        try { await applyControl(k, item.v); } catch (e) { /* ignore */ }
        for (const r of item.resolvers) r(CTRL);
      }
      ctlRunning = false;
    })();
  }
  return promise;
}

async function applyControl(id, v) {
  if (id === 'volume') {
    const n = Math.max(0, Math.min(100, Math.round(Number(v))));
    if (ctlHelper) {
      const st = await ctlCall('VOL ' + n);
      if (st) { syncCTL(st); return true; }
    }
    await runFile(OSA, ['-e', 'set volume output volume ' + n], 3000);
    setCtrl('volume', n);
    return true;
  }
  if (id === 'mute') {
    const on = !!v;
    if (ctlHelper) {
      const st = await ctlCall('MUTE ' + (on ? 1 : 0));
      if (st) { syncCTL(st); return true; }
    }
    await runFile(OSA, ['-e', 'set volume output muted ' + (on ? 'true' : 'false')], 3000);
    setCtrl('muted', on);
    return true;
  }
  if (id === 'brightness') {
    const n = Math.max(0, Math.min(100, Math.round(Number(v))));
    if (ctlHelper) {
      const st = await ctlCall('BRIGHT ' + n);
      if (st) { syncCTL(st); return true; }
    }
    const out = await runFile(BRIGHT, ['set', String(n / 100)], 3000);
    if (/^ok/i.test(String(out).trim())) { setCtrl('brightness', n); return true; }
    return false;
  }
  return false;
}

/* ============================================================
   应用列表 + 图标（对应需求 6）
   ============================================================ */
// 只列用户自己装的应用（系统应用几十个，图标会把数据线通道撑爆）
// 例外：Apple Music 在 /System/Applications，做面板时常用，单独加进来
const APP_DIRS = ['/Applications', path.join(os.homedir(), 'Applications')];
const EXTRA_APPS = ['/System/Applications/Music.app'];
const APP_NAME_OVERRIDES = { 'com.apple.Music': 'Apple Music' };
const apps = { rev: 0, list: [], at: 0 };
const icons = { rev: 0, map: {}, at: 0 };
let appsScanning = false;
let iconsBuilding = false;

function readPlist(appPath, key) {
  try {
    const candidates = [
      path.join(appPath, 'Contents', 'Info.plist'),
      path.join(appPath, 'Info.plist'),
    ];
    const plist = candidates.find((p) => fs.existsSync(p)) || candidates[0];
    return execSync('/usr/libexec/PlistBuddy -c "Print :' + key + '" ' + JSON.stringify(plist),
      { encoding: 'utf8', timeout: 3000, stdio: ['ignore', 'pipe', 'ignore'] }).trim();
  } catch (e) { return ''; }
}

// PlayCover 包装应用顶层没有 Contents/Info.plist，真正的 app 在
// WrappedBundle 符号链接或 Wrapper/*.app 里；脚本包装应用则保留顶层。
function resolveAppBundle(appPath) {
  if (fs.existsSync(path.join(appPath, 'Contents', 'Info.plist'))) return appPath;
  try {
    const real = fs.realpathSync(path.join(appPath, 'WrappedBundle'));
    if (real.endsWith('.app')
      && (fs.existsSync(path.join(real, 'Contents', 'Info.plist')) || fs.existsSync(path.join(real, 'Info.plist')))) return real;
  } catch (e) { /* ignore */ }
  try {
    const wrapperDir = path.join(appPath, 'Wrapper');
    const nested = fs.readdirSync(wrapperDir).find((name) => name.endsWith('.app'));
    if (nested) return path.join(wrapperDir, nested);
  } catch (e) { /* ignore */ }
  return appPath;
}

async function scanApps() {
  if (appsScanning) return;
  appsScanning = true;
  try {
    const found = new Map();
    const addApp = (p) => {
      const bundlePath = resolveAppBundle(p);
      // 脚本包装 app 的 Info.plist 可能没有 CFBundleIdentifier：合成稳定 id，
      // 同时保留顶层 path 给 `open -a` 启动使用。
      const bid = readPlist(bundlePath, 'CFBundleIdentifier') || ('local.app.' + fnv(p));
      if (found.has(bid)) return;
      const disp = APP_NAME_OVERRIDES[bid]
        || readPlist(bundlePath, 'CFBundleDisplayName')
        || readPlist(p, 'CFBundleDisplayName')
        || readPlist(bundlePath, 'CFBundleName')
        || readPlist(p, 'CFBundleName')
        || path.basename(p, '.app');
      found.set(bid, { bid, name: disp, path: p, bundlePath });
    };
    for (const dir of APP_DIRS) {
      let ents = [];
      try { ents = fs.readdirSync(dir, { withFileTypes: true }); } catch (e) { continue; }
      for (const ent of ents) {
        if (!ent.name.endsWith('.app')) continue;
        addApp(path.join(dir, ent.name));
      }
    }
    for (const p of EXTRA_APPS) {
      if (fs.existsSync(p)) addApp(p);
    }
    const list = Array.from(found.values()).sort((a, b) => a.name.localeCompare(b.name, 'zh-Hans-CN'));
    const sig = fnv(list.map((x) => x.bid).join(','));
    if (sig !== apps.sig) {
      apps.sig = sig;
      apps.list = list;
      apps.rev += 1;
      apps.at = Date.now();
      console.log('[apps] 扫描到 ' + list.length + ' 个应用（rev ' + apps.rev + '）');
      setTimeout(() => buildIcons(), 500);
    }
  } finally { appsScanning = false; }
}

function icnsOf(appPath) {
  try {
    const res = path.join(appPath, 'Contents', 'Resources');
    const named = readPlist(appPath, 'CFBundleIconFile');
    if (named) {
      const f = named.endsWith('.icns') ? named : named + '.icns';
      for (const dir of [res, appPath]) {
        if (fs.existsSync(path.join(dir, f))) return path.join(dir, f);
      }
    }
    if (fs.existsSync(res)) {
      const files = fs.readdirSync(res).filter((f) => f.endsWith('.icns')).sort();
      if (files.length) return path.join(res, files[0]);
    }
    // PlayCover 包装的 iOS app 没有 Contents/Resources，图标是 bundle 根目录的 AppIcon*.png。
    const pngs = fs.readdirSync(appPath).filter((f) => /^AppIcon.*\.png$/i.test(f));
    const preferred = pngs.find((f) => f.includes('76x76')) || pngs.find((f) => f.includes('60x60')) || pngs[0];
    return preferred ? path.join(appPath, preferred) : '';
  } catch (e) { return ''; }
}

async function buildIcons() {
  if (iconsBuilding) return;
  iconsBuilding = true;
  try {
    const dir = path.join(os.tmpdir(), 'deskpanel-icons');
    fs.mkdirSync(dir, { recursive: true });
    let added = 0;
    for (const app of apps.list) {
      try {
        if (icons.map[app.bid]) continue;
        const src = icnsOf(app.bundlePath || app.path);
        if (!src) continue;
        const out = path.join(dir, app.bid + '-64.png');
        if (!fs.existsSync(out)) await runFile(SIPS, ['-s', 'format', 'png', '-Z', '64', src, '--out', out], 6000);
        if (!fs.existsSync(out)) continue;
        const buf = fs.readFileSync(out);
        if (!buf || buf.length < 200) continue;
        icons.map[app.bid] = 'data:image/png;base64,' + buf.toString('base64');
        added += 1;
        if (added % 8 === 0) await new Promise((r) => setTimeout(r, 40));
      } catch (e) { /* 单个应用失败不影响整体 */ }
    }
    if (added) { icons.rev += 1; icons.at = Date.now(); console.log('[apps] 图标已生成 ' + Object.keys(icons.map).length + ' 个（rev ' + icons.rev + '）'); }
  } finally { iconsBuilding = false; }
}

const server = http.createServer((req, res) => {
  const u = new URL(req.url, 'http://localhost');
  // 设置了 PANEL_TOKEN 后，除 /healthz 外所有请求（API、/cmd）都必须带令牌：
  //   ?token=xxx  或请求头  x-axiom-token: xxx
  if (TOKEN && u.pathname !== '/healthz') {
    const supplied = u.searchParams.get('token') || String(req.headers['x-axiom-token'] || '');
    if (supplied !== TOKEN) {
      res.writeHead(401, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
      return res.end(JSON.stringify({ ok: false, error: 'unauthorized', hint: '需要 ?token= 或 x-axiom-token 请求头' }));
    }
  }
  if (u.pathname === '/api/stats') {
    hits += 1;
    const body = JSON.stringify({
      now: Date.now(),
      hits,
      cpu: state.cpu,
      cpuHist: state.cpuHist,
      mem: state.mem,
      disk: state.disk,
      net: state.net,
      netHist: state.netHist,
      battery: state.battery,
      media: state.media,
      // 保留扁平字段兼容；rev/vals 供手机端去重与解码。
      ctl: { ...CTRL, rev: ctrlRev, vals: CTRL },
      chip: state.chip,
      osver: state.osver || '',
      uptime: os.uptime(),
      resign: (function () {
        try { return JSON.parse(fs.readFileSync('/tmp/deskpanel-resign-status.json', 'utf8')); }
        catch (e) { return null; }
      })(),
      load: os.loadavg(),
      host: os.hostname(),
      ip: '127.0.0.1',
      port: PORT,
      macModel: state.macModel || '',
      macModelName: state.macModelName || '',
      lanIp: state.lanIp || null,
      phone: state.phone || null,
    });
    res.writeHead(200, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
    return res.end(body);
  }
  if (u.pathname === '/api/processes') {
    getProcesses()
      .then((data) => {
        res.writeHead(200, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
        res.end(JSON.stringify(data));
      })
      .catch(() => {
        res.writeHead(500, { 'content-type': 'application/json; charset=utf-8' });
        res.end(JSON.stringify({ error: 'process sampling failed' }));
      });
    return;
  }
  if (u.pathname === '/api/media') {
    const body = JSON.stringify({
      rev: mediaRev,
      title: (state.media && state.media.title) || '',
      artist: (state.media && state.media.artist) || '',
      album: (state.media && state.media.album) || '',
      lyrics: lyricsCache.text || '',
      lines: lyricsCache.lines || [],
      kind: lyricsCache.kind || 'none',
      art: artDataUri || '',
      blur: artBlurUri || '',
      src: (state.media && state.media.src) || '',
      pname: (state.media && state.media.pname) || '',
    });
    res.writeHead(200, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
    return res.end(body);
  }
  if (u.pathname === '/api/playlist') {
    const body = JSON.stringify(playlistPayload());
    res.writeHead(200, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
    return res.end(body);
  }
  if (u.pathname === '/api/covers') {
    const body = JSON.stringify({ rev: coverCache.rev, covers: coverCache.map });
    res.writeHead(200, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
    return res.end(body);
  }
  if (u.pathname === '/api/controls') {
    const body = JSON.stringify({ rev: ctrlRev, items: CONTROLS, vals: CTRL, at: Date.now() });
    res.writeHead(200, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
    return res.end(body);
  }
  if (u.pathname === '/api/apps') {
    const body = JSON.stringify({
      rev: apps.rev,
      apps: apps.list.map((a) => ({ bid: a.bid, name: a.name })),
    });
    res.writeHead(200, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
    return res.end(body);
  }
  if (u.pathname === '/api/icons') {
    const body = JSON.stringify({ rev: icons.rev, icons: icons.map });
    res.writeHead(200, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
    return res.end(body);
  }
  if ((u.pathname === '/api/device' || u.pathname === '/device') && req.method === 'POST') {
    let body = '';
    req.on('data', (c) => { body += c; if (body.length > 16384) req.destroy(); });
    req.on('end', () => {
      let obj = {};
      try { obj = JSON.parse(body || '{}') || {}; } catch { /* ignore */ }
      const phone = registerDevice(obj);
      if (!phone) {
        res.writeHead(400, { 'content-type': 'application/json; charset=utf-8' });
        return res.end(JSON.stringify({ ok: false, error: 'model or identifier required' }));
      }
      console.log('[device] 已登记手机：' + (phone.model || '?') + (phone.identifier ? ' (' + phone.identifier + ')' : '') + (phone.name ? ' · ' + phone.name : ''));
      res.writeHead(200, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
      res.end(JSON.stringify({ ok: true, phone }));
    });
    return;
  }
  if (u.pathname === '/cmd' && req.method === 'POST') {
    let body = '';
    req.on('data', (c) => { body += c; if (body.length > 16384) req.destroy(); });
    req.on('end', async () => {
      let obj = {};
      try { obj = JSON.parse(body || '{}') || {}; } catch { /* ignore */ }
      const cmd = String(obj.cmd || '');

      // 系统控制页：{t:'ctl', id, v}
      if (obj.t === 'ctl' && obj.id) {
        if (process.env.CTL_LOG !== '0') console.log('[ctl] ' + Date.now() + ' ' + (req.socket.remoteAddress || '?') + ' ' + obj.id + '=' + obj.v);
        // 立即回 200，执行放到串行队列里；滑块不必等 osascript 启动
        const v = Number(obj.v);
        const done = queueControl(String(obj.id), v);
        if (obj.wait) {
          await done;
          const ok = String(obj.id) === 'brightness' ? CTRL.brightness !== null : true;
          res.writeHead(200, { 'content-type': 'application/json' });
          return res.end(JSON.stringify({ ok, id: obj.id, v: obj.v, vals: CTRL, rev: ctrlRev, items: CONTROLS }));
        }
        const ok = String(obj.id) === 'brightness' ? CTRL.brightness !== null : true;
        res.writeHead(200, { 'content-type': 'application/json' });
        return res.end(JSON.stringify({ ok, id: obj.id, v: obj.v, vals: CTRL, rev: ctrlRev }));
      }

      // 快捷启动：{t:'app', bid}
      if (obj.t === 'app' && obj.bid) {
        const list = apps.list.find((a) => a.bid === obj.bid);
        let ok = false;
        const openB = await runFile('/usr/bin/open', ['-b', String(obj.bid)], 6000);
        if (!openB) ok = true;
        if (!ok && list) {
          const openA = await runFile('/usr/bin/open', ['-a', list.path], 6000);
          ok = !openA;
        }
        console.log('[app] 启动 ' + obj.bid + ' → ' + (ok ? 'ok' : '失败'));
        res.writeHead(200, { 'content-type': 'application/json' });
        return res.end(JSON.stringify({ ok, bid: obj.bid }));
      }

      const allowed = ['play', 'pause', 'toggle', 'playpause', 'next', 'prev', 'restart', 'ping'];
      const ok = allowed.includes(cmd);
      if (ok && cmd === 'ping') {
        // 链路探针：不碰播放，只用来测「手机点击 → Mac 执行」的往返延迟
        res.writeHead(200, { 'content-type': 'application/json' });
        res.end(JSON.stringify({ ok: true, cmd, at: Date.now() }));
        return;
      }
      if (ok) {
        let sent = false;
        if (mraReady()) sent = await mraCommand(cmd);
        if (!sent) {
          const musicOn = (await run('pgrep -x Music')).trim();
          const AS = { play: 'play', pause: 'pause', toggle: 'playpause', playpause: 'playpause', next: 'next track', prev: 'previous track', restart: 'set player position to 0' };
          if (musicOn) await runFile(OSA, ['-e', 'tell application "Music" to ' + AS[cmd]], 4000);
          else await runFile(NP, ['cmd', cmd]);
        }
        // 乐观更新：下一次推给手机的数据立刻带上新的播放状态，手机端不用等系统回读
        lastCmdAt = Date.now();
        if (state.media) {
          if (cmd === 'play') state.media.playing = true;
          else if (cmd === 'pause') state.media.playing = false;
          else if (cmd === 'toggle' || cmd === 'playpause') state.media.playing = !state.media.playing;
          else if (cmd === 'restart') state.media.pos = 0;
          mediaRev += 1;
          state.media.rev = mediaRev;
          state.media.ts = Date.now();
        }
      }
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ ok, cmd }));
    });
    return;
  }
  if (u.pathname === '/healthz') {
    res.writeHead(200, { 'content-type': 'text/plain' });
    return res.end('ok');
  }
  res.writeHead(404, { 'content-type': 'text/plain' });
  res.end('not found');
});

sampleCpu(); sampleMem(); sampleDisk(); sampleNet(); sampleBatt(); sampleChip(); sampleOs(); sampleMedia();
scanApps(); scanPlaylists();
if (fs.existsSync(MEDIACTL)) {
  startCtlHelper();
  setInterval(() => { ctlCall('GET').then(syncCTL).catch(() => {}); }, 120);
} else {
  readVolume(); readBrightness();
  setInterval(readVolume, 1000);
  setInterval(readBrightness, 1200);
}
detectMacModel(); detectLanIp();
setTimeout(() => buildIcons(), 5000);
// 采样频率：CPU 靠 os.cpus() 差分（不 spawn 子进程），其余都是外部命令，能省就省
setInterval(sampleMedia, 2500);
setInterval(sampleCpu, 1000);
setInterval(sampleMem, 3000);
setInterval(sampleDisk, 30000);
setInterval(sampleNet, 1200);
setInterval(sampleBatt, 10000);
// 播放列表：15 秒一轮（AppleScript 整表约 1 秒）；应用列表 10 分钟一轮
setInterval(scanPlaylists, 15000);
setInterval(scanApps, 600000);
setInterval(() => buildIcons(), 600000);
setInterval(detectLanIp, 60000);

process.on('SIGTERM', () => { server.close(() => process.exit(0)); setTimeout(() => process.exit(0), 1000); });
process.on('SIGINT', () => process.exit(0));

server.listen(PORT, BIND, () => {
  console.log('[desk-panel] listening on http://' + BIND + ':' + PORT + (IS_LOOPBACK ? ' (仅本机)' : ' (局域网可访问)'));
  console.log('[desk-panel] host=' + os.hostname() + ' chip=' + state.chip + ' node=' + process.version);
  if (TOKEN) {
    console.log('[desk-panel] PANEL_TOKEN 已启用：除 /healthz 外所有请求都需 ?token= 或 x-axiom-token 请求头');
  } else if (!IS_LOOPBACK) {
    console.log('[desk-panel] ⚠️ 风险提示：PANEL_BIND=' + BIND + ' 且未设置 PANEL_TOKEN，同一局域网内任何设备都能读取数据并控制这台 Mac（音量/亮度/启动应用）。请设置 PANEL_TOKEN=你的令牌 后重启。');
  } else {
    console.log('[desk-panel] 未设置 PANEL_TOKEN：当前仅绑定本机所以不鉴权是安全的；如果把 PANEL_BIND 改为 0.0.0.0，请务必同时设置 PANEL_TOKEN，否则同网设备无需令牌即可访问。');
  }
  // 数据线同步桥跑在同一个进程里（原来它是第二个 node 进程，两个 LaunchAgent）
  // PANEL_NO_SYNC=1 仅供测试：跳过同步桥，避免 devicectl 操作用户真机。
  const noSync = process.env.PANEL_NO_SYNC === '1' || process.env.PANEL_USB_SYNC === '0';
  if (noSync) {
    console.log('[desk-panel] PANEL_NO_SYNC=1：数据线同步桥未启动（测试模式）');
  } else {
    startSync({ base: 'http://127.0.0.1:' + PORT, token: TOKEN });
  }
});
