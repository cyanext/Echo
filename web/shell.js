// 宿主外壳唯一门面：全仓仅本模块允许读写 window.__echo* 与原生 WebView 桥接句柄。
// 统一兼容 macOS WKWebView、Windows WebView2 无边框窗口与普通桌面/移动浏览器。

let runtimeToken = '';

/** 供引导接口回写同源短期会话令牌（Cookie 票据握手场景，令牌不经过地址栏） */
export function setRuntimeToken(tok) {
  if (typeof tok === 'string' && tok.trim()) runtimeToken = tok.trim();
}

function getEchoHost() {
  if (typeof window === 'undefined') return null;
  return window.__echoShell || null;
}

/** 读取服务端/外壳注入的本地鉴权令牌（优先外壳注入，其次运行时握手令牌） */
export function getShellToken() {
  if (typeof window === 'undefined') return '';
  if (typeof window.__echoToken === 'string' && window.__echoToken) return window.__echoToken;
  const host = getEchoHost();
  if (host && typeof host.token === 'string' && host.token) return host.token;
  if (runtimeToken) return runtimeToken;
  return '';
}

function shellKind() {
  if (typeof window === 'undefined') return '';
  const raw = window.__echoKind ?? getEchoHost()?.kind ?? '';
  return String(raw).trim().toLowerCase();
}

export const isMacShell = () => shellKind() === 'mac';

export const isWindowsShell = () => {
  const k = shellKind();
  return k === 'windows' || k === 'win';
};

/** 是否支持调用原生目录选择面板 */
export function canPickFolder() {
  const host = getEchoHost();
  return typeof host?.pickFolder === 'function';
}

/** 调用原生目录选择面板，返回选中的路径或 null */
export async function pickFolder(initialPath = '') {
  const host = getEchoHost();
  if (typeof host?.pickFolder === 'function') {
    const res = await host.pickFolder(initialPath);
    return typeof res === 'string' && res.trim() ? res.trim() : null;
  }
  return null;
}

/** 同步主题选择到原生外壳（system / light / dark） */
export function syncShellTheme(choice) {
  const host = getEchoHost();
  if (typeof host?.setTheme === 'function') {
    try { host.setTheme(choice); } catch { /* 忽略 */ }
  }
}

/** 同步开机自动启动开关到原生外壳（SMAppService / Windows 启动项） */
export async function setLaunchAtLogin(enabled) {
  const host = getEchoHost();
  if (typeof host?.setLaunchAtLogin === 'function') {
    return host.setLaunchAtLogin(!!enabled);
  }
  return null;
}

/** 在文件管理器中定位显示指定路径 */
export async function revealInFinder(path) {
  const host = getEchoHost();
  if (typeof host?.revealInFinder === 'function') {
    try { await host.revealInFinder(path); return true; } catch { /* 降级 */ }
  }
  return false;
}

/** 在系统默认浏览器中打开受信任的外部链接 */
export function openExternal(url) {
  const s = String(url || '').trim();
  if (!/^https?:\/\//i.test(s)) return false;
  const host = getEchoHost();
  if (typeof host?.openExternal === 'function') {
    try { host.openExternal(s); return true; } catch { /* 降级 */ }
  }
  if (typeof window !== 'undefined' && typeof window.open === 'function') {
    window.open(s, '_blank', 'noopener,noreferrer');
    return true;
  }
  return false;
}

/** 复制纯文本到剪贴板（优先外壳桥接，其次 navigator.clipboard，最后 execCommand） */
export async function copyToClipboard(text) {
  const str = String(text ?? '');
  if (!str) return false;
  const host = getEchoHost();
  if (typeof host?.copy === 'function') {
    try { await host.copy(str); return true; } catch { /* 降级 */ }
  }
  if (typeof navigator !== 'undefined' && navigator.clipboard?.writeText) {
    try {
      await navigator.clipboard.writeText(str);
      return true;
    } catch {
      // 降级到 execCommand
    }
  }
  if (typeof document !== 'undefined') {
    const ta = document.createElement('textarea');
    ta.value = str;
    ta.style.cssText = 'position:fixed;left:-9999px;top:0;opacity:0';
    document.body.appendChild(ta);
    ta.select();
    let ok = false;
    try { ok = document.execCommand('copy'); } catch { ok = false; }
    ta.remove();
    return ok;
  }
  return false;
}

const SVG_NS = 'http://www.w3.org/2000/svg';
const winDragBoundDocs = new WeakSet();

/** Windows 无边框标题栏拖拽时忽略的交互控件选择器 */
export const WIN_DRAG_SKIP = 'a,button,input,textarea,select,label,summary,[role="button"],[contenteditable],[data-no-drag]';

function postWinAction(act, fallback) {
  const host = getEchoHost();
  if (typeof host?.[act] === 'function') return host[act]();
  if (fallback && typeof host?.[fallback] === 'function') return host[fallback]();
  if (typeof window !== 'undefined' && typeof window.chrome?.webview?.postMessage === 'function') {
    window.chrome.webview.postMessage({ act });
  }
}

export const winDrag = () => postWinAction('winDrag', 'windowDrag');
export const winDblClick = () => postWinAction('winDblClick');
export const winMinimize = () => postWinAction('winMinimize');
export const winToggleMaximize = () => postWinAction('winToggleMaximize');
export const winClose = () => postWinAction('winClose');

/** 判断鼠标按下事件是否应触发 Windows 顶栏拖拽/双击切换最大化 */
export function shouldTriggerWinDrag(e) {
  if (!isWindowsShell() || !e || e.button !== 0) return false;
  const t = e.target;
  if (!t || typeof t.closest !== 'function') return false;
  if (!t.closest('[data-app-drag]')) return false;
  return !t.closest(WIN_DRAG_SKIP);
}

function makeWinSvg(doc, cls, nodes) {
  const svg = doc.createElementNS(SVG_NS, 'svg');
  svg.setAttribute('viewBox', '0 0 10 10');
  svg.setAttribute('aria-hidden', 'true');
  if (cls) svg.setAttribute('class', cls);
  for (const [tag, attrs] of nodes) {
    const el = doc.createElementNS(SVG_NS, tag);
    for (const [k, v] of Object.entries(attrs)) el.setAttribute(k, v);
    svg.appendChild(el);
  }
  return svg;
}

/**
 * 仅在 Windows 桌面外壳（windows / win）挂载右上角极简 Win11 窗口控制组与 [data-app-drag] 拖拽桥接；
 * 对 Mac / 普通 Web / 移动端零影响。
 */
export function mountWindowsChrome(doc = typeof document !== 'undefined' ? document : null) {
  if (!isWindowsShell() || !doc?.body) return null;

  if (!winDragBoundDocs.has(doc)) {
    winDragBoundDocs.add(doc);
    doc.addEventListener('mousedown', e => {
      if (!shouldTriggerWinDrag(e)) return;
      e.preventDefault();
      if (e.detail >= 2) winDblClick();
      else winDrag();
    }, true);
  }

  let wrap = doc.getElementById('winControls');
  if (wrap) return wrap;

  wrap = doc.createElement('div');
  wrap.id = 'winControls';
  wrap.className = 'win-controls';
  wrap.setAttribute('role', 'group');
  wrap.setAttribute('aria-label', '窗口控制');
  wrap.setAttribute('data-no-drag', '');

  const makeBtn = (cls, label, onClick, ...icons) => {
    const btn = doc.createElement('button');
    btn.type = 'button';
    btn.tabIndex = -1;
    btn.className = `win-ctrl ${cls}`;
    btn.title = label;
    btn.setAttribute('aria-label', label);
    btn.addEventListener('click', onClick);
    for (const ic of icons) btn.appendChild(ic);
    return btn;
  };

  const minBtn = makeBtn(
    'win-ctrl-min',
    '最小化',
    () => winMinimize(),
    makeWinSvg(doc, '', [
      ['line', { x1: '0', y1: '5.5', x2: '10', y2: '5.5', stroke: 'currentColor', 'stroke-width': '1' }],
    ]),
  );

  const maxBtn = makeBtn(
    'win-ctrl-max',
    '最大化',
    () => winToggleMaximize(),
    makeWinSvg(doc, 'win-ic-max', [
      ['rect', { x: '0.5', y: '0.5', width: '9', height: '9', rx: '1', fill: 'none', stroke: 'currentColor', 'stroke-width': '1' }],
    ]),
    makeWinSvg(doc, 'win-ic-restore', [
      ['rect', { x: '0.5', y: '2.5', width: '7', height: '7', rx: '1', fill: 'none', stroke: 'currentColor', 'stroke-width': '1' }],
      ['path', { d: 'M2.5 2.5V1.5A1 1 0 0 1 3.5 0.5H8.5A1 1 0 0 1 9.5 1.5V6.5A1 1 0 0 1 8.5 7.5H7.5', fill: 'none', stroke: 'currentColor', 'stroke-width': '1' }],
    ]),
  );

  const closeBtn = makeBtn(
    'win-ctrl-close',
    '关闭',
    () => winClose(),
    makeWinSvg(doc, '', [
      ['path', { d: 'M1 1L9 9M9 1L1 9', stroke: 'currentColor', 'stroke-width': '1.05', 'stroke-linecap': 'round' }],
    ]),
  );

  wrap.appendChild(minBtn);
  wrap.appendChild(maxBtn);
  wrap.appendChild(closeBtn);
  doc.body.appendChild(wrap);

  const syncMax = maxed => {
    const on = Boolean(maxed);
    doc.documentElement?.classList?.toggle('win-max', on);
    const label = on ? '还原' : '最大化';
    maxBtn.title = label;
    maxBtn.setAttribute('aria-label', label);
  };
  if (typeof window !== 'undefined') window.__echoWinMax = syncMax;
  syncMax(doc.documentElement?.classList?.contains('win-max'));

  return wrap;
}
