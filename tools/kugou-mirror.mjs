import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

/**
 * 把酷狗 App 容器里的两个文件镜像到 /tmp，供 LaunchAgent 下的面板服务读取。
 *
 * 背景：macOS TCC 会拦住 launchd 里的 node 读取 ~/Library/Containers/...，
 * 但在 DSH 会话里启动的这个进程有权限；它每秒检查一次，有变化就原子替换。
 */
const CONF = path.join(os.homedir(), 'Library', 'Containers', 'com.kugou.mac.Music', 'Data', 'kugou_workbuddy.json');
const COVER_DB = path.join(os.homedir(), 'Library', 'Containers', 'com.kugou.mac.Music', 'Data',
  'Library', 'Application Support', 'com.kugou.mac.Music', 'kg_cover.sqlite');
const OUT_CONF = '/tmp/deskpanel-kugou.json';
const OUT_DB = '/tmp/deskpanel-kugou-cover.sqlite';

function sig(file) {
  try {
    const s = fs.statSync(file);
    return s.ino + ':' + s.size + ':' + Math.round(s.mtimeMs);
  } catch (e) {
    return 'err:' + (e && e.code ? e.code : 'error');
  }
}

function atomicCopy(from, to) {
  const tmp = to + '.tmp-' + process.pid;
  fs.copyFileSync(from, tmp);
  fs.renameSync(tmp, to);
}

let lastConf = '';
let lastDb = '';
let errShown = '';

function tick() {
  const cs = sig(CONF);
  if (cs !== lastConf) {
    if (!cs.startsWith('err:')) {
      try {
        atomicCopy(CONF, OUT_CONF);
        lastConf = cs;
        errShown = '';
        console.log(new Date().toLocaleTimeString('zh-CN', { hour12: false }) + ' 已镜像酷狗 config');
      } catch (e) {
        if (errShown !== 'conf') { errShown = 'conf'; console.log('镜像 config 失败：' + e.message); }
      }
    } else if (errShown !== cs) {
      errShown = cs;
      console.log('读取酷狗 config 失败：' + cs);
    }
  }
  const ds = sig(COVER_DB);
  if (ds !== lastDb) {
    if (!ds.startsWith('err:')) {
      try {
        atomicCopy(COVER_DB, OUT_DB);
        lastDb = ds;
      } catch { /* 封面库不是关键路径，静默 */ }
    }
  }
}

tick();
setInterval(tick, 1000);
console.log('酷狗镜像已启动：' + OUT_CONF + ' / ' + OUT_DB);
