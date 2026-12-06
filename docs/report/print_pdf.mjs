// 用无头 Edge 的 CDP 接口把 HTML 打成 PDF。
// 相比命令行 --print-to-pdf 的好处：可以自定义页脚（只显示「页码 / 总页数」，不显示文件路径）。
//
// 用法：node print_pdf.mjs <spec.json>
//   spec.json = [{ "html": "...", "pdf": "...", "footer": true, "header": true }, ...]

import { spawn } from "node:child_process";
import { mkdirSync, readFileSync, writeFileSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";

const PORT = 9337;
const EDGE_CANDIDATES = [
  "C:\\Program Files (x86)\\Microsoft\\Edge\\Application\\msedge.exe",
  "C:\\Program Files\\Microsoft\\Edge\\Application\\msedge.exe",
];

const specPath = process.argv[2];
if (!specPath) {
  console.error("需要 spec.json 路径");
  process.exit(2);
}
const jobs = JSON.parse(readFileSync(specPath, "utf8"));

const edge = EDGE_CANDIDATES.find((p) => existsSync(p));
if (!edge) {
  console.error("找不到 msedge.exe");
  process.exit(3);
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function waitForDevtools(timeoutMs = 20000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    try {
      const res = await fetch(`http://127.0.0.1:${PORT}/json/version`);
      if (res.ok) return await res.json();
    } catch {
      /* 还没起来 */
    }
    await sleep(250);
  }
  throw new Error("CDP 端口未就绪");
}

class Cdp {
  constructor(ws) {
    this.ws = ws;
    this.id = 0;
    this.pending = new Map();
    this.waiters = [];
    ws.addEventListener("message", (ev) => {
      const msg = JSON.parse(ev.data);
      if (msg.id && this.pending.has(msg.id)) {
        const { resolve, reject } = this.pending.get(msg.id);
        this.pending.delete(msg.id);
        msg.error ? reject(new Error(JSON.stringify(msg.error))) : resolve(msg.result);
        return;
      }
      // 事件：交给 waiter 判断
      for (const w of [...this.waiters]) {
        if (w.method === msg.method) {
          this.waiters.splice(this.waiters.indexOf(w), 1);
          w.resolve(msg.params);
        }
      }
    });
  }

  send(method, params = {}) {
    const id = ++this.id;
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject });
      this.ws.send(JSON.stringify({ id, method, params }));
    });
  }

  once(method, timeoutMs = 20000) {
    return new Promise((resolve, reject) => {
      const w = { method, resolve };
      this.waiters.push(w);
      setTimeout(() => {
        const i = this.waiters.indexOf(w);
        if (i >= 0) {
          this.waiters.splice(i, 1);
          reject(new Error(`等待事件超时：${method}`));
        }
      }, timeoutMs);
    });
  }
}

// 沙箱下系统临时目录不可写，把浏览器配置放在输出目录旁边
const outDir = dirname(jobs[0].pdf);
const userDataDir = join(outDir, "edge-profile");
mkdirSync(userDataDir, { recursive: true });
const child = spawn(
  edge,
  [
    "--headless=new",
    "--disable-gpu",
    "--no-first-run",
    "--no-default-browser-check",
    "--disable-extensions",
    `--user-data-dir=${userDataDir}`,
    `--remote-debugging-port=${PORT}`,
    "about:blank",
  ],
  { stdio: "ignore", detached: false }
);

const footer = `<div style="width:100%;font-size:9px;color:#64748b;font-family:'Microsoft YaHei',sans-serif;text-align:center;padding-top:4mm;"><span class="pageNumber"></span> / <span class="totalPages"></span></div>`;
const header = `<div style="width:100%;font-size:8px;color:#a8b3c4;font-family:'Microsoft YaHei',sans-serif;text-align:right;padding:0 6mm;">文本日程提取系统 · 实训报告</div>`;

let failed = 0;
try {
  await waitForDevtools();
  for (const job of jobs) {
    const targetRes = await fetch(
      `http://127.0.0.1:${PORT}/json/new?${encodeURIComponent("about:blank")}`,
      { method: "PUT" }
    );
    const target = await targetRes.json();
    const ws = new WebSocket(target.webSocketDebuggerUrl);
    await new Promise((resolve, reject) => {
      ws.addEventListener("open", resolve, { once: true });
      ws.addEventListener("error", reject, { once: true });
    });
    const cdp = new Cdp(ws);
    try {
      await cdp.send("Page.enable");
      const loaded = cdp.once("Page.loadEventFired", 30000);
      await cdp.send("Page.navigate", { url: "file:///" + job.html.replace(/\\/g, "/") });
      await loaded;
      // 等字体与内联 SVG 就绪，避免首屏空白
      await cdp.send("Runtime.evaluate", {
        expression:
          "document.fonts.ready.then(() => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r))))",
        awaitPromise: true,
      });
      await sleep(200);

      const { data, pageCount } = await cdp.send("Page.printToPDF", {
        printBackground: true,
        preferCSSPageSize: true,
        displayHeaderFooter: Boolean(job.footer),
        headerTemplate: job.header ? header : "<div></div>",
        footerTemplate: job.footer ? footer : "<div></div>",
        marginTop: 0,
        marginBottom: 0,
        marginLeft: 0,
        marginRight: 0,
        transferMode: "ReturnAsBase64",
      });
      writeFileSync(job.pdf, Buffer.from(data, "base64"));
      console.log(`  生成 ${job.pdf} (${pageCount ?? "?"} 页)`);
    } catch (err) {
      failed += 1;
      console.error(`  失败 ${job.html}: ${err.message}`);
    } finally {
      ws.close();
      try {
        await fetch(`http://127.0.0.1:${PORT}/json/close/${target.id}`);
      } catch {
        /* 忽略 */
      }
    }
  }
} finally {
  try {
    await fetch(`http://127.0.0.1:${PORT}/json/version`).then((r) => r.text());
  } catch {
    /* 忽略 */
  }
  child.kill();
  await sleep(300);
}

process.exit(failed ? 1 : 0);