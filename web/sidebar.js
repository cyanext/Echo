// L3 侧栏模块：1:1 复刻老回响 EchoBrowserSidebar + EchoBrowser footer + EchoDateMenu + 左栏就地全文搜索。
import { call, on } from './bus.js';
import { appDisplayName, appIconPath, duotoneIconHtml, iconHtml } from './icons.js';
import { api } from './net.js';
import { copyToClipboard, isMacShell, isWindowsShell, revealInFinder } from './shell.js';
import {
  DATE_PRESETS,
  buildDirTree,
  computeDateRange,
  dateFullLabel,
  dateShortLabel,
  dirContainsPath,
  parentFolderHint,
  sessionTimeMs,
  shortRole,
} from './sidebar_tree.js';
import { getState, setFilters, setSidebarTrashMode } from './state.js';
import { $, blankHtml, debounce, esc, formatHM, formatRelativeTime, highlightPlainText, setMenu, toast } from './ui.js';

const openDirState = new Map(); // path -> boolean
const expandedDirLimits = new Set();
const searchMoreGroups = new Set();
const pickedPaths = new Set(); // ⌘ / ⇧ 多选会话路径集合
let pickAnchor = '';
let dragPaths = [];
const DEFAULT_DIR_LIMIT = 5;

let sideSearchSeq = 0;
let sideSearchState = { query: '', running: false, groups: [], total: 0, capped: false, pickKey: '', error: '' };

function availableMonths() {
  const { sessionsData } = getState();
  const base = sessionsData.allMonths?.length ? sessionsData.allMonths : (sessionsData.months || []);
  return new Set(base);
}

function isDirOpen(node, level, currentSessionPath) {
  if (openDirState.has(node.path)) return openDirState.get(node.path);
  return level === 0 || dirContainsPath(node, currentSessionPath);
}

// ---------- 顶栏紧凑筛选按钮与 EchoPickMenu / EchoDateMenu ----------

let activePickKind = '';
let pickMenuKeyCleanup = null;

function closePickMenu() {
  const layer = $('popLayer');
  activePickKind = '';
  if (pickMenuKeyCleanup) {
    const fn = pickMenuKeyCleanup;
    pickMenuKeyCleanup = null;
    fn();
  }
  if (layer && layer.querySelector('.pick-menu')) {
    layer.hidden = true;
    layer.innerHTML = '';
  }
}

function bindPickMenuDismiss(layer) {
  const onKey = e => {
    if (e.key === 'Escape') {
      e.preventDefault();
      closePickMenu();
    }
  };
  const onBackdrop = e => {
    if (e.target === layer) closePickMenu();
  };
  document.addEventListener('keydown', onKey);
  layer.addEventListener('click', onBackdrop);
  pickMenuKeyCleanup = () => {
    document.removeEventListener('keydown', onKey);
    layer.removeEventListener('click', onBackdrop);
  };
}

function openDateMenu(anchor) {
  const layer = $('popLayer');
  if (!layer) return;
  const { filters } = getState();
  const selected = filters.datePreset || '';
  const months = availableMonths();
  const now = new Date();
  const thisYear = now.getFullYear();
  const thisMonth = now.getMonth() + 1;
  let pickerOpen = selected.startsWith('m');
  let viewYear = selected.startsWith('m') ? (Number(selected.slice(1, 5)) || thisYear) : thisYear;
  const minYear = Math.min(thisYear, ...[...months].map(k => Number(k.slice(1, 5)) || thisYear));

  const menu = document.createElement('div');
  menu.className = 'pick-menu date-menu';
  menu.setAttribute('role', 'menu');

  const renderMenu = () => {
    const isMonth = selected.startsWith('m');
    let html = DATE_PRESETS.map(p => {
      const on = selected === p.id;
      return `<button class="pick-item${on ? ' on' : ''}" type="button" role="menuitemradio" aria-checked="${on}" data-date-val="${esc(p.id)}">`
        + `<span class="pi-name">${esc(p.label)}</span>`
        + (on ? iconHtml('check', 'pi-ck') : '')
        + `</button>`;
    }).join('');

    html += `<button class="date-month-trigger${isMonth ? ' on' : ''}${pickerOpen ? ' open' : ''}" type="button" id="dmTrigger">`
      + `<span>${esc(isMonth ? dateFullLabel(selected) : '选择月份')}</span>`
      + `${duotoneIconHtml('calendar', isMonth, 15)}`
      + `</button>`;

    if (pickerOpen) {
      html += `<div class="month-picker">`
        + `<div class="mp-head">`
        + `<button class="mp-nav" type="button" id="mpPrevY"${viewYear <= minYear ? ' disabled' : ''} aria-label="上一年">${iconHtml('left')}</button>`
        + `<span class="mp-year">${viewYear} 年</span>`
        + `<button class="mp-nav" type="button" id="mpNextY"${viewYear >= thisYear ? ' disabled' : ''} aria-label="下一年">${iconHtml('right')}</button>`
        + `</div>`
        + `<div class="mp-grid">${Array.from({ length: 12 }, (_, idx) => {
          const m = idx + 1;
          const k = `m${viewYear}-${String(m).padStart(2, '0')}`;
          const valid = (months.size === 0 || months.has(k)) && (viewYear < thisYear || m <= thisMonth);
          const on = selected === k;
          const isNow = viewYear === thisYear && m === thisMonth;
          return `<button class="mp-cell${on ? ' on' : ''}${isNow && !on ? ' now' : ''}" type="button" data-date-val="${k}"${valid || on ? '' : ' disabled'}>${m}月</button>`;
        }).join('')}</div></div>`;
    }
    menu.innerHTML = html;
  };

  renderMenu();
  layer.innerHTML = '';
  layer.appendChild(menu);
  layer.hidden = false;

  const rect = anchor.getBoundingClientRect();
  const mw = menu.offsetWidth || 204;
  menu.style.left = `${Math.round(Math.max(8, Math.min(window.innerWidth - mw - 8, rect.right - mw)))}px`;
  menu.style.top = `${Math.round(rect.bottom + 6)}px`;

  menu.addEventListener('click', e => {
    if (e.target.closest('#dmTrigger')) {
      pickerOpen = !pickerOpen;
      renderMenu();
      return;
    }
    if (e.target.closest('#mpPrevY')) {
      if (viewYear > minYear) { viewYear--; renderMenu(); }
      return;
    }
    if (e.target.closest('#mpNextY')) {
      if (viewYear < thisYear) { viewYear++; renderMenu(); }
      return;
    }
    const btn = e.target.closest('[data-date-val]');
    if (!btn) return;
    const v = btn.dataset.dateVal || '';
    const rng = computeDateRange(v);
    setFilters({ datePreset: v, from: rng.from, until: rng.until });
    closePickMenu();
    call('app:reloadSessions');
  });

  bindPickMenuDismiss(layer);
}

function openPickMenu(kind, anchor) {
  const layer = $('popLayer');
  if (!layer) return;
  if (activePickKind === kind && !layer.hidden) {
    closePickMenu();
    return;
  }
  activePickKind = kind;
  if (kind === 'date') {
    openDateMenu(anchor);
    return;
  }

  const { sessionsData, filters } = getState();
  const allComputers = sessionsData.allComputers?.length ? sessionsData.allComputers : (sessionsData.computers || []);
  const allApps = sessionsData.allApps?.length ? sessionsData.allApps : (sessionsData.apps || []);
  let items = [];
  let selected = '';
  if (kind === 'computer') {
    selected = filters.computer || '';
    items = [
      { id: '', ic: iconHtml('laptop'), title: '全部电脑' },
      ...allComputers.map(c => ({ id: c, ic: iconHtml('laptop'), title: c })),
    ];
  } else {
    selected = filters.app || '';
    const apps = ['claude', 'codex', 'antigravity'].filter(a => !allApps.length || allApps.includes(a));
    items = [
      { id: '', ic: iconHtml('grid'), title: '全部' },
      ...apps.map(a => ({ id: a, ic: `<img src="${appIconPath(a)}" alt="">`, title: appDisplayName(a) })),
    ];
  }

  const menu = document.createElement('div');
  menu.className = 'pick-menu';
  menu.setAttribute('role', 'menu');
  menu.innerHTML = items.map(it => {
    const on = it.id === selected;
    return `<button class="pick-item${on ? ' on' : ''}" type="button" role="menuitemradio" aria-checked="${on}" data-val="${esc(it.id)}">`
      + `<span class="pi-ic">${it.ic}</span>`
      + `<span class="pi-name">${esc(it.title)}</span>`
      + (on ? iconHtml('check', 'pi-ck') : '')
      + `</button>`;
  }).join('');

  layer.innerHTML = '';
  layer.appendChild(menu);
  layer.hidden = false;

  const rect = anchor.getBoundingClientRect();
  const mw = menu.offsetWidth || 184;
  menu.style.left = `${Math.round(Math.max(8, Math.min(window.innerWidth - mw - 8, rect.right - mw)))}px`;
  menu.style.top = `${Math.round(rect.bottom + 6)}px`;

  menu.addEventListener('click', e => {
    const btn = e.target.closest('.pick-item');
    if (!btn) return;
    const v = btn.dataset.val || '';
    if (kind === 'computer') setFilters({ computer: v });
    else setFilters({ app: v });
    closePickMenu();
    call('app:reloadSessions');
  });

  bindPickMenuDismiss(layer);
}

function renderTopPicks() {
  const host = $('sidePicks');
  if (!host) return;
  const { sessionsData, filters, sidebarTrashMode } = getState();
  if (sidebarTrashMode) {
    host.innerHTML = '';
    return;
  }

  const parts = [];
  const allComputers = sessionsData.allComputers?.length ? sessionsData.allComputers : (sessionsData.computers || []);
  const allApps = sessionsData.allApps?.length ? sessionsData.allApps : (sessionsData.apps || []);
  const multiComp = allComputers.length > 1 || !!filters.computer;
  const multiApp = allApps.length > 1 || !!filters.app;

  if (multiComp) {
    const tip = filters.computer || '全部电脑';
    parts.push(
      `<button class="pick-btn${filters.computer ? ' on' : ''}" type="button" data-pick="computer" aria-label="按电脑筛选（${esc(tip)}）" data-tip="${esc(tip)}">`
      + `${iconHtml('laptop')}${iconHtml('down', 'pick-dn')}</button>`
    );
  }
  if (multiApp) {
    const tip = filters.app ? appDisplayName(filters.app) : '全部应用';
    const appIc = filters.app
      ? `<img class="pick-app-img" src="${appIconPath(filters.app)}" alt="">`
      : iconHtml('grid');
    parts.push(
      `<button class="pick-btn${filters.app ? ' on' : ''}" type="button" data-pick="app" aria-label="按应用筛选（${esc(tip)}）" data-tip="${esc(tip)}">`
      + `${appIc}${iconHtml('down', 'pick-dn')}</button>`
    );
  }
  const dateTip = `按最后使用时间筛选（${dateFullLabel(filters.datePreset)}）`;
  parts.push(
    `<button class="pick-btn${filters.datePreset ? ' on' : ''}" type="button" data-pick="date" aria-label="${esc(dateTip)}" data-tip="${esc(dateTip)}">`
    + `${duotoneIconHtml('calendar', !!filters.datePreset, 17)}`
    + `<span>${esc(dateShortLabel(filters.datePreset))}</span>`
    + `${iconHtml('down', 'pick-dn')}</button>`
  );

  host.innerHTML = parts.join('');
}

// ---------- 左栏就地全文搜索（1:1 对齐 docs/search-light.png） ----------

async function runSidebarSearch(raw) {
  const q = String(raw || '').trim();
  const seq = ++sideSearchSeq;
  if (!q) {
    sideSearchState = { query: '', running: false, groups: [], total: 0, capped: false, pickKey: '', error: '' };
    searchMoreGroups.clear();
    renderSidebarList();
    return;
  }

  sideSearchState = { ...sideSearchState, query: q, running: true, error: '' };
  renderSidebarList();

  const { filters, sessionsData } = getState();
  const lower = q.toLowerCase();
  const sessByPath = new Map((sessionsData.sessions || []).map(s => [s.path, s]));

  // 先匹配本地标题命中的会话（排序置前，对齐老回响）
  const titleMatched = (sessionsData.sessions || []).filter(s =>
    (s.title || '').toLowerCase().includes(lower)
  );

  let apiGroups = [];
  let totalHits = 0;
  let capped = false;
  let searchErr = '';
  try {
    const res = await api.search({
      q,
      app: filters.app,
      computer: filters.computer,
      from: filters.from,
      until: filters.until,
      limit: 200,
    });
    if (seq !== sideSearchSeq) return;
    apiGroups = res?.groups || [];
    totalHits = res?.total || 0;
    capped = !!res?.capped;
  } catch (err) {
    if (seq !== sideSearchSeq) return;
    searchErr = err?.message || '搜索失败，请稍后重试';
  }

  const merged = new Map();
  for (const s of titleMatched) {
    merged.set(s.path, {
      sessionPath: s.path,
      title: s.title || '未命名会话',
      app: s.app,
      computer: s.computer,
      cwd: s.cwd,
      dir: s.dir || (s.cwd ? s.cwd.split('/').filter(Boolean).pop() : ''),
      end: s.end || s.start,
      titleHit: true,
      hits: [],
    });
  }
  for (const g of apiGroups) {
    const existing = merged.get(g.sessionPath);
    const meta = sessByPath.get(g.sessionPath);
    if (existing) {
      existing.hits = g.hits || [];
    } else {
      merged.set(g.sessionPath, {
        sessionPath: g.sessionPath,
        title: g.title || meta?.title || '未命名会话',
        app: g.app || meta?.app || 'claude',
        computer: g.computer || meta?.computer || '',
        cwd: g.cwd || meta?.cwd || '',
        dir: meta?.dir || (g.cwd ? g.cwd.split('/').filter(Boolean).pop() : ''),
        end: meta?.end || meta?.start || g.hits?.[0]?.ts || '',
        titleHit: (g.title || '').toLowerCase().includes(lower),
        hits: g.hits || [],
      });
    }
  }

  const groups = [...merged.values()].sort((a, b) => {
    if (a.titleHit !== b.titleHit) return a.titleHit ? -1 : 1;
    return (Date.parse(b.end || '') || 0) - (Date.parse(a.end || '') || 0);
  });

  if (seq !== sideSearchSeq) return;
  sideSearchState = {
    query: q,
    running: false,
    groups,
    total: totalHits,
    capped,
    pickKey: sideSearchState.pickKey,
    error: searchErr,
  };
  renderSidebarList();
}

function renderSidebarSearch(listEl) {
  const { query, running, groups, total, capped, pickKey, error } = sideSearchState;
  let headText = '';
  if (running && !groups.length) headText = '正在搜索…';
  else if (error && !groups.length) headText = `搜索失败：${error}`;
  else if (!groups.length) headText = `没有找到「${query}」`;
  else headText = `${groups.length} 个会话${total > 0 ? `，${total} 处` : ''}${capped ? '（仅列前 200 处）' : ''}`;

  let html = `<div class="sr-head">${esc(headText)}</div>`;
  for (const g of groups) {
    const expanded = searchMoreGroups.has(g.sessionPath);
    const shownHits = expanded ? g.hits : g.hits.slice(0, 3);
    const rest = g.hits.length - shownHits.length;

    html += `<div class="sr-group" data-sr-path="${esc(g.sessionPath)}">`
      + `<button class="sr-sess-row" type="button" data-open-sess="${esc(g.sessionPath)}" data-tip="${esc(g.cwd || g.dir || '')}">`
      + `<span class="sr-sess-title">${g.titleHit ? highlightPlainText(g.title, query, 'span', 'sr-hl') : esc(g.title)}</span>`
      + `<span class="sr-sess-meta"><span class="sr-sess-dir">${esc(g.dir || '')}</span><span class="sr-sess-time">${esc(formatRelativeTime(g.end))}</span></span>`
      + `</button>`;

    for (const h of shownHits) {
      const k = `${g.sessionPath}:${h.line || 0}`;
      const on = k === pickKey;
      const tip = h.ts ? formatHM(h.ts) : '';
      html += `<button class="sr-hit-row${on ? ' on' : ''}" type="button" data-sr-hit="${esc(g.sessionPath)}" data-sr-key="${esc(k)}" data-sr-at="${h.ts ? Date.parse(h.ts) || '' : ''}" data-sr-q="${esc(query)}"${tip ? ` data-tip="${esc(tip)}"` : ''}>`
        + `<span class="sr-hit-role">${esc(shortRole(h.role))}</span>`
        + `<span class="sr-hit-text">${highlightPlainText(h.snippet || '', query, 'span', 'sr-hl')}</span>`
        + `</button>`;
    }
    if (rest > 0) {
      html += `<button class="sr-more-btn" type="button" data-sr-more="${esc(g.sessionPath)}">还有 ${rest} 处</button>`;
    }
    html += `</div>`;
  }
  listEl.innerHTML = html;
}

// ---------- 会话、目录与右下角 Logo 向上菜单 ----------

async function openSessionMenu(anchor, s) {
  const items = [];
  if (s.canRename !== false) {
    items.push({
      icon: 'edit',
      label: '重命名…',
      onClick: async () => {
        const next = await call('dialog:rename', { title: '重命名会话', current: s.title || '' });
        if (!next || next === s.title) return;
        try {
          await api.renameSession(s.path, next);
          toast('已重命名会话');
          await call('app:reloadSessions');
          const st = getState();
          if (st.activeView === 'session' && st.currentSessionPath === s.path) {
            const cTitle = $('cTitle');
            if (cTitle) {
              cTitle.textContent = next;
              cTitle.title = next;
            }
          }
        } catch (err) {
          toast(err?.message || '无法重命名会话');
        }
      },
    });
  }
  if (s.hasLocalResume || s.local) {
    items.push({
      icon: 'copy',
      label: '复制恢复命令',
      onClick: async () => {
        const cmd = s.resume || `ech resume ${s.sessionId || s.id}`;
        const ok = await copyToClipboard(cmd);
        toast(ok ? '已复制恢复命令' : '复制失败，请手动复制');
      },
    });
  }
  if (s.canRestore !== false) {
    items.push({
      icon: 'restore',
      label: '恢复到本机…',
      onClick: async () => {
        const res = await call('dialog:restoreSession', { title: s.title || '未命名会话', local: !!s.local });
        if (!res?.ok) return;
        try {
          const out = await api.restoreSession(s.path, !!res.checked);
          if (out?.command) {
            const ok = await copyToClipboard(out.command);
            toast(ok ? '已恢复到本机并复制恢复命令' : '已恢复到本机（复制命令失败）');
          } else {
            toast('已恢复到本机');
          }
          call('app:reloadSessions');
        } catch (err) {
          toast(err?.message || '无法恢复会话到本机');
        }
      },
    });
  }
  items.push({ sep: true });
  if (s.dirMissing && s.cwd) {
    items.push({ icon: 'search', label: '找到新位置…', onClick: () => runGuessDir(s.cwd) });
    items.push({ sep: true });
  }
  const multiPicked = pickedPaths.has(s.path) && pickedPaths.size > 1;
  const delTargets = multiPicked ? [...pickedPaths] : [s.path];
  items.push({
    icon: 'trash',
    label: multiPicked ? `移到废纸篓 ${delTargets.length} 个…` : '移到废纸篓',
    danger: true,
    onClick: async () => {
      const res = await call('dialog:confirm', {
        title: multiPicked ? `移到废纸篓（${delTargets.length} 个会话）` : '移到废纸篓',
        message: multiPicked
          ? `确定将选中的 ${delTargets.length} 个会话移到废纸篓？可随时在「最近删除」中恢复。`
          : `确定将「${s.title || '未命名会话'}」移到废纸篓？可随时在「最近删除」中恢复。`,
        confirmText: '移到废纸篓',
        danger: true,
        checkbox: '在总览中保留统计数据',
      });
      if (!res?.ok) return;
      try {
        const out = await api.deleteSessions(delTargets, !!res.checked, false);
        const errs = Array.isArray(out?.errors) ? out.errors.filter(Boolean) : [];
        if (!out || Number(out.deleted) <= 0 || errs.length > 0) {
          toast(errs[0] || '未能移到废纸篓，请重试');
          return;
        }
        pickedPaths.clear();
        const st = getState();
        if (st.activeView === 'session' && delTargets.includes(st.currentSessionPath)) {
          call('app:openOverview');
        }
        toast(multiPicked ? `已将 ${out.deleted} 个会话移到废纸篓` : '已移到废纸篓');
        call('app:reloadSessions');
        call('app:reloadTrash');
      } catch (err) {
        toast(err?.message || '无法删除会话');
      }
    },
  });

  call('dialog:menu', anchor, items);
}

async function runMoveDir(from) {
  if (!from) return;
  const res = await call('dialog:moveDir', { from });
  if (!res) return;
  try {
    const out = await api.moveDir(res.from, res.to, res.moveFolder);
    const errs = Array.isArray(out?.errors) ? out.errors.filter(Boolean) : [];
    if (!out || (Number(out.moved) <= 0 && !out.folderMove) || errs.length > 0) {
      toast(errs[0] || '未能移动文件夹或没有关联会话');
      return;
    }
    toast(`已更新 ${out.moved || 0} 个会话的文件夹归属`);
    call('app:reloadSessions');
  } catch (err) {
    toast(err?.message || '无法移动文件夹');
  }
}

async function runGuessDir(from) {
  if (!from) return;
  const picked = await call('dialog:guessDir', { path: from });
  if (!picked) return;
  try {
    const out = await api.moveDir(from, picked, false);
    const errs = Array.isArray(out?.errors) ? out.errors.filter(Boolean) : [];
    if (!out || Number(out.moved) <= 0 || errs.length > 0) {
      toast(errs[0] || '未能关联到新文件夹');
      return;
    }
    toast(`已关联 ${out.moved} 个会话到新文件夹`);
    call('app:reloadSessions');
  } catch (err) {
    toast(err?.message || '无法更新文件夹位置');
  }
}

function openDirMenu(anchor, dirPath) {
  const { sessionsData, bootstrap } = getState();
  const myComp = bootstrap?.computer || '';
  const norm = p => String(p || '').replace(/\/+$/, '');
  const prefix = norm(dirPath);
  const under = (sessionsData.sessions || []).filter(s => {
    const c = norm(s.cwd);
    return c === prefix || c.startsWith(`${prefix}/`);
  });
  const gone = under.some(s => s.dirMissing && norm(s.cwd) === prefix);
  const movable = under.some(s => !myComp || s.computer === myComp);
  const isGroup = !prefix.startsWith('/');
  const real = !gone && !isGroup;

  const items = [];
  if (gone && movable) {
    items.push({ icon: 'search', label: '找到新位置…', onClick: () => runGuessDir(dirPath) });
    items.push({ sep: true });
  }
  if (movable) {
    items.push({ icon: 'move', label: '移动会话到…', onClick: () => runMoveDir(dirPath) });
  }
  if (real) {
    const revealLabel = isMacShell() ? '在访达中显示' : isWindowsShell() ? '在资源管理器中显示' : '在文件管理器中显示';
    items.push({
      icon: 'folder',
      label: revealLabel,
      onClick: async () => {
        const ok = await revealInFinder(dirPath);
        if (!ok) {
          try { await api.openFile(dirPath, true); } catch (err) { toast(err?.message || '无法打开文件夹'); }
        }
      },
    });
  }
  if (!isGroup) {
    items.push({
      icon: 'copy',
      label: '复制路径',
      onClick: async () => {
        const ok = await copyToClipboard(dirPath);
        toast(ok ? '已复制路径' : '复制失败');
      },
    });
  }
  if (under.length) {
    if (items.length) items.push({ sep: true });
    const dirName = prefix.split('/').filter(Boolean).pop() || dirPath;
    items.push({
      icon: 'trash',
      label: `移到废纸篓（${under.length} 个会话）…`,
      danger: true,
      onClick: async () => {
        const res = await call('dialog:confirm', {
          title: `移到废纸篓（${under.length} 个会话）`,
          message: `确定将「${dirName}」下的 ${under.length} 个会话移到废纸篓？仅删除会话记录，不会动电脑里的文件夹本身。`,
          confirmText: '移到废纸篓',
          danger: true,
          checkbox: '在总览中保留统计数据',
        });
        if (!res?.ok) return;
        try {
          const paths = under.map(s => s.path);
          const out = await api.deleteSessions(paths, !!res.checked, false);
          const errs = Array.isArray(out?.errors) ? out.errors.filter(Boolean) : [];
          if (!out || Number(out.deleted) <= 0 || errs.length > 0) {
            toast(errs[0] || '未能移到废纸篓，请重试');
            return;
          }
          const st = getState();
          if (st.activeView === 'session' && paths.includes(st.currentSessionPath)) {
            call('app:openOverview');
          }
          toast(`已将 ${out.deleted} 个会话移到废纸篓`);
          call('app:reloadSessions');
          call('app:reloadTrash');
        } catch (err) {
          toast(err?.message || '无法删除会话');
        }
      },
    });
  }
  if (items.length) call('dialog:menu', anchor, items);
}

async function restoreTrashItem(id) {
  try {
    await api.restoreTrash(id);
    toast('已放回原处');
    call('app:reloadTrash');
    call('app:reloadSessions');
  } catch (err) {
    toast(err?.message || '无法放回会话');
  }
}

async function purgeTrashItem(id, title = '') {
  const ok = await call('dialog:confirm', {
    title: '彻底删除会话',
    message: title ? `确定彻底删除「${title}」？删除后无法恢复。` : '确定彻底删除该会话？删除后无法恢复。',
    confirmText: '彻底删除',
    danger: true,
  });
  if (!ok) return;
  try {
    await api.purgeTrash(id);
    toast('已彻底删除');
    call('app:reloadTrash');
  } catch (err) {
    toast(err?.message || '无法彻底删除会话');
  }
}

function openTrashItemMenu(anchor, item) {
  call('dialog:menu', anchor, [
    { icon: 'restore', label: '放回原处', onClick: () => restoreTrashItem(item.id) },
    { sep: true },
    { icon: 'trash', label: '彻底删除…', danger: true, onClick: () => purgeTrashItem(item.id, item.title || '未命名会话') },
  ]);
}

function openLogoMenu(anchor) {
  const { trashItems } = getState();
  const trashLabel = trashItems.length ? `最近删除（${trashItems.length}）` : '最近删除';
  call('dialog:menu', anchor, [
    {
      icon: 'trash',
      label: trashLabel,
      onClick: () => {
        setSidebarTrashMode(true);
        call('app:reloadTrash');
        if (window.innerWidth < 768) {
          setMenu(false);
          call('app:openTrash');
        }
      },
    },
    { sep: true },
    {
      icon: 'settings',
      label: '设置…',
      onClick: () => {
        setMenu(false);
        call('app:openSettings', 'general');
      },
    },
  ]);
}

// ---------- 侧栏主渲染 ----------

function renderDirNodeHtml(node, level, dupRoots, currentSessionPath, activeView) {
  const open = isDirOpen(node, level, currentSessionPath);
  const padLeft = level * 18 + 10;
  const showParent = level === 0 && dupRoots.has(node.name);
  const parentHint = showParent ? parentFolderHint(node.path) : '';

  const dirTip = node.missing
    ? `文件夹已不存在\n${node.path}\n右键「查找改名后的文件夹…」把会话移过去`
    : node.path;

  let html = `<div class="dir-node level-${level}${open ? ' open' : ''}${node.missing ? ' missing' : ''}" data-dir="${esc(node.path)}">`
    + `<div class="dir-row" data-drop-dir="${esc(node.path)}">`
    + `<button class="dir-toggle" type="button" style="padding-left:${padLeft}px" aria-expanded="${open}" data-dir-toggle="${esc(node.path)}" data-tip="${esc(dirTip)}">`
    + `<span class="dir-twist">${iconHtml('twist')}</span>`
    + `<span class="dir-name">${esc(node.name)}</span>`
    + (node.missing ? `<span class="dir-missing-ic" aria-label="文件夹已不存在">${iconHtml('alertCircle')}</span>` : '')
    + (parentHint ? `<span class="dir-parent-hint">${esc(parentHint)}</span>` : '')
    + `<span class="dir-count">${node.count}</span>`
    + `</button>`
    + (node.path !== '未分类' ? `<button class="dir-more-btn" type="button" aria-label="文件夹操作" data-dir-more="${esc(node.path)}">${iconHtml('more')}</button>` : '')
    + `</div>`;

  if (open) {
    const showAll = expandedDirLimits.has(node.path);
    const visibleSessions = showAll ? node.sessions : node.sessions.slice(0, DEFAULT_DIR_LIMIT);
    const restCount = node.sessions.length - visibleSessions.length;

    const entries = [
      ...node.children.map(c => ({ kind: 'dir', time: c.latest, node: c })),
      ...visibleSessions.map(s => ({ kind: 'session', time: sessionTimeMs(s), sess: s })),
    ].sort((a, b) => b.time - a.time);

    html += `<div class="dir-children" style="--depth:${level}">`;
    for (const ent of entries) {
      if (ent.kind === 'dir') {
        html += renderDirNodeHtml(ent.node, level + 1, dupRoots, currentSessionPath, activeView);
      } else {
        const s = ent.sess;
        const isCur = activeView === 'session' && currentSessionPath === s.path;
        const isPicked = pickedPaths.has(s.path);
        // 老回响风格：不加文件夹与会话行图标，靠留白区隔；应用、电脑和大小放在右边对话标题栏
        const metaParts = [formatRelativeTime(s.end || s.start)];
        if (s.merged) metaParts.push(s.merged);

        html += `<div class="sess-item${isCur ? ' current' : ''}${isPicked ? ' picked' : ''}" style="--depth:${level + 1}" data-path="${esc(s.path)}" draggable="true">`
          + `<button class="sess-btn" type="button" data-open-sess="${esc(s.path)}">`
          + `<span class="sess-row-top">`
          + `<span class="sess-title">${esc(s.title || '未命名会话')}</span>`
          + `</span>`
          + `<span class="sess-meta">${metaParts.filter(Boolean).map(p => `<span class="sess-meta-tag">${esc(p)}</span>`).join('<span>·</span>')}</span>`
          + `</button>`
          + `<button class="sess-more-btn" type="button" aria-label="更多会话操作" data-sess-more="${esc(s.path)}">${iconHtml('more')}</button>`
          + `</div>`;
      }
    }
    if (restCount > 0) {
      html += `<button class="dir-more-rows" type="button" style="--depth:${level + 1}" data-dir-expand="${esc(node.path)}">再显示 ${restCount} 个</button>`;
    }
    html += `</div>`;
  }

  html += `</div>`;
  return html;
}

function renderSidebarTrash(listEl) {
  const { trashItems } = getState();
  let html = `<div class="side-trash-head">`
    + `<button class="side-trash-back" type="button" id="sideTrashBack">${iconHtml('left')}<span>最近删除</span>`
    + (trashItems.length ? `<span class="side-trash-cnt">${trashItems.length}</span>` : '')
    + `</button>`
    + (trashItems.length ? `<button class="side-trash-purge-all" type="button" id="sideTrashPurgeAll">全部删除</button>` : '')
    + `</div>`;

  if (!trashItems.length) {
    html += `<div class="side-trash-note">没有删除的会话</div>`;
  } else {
    html += trashItems.map(it => {
      const sub = [appDisplayName(it.app), it.computer, formatRelativeTime(it.deletedAt)].filter(Boolean).join(' · ');
      return `<div class="side-trash-row" data-trash-id="${esc(it.id)}">`
        + `<button class="side-trash-info" type="button" data-trash-open="${esc(it.id)}">`
        + `<span class="side-trash-title">${esc(it.title || '未命名会话')}</span>`
        + `<span class="side-trash-sub">${esc(sub)}</span>`
        + `</button>`
        + `<button class="sess-more-btn" type="button" aria-label="更多操作" data-trash-more="${esc(it.id)}">${iconHtml('more')}</button>`
        + `</div>`;
    }).join('');
    html += `<div class="side-trash-note">在系统废纸篓里，清倒后从这里消失</div>`;
  }
  listEl.innerHTML = html;
}

function renderSidebarList() {
  const listEl = $('sideList');
  const searchBox = $('searchBox');
  if (!listEl) return;

  renderTopPicks();
  const { sessionsData, currentSessionPath, activeView, sidebarTrashMode } = getState();

  if (searchBox) searchBox.hidden = sidebarTrashMode;

  if (sidebarTrashMode) {
    renderSidebarTrash(listEl);
    return;
  }

  if (sideSearchState.query) {
    renderSidebarSearch(listEl);
    return;
  }

  const sessions = sessionsData.sessions || [];
  const isOv = activeView === 'overview';
  const overviewRow = `<button class="side-overview-row${isOv ? ' active' : ''}" type="button" id="navOverview">`
    + `${duotoneIconHtml('home', isOv, 19)}<span>总览</span></button>`;

  if (!sessionsData.loaded && !sessions.length) {
    listEl.innerHTML = overviewRow
      + `<div class="ui-skel" style="padding:12px 14px;display:flex;flex-direction:column;gap:12px">`
      + `<i class="sk" style="width:48%;height:12px"></i>`
      + `<i class="sk" style="width:82%;height:14px"></i>`
      + `<i class="sk" style="width:68%;height:14px"></i>`
      + `<i class="sk" style="width:76%;height:14px"></i>`
      + `</div>`;
    return;
  }

  if (!sessions.length) {
    listEl.innerHTML = overviewRow + blankHtml(
      'empty',
      '暂无会话',
      '备份完成后，历史会话将按文件夹归类显示在这里',
      true
    );
    return;
  }

  const tree = buildDirTree(sessions);
  const seenNames = new Set();
  const dupRoots = new Set();
  for (const r of tree) {
    if (seenNames.has(r.name)) dupRoots.add(r.name);
    seenNames.add(r.name);
  }
  const treeHtml = tree.map(node =>
    renderDirNodeHtml(node, 0, dupRoots, currentSessionPath, activeView)
  ).join('');

  listEl.innerHTML = overviewRow + treeHtml;
}

function renderStatusBar() {
  const icEl = $('sideCloudIc');
  const textEl = $('sideStatusText');
  const syncBtn = $('backupBtn');
  if (!icEl || !textEl || !syncBtn) return;

  const { progress, bootstrap, sessionsData, lastBackupAt } = getState();
  const count = sessionsData.sessions.length || bootstrap?.statsSummary?.sessions || 0;

  icEl.className = `side-cloud-ic${progress.running ? ' busy' : (progress.phase === 'error' ? ' warn' : '')}`;
  icEl.innerHTML = iconHtml('icloudCheck');

  let text = '尚未备份';
  if (progress.running) {
    text = progress.total > 0 ? `正在备份 ${progress.done}/${progress.total}` : (progress.label || '正在备份…');
  } else if (progress.phase === 'error') {
    text = '备份失败，点右边重试';
  } else if (lastBackupAt) {
    text = `上次备份：${formatRelativeTime(lastBackupAt)}`;
  } else if (count > 0) {
    text = `已备份 ${count} 个会话`;
  }
  textEl.textContent = text;
  syncBtn.disabled = !!progress.running;
}

function renderTrashView() {
  const root = $('viewTrash');
  if (!root) return;
  const { trashItems } = getState();

  const header = `<div class="trash-page"><div class="trash-page-head" data-app-drag>`
    + `<div><h1>最近删除</h1><p class="trash-note">会话位于系统废纸篓，清倒废纸篓后将不再显示。</p></div>`
    + (trashItems.length ? `<button class="btn danger sm" type="button" id="trashPurgeAll">全部彻底删除</button>` : '')
    + `</div>`;

  if (!trashItems.length) {
    root.innerHTML = `${header}${blankHtml('empty', '最近删除为空', '移到废纸篓的会话会暂时保留在这里，可随时放回原处')}</div>`;
    return;
  }

  root.innerHTML = `${header}<div class="trash-list">${trashItems.map(it =>
    `<div class="trash-card">`
    + `<img class="sess-app-ic" style="width:20px;height:20px" src="${appIconPath(it.app)}" alt="">`
    + `<div class="trash-info">`
    + `<span class="trash-title">${esc(it.title || '未命名会话')}</span>`
    + `<span class="trash-sub">${esc([appDisplayName(it.app), it.computer, formatRelativeTime(it.deletedAt)].filter(Boolean).join(' · '))}</span>`
    + `</div>`
    + `<div class="trash-acts">`
    + `<button class="btn sm" type="button" data-trash-restore="${esc(it.id)}">放回原处</button>`
    + `<button class="btn sm danger" type="button" data-trash-purge="${esc(it.id)}">彻底删除</button>`
    + `</div></div>`
  ).join('')}</div></div>`;

  root.querySelector('#trashPurgeAll')?.addEventListener('click', purgeAllTrash);

  root.querySelectorAll('[data-trash-restore]').forEach(btn => {
    btn.addEventListener('click', () => restoreTrashItem(btn.dataset.trashRestore));
  });

  root.querySelectorAll('[data-trash-purge]').forEach(btn => {
    btn.addEventListener('click', () => purgeTrashItem(btn.dataset.trashPurge));
  });
}

async function purgeAllTrash() {
  const { trashItems } = getState();
  if (!trashItems.length) return;
  const ok = await call('dialog:confirm', {
    title: '全部彻底删除',
    message: `确定彻底删除全部 ${trashItems.length} 个会话？删除后无法恢复。`,
    confirmText: '全部彻底删除',
    danger: true,
  });
  if (!ok) return;
  let failed = 0;
  for (const it of trashItems) {
    try { await api.purgeTrash(it.id); } catch { failed++; }
  }
  toast(failed ? `有 ${failed} 个会话删除失败` : '已全部彻底删除');
  call('app:reloadTrash');
}

export function initSidebar() {
  const listEl = $('sideList');
  const picksEl = $('sidePicks');
  const searchInput = $('globalSearch');
  const searchClear = $('searchClear');

  picksEl?.addEventListener('click', e => {
    const btn = e.target.closest('[data-pick]');
    if (!btn) return;
    openPickMenu(btn.dataset.pick, btn);
  });

  listEl?.addEventListener('click', e => {
    if (e.target.closest('#navOverview')) {
      setMenu(false);
      call('app:openOverview');
      return;
    }
    if (e.target.closest('#sideTrashBack')) {
      setSidebarTrashMode(false);
      return;
    }
    if (e.target.closest('#sideTrashPurgeAll')) {
      purgeAllTrash();
      return;
    }
    const trashMore = e.target.closest('[data-trash-more]');
    if (trashMore) {
      const item = getState().trashItems.find(x => x.id === trashMore.dataset.trashMore);
      if (item) openTrashItemMenu(trashMore, item);
      return;
    }
    const trashOpen = e.target.closest('[data-trash-open]');
    if (trashOpen) {
      setMenu(false);
      call('app:openTrash');
      return;
    }

    // 左栏就地搜索命中点击
    const srMore = e.target.closest('[data-sr-more]');
    if (srMore) {
      searchMoreGroups.add(srMore.dataset.srMore);
      renderSidebarList();
      return;
    }
    const srHit = e.target.closest('[data-sr-hit]');
    if (srHit) {
      sideSearchState.pickKey = srHit.dataset.srKey || '';
      renderSidebarList();
      setMenu(false);
      const at = srHit.dataset.srAt ? Number(srHit.dataset.srAt) : 0;
      call('app:openSession', srHit.dataset.srHit, { query: srHit.dataset.srQ || '', at });
      return;
    }

    const toggle = e.target.closest('[data-dir-toggle]');
    if (toggle) {
      const p = toggle.dataset.dirToggle;
      const curOpen = toggle.getAttribute('aria-expanded') === 'true';
      openDirState.set(p, !curOpen);
      renderSidebarList();
      return;
    }
    const dirMore = e.target.closest('[data-dir-more]');
    if (dirMore) {
      openDirMenu(dirMore, dirMore.dataset.dirMore);
      return;
    }
    const expand = e.target.closest('[data-dir-expand]');
    if (expand) {
      expandedDirLimits.add(expand.dataset.dirExpand);
      renderSidebarList();
      return;
    }
    const more = e.target.closest('[data-sess-more]');
    if (more) {
      const sess = getState().sessionsData.sessions.find(x => x.path === more.dataset.sessMore);
      if (sess) openSessionMenu(more, sess);
      return;
    }
    const openBtn = e.target.closest('[data-open-sess]');
    if (openBtn) {
      const p = openBtn.dataset.openSess;
      if (e.metaKey || e.ctrlKey) {
        if (pickedPaths.size === 0 && getState().activeView === 'session' && getState().currentSessionPath) {
          pickedPaths.add(getState().currentSessionPath);
        }
        if (pickedPaths.has(p)) pickedPaths.delete(p);
        else pickedPaths.add(p);
        pickAnchor = p;
        renderSidebarList();
        return;
      }
      if (e.shiftKey) {
        const visible = [...listEl.querySelectorAll('.sess-item[data-path]')].map(el => el.dataset.path);
        const anchor = pickAnchor || getState().currentSessionPath;
        const i = visible.indexOf(anchor);
        const j = visible.indexOf(p);
        if (i >= 0 && j >= 0) {
          pickedPaths.clear();
          const [lo, hi] = i <= j ? [i, j] : [j, i];
          for (let k = lo; k <= hi; k++) pickedPaths.add(visible[k]);
          renderSidebarList();
          return;
        }
      }
      pickedPaths.clear();
      pickAnchor = p;
      setMenu(false);
      call('app:openSession', p);
    }
  });

  // 拖拽会话到文件夹（对齐老回响 EchoBrowserDrag，支持多选一并拖拽）
  listEl?.addEventListener('dragstart', e => {
    const item = e.target.closest('.sess-item[data-path]');
    if (!item) return;
    const p = item.dataset.path;
    dragPaths = pickedPaths.has(p) && pickedPaths.size > 1 ? [...pickedPaths] : [p];
    e.dataTransfer?.setData('text/plain', dragPaths.join('\n'));
    if (e.dataTransfer) e.dataTransfer.effectAllowed = 'move';
    item.classList.add('dragging');
  });
  listEl?.addEventListener('dragend', () => {
    dragPaths = [];
    listEl.querySelectorAll('.dragging, .drop-over').forEach(el => el.classList.remove('dragging', 'drop-over'));
  });
  listEl?.addEventListener('dragover', e => {
    if (!dragPaths.length) return;
    const row = e.target.closest('.dir-row[data-drop-dir]');
    if (!row || row.dataset.dropDir === '未分类') return;
    e.preventDefault();
    if (e.dataTransfer) e.dataTransfer.dropEffect = 'move';
    listEl.querySelectorAll('.drop-over').forEach(el => { if (el !== row) el.classList.remove('drop-over'); });
    row.classList.add('drop-over');
  });
  listEl?.addEventListener('dragleave', e => {
    const row = e.target.closest('.dir-row[data-drop-dir]');
    if (row && !row.contains(e.relatedTarget)) row.classList.remove('drop-over');
  });
  listEl?.addEventListener('drop', async e => {
    const row = e.target.closest('.dir-row[data-drop-dir]');
    const targetDir = row?.dataset.dropDir;
    const paths = [...dragPaths];
    dragPaths = [];
    listEl.querySelectorAll('.dragging, .drop-over').forEach(el => el.classList.remove('dragging', 'drop-over'));
    if (!targetDir || targetDir === '未分类' || !paths.length) return;
    e.preventDefault();
    try {
      const out = await api.moveSessions(paths, targetDir);
      const errs = Array.isArray(out?.errors) ? out.errors.filter(Boolean) : [];
      if (!out || Number(out.moved) <= 0) {
        toast(errs[0] || '未能移动会话');
        return;
      }
      pickedPaths.clear();
      toast(`已移动 ${out.moved} 个会话到「${targetDir.split('/').filter(Boolean).pop() || targetDir}」`);
      call('app:reloadSessions');
    } catch (err) {
      toast(err?.message || '移动会话失败');
    }
  });

  // 桌面右键菜单
  listEl?.addEventListener('contextmenu', e => {
    const sessRow = e.target.closest('.sess-item, .sr-group');
    if (sessRow) {
      const p = sessRow.dataset.path || sessRow.dataset.srPath;
      const sess = getState().sessionsData.sessions.find(x => x.path === p);
      if (sess) {
        e.preventDefault();
        openSessionMenu({ x: e.clientX, y: e.clientY }, sess);
        return;
      }
    }
    const dirNode = e.target.closest('.dir-row');
    if (dirNode) {
      const dp = dirNode.querySelector('[data-dir-more]')?.dataset.dirMore;
      if (dp) {
        e.preventDefault();
        openDirMenu({ x: e.clientX, y: e.clientY }, dp);
      }
      return;
    }
    const trashRow = e.target.closest('.side-trash-row');
    if (trashRow) {
      e.preventDefault();
      const item = getState().trashItems.find(x => x.id === trashRow.dataset.trashId);
      if (item) openTrashItemMenu({ x: e.clientX, y: e.clientY }, item);
    }
  });

  // 输入即就地全文搜索（防抖 220ms），回车直接跳第一个命中（1:1 对齐老回响）
  const onSearchInput = debounce(val => {
    setFilters({ q: val });
    runSidebarSearch(val);
  }, 220);

  searchInput?.addEventListener('input', e => {
    const val = e.target.value;
    if (searchClear) searchClear.hidden = !val;
    onSearchInput(val);
  });
  searchClear?.addEventListener('click', () => {
    if (searchInput) {
      searchInput.value = '';
      searchInput.focus();
    }
    searchClear.hidden = true;
    setFilters({ q: '' });
    runSidebarSearch('');
  });
  searchInput?.addEventListener('keydown', async e => {
    if (e.key === 'Enter') {
      e.preventDefault();
      const q = searchInput.value.trim();
      if (!q) return;
      if (sideSearchState.query !== q || sideSearchState.running) {
        setFilters({ q });
        await runSidebarSearch(q);
      }
      if (sideSearchState.query !== q) return;
      const firstG = sideSearchState.groups[0];
      if (firstG) {
        const firstH = firstG.hits?.[0];
        setMenu(false);
        call('app:openSession', firstG.sessionPath, {
          query: q,
          at: firstH?.ts ? Date.parse(firstH.ts) || 0 : 0,
        });
      }
    }
  });

  // ⌥⌘F 聚焦左栏搜索框
  document.addEventListener('keydown', e => {
    if ((e.metaKey || e.ctrlKey) && e.altKey && e.key.toLowerCase() === 'f') {
      e.preventDefault();
      setSidebarTrashMode(false);
      if (window.innerWidth < 768) setMenu(true);
      searchInput?.focus();
      searchInput?.select();
    }
  });

  $('logoMenuBtn')?.addEventListener('click', e => {
    openLogoMenu(e.currentTarget);
  });

  $('backupBtn')?.addEventListener('click', () => {
    call('app:triggerBackup');
  });

  on('state:sessions', () => {
    renderSidebarList();
    renderStatusBar();
  });
  on('state:filters', f => {
    renderTopPicks();
    const q = (f?.q ?? searchInput?.value ?? '').trim();
    if (q && q === sideSearchState.query) {
      runSidebarSearch(q);
    }
  });
  on('state:view', renderSidebarList);
  on('state:sidebarTrashMode', renderSidebarList);
  on('state:progress', renderStatusBar);
  on('state:bootstrap', renderStatusBar);
  on('state:lastBackupAt', renderStatusBar);
  on('state:trash', () => {
    renderTrashView();
    if (getState().sidebarTrashMode) renderSidebarList();
  });
}
