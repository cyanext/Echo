// 纯渲染模块：完整 Markdown 渲染（marked + DOMPurify）、文件药丸与图片卡片、代码语法高亮与悬浮复制按钮、[已清理] 占位胶囊。
// 复用自 Lane web/said.js，不依赖应用状态，可在浏览器离线运行，Node 环境下安全降级。
(function (root) {
  "use strict";

  const Diff = root.EchoDiff || (typeof require === "function" ? require("./diff.js") : null);
  const Refs = root.EchoRefs || (typeof require === "function" ? require("./refs.js") : null);
  const esc = Diff ? Diff.escapeHtml : (s) => String(s == null ? "" : s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

  // 备份里清理掉的内容（占位「[已清理：类别，原 大小]」，旧版的「[图片已移除]」）显示成统一胶囊或轻标签
  const CLEANED = /\[已清理：([^，\]]+)，原 ([^\]]+)\]|\[(图片|文件)已移除\]/g;
  function chips(html) {
    return String(html == null ? "" : html).replace(CLEANED, (_, kind, size, old) => {
      const k = kind || old;
      return Refs ? Refs.cleanedHtml(k, size) : `<span class="cleaned">${esc(k)}已清理${size ? " · " + esc(size) : ""}</span>`;
    });
  }

  const COPY_SVG = '<svg viewBox="0 0 24 24"><rect x="8" y="8" width="12" height="12" rx="2.5"/><path d="M16 8V6.5A2.5 2.5 0 0 0 13.5 4h-7A2.5 2.5 0 0 0 4 6.5v7A2.5 2.5 0 0 0 6.5 16H8"/></svg>';
  const CHECK_SVG = '<svg viewBox="0 0 24 24"><path d="m5 12.5 4.5 4.5L19 7.5"/></svg>';

  let markedInstance = null;
  function getMarked() {
    if (markedInstance) return markedInstance;
    const M = root.marked && root.marked.Marked;
    if (!M) return null;
    markedInstance = new M({
      gfm: true,
      renderer: {
        // 回复里夹杂的原始 HTML 标签（如 <system-reminder>、<div>）照纯文字显示，不当网页标签解析
        html(token) {
          return esc(token && (token.text != null ? token.text : token.raw));
        },
        code({ text, lang }) {
          const cleanLang = String(lang == null ? "" : lang).trim().split(/\s+/)[0];
          const body = String(text == null ? "" : text).replace(/\n$/, "");
          return `<pre><code data-lang="${esc(cleanLang)}">${esc(body)}</code></pre>\n`;
        },
        link({ href, title, tokens }) {
          // Markdown 的 file:/// 链接先解成路径放进 <code>，经清理后照行内路径统一画成文件药丸和图片缩略图
          const fp = Refs ? Refs.fileLinkPath(href) : "";
          if (fp) return `<code>${esc(fp)}</code>`;
          const body = this.parser.parseInline(tokens);
          const t = title ? ` title="${esc(title)}"` : "";
          return `<a href="${esc(href == null ? "" : href)}"${t}>${body}</a>`;
        },
      },
    });
    return markedInstance;
  }

  function sanitize(rawHtml) {
    const purify = typeof root.DOMPurify === "object" && root.DOMPurify !== null ? root.DOMPurify : null;
    if (!purify) return rawHtml;
    return purify.sanitize(rawHtml, {
      FORBID_TAGS: ["style", "form", "input", "button", "textarea", "select", "iframe", "video", "audio", "svg", "math", "link", "meta"],
      FORBID_ATTR: ["style", "class", "id", "name"],
    });
  }

  function htmlToNode(html) {
    const tpl = document.createElement("template");
    tpl.innerHTML = html;
    return tpl.content.firstElementChild;
  }

  // 在 DOM 树内把文本节点里的「[已清理：...]」占位替换成胶囊，跳过按钮和已有药丸
  function applyChipsToDom(container) {
    const walker = document.createTreeWalker(container, NodeFilter.SHOW_TEXT, {
      acceptNode: (n) => {
        if (!n.nodeValue || !CLEANED.test(n.nodeValue)) return NodeFilter.FILTER_REJECT;
        CLEANED.lastIndex = 0;
        const p = n.parentElement;
        if (p && p.closest("button, .cleaned, .ref")) return NodeFilter.FILTER_REJECT;
        return NodeFilter.FILTER_ACCEPT;
      },
    });
    const nodes = [];
    while (walker.nextNode()) nodes.push(walker.currentNode);
    for (const node of nodes) {
      const text = node.nodeValue;
      const frag = document.createDocumentFragment();
      let last = 0;
      CLEANED.lastIndex = 0;
      let m;
      while ((m = CLEANED.exec(text)) !== null) {
        if (m.index > last) frag.appendChild(document.createTextNode(text.slice(last, m.index)));
        const kind = m[1] || m[3];
        const size = m[2];
        const el = Refs ? htmlToNode(Refs.cleanedHtml(kind, size)) : null;
        if (el) {
          frag.appendChild(el);
        } else {
          const span = document.createElement("span");
          span.className = "cleaned";
          span.textContent = `${kind}已清理${size ? " · " + size : ""}`;
          frag.appendChild(span);
        }
        last = m.index + m[0].length;
      }
      if (last < text.length) frag.appendChild(document.createTextNode(text.slice(last)));
      node.replaceWith(frag);
    }
  }

  function render(src, opts = {}) {
    const text = String(src == null ? "" : src);
    const md = getMarked();
    if (!md) {
      return `<div class="md"><p>${chips(esc(text)).replace(/\n/g, "<br>")}</p></div>`;
    }
    const cleanHtml = sanitize(md.parse(text, { gfm: true }));

    // 无 DOM 环境（如 Node 测试）直接返回清理后的 HTML + 芯片替换
    if (typeof document === "undefined") {
      return `<div class="md">${chips(cleanHtml)}</div>`;
    }

    const box = document.createElement("div");
    box.className = "md";
    box.innerHTML = cleanHtml;

    for (const a of box.querySelectorAll("a")) {
      a.target = "_blank";
      a.rel = "noopener noreferrer";
    }

    // 行内代码是文件路径时换成文件药丸；本机会话里的图片路径，在所在段落下方生成缩略图网格
    if (Refs) {
      const shots = new Map();
      const clickable = !!opts.local;
      for (const c of [...box.querySelectorAll("code")]) {
        if (c.closest("pre")) continue;
        const fp = Refs.filePath(c.textContent);
        if (!fp) continue;
        const isImg = !fp.endsWith("/") && Refs.isPicture(fp);
        const picSrc = isImg && clickable && opts.fileImgUrl ? opts.fileImgUrl(fp) : "";
        const pill = htmlToNode(Refs.filePillHtml(fp, Refs.baseName(fp), {
          dir: fp.endsWith("/"),
          clickable,
          picSrc,
        }));
        if (!pill) continue;
        c.replaceWith(pill);
        if (!picSrc) continue;
        pill.dataset.picPill = "1";
        const block = pill.closest("p, li, blockquote, td, th, h1, h2, h3, h4, h5, h6") || pill;
        if (!shots.has(block)) shots.set(block, []);
        const list = shots.get(block);
        if (!list.some((x) => x.path === fp)) list.push({ path: fp, src: picSrc, name: Refs.baseName(fp) });
      }
      // 对齐 Lane 0.9.2：纯图片段落/列表项直接替换为融合图片卡片；非纯图块末尾连续尾随的图片药丸剥除，避免与下方融合卡片重复堆叠
      const PURE_PIC_PUNCT = /[\s,，.。;；:：、/·•\-—–~～|()（）[\]【】「」『』《》〈〉"'“”‘’]/g;
      const TRAIL_PIC_SEP = /^[\s,，.。;；、/·•\-—–~～|()（）[\]【】「」『』《》〈〉"'“”‘’]+$/;
      const isPurePicBlock = (block) => {
        if (!block || !block.matches("p, li")) return false;
        const clone = block.cloneNode(true);
        const pills = clone.querySelectorAll('.ref[data-pic-pill="1"]');
        if (!pills.length) return false;
        for (const r of pills) r.remove();
        for (const br of clone.querySelectorAll("br")) br.remove();
        if (clone.querySelector(".ref, a, code, img, ul, ol, pre, table, blockquote, hr")) return false;
        return clone.textContent.replace(PURE_PIC_PUNCT, "") === "";
      };
      const stripTrailingPicPills = (block) => {
        if (!block || !block.matches("p, li")) return;
        const kids = [...block.childNodes];
        let idx = kids.length - 1, cut = kids.length, removed = 0;
        while (idx >= 0) {
          const n = kids[idx];
          if (n.nodeType === 1 && n.matches && n.matches('.ref[data-pic-pill="1"]')) {
            removed++;
            cut = idx;
            idx--;
            continue;
          }
          if (n.nodeType === 1 && n.tagName === "BR") { idx--; continue; }
          if (n.nodeType === 3 && (!n.data || TRAIL_PIC_SEP.test(n.data))) { idx--; continue; }
          break;
        }
        if (!removed) return;
        for (let i = kids.length - 1; i >= cut; i--) kids[i].remove();
        while (block.lastChild) {
          const n = block.lastChild;
          if (n.nodeType === 1 && n.tagName === "BR") { n.remove(); continue; }
          if (n.nodeType === 3) {
            const trimmed = n.data.replace(/[\s\u00a0]+$/g, "");
            if (!trimmed) { n.remove(); continue; }
            n.data = trimmed;
          }
          break;
        }
      };
      for (const [block, items] of shots) {
        const pure = isPurePicBlock(block);
        let keptPills = null;
        if (!pure) {
          stripTrailingPicPills(block);
          keptPills = new Set([...block.querySelectorAll('.ref[data-pic-pill="1"]')].map((r) => r.dataset.path));
        }
        const enriched = items.map((it) => ({ ...it, inlinePill: !!(keptPills && keptPills.has(it.path)) }));
        const grid = htmlToNode(Refs.picsGridHtml(enriched));
        if (!grid) continue;
        if (pure) {
          if (block.matches("li")) block.replaceChildren(grid);
          else block.replaceWith(grid);
        } else if (block.matches("li, td, th")) {
          block.append(grid);
        } else {
          block.after(grid);
        }
      }
      for (const r of box.querySelectorAll(".ref[data-pic-pill]")) delete r.dataset.picPill;
    }

    applyChipsToDom(box);
    if (Refs) Refs.glue(box);

    // 代码块：语法高亮 + 右上角悬浮轻复制按钮（对齐 Lane，去掉厚重顶栏）
    for (const pre of box.querySelectorAll("pre")) {
      const code = pre.querySelector(":scope > code");
      const rawLang = code ? (code.getAttribute("data-lang") || "") : "";
      const lang = Diff && rawLang ? Diff.langNamed(rawLang) : "";
      if (code && lang && Diff) {
        code.innerHTML = Diff.highlight(code.textContent, lang);
      }
      const wrap = document.createElement("div");
      wrap.className = "code";
      const btn = document.createElement("button");
      btn.className = "code-copy";
      btn.type = "button";
      btn.dataset.tip = rawLang ? `复制 ${rawLang} 代码` : "复制代码";
      btn.setAttribute("aria-label", "复制代码");
      btn.innerHTML = COPY_SVG;
      pre.replaceWith(wrap);
      wrap.append(pre, btn);
    }

    // 表格横向滚动容器
    for (const table of box.querySelectorAll("table")) {
      const wrap = document.createElement("div");
      wrap.className = "table-wrap";
      table.replaceWith(wrap);
      wrap.appendChild(table);
    }

    return box.outerHTML;
  }

  const api = {
    CLEANED,
    chips,
    COPY_SVG,
    CHECK_SVG,
    render,
  };

  if (typeof module !== "undefined" && module.exports) module.exports = api;
  root.EchoMarkdown = api;
})(typeof globalThis !== "undefined" ? globalThis : window);
