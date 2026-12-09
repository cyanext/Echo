// 纯渲染模块：完整 Markdown 渲染（marked + DOMPurify）、代码块语法高亮与复制按钮、[已清理] 占位标签。
// 复用自 Lane web/said.js，不依赖应用状态，可在浏览器离线运行，Node 环境下安全降级。
(function (root) {
  "use strict";

  const Diff = root.EchoDiff || (typeof require === "function" ? require("./diff.js") : null);
  const esc = Diff ? Diff.escapeHtml : (s) => String(s == null ? "" : s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

  // 备份里清理掉的内容（占位「[已清理：类别，原 大小]」，旧版的「[图片已移除]」）显示成灰色小标签
  const CLEANED = /\[已清理：([^，\]]+)，原 ([^\]]+)\]|\[(图片|文件)已移除\]/g;
  function chips(html) {
    return String(html == null ? "" : html).replace(CLEANED, (_, kind, size, old) =>
      `<span class="cleaned">${esc(kind || old)}已清理${size ? " · " + esc(size) : ""}</span>`);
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

  // 在 DOM 树内把文本节点里的「[已清理：...]」占位替换成灰色芯片，跳过按钮
  function applyChipsToDom(container) {
    const walker = document.createTreeWalker(container, NodeFilter.SHOW_TEXT, {
      acceptNode: (n) => {
        if (!n.nodeValue || !CLEANED.test(n.nodeValue)) return NodeFilter.FILTER_REJECT;
        CLEANED.lastIndex = 0;
        const p = n.parentElement;
        if (p && p.closest("button, .cleaned")) return NodeFilter.FILTER_REJECT;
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
        const span = document.createElement("span");
        span.className = "cleaned";
        const kind = m[1] || m[3];
        const size = m[2];
        span.textContent = `${kind}已清理${size ? " · " + size : ""}`;
        frag.appendChild(span);
        last = m.index + m[0].length;
      }
      if (last < text.length) frag.appendChild(document.createTextNode(text.slice(last)));
      node.replaceWith(frag);
    }
  }

  function render(src) {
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

    // 代码块：语法高亮 + 包装语言头与复制按钮
    for (const pre of box.querySelectorAll("pre")) {
      const code = pre.querySelector(":scope > code");
      const rawLang = code ? (code.getAttribute("data-lang") || "") : "";
      const lang = Diff && rawLang ? Diff.langNamed(rawLang) : "";
      if (code && lang && Diff) {
        code.innerHTML = Diff.highlight(code.textContent, lang);
      }
      const wrap = document.createElement("div");
      wrap.className = "code-wrap";
      const bar = document.createElement("div");
      bar.className = "code-bar";
      if (rawLang) {
        const tag = document.createElement("span");
        tag.className = "code-lang";
        tag.textContent = rawLang;
        bar.appendChild(tag);
      }
      const btn = document.createElement("button");
      btn.className = "code-copy";
      btn.type = "button";
      btn.dataset.tip = "复制代码";
      btn.setAttribute("aria-label", "复制代码");
      btn.innerHTML = COPY_SVG;
      bar.appendChild(btn);
      pre.replaceWith(wrap);
      wrap.append(bar, pre);
    }

    // 表格横向滚动容器
    for (const table of box.querySelectorAll("table")) {
      const wrap = document.createElement("div");
      wrap.className = "table-wrap";
      table.replaceWith(wrap);
      wrap.appendChild(table);
    }

    applyChipsToDom(box);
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
