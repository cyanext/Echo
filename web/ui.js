// 基础 UI 工具：DOM 辅助、纯文本安全高亮、防抖、轻提示、悬浮提示、缺省页、格式化与外壳外观初始化。
import { duotoneIconHtml, icon, logoMarkHtml } from './icons.js';
import { isMacShell, isWindowsShell, mountWindowsChrome, syncShellTheme } from './shell.js';

export const $ = id => document.getElementById(id);

export function esc(s) {
  return String(s == null ? '' : s).replace(/[&<>"']/g, c => ({
    '&': '&amp;',
    '<': '&lt;',
    '>': '&gt;',
    '"': '&quot;',
    "'": '&#39;',
  }[c]));
}

/**
 * 在纯文本中定位关键词再逐段 HTML 转义，彻底杜绝搜索 amp/quot/lt 等词时劈碎 HTML 实体导致乱码。
 */
export function highlightPlainText(text, query, tag = 'mark', cls = '') {
  const src = String(text ?? '');
  const q = String(query ?? '').trim();
  if (!q) return esc(src);
  const lowerSrc = src.toLowerCase();
  const lowerQ = q.toLowerCase();
  if (!lowerQ) return esc(src);

  const openTag = cls ? `<${tag} class="${cls}">` : `<${tag}>`;
  const closeTag = `</${tag}>`;
  let out = '';
  let pos = 0;
  let idx;
  while ((idx = lowerSrc.indexOf(lowerQ, pos)) !== -1) {
    if (idx > pos) out += esc(src.slice(pos, idx));
    out += `${openTag}${esc(src.slice(idx, idx + q.length))}${closeTag}`;
    pos = idx + q.length;
  }
  if (pos < src.length) out += esc(src.slice(pos));
  return out;
}

export function h(tag, props = {}, ...children) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(props)) {
    if (v == null || v === false) continue;
    if (k === 'class') el.className = v;
    else if (k === 'dataset') Object.assign(el.dataset, v);
    else if (k.startsWith('on')) el.addEventListener(k.slice(2).toLowerCase(), v);
    else if (k in el && !k.startsWith('aria-') && k !== 'role') el[k] = v;
    else el.setAttribute(k, v);
  }
  for (const c of children.flat()) {
    if (c != null && c !== false) el.append(c);
  }
  return el;
}

export function debounce(fn, wait = 180) {
  let timer = 0;
  return (...args) => {
    clearTimeout(timer);
    timer = setTimeout(() => fn(...args), wait);
  };
}

export function formatBytes(n) {
  const num = Number(n) || 0;
  if (num <= 0) return '0 B';
  if (num < 1024) return `${num} B`;
  let v = num;
  for (const u of ['KB', 'MB', 'GB', 'TB']) {
    v /= 1024;
    if (v < 1000 || u === 'TB') return `${v < 10 ? v.toFixed(1) : Math.round(v)} ${u}`;
  }
  return `${num} B`;
}

const WEEK = '日一二三四五六';
const p2 = n => String(n).padStart(2, '0');

export function formatHM(ts) {
  if (!ts) return '';
  const d = ts instanceof Date ? ts : new Date(ts);
  if (Number.isNaN(+d)) return '';
  return `${p2(d.getHours())}:${p2(d.getMinutes())}`;
}

export function formatMD(ts) {
  if (!ts) return '';
  const d = ts instanceof Date ? ts : new Date(ts);
  if (Number.isNaN(+d)) return '';
  return `${d.getMonth() + 1}月${d.getDate()}日`;
}

export function formatDay(ts) {
  if (!ts) return '';
  const d = ts instanceof Date ? ts : new Date(ts);
  if (Number.isNaN(+d)) return '';
  const yr = d.getFullYear() === new Date().getFullYear() ? '' : `${d.getFullYear()}年`;
  return `${yr}${d.getMonth() + 1}月${d.getDate()}日 周${WEEK[d.getDay()]}`;
}

/** 1:1 对齐老回响 EchoTime.short：今天 HH:mm / 昨天 HH:mm / M月d日 HH:mm / yyyy年M月d日 */
export function formatRelativeTime(ts) {
  if (!ts) return '';
  const d = ts instanceof Date ? ts : new Date(ts);
  if (Number.isNaN(+d)) return '';
  const now = new Date();
  const today0 = new Date(now.getFullYear(), now.getMonth(), now.getDate());
  const d0 = new Date(d.getFullYear(), d.getMonth(), d.getDate());
  const diffDays = Math.round((today0 - d0) / 86400e3);
  if (diffDays === 0) return `今天 ${formatHM(d)}`;
  if (diffDays === 1) return `昨天 ${formatHM(d)}`;
  if (d.getFullYear() === now.getFullYear()) return `${d.getMonth() + 1}月${d.getDate()}日 ${formatHM(d)}`;
  return `${d.getFullYear()}年${d.getMonth() + 1}月${d.getDate()}日`;
}

const BLANK_ART = {
  empty: 'assets/blank-empty.svg',
  search: 'assets/blank-search.svg',
  error: 'assets/blank-error.svg',
};

export function blankHtml(kind, title, desc = '', small = false, actionText = '') {
  const art = BLANK_ART[kind] || BLANK_ART.empty;
  return `<div class="blank${small ? ' small' : ''}">`
    + `<img class="art" src="${art}" alt="" aria-hidden="true">`
    + `<strong>${esc(title)}</strong>`
    + (desc ? `<p>${esc(desc)}</p>` : '')
    + (actionText ? `<button class="btn primary blank-act" type="button">${esc(actionText)}</button>` : '')
    + `</div>`;
}

let toastTimer = 0;
export function toast(msg, duration = 2200) {
  const el = $('toast');
  if (!el) return;
  el.textContent = String(msg || '');
  el.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => {
    el.hidden = true;
  }, duration);
}

export function setMenu(open) {
  const app = $('app');
  const scrim = $('scrim');
  if (!app) return;
  app.classList.toggle('menu', !!open);
  if (scrim) scrim.hidden = !open;
}

export function toggleDesktopSidebar() {
  const app = $('app');
  if (!app) return;
  const shut = app.classList.toggle('side-shut');
  try { localStorage.setItem('echo.sideShut', shut ? '1' : ''); } catch { /* 忽略 */ }
}

let tipEl = null;
let tipTarget = null;
let tipTimer = 0;

function hideTip() {
  clearTimeout(tipTimer);
  tipTarget = null;
  if (tipEl) tipEl.hidden = true;
}

function showTip(target) {
  if (!tipEl || !target) return;
  const lb = $('lightbox');
  if (lb && !lb.hidden) {
    hideTip();
    return;
  }
  const text = target.dataset.tip;
  if (!text) return;
  tipEl.textContent = text;
  tipEl.classList.toggle('multi', text.includes('\n'));
  tipEl.hidden = false;
  const rect = target.getBoundingClientRect();
  const tw = tipEl.offsetWidth;
  const th = tipEl.offsetHeight;
  let left = rect.left + rect.width / 2 - tw / 2;
  left = Math.max(8, Math.min(window.innerWidth - tw - 8, left));
  let top = rect.top - th - 8;
  if (top < 8) top = rect.bottom + 8;
  tipEl.style.left = `${Math.round(left)}px`;
  tipEl.style.top = `${Math.round(top)}px`;
}

function initTips() {
  if (tipEl || typeof document === 'undefined') return;
  tipEl = $('uiTip');
  if (!tipEl) return;
  if (!matchMedia('(hover: hover) and (pointer: fine)').matches) return;
  document.addEventListener('mouseover', e => {
    const t = e.target?.closest?.('[data-tip]');
    if (!t) { hideTip(); return; }
    if (t === tipTarget) return;
    tipTarget = t;
    clearTimeout(tipTimer);
    tipTimer = setTimeout(() => showTip(t), 280);
  });
  document.addEventListener('mouseout', e => {
    if (tipTarget && !tipTarget.contains(e.relatedTarget)) hideTip();
  });
  document.addEventListener('mousedown', hideTip, true);
  document.addEventListener('scroll', hideTip, true);
}

let inited = false;
export function initUi() {
  if (inited || typeof document === 'undefined') return;
  inited = true;

  if (isMacShell()) document.documentElement.classList.add('mac');
  if (isWindowsShell()) {
    document.documentElement.classList.add('win');
    mountWindowsChrome();
  }

  if (window.echoTheme) {
    syncShellTheme(window.echoTheme.get());
    window.addEventListener('echothemechange', e => {
      syncShellTheme(e.detail?.choice || window.echoTheme.get());
    });
  }

  const searchIc = $('searchIcon');
  if (searchIc) searchIc.innerHTML = duotoneIconHtml('search', false, 15);

  const logoBtn = $('logoMenuBtn');
  if (logoBtn && !logoBtn.querySelector('svg')) logoBtn.innerHTML = logoMarkHtml(14);

  const staticIcons = [
    ['searchClear', 'close'],
    ['backupBtn', 'refresh'],
    ['menuBtn', 'menu'],
    ['settingsBack', 'left'],
    ['settingsClose', 'close'],
    ['lbClose', 'close'],
  ];
  for (const [id, name] of staticIcons) {
    const el = $(id);
    if (el && !el.querySelector('svg')) el.append(icon(name));
  }

  try {
    const savedW = localStorage.getItem('echo.sideWidth');
    if (savedW) document.documentElement.style.setProperty('--side-drag', `${savedW}px`);
    if (localStorage.getItem('echo.sideShut') === '1') $('app')?.classList.add('side-shut');
  } catch { /* 忽略 */ }

  const grip = $('sideGrip');
  if (grip) {
    grip.addEventListener('pointerdown', e => {
      e.preventDefault();
      const app = $('app');
      app?.classList.add('side-drag');
      const onMove = ev => {
        const w = Math.max(200, Math.min(420, ev.clientX));
        document.documentElement.style.setProperty('--side-drag', `${w}px`);
        try { localStorage.setItem('echo.sideWidth', String(Math.round(w))); } catch { /* 忽略 */ }
      };
      const onUp = () => {
        app?.classList.remove('side-drag');
        window.removeEventListener('pointermove', onMove);
        window.removeEventListener('pointerup', onUp);
      };
      window.addEventListener('pointermove', onMove);
      window.addEventListener('pointerup', onUp);
    });
    grip.addEventListener('dblclick', () => {
      document.documentElement.style.removeProperty('--side-drag');
      try { localStorage.removeItem('echo.sideWidth'); } catch { /* 忽略 */ }
    });
  }

  if (matchMedia('(hover: hover) and (pointer: fine)').matches) {
    const timers = new Map();
    document.addEventListener('scroll', e => {
      const el = e.target === document ? document.documentElement : e.target;
      if (!el?.classList) return;
      el.classList.add('scrolling');
      clearTimeout(timers.get(el));
      timers.set(el, setTimeout(() => {
        el.classList.remove('scrolling');
        timers.delete(el);
      }, 900));
    }, { capture: true, passive: true });
  }

  initTips();
}
