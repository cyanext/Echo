// 纯渲染模块：代码语法高亮、按行 Diff 计算、Edit / MultiEdit / Write / apply_patch 红绿 Diff 视图。
// 复用自 Lane web/diff.js 与 steps.js 的行级 diff 能力，不依赖任何应用状态，可在浏览器与 Node 环境运行。
(function (root) {
  "use strict";

  // 文件扩展名到 highlight.js 语言名映射（参考 Lane web/diff.js）
  const EXT = {
    js: "javascript", mjs: "javascript", cjs: "javascript", jsx: "javascript",
    ts: "typescript", tsx: "typescript", mts: "typescript", ets: "typescript",
    go: "go", py: "python", sh: "bash", zsh: "bash", bash: "bash",
    css: "css", scss: "scss", less: "less",
    html: "xml", htm: "xml", xml: "xml", svg: "xml", plist: "xml",
    json: "json", jsonc: "json", json5: "json", webmanifest: "json",
    md: "markdown", markdown: "markdown", yml: "yaml", yaml: "yaml",
    toml: "ini", ini: "ini", conf: "ini", swift: "swift", sql: "sql",
    rs: "rust", java: "java", kt: "kotlin", kts: "kotlin",
    c: "c", h: "c", cc: "cpp", cpp: "cpp", hpp: "cpp", m: "objectivec", mm: "objectivec",
    cs: "csharp", rb: "ruby", php: "php", lua: "lua", pl: "perl", r: "r",
    graphql: "graphql", gql: "graphql", diff: "diff", patch: "diff", mk: "makefile",
  };
  const NAMES = {
    makefile: "makefile", gnumakefile: "makefile",
    ".zshrc": "bash", ".bashrc": "bash", ".zprofile": "bash", ".profile": "bash",
  };

  const MAX_LINES = 5000;
  const MAX_CHARS = 200000;

  const getHljs = () => (typeof root.hljs === "object" && root.hljs !== null ? root.hljs : null);
  const getPurify = () => (typeof root.DOMPurify === "object" && root.DOMPurify !== null ? root.DOMPurify : null);

  function escapeHtml(s) {
    return String(s == null ? "" : s).replace(/[&<>"']/g, (c) => ({
      "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;",
    }[c]));
  }

  function langOf(path) {
    const hljs = getHljs();
    const name = String(path == null ? "" : path).split("/").pop().toLowerCase();
    const ext = name.includes(".") ? name.split(".").pop() : "";
    const lang = NAMES[name] || EXT[ext] || "";
    if (!lang) return "";
    return hljs ? (hljs.getLanguage(lang) ? lang : "") : lang;
  }

  function langNamed(name) {
    const hljs = getHljs();
    const n = String(name == null ? "" : name).trim().split(/\s+/)[0].toLowerCase();
    if (!n) return "";
    if (n === "ets" || n === "arkts") return "typescript";
    if (!hljs) return EXT[n] || n;
    return hljs.getLanguage(n) ? n : langOf("x." + n);
  }

  function tooBig(text) {
    return text.length > MAX_CHARS || text.split("\n", MAX_LINES + 1).length > MAX_LINES;
  }

  function highlight(text, lang) {
    const raw = String(text == null ? "" : text);
    const hljs = getHljs();
    if (!lang || !hljs || tooBig(raw)) return escapeHtml(raw);
    try {
      const html = hljs.highlight(raw, { language: lang, ignoreIllegals: true }).value;
      const purify = getPurify();
      return purify ? purify.sanitize(html, { ALLOWED_TAGS: ["span"], ALLOWED_ATTR: ["class"] }) : html;
    } catch (_) {
      return escapeHtml(raw);
    }
  }

  // 高亮一段代码并按行拆分，跨行 span（多行注释/字符串）在行末闭合并在下一行重开
  function hlLines(text, lang) {
    const html = highlight(text, lang);
    const out = [];
    const open = [];
    let cur = "";
    const re = /<span class="([^"]*)">|<\/span>|\n|[^<\n]+/g;
    let m;
    while ((m = re.exec(html)) !== null) {
      const tok = m[0];
      const cls = m[1];
      if (tok === "\n") {
        out.push(cur + "</span>".repeat(open.length));
        cur = open.map((c) => `<span class="${c}">`).join("");
      } else if (cls != null) {
        open.push(cls);
        cur += tok;
      } else if (tok === "</span>") {
        open.pop();
        cur += tok;
      } else {
        cur += tok;
      }
    }
    out.push(cur + "</span>".repeat(open.length));
    return out;
  }

  // 按行 LCS 对比，返回 [mark, text] 数组：' ' 未变、'-' 删除、'+' 新增
  function lineDiff(a, b) {
    const x = String(a == null ? "" : a).split("\n");
    const y = String(b == null ? "" : b).split("\n");
    if (x.length * y.length > 250000) {
      return [...x.map((l) => ["-", l]), ...y.map((l) => ["+", l])];
    }
    const n = x.length;
    const m = y.length;
    const t = Array.from({ length: n + 1 }, () => new Uint16Array(m + 1));
    for (let i = n - 1; i >= 0; i--) {
      for (let j = m - 1; j >= 0; j--) {
        t[i][j] = x[i] === y[j] ? t[i + 1][j + 1] + 1 : Math.max(t[i + 1][j], t[i][j + 1]);
      }
    }
    const out = [];
    for (let i = 0, j = 0; i < n || j < m;) {
      if (i < n && j < m && x[i] === y[j]) {
        out.push([" ", x[i]]);
        i++;
        j++;
      } else if (i < n && (j === m || t[i + 1][j] >= t[i][j + 1])) {
        out.push(["-", x[i++]]);
      } else {
        out.push(["+", y[j++]]);
      }
    }
    return out;
  }

  // 解析 Codex apply_patch 文本格式
  function parseApplyPatch(patchText) {
    const lines = String(patchText == null ? "" : patchText).split("\n");
    const files = [];
    let cur = null;
    let hunk = null;
    const pushHunk = () => {
      if (cur && hunk && hunk.lines.length) cur.hunks.push(hunk);
      hunk = null;
    };
    for (const line of lines) {
      if (line.startsWith("*** Begin Patch") || line.startsWith("*** End Patch") || line.startsWith("*** End of File")) {
        continue;
      }
      const upd = line.match(/^\*\*\* (Update|Add|Delete) File:\s*(.+)$/);
      if (upd) {
        pushHunk();
        cur = { op: upd[1].toLowerCase(), path: upd[2].trim(), hunks: [] };
        files.push(cur);
        continue;
      }
      const mv = line.match(/^\*\*\* Move to:\s*(.+)$/);
      if (mv && cur) {
        cur.moveTo = mv[1].trim();
        continue;
      }
      if (!cur) continue;
      if (line.startsWith("@@")) {
        pushHunk();
        hunk = { header: line.slice(2).trim(), lines: [] };
        continue;
      }
      if (!hunk) hunk = { header: "", lines: [] };
      const prefix = line[0];
      if (prefix === "+" || prefix === "-" || prefix === " ") {
        hunk.lines.push([prefix, line.slice(1)]);
      } else if (cur.op === "add") {
        hunk.lines.push(["+", line]);
      } else if (cur.op === "delete") {
        hunk.lines.push(["-", line]);
      }
    }
    pushHunk();
    return files;
  }

  // 提取单次编辑工具的 { oldStr, newStr } 列表
  function editPairs(item) {
    const name = item && item.name ? item.name : "";
    const input = (item && item.input) || {};
    if (typeof input["已清理"] === "string") return null;
    if (name === "Edit") {
      return [{ oldStr: String(input.old_string == null ? "" : input.old_string), newStr: String(input.new_string == null ? "" : input.new_string) }];
    }
    if (name === "MultiEdit") {
      return (input.edits || []).map((e) => ({
        oldStr: String(e.old_string == null ? "" : e.old_string),
        newStr: String(e.new_string == null ? "" : e.new_string),
      }));
    }
    if (name === "edit_file") {
      if (Array.isArray(input.Edits) && input.Edits.length) {
        return input.Edits.map((e) => ({
          oldStr: String(e.Target == null ? "" : e.Target),
          newStr: String(e.Replacement == null ? "" : e.Replacement),
        }));
      }
      if (input.Target != null || input.Replacement != null) {
        return [{ oldStr: String(input.Target == null ? "" : input.Target), newStr: String(input.Replacement == null ? "" : input.Replacement) }];
      }
      if (input.old_string != null || input.new_string != null) {
        return [{ oldStr: String(input.old_string == null ? "" : input.old_string), newStr: String(input.new_string == null ? "" : input.new_string) }];
      }
    }
    if (name === "NotebookEdit" && input.new_source != null) {
      return [{ oldStr: "", newStr: String(input.new_source) }];
    }
    return null;
  }

  // 计算改动行数 { plus, minus }，无法统计或已清理时返回 null
  function editStat(item) {
    if (!item || item.kind !== "tool") return null;
    const input = item.input || {};
    if (typeof input["已清理"] === "string") return null;
    const name = item.name || "";
    if (name === "Write" || name === "write_file") {
      const content = String(input.content != null ? input.content : (input.Content != null ? input.Content : ""));
      return { plus: content ? content.split("\n").length : 0, minus: 0 };
    }
    if (name === "apply_patch") {
      const raw = typeof input.input === "string" ? input.input : (typeof input.patch === "string" ? input.patch : "");
      if (!raw) return null;
      const files = parseApplyPatch(raw);
      let plus = 0, minus = 0;
      for (const f of files) {
        for (const h of f.hunks) {
          for (const [mk] of h.lines) {
            if (mk === "+") plus++;
            else if (mk === "-") minus++;
          }
        }
      }
      return plus || minus ? { plus, minus } : null;
    }
    const pairs = editPairs(item);
    if (!pairs || !pairs.length) return null;
    let plus = 0, minus = 0;
    for (const p of pairs) {
      if (!p.oldStr) {
        plus += p.newStr ? p.newStr.split("\n").length : 0;
        continue;
      }
      for (const [mk] of lineDiff(p.oldStr, p.newStr)) {
        if (mk === "+") plus++;
        else if (mk === "-") minus++;
      }
    }
    return { plus, minus };
  }

  const diffRow = (cls, ln, mk, codeHtml) =>
    `<div class="dl${cls ? " " + cls : ""}"><span class="ln">${ln}</span><span class="mk">${mk}</span><code>${codeHtml || " "}</code></div>`;

  const diffNote = (text) =>
    `<div class="dl skip"><span class="ln"></span><span class="mk"></span><code>${escapeHtml(text)}</code></div>`;

  // 把 [[' ', text], ['-', text], ['+', text]] 渲染成带语法高亮的行（修改前后各自整段高亮，跨行注释不中断）
  function renderHunkRows(lines, lang, startNewLine) {
    const before = [];
    const after = [];
    for (const [mk, text] of lines) {
      if (mk !== "+") before.push(text);
      if (mk !== "-") after.push(text);
    }
    const a = hlLines(before.join("\n"), lang);
    const b = hlLines(after.join("\n"), lang);
    let i = 0, j = 0;
    let n = startNewLine || 0;
    return lines.map(([mk]) => {
      if (mk === "-") return diffRow("del", "", "−", a[i++]);
      if (mk === "+") return diffRow("add", n ? n++ : "", "+", b[j++]);
      i++;
      return diffRow("", n ? n++ : "", "", b[j++]);
    });
  }

  function renderDiff(pairs, path) {
    const lang = langOf(path);
    const rows = [];
    pairs.forEach((p, idx) => {
      if (idx > 0) rows.push(diffNote(`第 ${idx + 1} 处修改`));
      const lines = p.oldStr ? lineDiff(p.oldStr, p.newStr) : (p.newStr ? p.newStr.split("\n").map((l) => ["+", l]) : []);
      rows.push(...renderHunkRows(lines, lang, 0));
    });
    return `<div class="diff no-ln"><div class="diff-rows">${rows.join("")}</div></div>`;
  }

  // Write / 新建文件：带行号和语法高亮的全文代码预览（照 Lane wholeRows）
  function renderWriteCode(content, path) {
    const raw = String(content == null ? "" : content);
    const lang = langOf(path);
    const lines = raw.split("\n");
    const code = hlLines(raw, lang);
    const digits = String(lines.length).length;
    const rows = lines.map((_, idx) => diffRow("", idx + 1, "", code[idx]));
    return `<div class="diff whole" style="--digits:${digits}"><div class="diff-rows">${rows.join("")}</div></div>`;
  }

  // Codex apply_patch 多文件 Diff 渲染
  function renderPatchDiff(patchText) {
    const files = parseApplyPatch(patchText);
    if (!files.length) return "";
    return files.map((f) => {
      const lang = langOf(f.moveTo || f.path);
      const tag = f.op === "add" ? "新建" : f.op === "delete" ? "删除" : (f.moveTo ? `移至 ${f.moveTo}` : "修改");
      const rows = [];
      f.hunks.forEach((h, idx) => {
        if (h.header) rows.push(diffNote(h.header));
        else if (idx > 0) rows.push(diffNote("···"));
        rows.push(...renderHunkRows(h.lines, lang, 0));
      });
      return `<div class="patch-file"><div class="label"><span class="patch-tag">${escapeHtml(tag)}</span> ${escapeHtml(f.path)}</div><div class="diff no-ln"><div class="diff-rows">${rows.join("")}</div></div></div>`;
    }).join("");
  }

  const api = {
    escapeHtml,
    langOf,
    langNamed,
    highlight,
    hlLines,
    lineDiff,
    parseApplyPatch,
    editPairs,
    editStat,
    renderDiff,
    renderWriteCode,
    renderPatchDiff,
  };

  if (typeof module !== "undefined" && module.exports) module.exports = api;
  root.EchoDiff = api;
})(typeof globalThis !== "undefined" ? globalThis : window);
