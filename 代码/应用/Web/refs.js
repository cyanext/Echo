// 消息里的文件药丸、图片引用识别与中文标点粘合（复用自 Lane web/refs.js、web/said.js）。
// 纯逻辑模块，支持浏览器与 Node 单测环境。
(function (root) {
  "use strict";

  const Icons = root.EchoFileIcons || (typeof require === "function" ? require("./fileicons.js") : null);
  const esc = (s) => String(s == null ? "" : s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

  const isPicture = (name) => /\.(png|jpe?g|gif|webp|svg|bmp|heic)$/i.test(String(name == null ? "" : name));

  // 中间截断文件名并保留扩展名
  function midCut(name, max = 22) {
    const str = String(name == null ? "" : name);
    const chars = [...str];
    if (chars.length <= max) return str;
    const dot = str.lastIndexOf(".");
    const ext = dot > 0 && str.length - dot <= 8 ? str.slice(dot) : "";
    const base = [...(ext ? str.slice(0, dot) : str)];
    const head = base.slice(0, Math.max(4, max - [...ext].length - 1)).join("");
    return /\.$/.test(head) ? head.replace(/\.+$/, "") + "…" + ext.slice(1) : head + "…" + ext;
  }

  const baseName = (path) => String(path == null ? "" : path).replace(/\/+$/, "").split("/").pop() || String(path || "");

  // 常见文件扩展名：行内代码文件路径与用户话里相对路径识别共用
  const FILE_EXT = /\.(md|markdown|txt|html?|png|jpe?g|gif|webp|svg|heic|bmp|json5?|ya?ml|toml|css|m?js|cjs|tsx?|jsx|py|sh|zsh|ets|log|csv|xml|plist|conf|sql|go|rs|swift|java|kt|c|h|cpp|pdf|docx?|xlsx?|pptx?|mp3|m4a|aac|wav|ogg|mp4|mkv|zip|dmg)$/i;

  // 行内代码里的文件路径（允许末尾 :行号 或 :行号:列号）
  function filePath(text) {
    const s = String(text == null ? "" : text).trim().replace(/:\d+(:\d+)?$/, "");
    if (s.length <= 2 || s.length >= 300 || !s.includes("/")) return null;
    if (/[\n<>|*?"'`$;&=]|:\/\/|\s-{1,2}\w/.test(s)) return null;
    if (FILE_EXT.test(s)) return s;
    // 以 / 或 ~/ 开头、末尾带 / 的明确文件夹路径（至少两级）
    if (/^(?:\/|~\/)/.test(s) && s.endsWith("/")) {
      const segs = s.replace(/^~/, "").split("/").filter(Boolean);
      if (segs.length >= (s.startsWith("~") ? 1 : 2)) return s;
    }
    return null;
  }

  // Markdown 的 file:/// 链接转成本地路径
  function fileLinkPath(href) {
    const s = String(href == null ? "" : href).trim();
    if (!s.startsWith("file:///")) return "";
    let raw = s.slice("file://".length).split(/[?#]/)[0];
    try { raw = decodeURIComponent(raw); } catch { /* 保留原文 */ }
    return filePath(raw) || "";
  }

  const PATH = /(^|[\s(（「『“‘"'，。、：；])((?:~\/|\/)(?:\\.|[^\s\\，。、；：！？）」』“”‘’])+)/g;
  const TAIL = /(?<!\\)[，。、；：！？）」』”’,.;:!?)\]'"]+$/;
  const SEG = '[^()[\\]{}\\s\\\\/，。、；：！？（）「」『』“”‘’<>|*?"\'`$;&=:~]+';
  const REL = new RegExp(`(^|[\\s(（「『“‘"'，。、：；])((?:${SEG}/)+${SEG})`, "g");
  const DOMAIN = /^[\w-]+(\.[\w-]+)*\.(com|net|org|io|cn|dev|app|co|ai|me)$/i;
  const QUOTED = /(^|[\s(（「『“‘，。、：；=])(["'])((?:~\/|\/)[^\n"']*?)\2/g;
  const SPLIT = /^ [^\s/]*\.[A-Za-z0-9]{1,6}(?=$|[\s"'，。、；：！？）」』”’,;:!?)])/;

  function quotedPaths(text) {
    const out = [];
    for (const m of String(text == null ? "" : text).matchAll(QUOTED)) {
      const raw = m[3];
      const dir = raw.length > 1 && raw.endsWith("/");
      const path = dir ? raw.replace(/\/+$/, "") : raw;
      if (path.replace(/^~/, "").split("/").filter(Boolean).length < (path.startsWith("~") ? 1 : 2)) continue;
      const start = m.index + m[1].length;
      out.push({ start, end: start + m[0].length - m[1].length, path, name: baseName(path), dir });
    }
    return out;
  }

  function absPaths(text) {
    const out = [];
    const s = String(text == null ? "" : text);
    for (const m of s.matchAll(PATH)) {
      let raw = m[2];
      const tail = TAIL.exec(raw);
      if (tail) raw = raw.slice(0, tail.index);
      const plain = raw.replace(/\\(.)/g, "$1");
      const dir = plain.length > 1 && plain.endsWith("/");
      const path = dir ? plain.replace(/\/+$/, "") : plain;
      const segs = path.replace(/^~/, "").split("/").filter(Boolean);
      if (segs.length < (path.startsWith("~") ? 1 : 2)) continue;
      const start = m.index + m[1].length;
      if (!dir && !/\.[^./]+$/.test(baseName(path).replace(/^\.+/, "")) && SPLIT.test(s.slice(start + raw.length))) continue;
      out.push({ start, end: start + raw.length, path, name: baseName(path), dir });
    }
    return out;
  }

  function findPaths(text) {
    const s = String(text == null ? "" : text);
    const out = quotedPaths(s);
    for (const p of absPaths(s)) {
      if (!out.some((q) => q.start < p.end && p.start < q.end)) out.push(p);
    }
    for (const m of s.matchAll(REL)) {
      let raw = m[2];
      const tail = TAIL.exec(raw);
      if (tail) raw = raw.slice(0, tail.index);
      const start = m.index + m[1].length;
      const end = start + raw.length;
      if (!FILE_EXT.test(raw) || DOMAIN.test(raw.split("/")[0]) || out.some((p) => p.start < end && start < p.end)) continue;
      out.push({ start, end, path: raw, name: baseName(raw), dir: false });
    }
    return out.sort((a, b) => a.start - b.start);
  }

  // 把用户话里的 [Image #N] 对应到消息里的第几张图（从 0 起）
  function splitPics(text, count) {
    const s = String(text == null ? "" : text);
    const re = /\[Image #(\d+)\]/g;
    const found = [...s.matchAll(re)];
    const nums = [...new Set(found.map((m) => Number(m[1])))].sort((a, b) => a - b);
    const byNumber = nums.every((n) => n >= 1 && n <= count);
    const out = [];
    let last = 0;
    for (const m of found) {
      const k = byNumber ? Number(m[1]) - 1 : nums.indexOf(Number(m[1]));
      if (k < 0 || k >= count) continue;
      if (m.index > last) out.push({ text: s.slice(last, m.index) });
      out.push({ pic: k });
      last = m.index + m[0].length;
    }
    if (last < s.length) out.push({ text: s.slice(last) });
    return out;
  }

  function iconSrc(name, dir) {
    return Icons ? Icons.fileIcon(name, dir) : "";
  }

  // 生成文件药丸 DOM 节点（或用于字符串拼装的 HTML）
  function filePillHtml(path, name, opts = {}) {
    const dir = !!opts.dir || (String(path).length > 1 && String(path).endsWith("/"));
    const cleanPath = dir ? String(path).replace(/\/+$/, "") : String(path);
    const label = midCut(name || baseName(cleanPath)) + (dir ? "/" : "");
    const img = !dir && isPicture(cleanPath);
    const live = !!opts.clickable;
    const tag = live ? "button" : "span";
    const typeAttr = live ? ' type="button"' : "";
    const picAttr = img && opts.picSrc ? ` data-pic-src="${esc(opts.picSrc)}"` : "";
    const imgAttr = img ? ' data-img="1"' : "";
    const cls = `ref${live ? "" : " ref-static"}${img ? " pic-ref" : ""}`;
    const tip = live ? `${cleanPath}${img ? "\n点击查看大图" : "\n点击打开 · ⌘ 点击在访达显示"}` : cleanPath;
    const ic = iconSrc(name || baseName(cleanPath), dir);
    return `<${tag} class="${cls}"${typeAttr} data-path="${esc(cleanPath)}" data-dir="${dir ? "1" : ""}"${imgAttr}${picAttr} data-tip="${esc(tip)}"><img class="ref-icon" src="${ic}" alt=""><span>${esc(label)}</span></${tag}>`;
  }

  function picPillHtml(index, picSrc) {
    const ic = iconSrc("图片.png", false);
    const live = !!picSrc;
    const tag = live ? "button" : "span";
    const typeAttr = live ? ' type="button"' : "";
    const srcAttr = live ? ` data-pic-src="${esc(picSrc)}"` : "";
    return `<${tag} class="ref pic-ref${live ? "" : " ref-static"}"${typeAttr}${srcAttr} data-pic-name="图片 ${index + 1}" data-tip="查看大图"><img class="ref-icon" src="${ic}" alt=""><span>图片 ${index + 1}</span></${tag}>`;
  }

  // [已清理：图片/文件，原 xxx] 升级为带彩色图标的统一胶囊，其他类型保持轻标签
  function cleanedHtml(kind, size) {
    const k = String(kind || "");
    const label = `${k}已清理${size ? " · " + size : ""}`;
    if (k === "图片" || k === "文件") {
      const ic = iconSrc(k === "图片" ? "图片.png" : "文件.bin", false);
      return `<span class="ref ref-cleaned" data-tip="备份时已按清理设置移除原始附件"><img class="ref-icon" src="${ic}" alt=""><span>${esc(label)}</span></span>`;
    }
    return `<span class="cleaned">${esc(label)}</span>`;
  }

  function picsGridHtml(items) {
    if (!items || !items.length) return "";
    const grid = items.length >= 2;
    const cls = "pics" + (grid ? " grid" : " one");
    const cards = items.map((p) => {
      const ar = p.w && p.h ? (p.w / p.h) : (p.ar || 0);
      const arStyle = `--ar:${ar > 0 ? ar.toFixed(4) : "1.3333"}`;
      const hasCard = !!p.path;
      const label = p.name || (p.path ? baseName(p.path) : "");
      const pathAttr = p.path ? ` data-path="${esc(p.path)}"` : "";
      const nameAttr = label ? ` data-pic-name="${esc(label)}"` : "";
      const inlineAttr = p.inlinePill ? ' data-inline-pill="1"' : "";
      const knownAr = ar > 0 ? ' data-ar="1"' : "";
      const titleAttr = ` title="${esc(p.path || label || "查看大图")}"`;
      if (hasCard) {
        const ic = iconSrc(label || "图片.png", false);
        const cap = `<span class="pic-cap"><img class="pic-cap-ic" src="${ic}" alt=""><span class="pic-cap-name">${esc(label)}</span><span class="pic-cap-state">无法加载</span></span>`;
        const canvasStyle = grid ? "" : ` style="${arStyle}"`;
        return `<button class="pic pic-card loading" type="button" style="${arStyle}" data-pic-src="${esc(p.src)}"${pathAttr}${nameAttr}${inlineAttr}${knownAr}${titleAttr}><span class="pic-canvas"${canvasStyle}></span>${cap}</button>`;
      }
      return `<button class="pic loading" type="button" style="${arStyle}" data-pic-src="${esc(p.src)}"${pathAttr}${nameAttr}${inlineAttr}${knownAr}${titleAttr}></button>`;
    }).join("");
    return `<div class="${cls}">${cards}</div>`;
  }

  // 中文标点粘合与收边（对齐 Lane web/said.js glue）
  const TRIM_BEFORE = /[。，、；：？）」』】》〉]$/;
  const TRIM_AFTER = /^[（「『【《〈]/;
  const WORD_END = /^[\p{L}\p{N}]$/u;

  function beside(node, dir) {
    let n = dir < 0 ? node.previousSibling : node.nextSibling;
    while (n && n.nodeType === 3 && !n.data) n = dir < 0 ? n.previousSibling : n.nextSibling;
    const t = (n && n.textContent) || "";
    const arr = [...t];
    return arr.length ? (dir < 0 ? arr[arr.length - 1] : arr[0]) : "";
  }

  function glue(container) {
    if (!container || typeof document === "undefined") return container;
    for (const r of container.querySelectorAll(".ref")) {
      const t = r.nextSibling;
      const m = t && t.nodeType === 3 && /^[。，、；：！？）」』”’,.;:!?)]+/.exec(t.data);
      if (m) {
        t.data = t.data.slice(m[0].length);
        const w = document.createElement("span");
        w.className = "ref-glue";
        r.replaceWith(w);
        w.append(r, document.createTextNode(m[0]));
      } else if (t && t.nodeType === 3 && TRIM_AFTER.test(t.data)) {
        const ch = t.data[0];
        t.data = t.data.slice(1);
        const w = document.createElement("span");
        w.className = "ref-glue";
        const sp = document.createElement("span");
        sp.className = "ref-trim-l";
        sp.textContent = ch;
        r.replaceWith(w);
        w.append(r, sp);
      }
      const host = r.parentNode && r.parentNode.classList && r.parentNode.classList.contains("ref-glue") ? r.parentNode : r;
      let p = host.previousSibling;
      while (p && p.nodeType === 3 && !p.data) p = p.previousSibling;
      if (p && p.nodeType === 1 && p.classList.contains("ref-glue")) p = p.lastChild;
      if (p && p.nodeType === 3 && TRIM_BEFORE.test(p.data)) {
        const ch = p.splitText(p.data.length - 1);
        const sp = document.createElement("span");
        sp.className = "ref-trim-r";
        sp.textContent = ch.data;
        ch.replaceWith(sp);
      }
    }
    for (const r of container.querySelectorAll(".ref")) {
      const host = r.parentNode && r.parentNode.classList && r.parentNode.classList.contains("ref-glue") ? r.parentNode : r;
      const l = WORD_END.test(beside(host, -1));
      const rt = host === r && WORD_END.test(beside(host, 1));
      if (!l && !rt) continue;
      const g = document.createElement("span");
      g.className = "ref-gap" + (l ? " l" : "") + (rt ? " r" : "");
      host.replaceWith(g);
      g.append(host);
    }
    return container;
  }

  const api = {
    FILE_EXT,
    isPicture,
    midCut,
    baseName,
    filePath,
    fileLinkPath,
    findPaths,
    splitPics,
    filePillHtml,
    picPillHtml,
    cleanedHtml,
    picsGridHtml,
    glue,
  };
  if (typeof module !== "undefined" && module.exports) module.exports = api;
  root.EchoRefs = api;
})(typeof globalThis !== "undefined" ? globalThis : window);
