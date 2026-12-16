// tools/make-web.mjs —— 把 iOS 版 panel.html 转成浏览器版 web/index.html
// 差别只有三处：数据入口（USB 注入 vs HTTP 轮询）、chip/页脚文案、地址行
import { readFile, writeFile } from "node:fs/promises";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const SRC = join(here, "..", "ios", "DeskPanel", "panel.html");
const OUT = join(here, "..", "web", "index.html");

let src = await readFile(SRC, "utf8");
const miss = [];

// 1) chip 文案
const chipHits = src.split("ok ? '数据线' : '未连接'").length - 1;
if (!chipHits) miss.push("chip"); else src = src.split("ok ? '数据线' : '未连接'").join("ok ? '局域网' : '未连接'");

// 2) 页脚
if (src.indexOf("USB 数据线 · 只读数据") < 0) miss.push("note");
else src = src.split("USB 数据线 · 只读数据").join("局域网直连 · 只读数据");

// 3) 地址行
const addrRe = /\$\('addr'\)\.textContent = 'USB · ' \+ String\(s\.host \|\| 'Mac'\)\.replace\(\/\\\.local\$\/, ''\);/;
if (!addrRe.test(src)) miss.push("addr");
else src = src.replace(addrRe, "$('addr').textContent = location.host;");

// 4) WKWebView 桥 → fetch('/cmd')
const sendRe = /  function send\(obj\)\{[\s\S]*?\n  \}\n/;
if (!sendRe.test(src)) miss.push("send");
else src = src.replace(sendRe, "  function send(obj){\n    fetch('/cmd', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(obj) }).catch(function(){});\n  }\n");

// 5) 末尾加轮询入口（保留全部渲染逻辑）
const marker = "  setOnline(false);\n})();";
if (src.indexOf(marker) < 0) miss.push("tail");
else {
  const boot = [
    "  var fails = 0, busy = false;",
    "  function poll(){",
    "    if (busy) return;",
    "    busy = true;",
    "    var ctl = window.AbortController ? new AbortController() : null;",
    "    var to = setTimeout(function(){ if (ctl) ctl.abort(); }, 4000);",
    "    fetch('/api/stats', { cache: 'no-store', signal: ctl ? ctl.signal : undefined })",
    "      .then(function(r){ if (!r.ok) throw new Error('http'); return r.json(); })",
    "      .then(function(d){ clearTimeout(to); fails = 0; window.__apply(d); })",
    "      .catch(function(){ clearTimeout(to); fails++; if (fails >= 2) window.__offline(); })",
    "      .then(function(){ busy = false; });",
    "  }",
    "  poll(); setInterval(poll, 1000);",
    "",
    "  function pollJson(url, ms, fn){",
    "    var rev = -1;",
    "    function once(){",
    "      fetch(url, { cache: 'no-store' }).then(function(r){ return r.json(); }).then(function(d){",
    "        if (!d) return;",
    "        if (d.rev === rev) return;",
    "        rev = d.rev;",
    "        fn(d);",
    "      }).catch(function(){});",
    "    }",
    "    once(); setInterval(once, ms);",
    "  }",
    "  pollJson('/api/media', 3000, function(m){ window.__media(m.title ? m : { playing: false, title: '', artist: '', dur: 0, pos: 0, art: '', lyrics: '' }); });",
    "  pollJson('/api/playlist', 15000, function(p){ window.__playlist(p); });",
    "  pollJson('/api/apps', 30000, function(a){ window.__apps(a); });",
    "  pollJson('/api/icons', 30000, function(i){ window.__icons(i); });",
    "  pollJson('/api/controls', 10000, function(c){ window.__controls(c); });",
    "",
    "  setOnline(false);",
    "})();",
  ].join("\n");
  src = src.replace(marker, boot);
}

if (miss.length) { console.error("未匹配：", miss.join(", ")); process.exit(1); }
await writeFile(OUT, src, "utf8");
console.log("已生成 web/index.html，" + src.length + " 字节");
