// 对话正文。数据格式见 EchoExport.swift（EchoTranscript.webJSON）。
// 应用里数据来自 echo://app/session.json（EchoWeb.swift 的 EchoScheme），复制恢复命令交给 Swift 写剪贴板；
// 设计稿 设计/浏览窗口/ 先放好 window.SESSION 再引用本文件。
(function () {
  const root = typeof document === "undefined" ? null : document.getElementById("conv");

  const ICON = {
    find: '<svg viewBox="0 0 24 24"><circle cx="11" cy="11" r="6.5"/><path d="m20 20-4.2-4.2"/></svg>',
    view: '<svg viewBox="0 0 24 24"><path d="M4 7h10M18 7h2M4 17h4M12 17h8"/><circle cx="16" cy="7" r="2"/><circle cx="10" cy="17" r="2"/></svg>',
    copy: '<svg viewBox="0 0 24 24"><rect x="8" y="8" width="12" height="12" rx="2.5"/><path d="M16 8V6.5A2.5 2.5 0 0 0 13.5 4h-7A2.5 2.5 0 0 0 4 6.5v7A2.5 2.5 0 0 0 6.5 16H8"/></svg>',
    chev: '<svg class="chev" viewBox="0 0 24 24"><path d="m9 6 6 6-6 6"/></svg>',
    cmd: '<svg viewBox="0 0 24 24"><path d="m5 8 4 4-4 4M12 17h7"/></svg>',
    branch: '<svg viewBox="0 0 24 24"><circle cx="6.5" cy="5.5" r="2"/><circle cx="6.5" cy="18.5" r="2"/><circle cx="17.5" cy="8.5" r="2"/><path d="M6.5 7.5v9M17.5 10.5c0 4-5 3.5-9.6 6.6"/></svg>',
    check: '<svg viewBox="0 0 24 24"><path d="m5 12.5 4.5 4.5L19 7.5"/></svg>',
    sys: '<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="8"/><path d="M12 11v5M12 8h.01"/></svg>',
    panel: '<svg viewBox="0 0 24 24"><rect x="3.5" y="4.5" width="17" height="15" rx="2.5"/><path d="M14.5 4.5v15"/></svg>',
    close: '<svg viewBox="0 0 24 24"><path d="m7 7 10 10M17 7 7 17"/></svg>',
    msgs: '<svg viewBox="0 0 24 24"><path d="M4.5 16V6.5A2 2 0 0 1 6.5 4.5h8A2 2 0 0 1 16.5 6.5v5a2 2 0 0 1-2 2H8z"/><path d="M19.5 9.5v10l-3-2.5h-6.5a2 2 0 0 1-2-2"/></svg>',
  };

  const Md = typeof window !== "undefined" ? window.EchoMarkdown : null;
  const Steps = typeof window !== "undefined" ? window.EchoSteps : null;
  const Refs = typeof window !== "undefined" ? window.EchoRefs : null;
  const esc = (s) => String(s == null ? "" : s).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));
  // 备份里清理掉的内容（占位「[已清理：类别，原 大小]」，旧版的「[图片已移除]」）显示成统一胶囊或轻标签。用在转义之后的 HTML 上
  const CLEANED = Md ? Md.CLEANED : /\[已清理：([^，\]]+)，原 ([^\]]+)\]|\[(图片|文件)已移除\]/g;
  const chips = Md ? Md.chips : (html) => html.replace(CLEANED, (_, kind, size, old) => `<span class="cleaned">${kind || old}已清理${size ? " · " + size : ""}</span>`);
  const p2 = (n) => String(n).padStart(2, "0");
  const WEEK = "日一二三四五六";
  const hm = (d) => `${p2(d.getHours())}:${p2(d.getMinutes())}`;
  const md0 = (d) => `${d.getMonth() + 1}月${d.getDate()}日`;
  const dayKey = (d) => `${d.getFullYear()}-${d.getMonth()}-${d.getDate()}`;
  const day = (d) => (d.getFullYear() === new Date().getFullYear() ? "" : `${d.getFullYear()}年`) + `${md0(d)} 周${WEEK[d.getDay()]}`;

  // 当前会话媒体上下文（start 初始化）：控制本机路径可点与图片按需代理地址
  let CTX = { local: false, token: "", picUrl: () => "", fileImgUrl: () => "" };
  const COPY_BANK = [];
  const stashCopy = (text) => COPY_BANK.push(String(text == null ? "" : text)) - 1;

  // 完整 Markdown 渲染（marked + DOMPurify + 文件药丸/图片卡片 + 代码高亮 + [已清理] 胶囊，见 markdown.js）
  function md(src) {
    return Md ? Md.render(src, { local: CTX.local, fileImgUrl: CTX.fileImgUrl }) : `<div class="md"><p>${chips(esc(src))}</p></div>`;
  }

  // 思考和工具的内容可能很长，先只记下来，点开时才生成，几千条的会话也不卡
  const STEPS = [];
  let enhanceNode = () => {};
  function fillStep(det) {
    const io = det.querySelector(":scope > .io");
    if (io && !io.dataset.done && Steps) {
      io.innerHTML = Steps.renderStepBody(STEPS[det.dataset.i], { picUrl: CTX.picUrl });
      io.dataset.done = "1";
      enhanceNode(io);
    }
  }
  function renderSteps(steps) {
    return Steps ? Steps.renderSteps(steps, (b) => STEPS.push(b) - 1, { picUrl: CTX.picUrl }) : "";
  }

  // 要点栏的要点（方案 需求文档/版本需求/v0.3.0-浏览窗口改版.html）：标三类
  // 1. 手动压缩：阶段总结的 trigger 是 manual；自动压缩不标
  // 2. 版本提交：同一个「模块 + 版本号」只标最后一次；会话里一次版本提交都没有时，每次提交都标
  // 3. 回顾（Claude 的 recap）：隔 2 小时以上算新的一段，每段留最后一条；手动压缩前 1 小时内有回顾时，压缩那一行用回顾的话，这条回顾不再单列
  const RECAP_GAP = 2 * 3600e3, RECAP_NEAR = 3600e3;
  // 回顾的第一句：到第一个句号或分号为止
  const firstSentence = (s) => { const m = s.replace(/\s+/g, " ").trim().match(/^.+?[。；;!！?？]/); return (m ? m[0] : s).replace(/[。；;]$/, "").slice(0, 80); };
  function keyPoints(turns) {
    const found = [];
    let lastAsk = "", lastShort = "", lastRecap = null;
    const used = new Set();
    turns.forEach((t, i) => {
      if (t.role === "recap") { lastRecap = { t, i }; return; }
      // 手动压缩的说明：压缩前最后一条 10 个字以上的消息（「做吧」这类短确认往前找，跳过 / 命令）
      if (t.role === "user" && !/^\//.test(t.text.trim())) {
        const x = t.text.replace(/\s+/g, " ").trim();
        if (x.length >= 10) lastAsk = x;
        else if (!lastAsk) lastShort = x;
      } else if (t.role === "summary" && t.trigger === "manual") {
        const r = lastRecap && t.ts && lastRecap.t.ts && new Date(t.ts) - new Date(lastRecap.t.ts) <= RECAP_NEAR ? lastRecap : null;
        if (r) used.add(r.i);
        found.push({ obj: t, turn: i, kind: "compact", ts: t.ts, label: "手动压缩", sub: r ? firstSentence(r.t.text) : lastAsk || lastShort || summaryLine(t.text), full: r ? r.t.text : "" });
        lastAsk = lastShort = "";
      } else if (t.role === "assistant") {
        t.blocks.forEach((b) => {
          // git 提交由回响认好（b.commit 说明第一行、b.ver 版本号，和 ech 分段同一套规则），这里不再自己认
          if (b.commit) found.push({ obj: b, turn: i, kind: "commit", ts: t.ts, label: b.commit, ver: b.ver || null });
        });
      }
    });
    // 回顾按 2 小时分段，每段留最后一条（已经用在压缩那一行的不再单列），按位置插回去
    const recaps = turns.map((t, i) => (t.role === "recap" ? { t, i } : null)).filter(Boolean);
    recaps.forEach((r, n) => {
      const next = recaps[n + 1];
      const lastOfRun = !next || !r.t.ts || !next.t.ts || new Date(next.t.ts) - new Date(r.t.ts) > RECAP_GAP;
      if (lastOfRun && !used.has(r.i)) found.push({ obj: r.t, turn: r.i, kind: "recap", ts: r.t.ts, label: firstSentence(r.t.text), full: r.t.text });
    });
    found.sort((a, b) => a.turn - b.turn);
    // 同一个版本标在它最后一次提交的位置：提交是这一版的终点。版本之后没带版本号的提交（「方案：按反馈改…」、小修）
    // 并进这个版本，位置延到下一个版本之前的最后一次提交；说明取这一版第一次提交那句
    const anyVer = found.some((k) => k.ver);
    const last = new Map(), first = new Map();
    let curVer = null;
    found.forEach((k, i) => {
      if (k.kind !== "commit") return;
      if (k.ver) { curVer = k.ver; if (!first.has(k.ver)) first.set(k.ver, k.label); }
      if (curVer) last.set(curVer, i);
    });
    const at = new Map([...last].map(([v, i]) => [i, v]));
    const keys = found.filter((k, i) => k.kind !== "commit" || !anyVer || at.has(i));
    keys.forEach((k) => { if (k.kind === "commit" && anyVer) { k.ver = at.get(found.indexOf(k)); k.label = first.get(k.ver); } });
    keys.forEach((k, n) => { k.id = "k" + n; k.obj._kid = k.id; delete k.obj; });
    return keys;
  }

  // 阶段总结没有压缩前的用户消息可用时，从摘要里取第一句像样的话（跳过开场白、系统标签、半截标题）
  function summaryLine(text) {
    let t = text.replace(/<system-reminder>[\s\S]*?<\/system-reminder>/g, "").replace(/<[^>]+>/g, "");
    const at = t.search(/Summary:/);
    if (at >= 0) t = t.slice(at + 8);
    const clean = (x) => x.replace(/^[\s#>*\-•\d.、)）]+/, "").replace(/\*\*/g, "").trim();
    const good = (x) => x.length >= 10 && !/[:：]$/.test(x) && !/This session is being continued|^(Primary Request and Intent|主要需求和意图|Analysis)$/i.test(x);
    return (t.split("\n").map(clean).find(good) || "").slice(0, 80);
  }

  function renderAI(blocks) {
    const out = [];
    let run = [];
    const flush = () => { if (run.length) out.push(renderSteps(run)); run = []; };
    // 文字块前放一个空的时间标记（不占位置），左栏搜索结果进来时按时间找到这一条
    blocks.forEach((b) => { if (b.kind === "text") { flush(); out.push(tsMark(b._ts) + md(b.text)); } else run.push(b); });
    flush();
    return `<div class="msg ai">${out.join("")}</div>`;
  }

  const tsMark = (ts) => (ts ? `<i class="ts" data-ts="${esc(ts)}"></i>` : "");

  // 用户消息气泡：支持「!」终端命令、长文本折叠、路径文件药丸、[Image #N] 图片药丸与原比例缩略图卡片
  function withPillsHtml(text, imgOut) {
    if (!Refs) return chips(esc(text));
    const found = Refs.findPaths(text);
    if (!found.length) return chips(esc(text));
    let out = "", last = 0;
    for (const p of found) {
      if (p.start > last) out += chips(esc(text.slice(last, p.start)));
      const isImg = !p.dir && Refs.isPicture(p.path);
      const picSrc = isImg && CTX.local ? CTX.fileImgUrl(p.path) : "";
      out += Refs.filePillHtml(p.path, p.name, { dir: p.dir, clickable: CTX.local, picSrc });
      if (picSrc && imgOut && !imgOut.some((x) => x.path === p.path)) {
        imgOut.push({ path: p.path, src: picSrc, name: p.name });
      }
      last = p.end;
    }
    if (last < text.length) out += chips(esc(text.slice(last)));
    return out;
  }

  function renderUserBubble(t) {
    const text = String(t.text == null ? "" : t.text);
    const pics = Array.isArray(t.pics) ? t.pics : [];
    const shell = !pics.length && /^!/.test(text);
    if (shell) return { long: false, html: `<div class="bubble shell">${esc(text)}</div>` };
    const long = Steps ? Steps.isLongUserText(text) : (text.length > 900 || text.split("\n").length > 16);
    if (long && Steps) {
      const picGrid = pics.length && Refs
        ? Refs.picsGridHtml(pics.map((p, i) => ({ src: CTX.picUrl(p.id), w: p.w, h: p.h, name: `图片 ${i + 1}` })))
        : "";
      return { long: true, html: `<div class="bubble">${Steps.renderFoldedCard(text, "user")}${picGrid ? `<div class="fold-pics">${picGrid}</div>` : ""}</div>` };
    }
    const hasPath = Refs && Refs.findPaths(text).length > 0;
    const hasCleaned = (CLEANED.lastIndex = 0, CLEANED.test(text));
    if (!pics.length && !hasPath) {
      return { long: false, html: `<div class="bubble${hasCleaned ? " rich-inline" : ""}">${chips(esc(text))}</div>` };
    }
    if (!Refs) return { long: false, html: `<div class="bubble">${chips(esc(text))}</div>` };

    const parts = Refs.splitPics(text, pics.length);
    const shown = new Set();
    const out = [];
    const embItem = (k) => {
      const p = pics[k];
      return p ? { src: CTX.picUrl(p.id), w: p.w, h: p.h, name: `图片 ${k + 1}` } : null;
    };
    const buildGrid = (idxList, pathImgs) => {
      const items = [];
      const fresh = [...new Set(idxList)].filter((n) => !shown.has(n)).sort((a, b) => a - b);
      for (const n of fresh) {
        shown.add(n);
        const it = embItem(n);
        if (it && it.src) items.push(it);
      }
      if (pathImgs && pathImgs.length) items.push(...pathImgs);
      return items.length ? Refs.picsGridHtml(items) : "";
    };

    if (parts.some((p) => p.text && p.text.trim())) {
      let line = [], here = [];
      const flush = () => {
        const pathImgs = [];
        if (line.length) {
          const inner = line.map((p) => (p.text != null ? withPillsHtml(p.text, pathImgs) : Refs.picPillHtml(p.pic, CTX.picUrl(pics[p.pic] && pics[p.pic].id)))).join("");
          out.push(`<div class="said-line">${inner}</div>`);
        }
        const grid = buildGrid(here, pathImgs);
        if (grid) out.push(grid);
        line = [];
        here = [];
      };
      for (const p of parts) {
        if (p.text == null) { line.push(p); here.push(p.pic); continue; }
        p.text.split(/(\n[ \t]*\n\s*)/).forEach((seg, idx) => {
          if (idx % 2 && (here.length || (CTX.local && Refs.findPaths(line.map((x) => x.text || "").join("")).some((x) => !x.dir && Refs.isPicture(x.path))))) {
            flush();
          } else if (seg) {
            line.push({ text: seg });
          }
        });
      }
      flush();
    }
    const rest = buildGrid(pics.map((_, i) => i), null);
    if (rest) out.push(rest);
    return { long: false, html: `<div class="bubble rich">${out.join("")}</div>` };
  }

  // 每一轮回答下面一行：分支按钮、复制回复、时间和已分出的分支菜单；悬停这一轮时出现，最后一轮一直在
  let BR = { ok: false, total: 0, branches: [] };
  function replyFooter(k, ts, copyIdx, allowBranch) {
    const d = ts ? new Date(ts) : null;
    const bs = allowBranch ? BR.branches.filter((b) => b.turn === k) : [];
    const copyBtn = copyIdx >= 0 ? `<button class="br-btn msg-copy" type="button" data-copy-i="${copyIdx}" data-tip="复制回复">${ICON.copy}</button>` : "";
    const brBtn = allowBranch ? `<button class="br-btn br-go" type="button" data-tip="分支到新聊天">${ICON.branch}</button>` : "";
    if (!brBtn && !copyBtn && !d) return "";
    return `<div class="br-row${allowBranch && k === BR.total ? " last" : ""}${bs.length ? " has" : ""}" data-turn="${k}">${brBtn}${copyBtn}<span class="br-time">${d ? hm(d) : ""}</span>`
      + (bs.length ? `<span class="br-wrap"><button class="br-n" type="button">${bs.length} 个分支对话</button><span class="br-menu" hidden>${bs.map((b) => `<button type="button" data-open="${esc(b.path)}">${esc(b.title)}</button>`).join("")}</span></span>` : "")
      + `</div>`;
  }

  // 每段一个 HTML 片段：日期线、一条消息、一段回复
  // 每段是一个函数，画到它时才生成 HTML（长会话打开时不用先把全部消息排一遍版）
  function render(turns, partOf) {
    const out = [];
    let lastDay = "", userNo = 0;
    for (let i = 0; i < turns.length; i++) {
      const t = turns[i];
      if (t.role === "user") userNo++;
      const d = t.ts ? new Date(t.ts) : null;
      if (d && dayKey(d) !== lastDay) {
        lastDay = dayKey(d);
        const label = day(d);
        out.push(() => `<div class="divider"><span>${label}</span></div>`);
      }
      partOf[i] = out.length;
      if (t.role === "assistant") {
        // 连着的几条回复合成一段
        t.blocks.forEach((b) => { b._ts = t.ts; });
        let blocks = t.blocks.slice();
        while (turns[i + 1] && turns[i + 1].role === "assistant") {
          const n = turns[++i];
          n.blocks.forEach((b) => { b._ts = n.ts; });
          blocks = blocks.concat(n.blocks); partOf[i] = out.length;
        }
        // 这一轮最后一段回复下面放分支按钮（到下一条我的消息之前还有回复的，放在那一段下面）
        let later = false;
        for (let j = i + 1; j < turns.length && turns[j].role !== "user"; j++) if (turns[j].role === "assistant") { later = true; break; }
        const k = userNo, ts = turns[i].ts;
        const plainReply = blocks.filter((b) => b.kind === "text" && b.text && b.text.trim()).map((b) => b.text.trim()).join("\n\n");
        const copyIdx = plainReply ? stashCopy(plainReply) : -1;
        const allowBranch = BR.ok && k > 0 && !later;
        out.push(() => renderAI(blocks) + replyFooter(k, ts, copyIdx, allowBranch));
      } else if (t.role === "user") {
        const copyIdx = t.text && t.text.trim() ? stashCopy(t.text) : -1;
        out.push(() => {
          const b = renderUserBubble(t);
          const copyBtn = copyIdx >= 0 ? `<button class="msg-copy" type="button" data-copy-i="${copyIdx}" data-tip="复制">${ICON.copy}</button>` : "";
          return tsMark(t.ts) + `<div class="msg user${b.long ? " long" : ""}"${t._uid ? ` id="${t._uid}"` : ""}>${b.html}<div class="msg-meta"><span class="stamp">${d ? hm(d) : ""}</span>${copyBtn}</div></div>`;
        });
      } else if (t.role === "command") {
        out.push(() => `<div class="event">${ICON.cmd}<code>${esc(t.text)}</code></div>`);
      } else if (t.role === "recap") {
        // 回顾：Claude 在你离开一阵后写的阶段小结，淡色小卡片，留在原来的位置
        out.push(() => tsMark(t.ts) + `<div class="recap"${t._kid ? ` id="${t._kid}"` : ""}><span class="recap-tag">回顾</span><span class="recap-text">${esc(t.text)}</span><span class="recap-time">${d ? hm(d) : ""}</span></div>`);
      } else if (t.role === "summary") {
        out.push(() => tsMark(t.ts) + `<details class="compact"${t._kid ? ` id="${t._kid}"` : ""}><summary><div class="divider"><span>会话在这里压缩过，点开看摘要</span></div></summary>${md(t.text)}</details>`);
      } else {
        const longSys = Steps && Steps.isLongSystemText(t.text);
        if (longSys) out.push(() => `<div class="event system long">${Steps.renderFoldedCard(t.text, "system")}</div>`);
        else out.push(() => `<div class="event system">${ICON.sys}<span>${chips(esc(t.text))}</span></div>`);
      }
    }
    return out;
  }

  function start(S) {
    const m = S.meta;
    const token = new URLSearchParams(location.search).get("s") || "";
    CTX = {
      local: !!m.local,
      token,
      picUrl: (id) => (token && id ? `pic?s=${encodeURIComponent(token)}&id=${encodeURIComponent(id)}` : ""),
      fileImgUrl: (p) => (m.local && token && p ? `file-img?s=${encodeURIComponent(token)}&path=${encodeURIComponent(p)}` : ""),
    };
    COPY_BANK.length = 0;
    const s0 = m.start ? new Date(m.start) : null, s1 = m.end ? new Date(m.end) : null;
    let span = "";
    if (s0 && s1) span = `${md0(s0)} ${hm(s0)} 至 ${dayKey(s0) === dayKey(s1) ? "" : md0(s1) + " "}${hm(s1)}`;
    const asks = S.turns.filter((t) => t.role === "user").length;
    BR = { ok: !m.trash, total: asks, branches: m.branches || [] };
    const from = m.branchOf ? `<span class="c-branch" data-open="${esc(m.branchOf.path)}" data-at="${m.branchOf.at || ""}">接自「${esc(m.branchOf.title)}」第 ${m.branchOf.turn} 轮</span>` : "";
    const meta = [span, m.gitBranch && m.gitBranch !== "HEAD" ? m.gitBranch : "", `${asks} 次提问`].filter(Boolean);
    // 标题后面一直写：应用图标、电脑、大小（第二行滚动时换成当前要点，这几项不跟着换）
    const side = `<div class="c-side" data-tip="${esc(m.cwd + "\n" + m.id)}"><img class="c-app" src="app-${m.app || "claude"}.svg" alt="">${[m.computer, m.size].filter(Boolean).map((x) => `<span>${esc(x)}</span>`).join("")}</div>`;

    root.innerHTML = `
      <header class="c-head"><div class="c-head-in">
        <div class="c-tt"><div class="c-tt-row"><h1 id="h-title">${esc(m.title)}</h1>${side}</div><div class="c-meta" id="h-meta">${meta.map((x) => `<span>${esc(x)}</span>`).join("")}${from}</div>${m.trash ? `<div class="c-trash">在废纸篓里，只能查看<button class="c-btn" id="purge" type="button">彻底删除</button><button class="c-btn pri" id="restore" type="button">恢复</button></div>` : ""}</div>
        <div class="c-actions">
          <label class="c-find" data-tip="查找（⌘F）">${ICON.find}<input id="search" type="search" placeholder="查找" autocomplete="off"><span class="hits" id="hits"></span></label>
          <div class="c-menu-wrap">
            <button class="c-btn icon" id="view-btn" type="button" data-tip="显示">${ICON.view}</button>
            <div class="c-menu" id="view-menu" hidden>
              <label><input type="checkbox" id="show-thinking" checked>思考过程</label>
              <label><input type="checkbox" id="show-tools" checked>工具调用</label>
              <label><input type="checkbox" id="show-system">系统消息</label>
              <hr><button type="button" id="expand-all">全部展开</button>
            </div>
          </div>
          <button class="c-btn icon${m.trash ? " hidden" : ""}" id="copy-resume" type="button" data-tip="复制恢复命令">${ICON.copy}</button>
          <button class="c-btn hidden" id="utoggle" type="button" data-tip="展开我的消息（⌘⇧F）">${ICON.msgs}<span class="lbl">我的消息</span></button>
        </div>
      </div></header>
      <div class="c-body"><nav class="c-rail left" id="rail"></nav><main class="c-main" id="turns"></main><nav class="c-rail right" id="urail"></nav></div>
      <div class="toast" id="toast"></div>
      <div class="lightbox" id="lightbox" hidden>
        <div class="lb-bar"><span class="lb-name" id="lb-name"></span><div class="lb-acts"><button class="lb-btn" id="lb-reveal" type="button" hidden>在访达中显示</button><button class="lb-btn icon" id="lb-close" type="button" aria-label="关闭">${ICON.close}</button></div></div>
        <div class="lb-stage" id="lb-stage"><img id="lb-img" alt=""></div>
      </div>`;

    const $ = (id) => document.getElementById(id);
    const all = (sel) => root.querySelectorAll(sel);

    // 图片按需懒加载：滚到可视区前 300px 时取图；对齐 Lane 0.9.2：带文件名的融合卡加载失败退化为紧凑静音胶囊保留路径，其余静默移除
    const picIO = new IntersectionObserver((entries) => {
      for (const e of entries) {
        if (!e.isIntersecting) continue;
        const btn = e.target;
        picIO.unobserve(btn);
        const src = btn.dataset.picSrc;
        if (!src) { btn.remove(); continue; }
        const wrap = btn.closest(".pics");
        const isGrid = !!(wrap && wrap.classList.contains("grid"));
        const isCard = btn.classList.contains("pic-card");
        const canvas = isCard ? (btn.querySelector(".pic-canvas") || btn) : btn;
        const img = document.createElement("img");
        img.alt = btn.dataset.picName || "";
        img.onload = () => {
          if (!isGrid && !btn.dataset.ar && img.naturalWidth && img.naturalHeight) {
            const ar = (img.naturalWidth / img.naturalHeight).toFixed(4);
            btn.style.setProperty("--ar", ar);
            if (isCard && canvas !== btn) canvas.style.setProperty("--ar", ar);
          }
          btn.classList.remove("loading");
        };
        img.onerror = () => {
          if (!isCard || btn.dataset.inlinePill === "1") {
            btn.remove();
            if (!wrap) return;
            const left = wrap.querySelectorAll(".pic").length;
            if (!left) { wrap.remove(); return; }
            if (left === 1) { wrap.classList.remove("grid", "all-failed"); wrap.classList.add("one"); }
            else if (wrap.classList.contains("grid")) {
              const rest = [...wrap.querySelectorAll(".pic")];
              wrap.classList.toggle("all-failed", rest.length > 0 && rest.every((el) => el.classList.contains("pic-failed")));
            }
            return;
          }
          btn.classList.remove("loading");
          btn.classList.add("pic-failed");
          if (wrap && wrap.classList.contains("grid")) {
            const allCards = [...wrap.querySelectorAll(".pic")];
            if (allCards.length && allCards.every((el) => el.classList.contains("pic-failed"))) wrap.classList.add("all-failed");
          }
        };
        img.src = src;
        canvas.prepend(img);
      }
    }, { rootMargin: "300px" });

    enhanceNode = (scope) => {
      if (!scope) return;
      if (Refs) {
        scope.querySelectorAll(".bubble.rich:not([data-glued]), .bubble.rich-inline:not([data-glued])").forEach((b) => {
          Refs.glue(b);
          b.dataset.glued = "1";
        });
      }
      scope.querySelectorAll(".pic.loading:not([data-obs])").forEach((btn) => {
        btn.dataset.obs = "1";
        picIO.observe(btn);
      });
    };

    const keys = keyPoints(S.turns);
    const myMsgs = [];   // 你的消息，右边我的消息栏用
    S.turns.forEach((t, i) => { if (t.role === "user") { t._uid = "u" + i; myMsgs.push({ id: t._uid, turn: i, text: t.text, ts: t.ts }); } });
    const partOf = [];
    const parts = render(S.turns, partOf);
    // 段按需画：打开时先画最底下一屏（最新的），往上滚再往前补；从要点、搜索跳进来时从那一段画起。
    // 画好的是连着的一截 [lo, hi)，前后各放一个哨兵，离窗口不到 1200 像素时接着画
    let lo = 0, hi = 0;
    const above = document.createElement("div"), sentinel = document.createElement("div");
    // 每段前放一个锚点 p<段号>：要点栏点一条时跳到这一段的开头
    const html = (a, b) => parts.slice(a, b).map((h, j) => `<i class="pa" id="p${a + j}"></i>${h()}`).join("");
    function draw(n) {   // 往下画 n 段
      if (hi >= parts.length) return;
      const end = Math.min(parts.length, hi + n);
      sentinel.remove();
      $("turns").insertAdjacentHTML("beforeend", html(hi, end));
      hi = end;
      if (hi < parts.length) $("turns").appendChild(sentinel);
      applyToggles();
      enhanceNode($("turns"));
    }
    function drawUp(n) {   // 往上补 n 段，补完看到的内容不动
      if (lo <= 0) return;
      const from = Math.max(0, lo - n), h0 = document.documentElement.scrollHeight, y0 = window.scrollY;
      above.remove();
      $("turns").insertAdjacentHTML("afterbegin", html(from, lo));
      lo = from;
      if (lo > 0) $("turns").prepend(above);
      window.scrollTo(0, y0 + document.documentElement.scrollHeight - h0);
      applyToggles();
      enhanceNode($("turns"));
    }
    // 画到第 p 段；离画好的那截太远时从 p 重新画，中间的不画
    const reach = (p) => {
      if (p >= lo && p < hi) return;
      if (p < lo - 120 || p >= hi + 120) {
        $("turns").innerHTML = ""; lo = hi = p; draw(40);
        if (lo > 0) $("turns").prepend(above);
        return;
      }
      if (p >= hi) draw(p - hi + 1); else drawUp(lo - p);
    };
    const drawAll = () => { drawUp(lo); draw(parts.length); };
    const io = new IntersectionObserver((es) => es.forEach((e) => {
      if (e.isIntersecting) e.target === sentinel ? draw(80) : drawUp(40);
    }), { rootMargin: "1200px" });
    io.observe(sentinel);
    io.observe(above);
    // 要点栏（左，常驻）和我的消息（右，可收起），规范 需求文档/设计规范/设计规范.md「布局」「组件」。两栏共用 makeRail：
    // 栏名一行，下面一行一项；点了跳过去；滚动对话时当前那项变浅蓝，栏跟着把它滚到中间。
    // 窗口窄时要点栏只剩一列短横线，悬停浮出说明；我的消息收起时什么都不显示
    let LINE = 120;   // 标题栏下面那条线，判断读到哪用它；标题换行变高时跟着改（measureHead）
    const posOf = (id, turn) => {
      const el = document.getElementById(id);
      if (!el) return partOf[turn] < lo ? -Infinity : Infinity;   // 还没画出来的：在画好的那截上面还是下面
      return (el.closest("details.steps:not([open])") || el).getBoundingClientRect().top;
    };
    // 量标题栏高度：写进 --head-h（窄模式的起点、跳转停的位置），读到哪的那条线放在标题栏下 48
    const measureHead = () => {
      const h = root.querySelector(".c-head").offsetHeight;
      root.style.setProperty("--head-h", h + "px");
      document.documentElement.style.setProperty("--head-h", h + "px");
      LINE = h + 48;
    };
    // 刚点过的那一栏和滚动停下时的位置，页面没再动时保持点中的那项。点的时候正文还在平滑滚动，
    // 要等滚动停下（150 毫秒没动）才记位置：页面到底时最后几个要点滚不到顶上，按位置算会落到前一个
    let pinned = null, pinT = 0;
    const settle = () => { if (pinned && pinned.y === null) pinned.y = window.scrollY; };
    const pin = (nav) => { pinned = { rail: nav, y: null }; clearTimeout(pinT); pinT = setTimeout(settle, 250); };
    // 两栏固定在窗口两边，正文栏用左右内边距让开：要点栏 240（窗口窄于 1000 时只剩 44 宽的横线）；
    // 我的消息展开 260，正文剩下不到 560 时浮在正文上，收起时什么都不显示
    const layout = () => {
      const W = document.documentElement.clientWidth, L = $("rail"), R = $("urail");
      let lw = 0, rw = 0;
      if (keys.length) { const slim = W < 1000; L.classList.toggle("slim", slim); lw = slim ? 44 : 240; }
      if (myMsgs.length) {
        const open = R.classList.contains("open"), dock = open && W - lw - 260 >= 560;
        R.classList.toggle("float", open && !dock);
        rw = dock ? 260 : 0;
      }
      root.style.paddingLeft = lw + "px";
      root.style.paddingRight = rw + "px";
    };
    // 跳转统一平滑滚动（点我的消息时正文是瞬间跳过去的）。离得超过两屏的先瞬移到目标前一屏再滚，长会话里不会滚很久；
    // 系统开了「减少动态效果」就直接跳
    const calm = window.matchMedia && matchMedia("(prefers-reduced-motion: reduce)").matches;
    const glide = (el, block) => {
      if (calm) return el.scrollIntoView({ block });
      const H = window.innerHeight, d = el.getBoundingClientRect().top - (block === "center" ? H / 2 : 0);
      if (Math.abs(d) > 2 * H) window.scrollBy(0, d - Math.sign(d) * H);
      el.scrollIntoView({ block, behavior: "smooth" });
    };
    // 画到第 part 段，滚到 id 那里（停在标题栏下），闪一下
    const goTo = (part, id) => {
      if (/^p\d+$/.test(id)) reach(Math.min(part, +id.slice(1)));   // 跳到段开头时，那一段也要画出来
      reach(part);
      const el = document.getElementById(id);
      if (!el) return;
      for (let p = el.parentElement; p; p = p.parentElement) {
        if (p.tagName === "DETAILS") p.open = true;
      }
      glide(el, "start");
      // 段的锚点闪它后面那一条；跳过不显示的时间标记 .ts
      let fl = el.classList.contains("pa") ? el.nextElementSibling : el;
      while (fl && fl.classList.contains("ts")) fl = fl.nextElementSibling;
      if (fl) { fl.classList.remove("flash"); void fl.offsetWidth; fl.classList.add("flash"); }
    };

    function makeRail(nav, items, o) {
      let html = "", lastGroup;
      items.forEach((it) => {
        if (it.group !== lastGroup) { html += `<div class="r-group">${it.group && o.groupIcon ? o.groupIcon : ""}${esc(it.group || "")}</div>`; lastGroup = it.group; }
        html += `<div class="k-row ${it.cls}" role="button" data-k="${it.id}"><i></i>${it.icon ? `<span class="ic">${it.icon}</span>` : ""}<div class="note">${it.row}</div></div>`;
      });
      nav.innerHTML = `${o.head}<div class="r-scroll"><div class="r-list">${html}</div></div><div class="tip"></div>`;
      const scroller = nav.querySelector(".r-scroll"), tip = nav.querySelector(".tip");
      // 在栏里滚动只滚栏，不带着正文滚：栏滚到头就停；栏名、搜索框这些不能滚的地方滚轮不起作用
      if (!nav.dataset.trap) {
        nav.dataset.trap = "1";
        nav.addEventListener("wheel", (e) => {
          const sc = e.target.closest(".r-scroll");
          if (!sc) { e.preventDefault(); return; }
          const up = e.deltaY < 0;
          if ((up && sc.scrollTop <= 0) || (!up && sc.scrollTop + sc.clientHeight >= sc.scrollHeight - 1)) e.preventDefault();
        }, { passive: false });
      }
      const rows = [...nav.querySelectorAll(".k-row")];
      const byId = Object.fromEntries(items.map((it) => [it.id, it]));
      // 悬停浮出全文：要点栏的一行会截断，鼠标移上去在栏右边浮出这一条的全文；我的消息栏的气泡已经写全，不浮
      const hasTip = () => nav.classList.contains("left");
      let over = false, current;
      // 当前那项变浅蓝；它不在栏中间 60% 的范围里时滚到中间；鼠标在栏上时不滚，免得和用户自己滚冲突
      const mark = (id) => {
        if (id !== current) {
          current = id;
          rows.forEach((x) => x.classList.toggle("on", x.dataset.k === id));
          if (o.onChange) o.onChange(id && byId[id]);
          if (!id && !over) scroller.scrollTo({ top: 0, behavior: "smooth" });
        }
        const row = id && rows.find((x) => x.dataset.k === id);
        if (!row || over) return;
        const y = row.offsetTop - scroller.scrollTop + row.offsetHeight / 2, h = scroller.clientHeight;
        if (y < h * 0.2 || y > h * 0.8) scroller.scrollTo({ top: row.offsetTop - h / 2 + row.offsetHeight / 2, behavior: "smooth" });
      };
      nav.addEventListener("mouseenter", () => (over = true));
      nav.addEventListener("mouseleave", () => { over = false; tip.classList.remove("show"); });
      nav.addEventListener("click", (e) => {
        const t = e.target.closest("[data-k]");
        if (!t) return;
        o.jump(byId[t.dataset.k]);   // 栏名、搜索框不带 data-k，不会走到这里
        mark(t.dataset.k);
        pin(nav);
        spot();
      });
      nav.addEventListener("mouseover", (e) => {
        const t = e.target.closest(".k-row");
        if (!t || !hasTip()) { tip.classList.remove("show"); return; }
        const it = byId[t.dataset.k];
        const d = it.ts ? new Date(it.ts) : null;
        tip.innerHTML = `<div class="tip-label">${it.tip}</div><div class="tip-time">${d ? md0(d) + " " + hm(d) : ""}</div>`;
        tip.style.top = t.offsetTop - scroller.scrollTop + scroller.offsetTop + t.offsetHeight / 2 + "px";
        tip.style.left = nav.offsetWidth + 4 + "px";   // 贴着栏的右边
        tip.classList.add("show");
      });
      return { nav, mark, cur: o.cur, rows, byId };
    }

    const rails = [];

    // 要点栏：版本、手动压缩、回顾。一个要点是它前面那一段的终点（提交「0.1.0」之前的对话都属于 0.1.0），
    // 所以读到哪，就看前面遇到的下一个要点
    if (keys.length) {
      root.classList.add("has-rail");
      const verOf = (k) => (k.ver || "").split(" ").pop();
      // 分组名：版本提交是模块名；没有版本号的提交是冒号前的短前缀（「方案：…」的「方案」），写一次在上面，每行不再重复
      const PREFIX = /^([^\s:：]{1,6})[:：]\s*/;
      const moduleOf = (k) => {
        if (k.kind !== "commit") return "";
        if (k.ver) return k.ver.split(" ").slice(0, -1).join(" ");
        const p = k.label.match(PREFIX);
        return p ? p[1] : "";
      };
      // 一句做了什么：去掉模块和版本号、「需求：」这类前缀，到第一个括号或分号截住
      const brief = (k) => {
        const mod = moduleOf(k), ver = verOf(k);
        let t = k.label.replace(new RegExp((mod ? mod.replace(/[.*+?^${}()|[\]\\]/g, "\\$&") + "\\s*" : "") + "v?" + ver.replace(/\./g, "\\.")), "");
        t = t.replace(/\s{2,}/g, " ").replace(/^[\s:：、,，-]+/, "").replace(/^[^\s:：]{1,6}[:：]\s*/, "");
        const cut = t.search(/[（(；;]/);
        if (cut >= 6) t = t.slice(0, cut);
        return t.trim();
      };
      const noteText = (k) => {
        if (k.kind === "compact") return `<span class="n-tag">压缩</span><span class="n-text">${esc(k.sub || "")}</span>`;
        if (k.kind === "recap") return `<span class="n-tag">回顾</span><span class="n-text">${esc(k.label)}</span>`;
        if (!k.ver) return `<span class="n-text">${esc(k.label.replace(PREFIX, ""))}</span>`;
        return `<span class="n-ver">${esc(verOf(k))}</span><span class="n-text">${esc(brief(k))}</span>`;
      };
      const full = (k) => (k.kind === "compact" ? `手动压缩：${esc(k.full || k.sub || "")}` : k.kind === "recap" ? `回顾：${esc(k.full)}` : esc(k.label).replace(/(v\d+\.\d+(?:\.\d+)?|\d+\.\d+\.\d+)/i, '<b class="ver">$1</b>'));

      // 标题栏固定两行：标题一直写会话标题；小字写当前所在的要点和时间，读到第一个要点之前写会话的信息
      const homeMeta = $("h-meta").innerHTML;
      $("h-title").title = $("h-title").textContent;   // 标题只占一行，悬停看全文
      const keyLine = (k) => (k.kind === "recap" ? `<span class="h-tag">回顾</span>${esc(k.full)}` : k.kind === "compact" ? `<span class="h-tag">手动压缩</span>${esc(k.full || k.sub || "")}` : full(k));
      const setHead = (k) => {
        const d = k && k.ts ? new Date(k.ts) : null;
        $("h-meta").innerHTML = k ? `<span class="h-key">${keyLine(k)}</span>${d ? `<span class="h-time">${md0(d)} ${hm(d)}</span>` : ""}` : homeMeta;
        $("h-meta").classList.toggle("key", !!k);
        $("h-meta").classList.remove("swap"); void $("h-meta").offsetWidth; $("h-meta").classList.add("swap");
        measureHead();
      };

      rails.push(makeRail($("rail"), keys.map((k) => ({
        id: k.id, ts: k.ts, cls: "t-" + k.kind, group: moduleOf(k), row: noteText(k), tip: full(k),
      })), {
        head: "",
        onChange: (it) => setHead(it && keys.find((k) => k.id === it.id)),
        // 点一项跳到这一段的开头：上一个要点之后
        jump: (it) => {
          const n = keys.findIndex((k) => k.id === it.id), k = keys[n], prev = keys[n - 1];
          let start = prev ? partOf[prev.turn] + 1 : 0;
          start = Math.min(start, partOf[k.turn]);
          goTo(partOf[k.turn], "p" + start);
        },
        cur: () => {
          const next = keys.find((k) => posOf(k.id, k.turn) > LINE);
          return next ? next.id : null;
        },
      }));
    }

    // 我的消息（右，可收起）：顶上搜索框，按天列你的消息，一条一个气泡、内容写全；打字只留下命中的。
    // 消息是一段对话的起点，读到哪就看读过的最后一条；展开收起记在本机，下次照旧
    if (myMsgs.length) {
      root.classList.add("has-urail");
      const dayOf = (ts) => (ts ? day(new Date(ts)) : "");
      const oneLine = (x) => x.replace(/\s+/g, " ").trim();
      // 气泡里写全文；超过 1000 字的截断并写总字数，免得一条占满整栏；搜索命中的字高亮
      const CAP = 1000;
      const msgText = (t, q) => {
        let h = esc(t.length > CAP ? t.slice(0, CAP) : t);
        if (q) h = h.replace(new RegExp(q.replace(/[.*+?^${}()|[\]\\]/g, "\\$&").replace(/[&<>"]/g, (c) => esc(c)), "gi"), (x) => `<mark>${x}</mark>`);
        return h + (t.length > CAP ? `<span class="n-more">…共 ${t.length} 字</span>` : "");
      };
      const r = makeRail($("urail"), myMsgs.map((a) => ({
        id: a.id, ts: a.ts, cls: "t-ask" + (a.text.trim().length <= 6 ? " short" : ""), group: dayOf(a.ts),   // 「发布」「继续」这种短确认淡一些
        row: `<span class="n-text">${msgText(a.text.trim(), "")}</span><span class="n-time">${a.ts ? hm(new Date(a.ts)) : ""}</span>`,
        tip: esc(oneLine(a.text).slice(0, 200)),
      })), {
        head: `<div class="r-hd">我的消息<span class="c">${myMsgs.length}</span><button class="c-btn icon" id="uclose" type="button" data-tip="收起">${ICON.close}</button></div>
          <label class="r-findw">${ICON.find}<input class="r-find" id="ufind" type="search" placeholder="搜我的消息" autocomplete="off"><span class="r-count" id="ucount"></span></label>`,
        jump: (it) => goTo(partOf[myMsgs.find((a) => a.id === it.id).turn], it.id),
        cur: () => {
          let cur = null;
          for (const a of myMsgs) { const y = posOf(a.id, a.turn); if (y > LINE) break; cur = a.id; }
          return cur;
        },
      });
      rails.push(r);
      const nav = r.nav;
      $("utoggle").classList.remove("hidden");
      const setOpen = (open) => {
        nav.classList.toggle("open", open);
        $("utoggle").dataset.tip = open ? "收起我的消息" : "展开我的消息（⌘⇧F）";
        $("utoggle").classList.toggle("on", open);
        try { localStorage.setItem("echo.urail.open", open ? "1" : ""); } catch (e) {}
        layout();
        measureHead();
        if (open) setTimeout(() => $("ufind").focus(), 0);
      };
      let saved = "";
      try { saved = localStorage.getItem("echo.urail.open") || ""; } catch (e) {}
      nav.classList.toggle("open", saved === "1");
      $("utoggle").classList.toggle("on", saved === "1");
      $("utoggle").addEventListener("click", (e) => { e.stopPropagation(); setOpen(!nav.classList.contains("open")); });
      $("uclose").addEventListener("click", () => setOpen(false));
      document.addEventListener("keydown", (e) => { if (e.metaKey && e.shiftKey && (e.key === "f" || e.key === "F")) { e.preventDefault(); setOpen(true); } });
      // 检索：只留下包含关键词的消息，命中的字高亮；没有命中的日期组一起藏起来
      const texts = Object.fromEntries(myMsgs.map((a) => [a.id, a.text.trim()]));
      $("ufind").addEventListener("input", (e) => {
        const raw = e.target.value.trim(), q = raw.toLowerCase();
        let n = 0;
        r.rows.forEach((row) => {
          const t = texts[row.dataset.k], hit = !q || t.toLowerCase().includes(q);
          row.classList.toggle("miss", !hit);
          if (hit && q) n++;
          row.querySelector(".n-text").innerHTML = msgText(t, hit ? raw : "");
        });
        nav.querySelectorAll(".r-group").forEach((g) => {
          let x = g.nextElementSibling, any = false;
          while (x && !x.classList.contains("r-group")) { if (!x.classList.contains("miss")) any = true; x = x.nextElementSibling; }
          g.classList.toggle("miss", !any);
        });
        $("ucount").textContent = q ? `${n} 条` : "";
        let none = nav.querySelector(".r-none");   // 一条都没搜到：缺省页
        if (!none) { none = document.createElement("div"); none.className = "r-none"; none.innerHTML = Blank.html("search", "没有找到", "换个词再搜", true); nav.querySelector(".r-scroll").appendChild(none); }
        none.hidden = !(q && n === 0);
      });
      $("ufind").addEventListener("keydown", (e) => {
        if (e.key === "Escape") { if (e.target.value) { e.target.value = ""; e.target.dispatchEvent(new Event("input")); } else setOpen(false); }
        if (e.key === "Enter") { const first = r.rows.find((x) => !x.classList.contains("miss")); if (first) first.click(); }
      });
    }

    function spot() {
      if (pinned && pinned.y !== null && Math.abs(window.scrollY - pinned.y) >= 4) pinned = null;
      rails.forEach((r) => { if (!pinned || pinned.rail !== r.nav) r.mark(r.cur()); });
    }
    if (rails.length) {
      measureHead();
      layout();
      window.addEventListener("resize", () => { layout(); measureHead(); });
      let ticking = false;
      window.addEventListener("scroll", () => {
        if (pinned && pinned.y === null) { clearTimeout(pinT); pinT = setTimeout(settle, 150); }
        if (!ticking) { ticking = true; setTimeout(() => { spot(); ticking = false; }, 60); } }, { passive: true });
      spot();
    }

    $("turns").addEventListener("toggle", (e) => { if (e.target.dataset && e.target.dataset.i && e.target.open) fillStep(e.target); }, true);

    // 显示开关：一组里的步骤全藏了，这一组也藏
    function applyToggles() {
      all(".step.thinking").forEach((e) => e.classList.toggle("hidden", !$("show-thinking").checked));
      all(".step.tool").forEach((e) => e.classList.toggle("hidden", !$("show-tools").checked));
      all(".event.system").forEach((e) => e.classList.toggle("hidden", !$("show-system").checked));
      all(".step-quiet-wrap").forEach((w) => w.classList.toggle("hidden", !w.querySelector(".step:not(.hidden)")));
      all(".steps").forEach((g) => g.classList.toggle("hidden", !g.querySelector(".step:not(.hidden)")));
    }
    ["show-thinking", "show-tools", "show-system"].forEach((id) => $(id).addEventListener("change", applyToggles));

    $("view-btn").addEventListener("click", (e) => { e.stopPropagation(); $("view-menu").hidden = !$("view-menu").hidden; $("view-btn").classList.toggle("on", !$("view-menu").hidden); });
    document.addEventListener("click", (e) => { if (!e.target.closest(".c-menu")) { $("view-menu").hidden = true; $("view-btn").classList.remove("on"); } });

    let expanded = false;
    $("expand-all").addEventListener("click", () => {
      expanded = !expanded;
      if (expanded) drawAll();
      all("#turns details").forEach((d) => { if (expanded && d.dataset.i) fillStep(d); d.open = expanded; });
      $("expand-all").textContent = expanded ? "全部折叠" : "全部展开";
    });

    const copyText = (text) => {
      if (window.webkit && window.webkit.messageHandlers.echo) window.webkit.messageHandlers.echo.postMessage({ copy: text });
      else if (navigator.clipboard) navigator.clipboard.writeText(text);
    };
    const flashCopied = (btn) => {
      btn.classList.add("done");
      btn.innerHTML = Md ? Md.CHECK_SVG : ICON.check;
      clearTimeout(btn._t);
      btn._t = setTimeout(() => { btn.classList.remove("done"); btn.innerHTML = Md ? Md.COPY_SVG : ICON.copy; }, 1600);
    };

    // 大图灯箱预览
    let lbPath = "";
    function openLightbox(src, name, path) {
      if (!src) return;
      const lb = $("lightbox"), img = $("lb-img");
      lbPath = path || "";
      $("lb-name").textContent = name || (path && Refs ? Refs.baseName(path) : "图片");
      $("lb-reveal").hidden = !(CTX.local && lbPath);
      img.classList.remove("zoomed");
      img.onerror = () => { closeLightbox(); toast("图片无法加载，可能已被移动或删除"); };
      img.src = src;
      lb.hidden = false;
    }
    function closeLightbox() {
      const lb = $("lightbox");
      if (!lb || lb.hidden) return;
      lb.hidden = true;
      $("lb-img").removeAttribute("src");
      lbPath = "";
    }
    $("lb-close").addEventListener("click", closeLightbox);
    $("lb-stage").addEventListener("click", (e) => {
      if (e.target === $("lb-img")) $("lb-img").classList.toggle("zoomed");
      else closeLightbox();
    });
    $("lb-reveal").addEventListener("click", () => { if (lbPath) post({ openFile: lbPath, reveal: true }); });
    document.addEventListener("keydown", (e) => { if (e.key === "Escape" && !$("lightbox").hidden) closeLightbox(); });

    $("turns").addEventListener("click", (e) => {
      const pic = e.target.closest(".pic");
      if (pic) {
        if (pic.classList.contains("pic-failed") || ((e.metaKey || e.altKey) && pic.dataset.path)) {
          if (pic.dataset.path) post({ openFile: pic.dataset.path, reveal: true });
          return;
        }
        openLightbox(pic.dataset.picSrc, pic.dataset.picName, pic.dataset.path);
        return;
      }
      const ref = e.target.closest(".ref");
      if (ref && !ref.classList.contains("ref-cleaned") && !ref.classList.contains("ref-static")) {
        if (ref.closest("summary")) { e.preventDefault(); e.stopPropagation(); }
        if (ref.dataset.picSrc && !e.metaKey && !e.altKey) {
          openLightbox(ref.dataset.picSrc, ref.dataset.picName, ref.dataset.path);
          return;
        }
        if (ref.dataset.path) {
          post({ openFile: ref.dataset.path, dir: ref.dataset.dir === "1", reveal: !!(e.metaKey || e.altKey) });
          return;
        }
      }
      const fh = e.target.closest(".fold-head");
      if (fh) {
        const box = fh.closest(".folded");
        const open = box.classList.toggle("open");
        fh.setAttribute("aria-expanded", String(open));
        const msg = box.closest(".msg.user.long");
        if (msg) msg.classList.toggle("open", open);
        return;
      }
      const cp = e.target.closest(".code-copy");
      if (cp) {
        const host = cp.closest(".code") || cp.closest(".code-wrap");
        const pre = host && host.querySelector("pre");
        const text = pre ? pre.textContent.replace(/\n$/, "") : "";
        copyText(text);
        flashCopied(cp);
        return;
      }
      const mc = e.target.closest(".msg-copy");
      if (mc) {
        const text = COPY_BANK[+mc.dataset.copyI] || "";
        if (text) { copyText(text); flashCopied(mc); }
        return;
      }
      const b = e.target.closest(".more");
      if (!b) return;
      const box = b.closest(".msg");
      box.classList.toggle("open");
      b.textContent = box.classList.contains("open") ? "收起" : "展开全部";
    });

    function toast(msg) {
      const el = $("toast");
      el.textContent = msg;
      el.classList.add("show");
      clearTimeout(toast.t);
      toast.t = setTimeout(() => el.classList.remove("show"), 1800);
    }
    window.echoToast = toast;

    // 废纸篓里那份：「恢复」交给回响放回原处，浏览窗口跟到放回的位置
    const post = (x) => window.webkit && window.webkit.messageHandlers.echo && window.webkit.messageHandlers.echo.postMessage(x);

    // 从这里分支：点分支按钮交给回响复制提示词（顺手备份一次），复制好后这一行显示「✓ 已复制」和提示词，3 秒后或鼠标离开后恢复
    root.addEventListener("click", (e) => {
      const b = e.target.closest(".br-go");
      if (b) { post({ branch: +b.closest(".br-row").dataset.turn, sid: m.id }); return; }
      const n = e.target.closest(".br-n");
      if (n) { e.stopPropagation(); const menu = n.nextElementSibling; menu.hidden = !menu.hidden; n.closest(".br-row").classList.toggle("open", !menu.hidden); return; }
      const o = e.target.closest("[data-open]");
      if (o) post({ open: o.dataset.open, at: +(o.dataset.at || 0) || undefined });
    });
    document.addEventListener("click", (e) => {
      if (e.target.closest(".br-wrap")) return;
      root.querySelectorAll(".br-row.open").forEach((r) => { r.classList.remove("open"); r.querySelector(".br-menu").hidden = true; });
    });
    window.echoBranched = (k, prompt) => {
      const row = root.querySelector(`.br-row[data-turn="${k}"]`);
      if (!row) return;
      const keep = row.innerHTML;
      row.classList.add("done");
      row.innerHTML = `<span class="br-ok">${ICON.check}已复制</span><code class="br-cmd">${esc(prompt)}</code><span class="br-hint">新开会话粘贴发送</span>`;
      let t;
      const back = () => { clearTimeout(t); row.removeEventListener("mouseleave", back); row.classList.remove("done"); row.innerHTML = keep; };
      t = setTimeout(back, 3000);
      setTimeout(() => row.addEventListener("mouseleave", back), 400);
    };
    if (m.trash) {
      $("restore").addEventListener("click", () => post({ restore: m.trash }));
      $("purge").addEventListener("click", () => post({ purge: m.trash }));
    }

    // 只有本机的会话能恢复，另一台电脑的会话只提示在哪台电脑上
    $("copy-resume").addEventListener("click", () => {
      if (!m.local) { toast(`这个会话在 ${m.computer} 上`); return; }
      const cmd = m.resume;   // 恢复命令由回响拼好（EchoResume），这里只复制
      copyText(cmd);
      toast("已复制恢复命令");
    });

    // 会话内查找：只找对话（见 search 里的 SAID），高亮所有命中，回车跳到下一个，命中在折叠的阶段总结里时自动展开
    let marks = [];
    let cur = -1;
    function clearMarks() {
      all("#turns mark").forEach((mk) => mk.replaceWith(document.createTextNode(mk.textContent)));
      $("turns").normalize();
      marks = [];
      cur = -1;
    }
    // go：查完跳到第一个；从左栏搜索结果进来、重新整理后停在原处时不跳，由调用的地方定停在哪
    function search(q, go = true) {
      clearMarks();
      if (!q) { $("hits").textContent = ""; return; }
      const lower = q.toLowerCase();
      drawAll();
      // 只在对话里找：你的消息、AI 回复的正文、回顾、阶段总结；思考过程、工具调用、系统消息、折叠头、复制按钮不找
      const SAID = ".msg.user .bubble, .msg.ai > .md, .recap-text, details.compact > .md";
      const walker = document.createTreeWalker($("turns"), NodeFilter.SHOW_TEXT, {
        acceptNode: (n) => (n.parentElement && n.parentElement.closest(SAID) && !n.parentElement.closest(".step, summary, .fold-head, .code-copy, .msg-meta, .br-row") ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_REJECT),
      });
      const nodes = [];
      while (walker.nextNode()) if (walker.currentNode.nodeValue.toLowerCase().includes(lower)) nodes.push(walker.currentNode);
      nodes.forEach((node) => {
        const text = node.nodeValue;
        const frag = document.createDocumentFragment();
        let pos = 0;
        let idx;
        while ((idx = text.toLowerCase().indexOf(lower, pos)) !== -1) {
          frag.appendChild(document.createTextNode(text.slice(pos, idx)));
          const mk = document.createElement("mark");
          mk.textContent = text.slice(idx, idx + q.length);
          frag.appendChild(mk);
          marks.push(mk);
          pos = idx + q.length;
        }
        frag.appendChild(document.createTextNode(text.slice(pos)));
        node.replaceWith(frag);
      });
      $("hits").textContent = marks.length ? "" : "无结果";
      if (go) next();
    }
    function next() {
      if (!marks.length) return;
      if (cur >= 0) marks[cur].classList.remove("current");
      cur = (cur + 1) % marks.length;
      const mk = marks[cur];
      for (let p = mk.parentElement; p; p = p.parentElement) {
        if (p.tagName === "DETAILS") { p.open = true; p.classList.remove("hidden"); }
        if (p.classList && (p.classList.contains("step") || p.classList.contains("event"))) p.classList.remove("hidden");
        if (p.classList && p.classList.contains("folded")) {
          p.classList.add("open");
          const h = p.querySelector(":scope > .fold-head");
          if (h) h.setAttribute("aria-expanded", "true");
        }
        if (p.classList && p.classList.contains("long")) p.classList.add("open");
      }
      mk.classList.add("current");
      glide(mk, "center");
      $("hits").textContent = `${cur + 1}/${marks.length}`;
    }
    let timer;
    $("search").addEventListener("input", (e) => {
      e.target.parentElement.classList.toggle("has", !!e.target.value);
      clearTimeout(timer);
      timer = setTimeout(() => search(e.target.value.trim()), 200);
    });
    $("search").addEventListener("keydown", (e) => { if (e.key === "Enter") { e.preventDefault(); next(); } });
    document.addEventListener("keydown", (e) => { if ((e.metaKey || e.ctrlKey) && e.key === "f") { e.preventDefault(); $("search").focus(); $("search").select(); } });

    // 从总览点版本或提交进来时带 ?at=毫秒、&v=版本号：先找这个版本的要点（版本要点标在这一版最后一次提交的位置，
    // 往往比打版本号那次提交晚，只按时间找会停到别的版本上）；没带版本号或没找到，跳到离那个时间最近的提交要点（15 分钟内），再没有就跳到那时候正在进行的那一段
    window.echoJump = (at, ver) => {
      const mine = ver && keys.find((k) => k.kind === "commit" && k.ver && (k.ver === ver || k.ver.endsWith(" " + ver)));
      if (mine) return goTo(partOf[mine.turn], mine.id);
      const near = keys.filter((k) => k.kind === "commit" && k.ts).map((k) => [Math.abs(new Date(k.ts) - at), k]).sort((a, b) => a[0] - b[0])[0];
      if (near && near[0] < 15 * 60e3) return goTo(partOf[near[1].turn], near[1].id);
      let i = -1;
      S.turns.forEach((t, j) => { if (t.ts && new Date(t.ts) <= at) i = j; });
      if (i >= 0) goTo(partOf[i], "p" + partOf[i]);
    };

    // 从左栏搜索结果进来：查找关键词，停在 at（命中那一条的时间）那条消息里的第一个命中。
    // 左栏只搜对话，工具调用和思考过程里的命中跳过；找不到时退到那一段之后的第一个。只跳一次，不先滚到第一个再滚回来
    const showFind = (q) => {
      $("search").value = q;
      $("search").parentElement.classList.toggle("has", !!q);
      search(q, false);
    };
    window.echoFind = (q, at) => {
      showFind(q);
      if (!marks.length) return;
      const after = (a) => (mk) => a.compareDocumentPosition(mk) & Node.DOCUMENT_POSITION_FOLLOWING;
      const said = (mk) => !mk.closest(".step");
      let k = -1;
      if (at) {
        const tm = [...all("#turns i.ts")].find((x) => Date.parse(x.dataset.ts) >= at - 2);
        k = tm ? marks.findIndex((mk) => after(tm)(mk) && said(mk)) : -1;
        if (k < 0) {
          let i = -1;
          S.turns.forEach((t, j) => { if (t.ts && new Date(t.ts) <= at) i = j; });
          const a = i >= 0 && $("p" + partOf[i]);
          k = a ? marks.findIndex(after(a)) : -1;
        }
      }
      cur = Math.max(k, 0) - 1;
      next();
    };

    // 打开会话停在最底下一条（最新的）；没带跳转位置时打开就在这里
    window.echoEnd = () => {
      if (parts.length - hi > 40) { $("turns").innerHTML = ""; lo = hi = parts.length; }   // 离底下还远：从底下重新画，中间的不画
      draw(parts.length - hi);
      if (hi - lo < 30) drawUp(30 - (hi - lo));
      window.scrollTo(0, document.documentElement.scrollHeight);
    };

    // 正在进行的会话又写了，应用重新整理这一页：先问读到哪（最后一个滚过窗口顶的段锚点和它的位置）、页面里查找的词和查到第几个，
    // 新页面停回原处，不跳回搜索命中的那一处；停在最底下时新页面也停在最底下，跟着看新消息
    let touched = 0, scrolled = 0;   // 用户最后一次滚轮、按键、按下鼠标，和页面最后一次滚动的时间
    ["wheel", "keydown", "mousedown"].forEach((ev) => addEventListener(ev, () => (touched = Date.now()), { passive: true, capture: true }));
    addEventListener("scroll", () => (scrolled = Date.now()), { passive: true });
    window.echoKeep = () => {
      if (Date.now() - touched < 1200 || Date.now() - scrolled < 300) return "busy";   // 正在滚，等停下再换页
      let p = 0, y = 0;
      all("#turns i.pa").forEach((a) => { const t = a.getBoundingClientRect().top; if (t <= 0) { p = +a.id.slice(1); y = t; } });
      const q = $("search").value.trim(), end = window.scrollY + window.innerHeight >= document.documentElement.scrollHeight - 4;
      return `&keep=${end ? "end" : p + "," + Math.round(y)},${cur}` + (q ? "&q=" + encodeURIComponent(q) : "");
    };
    const keepAt = (keep, q) => {
      const f = keep.split(","), end = f[0] === "end", c = +f[f.length - 1], p = +f[0], y = +f[1];
      if (q) {
        showFind(q);
        if (marks[c]) { cur = c; marks[c].classList.add("current"); $("hits").textContent = `${c + 1}/${marks.length}`; }
      }
      if (end) return window.echoEnd();
      reach(p);
      const a = $("p" + p);
      if (a) window.scrollTo(0, a.getBoundingClientRect().top + window.scrollY - y);
    };

    const params = new URLSearchParams(location.search);
    const at0 = +params.get("at"), q0 = params.get("q"), v0 = params.get("v"), keep0 = params.get("keep");
    if (keep0) keepAt(keep0, q0);   // 不等下一轮：页面第一次画出来就在原处，不先闪一下开头
    else if (q0) setTimeout(() => window.echoFind(q0, at0), 0);
    else if (at0) setTimeout(() => window.echoJump(at0, v0), 0);
    else window.echoEnd();   // 不等下一轮：页面第一次画出来就在最底下
  }

  // 回归测试（tests/timeline_test.js）在 node 里加载本文件，取时间轴的规则
  if (typeof module !== "undefined") { module.exports = { summaryLine, keyPoints }; return; }
  // 加载占位：会话还在整理时（长会话要一两秒）应用先打开 ?skel，画几块灰的消息，整块一起呼吸
  const skeleton = () => {
    const ask = `<div class="sk-u"><i class="sk"></i></div>`, reply = `<div class="sk-a">${"<i class=\"sk\"></i>".repeat(4)}</div>`;
    root.innerHTML = `<div class="c-skel"><header class="c-head"><div class="c-head-in"><div class="c-tt"><i class="sk"></i><i class="sk"></i></div></div></header>
      <main class="c-main">${(ask + reply).repeat(3)}</main></div>`;
  };
  if (window.SESSION) start(window.SESSION);
  else if (new URLSearchParams(location.search).has("skel")) skeleton();
  else fetch("session.json" + location.search).then((r) => r.json()).then(start)
    .catch(() => { document.body.innerHTML = Blank.html("error", "这个会话读不出来", "备份文件可能正在写入或已损坏，稍后再打开试试"); });
})();
