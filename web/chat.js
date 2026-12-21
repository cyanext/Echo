// L3 会话详情视图：1:1 复刻老回响对话阅读体验 + 增量渲染 + 前端稳定提取要点 {id, turn} + 安全高亮 + 图片路径参数修补。
import { call, on } from './bus.js';
import { extractKeyPoints, findPartOccurrences, turnSearchText } from './chat_index.js';
import { appIconPath, iconHtml } from './icons.js';
import { CHECK_SVG, CLEANED, COPY_SVG, chipsText, render as renderMd } from './markdown.js';
import { api, fileImgUrl, mediaUrl } from './net.js';
import { baseName, filePillHtml, findPaths, glue, isPicture, picPillHtml, picsGridHtml, splitPics } from './refs.js';
import { copyToClipboard } from './shell.js';
import { getState } from './state.js';
import { isLongSystemText, isLongUserText, renderFoldedCard, renderStepBody, renderSteps } from './steps.js';
import { $, blankHtml, debounce, esc, formatBytes, formatDay, formatHM, formatMD, highlightPlainText, toast } from './ui.js';

let loadSeq = 0;
let activeCleanup = null;

const dayKey = d => `${d.getFullYear()}-${d.getMonth()}-${d.getDate()}`;

function renderSession(root, sessionData, opts = {}) {
  activeCleanup?.();
  activeCleanup = null;

  const m = sessionData.meta || {};
  const turns = Array.isArray(sessionData.turns) ? sessionData.turns : [];
  // 必传 path 给 /api/media
  const sessPath = opts.path || sessionData.path || '';
  const local = !!(sessionData.local ?? m.local);
  const cwd = sessionData.cwd || m.cwd || '';
  const picUrl = id => (id ? mediaUrl(sessPath, id) : '');
  const imgUrl = p => (local && p ? fileImgUrl(cwd, p) : '');

  const COPY_BANK = [];
  const stashCopy = text => COPY_BANK.push(String(text ?? '')) - 1;
  const STEPS = [];

  const md = src => renderMd(src, { local, fileImgUrl: imgUrl });
  const tsMark = ts => (ts ? `<i class="ts" data-ts="${esc(ts)}"></i>` : '');

  const asks = turns.filter(t => t.role === 'user').length;
  const branches = sessionData.branches || m.branches || [];
  const parent = sessionData.parent || m.branchOf || null;

  function withPillsHtml(text, imgOut) {
    const found = findPaths(text);
    if (!found.length) return chipsText(text);
    let out = '';
    let last = 0;
    for (const p of found) {
      if (p.start > last) out += chipsText(text.slice(last, p.start));
      const isImg = !p.dir && isPicture(p.path);
      const src = isImg && local ? imgUrl(p.path) : '';
      out += filePillHtml(p.path, p.name, { dir: p.dir, clickable: local, picSrc: src });
      if (src && imgOut && !imgOut.some(x => x.path === p.path)) {
        imgOut.push({ path: p.path, src, name: p.name });
      }
      last = p.end;
    }
    if (last < text.length) out += chipsText(text.slice(last));
    return out;
  }

  function renderUserBubble(t) {
    const text = String(t.text ?? '');
    const pics = Array.isArray(t.pics) ? t.pics : [];
    if (!pics.length && /^!/.test(text)) {
      return { long: false, html: `<div class="bubble shell">${esc(text)}</div>` };
    }
    const long = isLongUserText(text);
    if (long) {
      const picGrid = pics.length
        ? picsGridHtml(pics.map((p, i) => ({ src: picUrl(p.id), w: p.w, h: p.h, name: `图片 ${i + 1}` })))
        : '';
      return { long: true, html: `<div class="bubble">${renderFoldedCard(text, 'user')}${picGrid ? `<div class="fold-pics">${picGrid}</div>` : ''}</div>` };
    }
    const hasPath = findPaths(text).length > 0;
    CLEANED.lastIndex = 0;
    const hasCleaned = CLEANED.test(text);
    if (!pics.length && !hasPath) {
      return { long: false, html: `<div class="bubble${hasCleaned ? ' rich-inline' : ''}">${chipsText(text)}</div>` };
    }

    const parts = splitPics(text, pics.length);
    const shown = new Set();
    const out = [];
    const buildGrid = (idxList, pathImgs) => {
      const items = [];
      for (const n of [...new Set(idxList)].filter(x => !shown.has(x)).sort((a, b) => a - b)) {
        shown.add(n);
        const p = pics[n];
        const src = p ? picUrl(p.id) : '';
        if (src) items.push({ src, w: p.w, h: p.h, name: `图片 ${n + 1}` });
      }
      if (pathImgs?.length) items.push(...pathImgs);
      return items.length ? picsGridHtml(items) : '';
    };

    if (parts.some(p => p.text && p.text.trim())) {
      let line = [];
      let here = [];
      const flush = () => {
        const pathImgs = [];
        if (line.length) {
          const inner = line.map(p => (p.text != null ? withPillsHtml(p.text, pathImgs) : picPillHtml(p.pic, picUrl(pics[p.pic]?.id)))).join('');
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
          if (idx % 2 && (here.length || (local && findPaths(line.map(x => x.text || '').join('')).some(x => !x.dir && isPicture(x.path))))) {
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
    return { long: false, html: `<div class="bubble rich">${out.join('')}</div>` };
  }

  function renderAI(blocks) {
    const out = [];
    let run = [];
    const flush = () => {
      if (run.length) out.push(renderSteps(run, b => STEPS.push(b) - 1, { picUrl }));
      run = [];
    };
    for (const b of blocks) {
      if (b.kind === 'text') {
        flush();
        out.push(tsMark(b._ts) + md(b.text));
      } else {
        run.push(b);
      }
    }
    flush();
    return `<div class="msg ai">${out.join('')}</div>`;
  }

  function replyFooter(k, ts, copyIdx, allowBranch) {
    const d = ts ? new Date(ts) : null;
    const bs = allowBranch ? branches.filter(b => b.turn === k) : [];
    const copyBtn = copyIdx >= 0
      ? `<button class="br-btn msg-copy" type="button" data-copy-i="${copyIdx}" data-tip="复制回复" aria-label="复制回复">${COPY_SVG}</button>`
      : '';
    const brBtn = allowBranch
      ? `<button class="br-btn br-go" type="button" data-tip="从此处分支会话" aria-label="从此处分支会话">${iconHtml('branch')}</button>`
      : '';
    if (!brBtn && !copyBtn && !d) return '';
    return `<div class="br-row${allowBranch && k === asks ? ' last' : ''}${bs.length ? ' has' : ''}" data-turn="${k}">`
      + `${brBtn}${copyBtn}<span class="br-time">${d ? formatHM(d) : ''}</span>`
      + (bs.length
        ? `<span class="br-wrap"><button class="br-n" type="button" aria-expanded="false">${bs.length} 个分支会话</button>`
          + `<div class="br-menu" hidden>${bs.map(b => `<button type="button" data-open="${esc(b.path)}">${esc(b.title || '未命名会话')}</button>`).join('')}</div></span>`
        : '')
      + `</div>`;
  }

  // 始终由前端提取带精确 {id, turn} 的要点（压缩/提交/回顾），确保要点栏点击精准跳转
  const keys = extractKeyPoints(turns);
  const myMsgs = [];
  turns.forEach((t, i) => {
    if (t.role === 'user') {
      t._uid = 'u' + i;
      myMsgs.push({ id: t._uid, turn: i, text: String(t.text || ''), ts: t.ts });
    }
  });

  // 构建惰性渲染片段数组 + 内存检索索引（零同步全量渲染）
  const partOf = [];
  const parts = [];
  const partSearchTexts = [];
  let lastDay = '';
  let userNo = 0;

  for (let i = 0; i < turns.length; i++) {
    const t = turns[i];
    if (t.role === 'user') userNo++;
    const d = t.ts ? new Date(t.ts) : null;
    if (d && !Number.isNaN(+d) && dayKey(d) !== lastDay) {
      lastDay = dayKey(d);
      const label = formatDay(d);
      parts.push(() => `<div class="divider"><span>${esc(label)}</span></div>`);
      partSearchTexts.push({ part: parts.length - 1, text: '', ts: 0 });
    }

    const pIdx = parts.length;
    partOf[i] = pIdx;
    if (t.role === 'assistant') {
      (t.blocks || []).forEach(b => { b._ts = t.ts; });
      let blocks = (t.blocks || []).slice();
      let combinedText = turnSearchText(t);
      const firstTs = t.ts ? Date.parse(t.ts) || 0 : 0;
      while (turns[i + 1] && turns[i + 1].role === 'assistant') {
        const n = turns[++i];
        (n.blocks || []).forEach(b => { b._ts = n.ts; });
        blocks = blocks.concat(n.blocks || []);
        combinedText += '\n' + turnSearchText(n);
        partOf[i] = pIdx;
      }
      let later = false;
      for (let j = i + 1; j < turns.length && turns[j].role !== 'user'; j++) {
        if (turns[j].role === 'assistant') { later = true; break; }
      }
      const k = userNo;
      const ts = turns[i].ts;
      const plainReply = blocks.filter(b => b.kind === 'text' && b.text?.trim()).map(b => b.text.trim()).join('\n\n');
      const copyIdx = plainReply ? stashCopy(plainReply) : -1;
      const allowBranch = k > 0 && !later;
      parts.push(() => renderAI(blocks) + replyFooter(k, ts, copyIdx, allowBranch));
      partSearchTexts.push({ part: pIdx, text: combinedText.toLowerCase(), ts: firstTs });
    } else if (t.role === 'user') {
      const copyIdx = t.text?.trim() ? stashCopy(t.text) : -1;
      parts.push(() => {
        const b = renderUserBubble(t);
        const copyBtn = copyIdx >= 0
          ? `<button class="msg-copy" type="button" data-copy-i="${copyIdx}" data-tip="复制消息" aria-label="复制消息">${COPY_SVG}</button>`
          : '';
        return tsMark(t.ts) + `<div class="msg user${b.long ? ' long' : ''}" id="${t._uid}">${b.html}<div class="msg-meta"><span class="stamp">${d ? formatHM(d) : ''}</span>${copyBtn}</div></div>`;
      });
      partSearchTexts.push({ part: pIdx, text: turnSearchText(t).toLowerCase(), ts: t.ts ? Date.parse(t.ts) || 0 : 0 });
    } else if (t.role === 'command') {
      parts.push(() => `<div class="event">${iconHtml('terminal')}<code>${esc(t.text)}</code></div>`);
      partSearchTexts.push({ part: pIdx, text: String(t.text || '').toLowerCase(), ts: t.ts ? Date.parse(t.ts) || 0 : 0 });
    } else if (t.role === 'recap') {
      parts.push(() => tsMark(t.ts) + `<div class="recap"${t._kid ? ` id="${t._kid}"` : ''}><span class="recap-tag">回顾</span><span class="recap-text">${esc(t.text)}</span><span class="recap-time">${d ? formatHM(d) : ''}</span></div>`);
      partSearchTexts.push({ part: pIdx, text: String(t.text || '').toLowerCase(), ts: t.ts ? Date.parse(t.ts) || 0 : 0 });
    } else if (t.role === 'summary') {
      parts.push(() => tsMark(t.ts) + `<details class="compact"${t._kid ? ` id="${t._kid}"` : ''}><summary><div class="divider"><span>会话在这里压缩过，点开看摘要</span></div></summary>${md(t.text)}</details>`);
      partSearchTexts.push({ part: pIdx, text: String(t.text || '').toLowerCase(), ts: t.ts ? Date.parse(t.ts) || 0 : 0 });
    } else {
      const longSys = isLongSystemText(t.text);
      if (longSys) parts.push(() => `<div class="event system long">${renderFoldedCard(t.text, 'system')}</div>`);
      else parts.push(() => `<div class="event system">${iconHtml('sys')}<span>${chipsText(t.text)}</span></div>`);
      partSearchTexts.push({ part: pIdx, text: '', ts: 0 });
    }
  }

  const s0 = m.start ? new Date(m.start) : null;
  const s1 = m.end ? new Date(m.end) : null;
  let span = '';
  if (s0 && s1) {
    span = `${formatMD(s0)} ${formatHM(s0)} 至 ${dayKey(s0) === dayKey(s1) ? '' : formatMD(s1) + ' '}${formatHM(s1)}`;
  }
  const metaItems = [span, m.gitBranch && m.gitBranch !== 'HEAD' ? m.gitBranch : '', `${asks} 次提问`].filter(Boolean);
  const fromBtn = parent
    ? `<button class="c-branch" type="button" data-open="${esc(parent.path)}" data-turn="${parent.turn || ''}" data-at="${parent.at || ''}">接自「${esc(parent.title)}」第 ${parent.turn || 1} 轮</button>`
    : '';
  const sizeText = typeof m.size === 'number' ? (m.size > 0 ? formatBytes(m.size) : '') : m.size;
  const sideInfo = `<div class="c-side" data-tip="${esc(`${cwd}\n${m.id || ''}`)}"><img class="c-app" src="${appIconPath(m.app)}" alt="">${[m.computer, sizeText].filter(Boolean).map(x => `<span>${esc(x)}</span>`).join('')}</div>`;

  root.innerHTML = `<div class="conv${keys.length ? ' has-keys' : ''}" id="conv">`
    + `<header class="c-head" data-app-drag><div class="c-head-in">`
    + `<div class="c-tt"><div class="c-tt-row"><h1 id="cTitle" title="${esc(m.title || '未命名会话')}">${esc(m.title || '未命名会话')}</h1>${sideInfo}</div>`
    + `<div class="c-meta" id="cMeta">${metaItems.map(x => `<span>${esc(x)}</span>`).join('')}${fromBtn}</div>`
    + `</div>`
    + `<div class="c-actions">`
    + `<label class="c-find" data-tip="会话内查找（⌘F）">${iconHtml('search')}<input id="cSearch" type="search" placeholder="查找对话" autocomplete="off" aria-label="会话内查找"><span class="hits" id="cHits"></span></label>`
    + `<div class="c-menu-wrap"><button class="c-btn" id="cViewBtn" type="button" aria-label="显示选项" aria-haspopup="menu" aria-expanded="false" data-tip="显示选项">${iconHtml('sliders')}</button>`
    + `<div class="c-menu" id="cViewMenu" role="menu" hidden>`
    + `<label><input type="checkbox" id="showThinking" checked><span>思考过程</span></label>`
    + `<label><input type="checkbox" id="showTools" checked><span>工具调用</span></label>`
    + `<label><input type="checkbox" id="showSystem"><span>系统消息</span></label>`
    + `<hr><button type="button" id="expandAllBtn">全部展开</button>`
    + `</div></div>`
    + `<button class="c-btn" id="cCopyResume" type="button" aria-label="复制恢复命令" data-tip="复制恢复命令">${iconHtml('copy')}</button>`
    + (keys.length ? `<button class="c-btn" id="cKeyToggle" type="button" aria-label="要点定位" aria-expanded="false" data-tip="要点定位">${iconHtml('list')}<span class="lbl">要点</span></button>` : '')
    + (myMsgs.length ? `<button class="c-btn" id="cUserToggle" type="button" aria-label="我的消息" aria-expanded="false" data-tip="我的消息">${iconHtml('msgs')}<span class="lbl">我的消息</span></button>` : '')
    + `</div></div></header>`
    + `<div class="c-body">`
    + `<nav class="c-rail left${keys.length ? ' has-items' : ''}" id="cKeyRail" aria-label="要点定位"></nav>`
    + `<div class="c-main" id="cTurns"></div>`
    + `<nav class="c-rail right" id="cUserRail" aria-label="我的消息"></nav>`
    + `</div></div>`;

  const turnsEl = root.querySelector('#cTurns');
  const showThinkingEl = root.querySelector('#showThinking');
  const showToolsEl = root.querySelector('#showTools');
  const showSystemEl = root.querySelector('#showSystem');

  // 图片按需懒加载 Observer
  const picIO = new IntersectionObserver(entries => {
    for (const e of entries) {
      if (!e.isIntersecting) continue;
      const btn = e.target;
      picIO.unobserve(btn);
      const src = btn.dataset.picSrc;
      if (!src) { btn.remove(); continue; }
      const wrap = btn.closest('.pics');
      const isGrid = !!wrap?.classList.contains('grid');
      const isCard = btn.classList.contains('pic-card');
      const canvas = isCard ? (btn.querySelector('.pic-canvas') || btn) : btn;
      const img = document.createElement('img');
      img.alt = btn.dataset.picName || '';
      img.onload = () => {
        if (!isGrid && !btn.dataset.ar && img.naturalWidth && img.naturalHeight) {
          const ar = (img.naturalWidth / img.naturalHeight).toFixed(4);
          btn.style.setProperty('--ar', ar);
          if (isCard && canvas !== btn) canvas.style.setProperty('--ar', ar);
        }
        btn.classList.remove('loading');
      };
      img.onerror = () => {
        if (!isCard || btn.dataset.inlinePill === '1') {
          btn.remove();
          if (!wrap) return;
          const left = wrap.querySelectorAll('.pic').length;
          if (!left) wrap.remove();
          else if (left === 1) { wrap.classList.remove('grid', 'all-failed'); wrap.classList.add('one'); }
          return;
        }
        btn.classList.remove('loading');
        btn.classList.add('pic-failed');
        if (wrap?.classList.contains('grid')) {
          const allCards = [...wrap.querySelectorAll('.pic')];
          if (allCards.length && allCards.every(el => el.classList.contains('pic-failed'))) wrap.classList.add('all-failed');
        }
      };
      img.src = src;
      canvas.prepend(img);
    }
  }, { rootMargin: '300px' });

  function enhanceScope(scope) {
    if (!scope) return;
    scope.querySelectorAll('.bubble.rich:not([data-glued]), .bubble.rich-inline:not([data-glued])').forEach(b => {
      glue(b);
      b.dataset.glued = '1';
    });
    scope.querySelectorAll('.pic.loading:not([data-obs])').forEach(btn => {
      btn.dataset.obs = '1';
      picIO.observe(btn);
    });
  }

  function applyTogglesScope(scope) {
    if (!scope) return;
    const st = !!showThinkingEl?.checked;
    const tl = !!showToolsEl?.checked;
    const sy = !!showSystemEl?.checked;
    scope.querySelectorAll('.step.thinking').forEach(e => { e.hidden = !st; });
    scope.querySelectorAll('.step.tool').forEach(e => { e.hidden = !tl; });
    scope.querySelectorAll('.event.system').forEach(e => { e.hidden = !sy; });
    scope.querySelectorAll('.step-quiet-wrap').forEach(w => {
      w.hidden = !w.querySelector('.step:not([hidden])');
    });
    scope.querySelectorAll('.steps').forEach(g => {
      g.hidden = !g.querySelector('.step:not([hidden])');
    });
  }

  function fillStep(det) {
    const ioEl = det.querySelector(':scope > .io');
    if (ioEl && !ioEl.dataset.done) {
      ioEl.innerHTML = renderStepBody(STEPS[Number(det.dataset.i)], { picUrl });
      ioEl.dataset.done = '1';
      enhanceScope(ioEl);
    }
  }

  // 增量渲染窗口 [lo, hi)
  let lo = 0;
  let hi = 0;
  const above = document.createElement('div');
  const sentinel = document.createElement('div');

  function buildFragment(a, b) {
    const tpl = document.createElement('template');
    tpl.innerHTML = parts.slice(a, b).map((fn, j) => `<i class="pa" id="p${a + j}"></i>${fn()}`).join('');
    const frag = tpl.content;
    applyTogglesScope(frag);
    enhanceScope(frag);
    return frag;
  }

  function drawDown(n) {
    if (hi >= parts.length) return;
    const end = Math.min(parts.length, hi + n);
    sentinel.remove();
    turnsEl.appendChild(buildFragment(hi, end));
    hi = end;
    if (hi < parts.length) turnsEl.appendChild(sentinel);
  }

  function drawUp(n) {
    if (lo <= 0) return;
    const from = Math.max(0, lo - n);
    const scroller = $('viewSession');
    const h0 = scroller ? scroller.scrollHeight : 0;
    const y0 = scroller ? scroller.scrollTop : 0;
    above.remove();
    turnsEl.prepend(buildFragment(from, lo));
    lo = from;
    if (lo > 0) turnsEl.prepend(above);
    if (scroller) scroller.scrollTop = y0 + (scroller.scrollHeight - h0);
  }

  function reach(p) {
    const clamped = Math.max(0, Math.min(parts.length - 1, p));
    if (clamped >= lo && clamped < hi) return;
    if (clamped < lo - 90 || clamped >= hi + 90) {
      turnsEl.innerHTML = '';
      lo = Math.max(0, clamped - 6);
      hi = lo;
      drawDown(40);
      if (lo > 0) turnsEl.prepend(above);
      return;
    }
    if (clamped >= hi) drawDown(clamped - hi + 12);
    else drawUp(lo - clamped + 8);
  }

  const batchIO = new IntersectionObserver(entries => {
    for (const e of entries) {
      if (!e.isIntersecting) continue;
      if (e.target === sentinel) drawDown(60);
      else if (e.target === above) drawUp(40);
    }
  }, { root: $('viewSession'), rootMargin: '900px' });
  batchIO.observe(sentinel);
  batchIO.observe(above);

  const calm = typeof matchMedia === 'function' && matchMedia('(prefers-reduced-motion: reduce)').matches;
  const glide = (el, block = 'start') => {
    el?.scrollIntoView({ block, behavior: calm ? 'auto' : 'smooth' });
  };

  function goTo(part, id) {
    if (/^p\d+$/.test(id)) reach(Math.min(part, Number(id.slice(1))));
    reach(part);
    const el = document.getElementById(id) || document.getElementById('p' + part);
    if (!el) return;
    for (let p = el.parentElement; p && p !== turnsEl; p = p.parentElement) {
      if (p.tagName === 'DETAILS') p.open = true;
    }
    glide(el, 'start');
    let fl = el.classList.contains('pa') ? el.nextElementSibling : el;
    while (fl && fl.classList.contains('ts')) fl = fl.nextElementSibling;
    if (fl) {
      fl.classList.remove('flash');
      void fl.offsetWidth;
      fl.classList.add('flash');
    }
  }

  // 左要点栏（语义化 <button>，条数少时上下居中 + 右侧悬停全文气泡浮层 + 精准跳转）
  const convEl = root.querySelector('#conv');
  const metaEl = root.querySelector('#cMeta');
  const defaultMetaHtml = metaEl ? metaEl.innerHTML : '';
  const keyRail = root.querySelector('#cKeyRail');
  const keyToggle = root.querySelector('#cKeyToggle');
  let kTipEl = null;

  function hideKeyTip() {
    if (kTipEl) {
      kTipEl.remove();
      kTipEl = null;
    }
  }

  function showKeyTip(k, rowBtn) {
    hideKeyTip();
    if (!k || !rowBtn) return;
    const rect = rowBtn.getBoundingClientRect();
    const el = document.createElement('div');
    el.className = 'k-tip';
    const fullText = k.full || (k.kind === 'compact' ? (k.sub || k.label) : k.label) || '';
    const prefix = k.kind === 'recap'
      ? '回顾：'
      : k.kind === 'compact'
        ? '压缩：'
        : k.ver
          ? `<span class="ver">v${esc(k.ver.replace(/^v/i, ''))}</span>`
          : '';
    const timeStr = k.ts ? `${formatMD(k.ts)} ${formatHM(k.ts)}` : '';
    el.innerHTML = `<div class="k-tip-label">${prefix}${esc(fullText)}</div>`
      + (timeStr ? `<div class="k-tip-time">${esc(timeStr)}</div>` : '');
    document.body.appendChild(el);
    const left = Math.min(window.innerWidth - el.offsetWidth - 12, rect.right + 10);
    const top = Math.max(48, Math.min(window.innerHeight - 48, rect.top + rect.height / 2));
    el.style.left = `${Math.round(left)}px`;
    el.style.top = `${Math.round(top)}px`;
    kTipEl = el;
  }

  function updateHeaderKey(k) {
    if (!metaEl) return;
    if (!k) {
      metaEl.classList.remove('key');
      metaEl.innerHTML = defaultMetaHtml;
      return;
    }
    const verHtml = k.ver ? `<span class="ver">v${esc(k.ver.replace(/^v/i, ''))}</span>` : '';
    const tagHtml = !k.ver && (k.kind === 'compact' || k.kind === 'recap')
      ? `<span class="h-tag">${k.kind === 'compact' ? '压缩' : '回顾'}</span>`
      : '';
    const text = k.kind === 'compact' ? (k.sub || k.label) : k.label;
    const timeStr = k.ts ? `${formatMD(k.ts)} ${formatHM(k.ts)}` : '';
    metaEl.classList.add('key');
    metaEl.innerHTML = `<span class="h-key">${verHtml}${tagHtml}${esc(text || '')}</span>`
      + (timeStr ? `<span class="h-time">${esc(timeStr)}</span>` : '');
  }

  const setActiveRailRow = (rail, pred) => rail?.querySelectorAll('.k-row').forEach((r, idx) => r.classList.toggle('on', pred(r, idx)));
  const setKeyOpen = open => {
    keyRail?.classList.toggle('open', open);
    keyToggle?.classList.toggle('on', open);
    keyToggle?.setAttribute('aria-expanded', String(open));
  };

  if (keys.length && keyRail) {
    keyRail.innerHTML = `<div class="r-hd"><span>要点</span><span class="c">${keys.length}</span><button class="icon-btn" id="cKeyClose" type="button" aria-label="收起要点栏">${iconHtml('close')}</button></div>`
      + `<div class="r-scroll"><div class="r-list">${keys.map(k => {
        const tag = k.kind === 'compact' ? '压缩' : k.kind === 'recap' ? '回顾' : (k.ver ? `v${k.ver}` : '');
        const label = k.kind === 'compact' ? (k.sub || '手动压缩') : k.label;
        return `<button class="k-row t-${esc(k.kind)}" type="button" data-k="${esc(k.id)}"><i></i><span class="note">${tag ? `<span class="${k.ver ? 'n-ver' : 'n-tag'}">${esc(tag)}</span>` : ''}<span class="n-text">${esc(label || '')}</span></span></button>`;
      }).join('')}</div></div>`;

    keyRail.addEventListener('mouseover', e => {
      const btn = e.target.closest('[data-k]');
      if (!btn) return;
      const k = keys.find(x => x.id === btn.dataset.k);
      if (k) showKeyTip(k, btn);
    });
    keyRail.addEventListener('mouseleave', hideKeyTip);

    keyRail.addEventListener('click', e => {
      hideKeyTip();
      if (e.target.closest('#cKeyClose')) {
        setKeyOpen(false);
        return;
      }
      const btn = e.target.closest('[data-k]');
      if (!btn) return;
      const idx = keys.findIndex(k => k.id === btn.dataset.k);
      if (idx < 0) return;
      const k = keys[idx];
      const targetPart = partOf[k.turn] ?? 0;
      const prev = keys[idx - 1];
      const start = prev ? Math.min((partOf[prev.turn] ?? 0) + 1, targetPart) : 0;
      goTo(targetPart, k.kind === 'commit' ? 'p' + start : k.id);
      setActiveRailRow(keyRail, r => r === btn);
      updateHeaderKey(k);
      if (window.innerWidth < 1280) setKeyOpen(false);
    });

    keyToggle?.addEventListener('click', () => setKeyOpen(!keyRail.classList.contains('open')));
  }

  // 右我的消息栏（首次展开时惰性挂载列表 DOM，避免长会话隐藏态同步拼接 500+ 行）
  const userRail = root.querySelector('#cUserRail');
  const userToggle = root.querySelector('#cUserToggle');
  let setUserOpen = () => {};
  if (myMsgs.length && userRail) {
    const CAP = 400;
    const renderMsgText = (t, q) => {
      const body = t.length > CAP ? t.slice(0, CAP) : t;
      return highlightPlainText(body, q) + (t.length > CAP ? `…（共 ${t.length} 字）` : '');
    };
    let userRailMounted = false;
    const mountUserRail = () => {
      if (userRailMounted) return;
      userRailMounted = true;
      let lastG = '';
      const rowsHtml = myMsgs.map(a => {
        const g = a.ts ? formatDay(a.ts) : '';
        let prefix = '';
        if (g !== lastG) {
          lastG = g;
          prefix = `<div class="r-group">${esc(g)}</div>`;
        }
        return `${prefix}<button class="k-row${a.text.trim().length <= 6 ? ' short' : ''}" type="button" data-u="${esc(a.id)}">`
          + `<span class="note"><span class="n-text">${renderMsgText(a.text.trim(), '')}</span><span class="n-time">${a.ts ? formatHM(a.ts) : ''}</span></span></button>`;
      }).join('');

      userRail.innerHTML = `<div class="r-hd" data-app-drag><span>我的消息</span><span class="c">${myMsgs.length}</span><button class="icon-btn" id="cUserClose" type="button" aria-label="收起我的消息">${iconHtml('close')}</button></div>`
        + `<label class="r-findw">${iconHtml('search')}<input class="r-find" id="uFind" type="search" placeholder="搜我的消息" autocomplete="off" aria-label="搜我的消息"><span class="r-count" id="uCount"></span></label>`
        + `<div class="r-scroll" id="uScroll">${rowsHtml}<div id="uNone" hidden>${blankHtml('search', '未找到匹配消息', '换个关键词试试', true)}</div></div>`;

      userRail.querySelector('#cUserClose')?.addEventListener('click', () => setUserOpen(false));
      const msgMap = Object.fromEntries(myMsgs.map(a => [a.id, a.text.trim()]));
      const filterMyMsgs = debounce(raw => {
        const q = raw.trim().toLowerCase();
        const rows = [...userRail.querySelectorAll('.k-row')];
        let hits = 0;
        for (const row of rows) {
          const txt = msgMap[row.dataset.u] || '';
          const matched = !q || txt.toLowerCase().includes(q);
          row.classList.toggle('miss', !matched);
          if (matched && q) hits++;
          const nText = row.querySelector('.n-text');
          if (nText) nText.innerHTML = renderMsgText(txt, matched ? raw.trim() : '');
        }
        userRail.querySelectorAll('.r-group').forEach(g => {
          let x = g.nextElementSibling;
          let any = false;
          while (x && !x.classList.contains('r-group') && x.id !== 'uNone') {
            if (!x.classList.contains('miss')) any = true;
            x = x.nextElementSibling;
          }
          g.classList.toggle('miss', !any);
        });
        const cnt = userRail.querySelector('#uCount');
        if (cnt) cnt.textContent = q ? `${hits} 条` : '';
        const none = userRail.querySelector('#uNone');
        if (none) none.hidden = !(q && hits === 0);
      }, 160);
      userRail.querySelector('#uFind')?.addEventListener('input', e => filterMyMsgs(e.target.value));
    };

    setUserOpen = open => {
      if (open) mountUserRail();
      userRail.classList.toggle('open', open);
      convEl?.classList.toggle('urail-open', open);
      userToggle?.classList.toggle('on', open);
      userToggle?.setAttribute('aria-expanded', String(open));
      if (open) setTimeout(() => userRail.querySelector('#uFind')?.focus(), 0);
    };
    userToggle?.addEventListener('click', () => setUserOpen(!userRail.classList.contains('open')));
    userRail.addEventListener('click', e => {
      const btn = e.target.closest('[data-u]');
      if (!btn) return;
      const item = myMsgs.find(a => a.id === btn.dataset.u);
      if (!item) return;
      goTo(partOf[item.turn] ?? 0, item.id);
      setActiveRailRow(userRail, r => r === btn);
      if (window.innerWidth < 1120) setUserOpen(false);
    });
  }

  // 会话内内存索引搜索（支持按 (part, occIdx) 逐处跳转单条长回复中的每个 <mark>，无结果时绝不白屏）
  let matchedOccs = [];
  let matchIdx = -1;
  let currentQuery = '';
  const hitsEl = root.querySelector('#cHits');
  const searchInput = root.querySelector('#cSearch');

  function clearMarks() {
    turnsEl.querySelectorAll('mark').forEach(mk => mk.replaceWith(document.createTextNode(mk.textContent)));
    turnsEl.normalize();
  }

  function highlightInCurrentDom(q, targetPart, targetOcc) {
    clearMarks();
    if (!q) return null;
    const lower = q.toLowerCase();
    const anchor = document.getElementById('p' + targetPart);
    if (!anchor) return null;

    const nodesToMark = [];
    const SAID = '.msg.user .bubble, .msg.ai > .md, .recap-text, details.compact > .md, .event code';
    let curNode = anchor.nextElementSibling;
    while (curNode && !curNode.classList.contains('pa')) {
      const walker = document.createTreeWalker(curNode, NodeFilter.SHOW_TEXT, {
        acceptNode: n => (n.parentElement?.closest(SAID) && !n.parentElement.closest('.step, summary, .fold-head, .code-copy, .msg-meta, .br-row')
          ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_REJECT),
      });
      while (walker.nextNode()) {
        if (walker.currentNode.nodeValue.toLowerCase().includes(lower)) nodesToMark.push(walker.currentNode);
      }
      curNode = curNode.nextElementSibling;
    }

    const created = [];
    for (const node of nodesToMark) {
      const text = node.nodeValue;
      const frag = document.createDocumentFragment();
      let pos = 0;
      let idx;
      while ((idx = text.toLowerCase().indexOf(lower, pos)) !== -1) {
        frag.appendChild(document.createTextNode(text.slice(pos, idx)));
        const mk = document.createElement('mark');
        mk.textContent = text.slice(idx, idx + q.length);
        created.push(mk);
        frag.appendChild(mk);
        pos = idx + q.length;
      }
      frag.appendChild(document.createTextNode(text.slice(pos)));
      node.replaceWith(frag);
    }
    if (!created.length) return null;
    const chosen = created[Math.min(Math.max(0, targetOcc || 0), created.length - 1)];
    chosen.classList.add('current');
    return chosen;
  }

  function jumpToMatch(index) {
    if (!matchedOccs.length) return;
    matchIdx = ((index % matchedOccs.length) + matchedOccs.length) % matchedOccs.length;
    const target = matchedOccs[matchIdx];
    reach(target.part);
    const mk = highlightInCurrentDom(currentQuery, target.part, target.occ);
    if (mk) {
      for (let p = mk.parentElement; p && p !== turnsEl; p = p.parentElement) {
        if (p.tagName === 'DETAILS') { p.open = true; p.hidden = false; }
        if (p.classList?.contains('folded')) {
          p.classList.add('open');
          p.querySelector(':scope > .fold-head')?.setAttribute('aria-expanded', 'true');
        }
      }
      glide(mk, 'center');
    } else {
      goTo(target.part, 'p' + target.part);
    }
    if (hitsEl) hitsEl.textContent = `${matchIdx + 1}/${matchedOccs.length}`;
  }

  function ensureTailRendered() {
    if (hi > lo || !parts.length) return;
    lo = Math.max(0, parts.length - 30);
    hi = lo;
    drawDown(30);
    if (lo > 0) turnsEl.prepend(above);
    const scroller = $('viewSession');
    if (scroller) scroller.scrollTop = scroller.scrollHeight;
  }

  function runInSessionSearch(q, preferAt = 0) {
    currentQuery = String(q || '').trim();
    clearMarks();
    matchedOccs = [];
    matchIdx = -1;
    if (!currentQuery) {
      if (hitsEl) hitsEl.textContent = '';
      ensureTailRendered();
      return;
    }
    matchedOccs = findPartOccurrences(partSearchTexts, currentQuery);
    if (!matchedOccs.length) {
      if (hitsEl) hitsEl.textContent = '无结果';
      ensureTailRendered();
      return;
    }
    let startIdx = 0;
    if (preferAt) {
      const nearIdx = matchedOccs.findIndex(x => x.ts >= preferAt - 2000);
      if (nearIdx >= 0) startIdx = nearIdx;
    }
    jumpToMatch(startIdx);
  }

  const debouncedSearch = debounce(v => runInSessionSearch(v), 180);
  searchInput?.addEventListener('input', e => {
    e.target.parentElement?.classList.toggle('has', !!e.target.value);
    debouncedSearch(e.target.value);
  });
  searchInput?.addEventListener('keydown', e => {
    if (e.key === 'Enter') {
      e.preventDefault();
      if (matchedOccs.length) jumpToMatch(matchIdx + (e.shiftKey ? -1 : 1));
    }
  });

  // 显示菜单 & 全部展开/收起
  const viewBtn = root.querySelector('#cViewBtn');
  const viewMenu = root.querySelector('#cViewMenu');
  let expandedAll = false;
  viewBtn?.addEventListener('click', e => {
    e.stopPropagation();
    const open = viewMenu.hidden;
    viewMenu.hidden = !open;
    viewBtn.classList.toggle('on', open);
    viewBtn.setAttribute('aria-expanded', String(open));
  });
  const onDocClick = e => {
    if (viewMenu && !viewMenu.hidden && !e.target.closest('.c-menu-wrap')) {
      viewMenu.hidden = true;
      viewBtn?.classList.remove('on');
      viewBtn?.setAttribute('aria-expanded', 'false');
    }
    if (!e.target.closest('.br-wrap')) {
      root.querySelectorAll('.br-row.open').forEach(r => {
        r.classList.remove('open');
        const menu = r.querySelector('.br-menu');
        if (menu) menu.hidden = true;
        r.querySelector('.br-n')?.setAttribute('aria-expanded', 'false');
      });
    }
  };
  document.addEventListener('click', onDocClick);

  [showThinkingEl, showToolsEl, showSystemEl].forEach(el => {
    el?.addEventListener('change', () => applyTogglesScope(turnsEl));
  });

  root.querySelector('#expandAllBtn')?.addEventListener('click', e => {
    expandedAll = !expandedAll;
    turnsEl.querySelectorAll('details').forEach(d => {
      if (expandedAll && d.dataset.i) fillStep(d);
      d.open = expandedAll;
    });
    e.currentTarget.textContent = expandedAll ? '全部收起' : '全部展开';
  });

  turnsEl.addEventListener('toggle', e => {
    if (e.target?.dataset?.i && e.target.open) fillStep(e.target);
  }, true);

  const flashCopied = btn => {
    btn.classList.add('done');
    btn.innerHTML = CHECK_SVG;
    clearTimeout(btn._t);
    btn._t = setTimeout(() => {
      btn.classList.remove('done');
      btn.innerHTML = COPY_SVG;
    }, 1500);
  };

  root.addEventListener('click', async e => {
    const pic = e.target.closest('.pic');
    if (pic) {
      if (pic.classList.contains('pic-failed') || ((e.metaKey || e.altKey) && pic.dataset.path)) {
        if (pic.dataset.path) {
          api.openFile(pic.dataset.path, cwd, true).then(r => { if (r?.notice) toast(r.notice); }).catch(err => toast(err?.message || '无法打开文件'));
        }
        return;
      }
      call('dialog:lightbox', {
        src: pic.dataset.picSrc,
        name: pic.dataset.picName || (pic.dataset.path ? baseName(pic.dataset.path) : '图片'),
        path: pic.dataset.path || '',
        cwd,
        local,
      });
      return;
    }

    const ref = e.target.closest('button.ref');
    if (ref && !ref.classList.contains('ref-cleaned') && !ref.classList.contains('ref-static')) {
      if (ref.closest('summary')) { e.preventDefault(); e.stopPropagation(); }
      if (ref.dataset.picSrc && !e.metaKey && !e.altKey) {
        call('dialog:lightbox', {
          src: ref.dataset.picSrc,
          name: ref.dataset.picName || baseName(ref.dataset.path || '图片'),
          path: ref.dataset.path || '',
          cwd,
          local,
        });
        return;
      }
      if (ref.dataset.path) {
        api.openFile(ref.dataset.path, cwd, !!(e.metaKey || e.altKey))
          .then(r => { if (r?.notice) toast(r.notice); })
          .catch(err => toast(err?.message || '无法打开文件'));
        return;
      }
    }

    const fh = e.target.closest('.fold-head');
    if (fh) {
      const box = fh.closest('.folded');
      const open = box.classList.toggle('open');
      fh.setAttribute('aria-expanded', String(open));
      box.closest('.msg.user.long')?.classList.toggle('open', open);
      return;
    }

    const cp = e.target.closest('.code-copy');
    if (cp) {
      const pre = cp.closest('.code')?.querySelector('pre');
      const text = pre ? pre.textContent.replace(/\n$/, '') : '';
      const ok = await copyToClipboard(text);
      if (ok) flashCopied(cp);
      else toast('复制失败，请手动复制');
      return;
    }

    const mc = e.target.closest('.msg-copy');
    if (mc) {
      const text = COPY_BANK[Number(mc.dataset.copyI)] || '';
      if (text) {
        const ok = await copyToClipboard(text);
        if (ok) flashCopied(mc);
        else toast('复制失败，请手动复制');
      }
      return;
    }

    const brGo = e.target.closest('.br-go');
    if (brGo) {
      const row = brGo.closest('.br-row');
      const turnNum = Number(row?.dataset.turn || 1);
      const prompt = `/ech context ${m.id || ''} ${turnNum}`;
      const ok = await copyToClipboard(prompt);
      if (!ok) {
        toast('复制失败，请手动复制');
        return;
      }
      if (row) {
        const prev = row.innerHTML;
        row.classList.add('done');
        row.innerHTML = `<span class="br-ok">${iconHtml('check')}已复制</span><code class="br-cmd">${esc(prompt)}</code><span class="br-hint">新建会话后粘贴发送</span>`;
        setTimeout(() => {
          row.classList.remove('done');
          row.innerHTML = prev;
        }, 3200);
      }
      return;
    }

    const brN = e.target.closest('.br-n');
    if (brN) {
      e.stopPropagation();
      const menu = brN.nextElementSibling;
      const open = menu.hidden;
      menu.hidden = !open;
      brN.setAttribute('aria-expanded', String(open));
      brN.closest('.br-row')?.classList.toggle('open', open);
      return;
    }

    const openTarget = e.target.closest('[data-open]');
    if (openTarget) {
      const at = openTarget.dataset.at ? Number(openTarget.dataset.at) : 0;
      const turn = openTarget.dataset.turn ? Number(openTarget.dataset.turn) : 0;
      call('app:openSession', openTarget.dataset.open, { at, turn });
    }
  });

  root.querySelector('#cCopyResume')?.addEventListener('click', async () => {
    if (!local && !sessionData.hasLocalResume) {
      toast(`此会话位于 ${m.computer || '其他电脑'}，可先在左侧菜单选择「恢复到本机…」`);
      return;
    }
    const cmd = m.resume || `ech resume ${m.id || ''}`;
    const ok = await copyToClipboard(cmd);
    toast(ok ? '已复制恢复命令' : '复制失败，请手动复制');
  });

  // 滚动同步：自动高亮当前要点、动态更新顶栏当前要点，并高亮当前「我的消息」
  const scrollerEl = $('viewSession');
  const syncActiveOnScroll = debounce(() => {
    if (!scrollerEl) return;
    const topLine = scrollerEl.getBoundingClientRect().top + 88;
    if (scrollerEl.scrollTop < 24) {
      updateHeaderKey(null);
      setActiveRailRow(keyRail, (_r, idx) => idx === 0);
      return;
    }
    if (keys.length && keyRail) {
      let curK = keys[0];
      for (const k of keys) {
        const el = document.getElementById(k.id) || document.getElementById('p' + (partOf[k.turn] ?? 0));
        if (el && el.getBoundingClientRect().top <= topLine) curK = k;
      }
      if (curK) {
        updateHeaderKey(curK);
        setActiveRailRow(keyRail, r => r.dataset.k === curK.id);
      }
    }
    if (myMsgs.length && userRail && userRail.classList.contains('open')) {
      let curU = null;
      for (const u of myMsgs) {
        const el = document.getElementById(u.id);
        if (el && el.getBoundingClientRect().top <= topLine + 80) curU = u;
      }
      if (curU) setActiveRailRow(userRail, r => r.dataset.u === curU.id);
    }
  }, 60);
  scrollerEl?.addEventListener('scroll', syncActiveOnScroll, { passive: true });

  const onKeyDown = e => {
    const st = getState();
    if (st.activeView !== 'session' || st.settingsOpen || st.onboardMode) return;
    if ((e.metaKey || e.ctrlKey) && e.shiftKey && e.key.toLowerCase() === 'f') {
      if (myMsgs.length) {
        e.preventDefault();
        setUserOpen(!userRail?.classList.contains('open'));
      }
      return;
    }
    if ((e.metaKey || e.ctrlKey) && !e.altKey && e.key.toLowerCase() === 'f') {
      e.preventDefault();
      searchInput?.focus();
      searchInput?.select();
    }
  };
  document.addEventListener('keydown', onKeyDown);

  activeCleanup = () => {
    hideKeyTip();
    picIO.disconnect();
    batchIO.disconnect();
    scrollerEl?.removeEventListener('scroll', syncActiveOnScroll);
    document.removeEventListener('click', onDocClick);
    document.removeEventListener('keydown', onKeyDown);
  };

  // 初始定位：按搜索词、分支轮次、时间点/版本号或末尾展开
  if (opts.query) {
    if (searchInput) {
      searchInput.value = opts.query;
      searchInput.parentElement?.classList.add('has');
    }
    runInSessionSearch(opts.query, opts.at || 0);
  } else if (opts.turn > 0) {
    let seenUser = 0;
    let targetIdx = -1;
    for (let j = 0; j < turns.length; j++) {
      if (turns[j].role === 'user' || turns[j].role === 'command') {
        seenUser++;
        if (seenUser === opts.turn) {
          targetIdx = j;
          break;
        }
      }
    }
    if (targetIdx >= 0) {
      const tObj = turns[targetIdx];
      goTo(partOf[targetIdx] ?? 0, tObj._uid || ('p' + (partOf[targetIdx] ?? 0)));
    } else {
      ensureTailRendered();
    }
  } else if (opts.at || opts.ver) {
    const byVer = opts.ver && keys.find(k => k.kind === 'commit' && k.ver && (k.ver === opts.ver || k.ver.endsWith(' ' + opts.ver)));
    if (byVer) {
      goTo(partOf[byVer.turn] ?? 0, byVer.id);
    } else {
      let idx = -1;
      turns.forEach((t, j) => {
        if (t.ts && Date.parse(t.ts) <= opts.at) idx = j;
      });
      if (idx >= 0) goTo(partOf[idx] ?? 0, 'p' + (partOf[idx] ?? 0));
      else ensureTailRendered();
    }
  } else {
    ensureTailRendered();
  }
}

export async function openSession(path, opts = {}) {
  const root = $('viewSession');
  if (!root || !path) return;
  activeCleanup?.();
  activeCleanup = null;
  const seq = ++loadSeq;
  root.innerHTML = `<div class="c-main ui-skel">`
    + `<i class="sk" style="width:42%;height:20px;margin:16px 0 12px"></i>`
    + `<i class="sk" style="width:88%;margin:12px 0"></i>`
    + `<i class="sk" style="width:74%;margin:12px 0"></i>`
    + `<i class="sk" style="width:62%;margin:12px 0"></i>`
    + `</div>`;
  try {
    const data = await api.session(path);
    if (seq !== loadSeq) return;
    renderSession(root, data, { ...opts, path });
  } catch (err) {
    if (seq !== loadSeq) return;
    activeCleanup?.();
    activeCleanup = null;
    root.innerHTML = blankHtml('error', '无法读取会话', err?.message || '备份文件可能正在写入或已损坏，请稍后重试');
  }
}

export function initChat() {
  on('state:view', ({ view, sessionPath, query, at, ver, turn }) => {
    if (view === 'session' && sessionPath) {
      openSession(sessionPath, { query, at, ver, turn });
    } else {
      loadSeq++;
      activeCleanup?.();
      activeCleanup = null;
    }
  });
}
