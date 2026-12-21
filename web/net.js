// 网络层：严格对齐 Go 后端 HTTP + SSE 契约，自动附加 X-Echo-Token，零生产假数据。
import { getShellToken } from './shell.js';

function buildHeaders(hasBody) {
  const headers = { Accept: 'application/json' };
  const token = getShellToken();
  if (token) headers['X-Echo-Token'] = token;
  if (hasBody) headers['Content-Type'] = 'application/json';
  return headers;
}

async function request(method, path, body) {
  const res = await fetch(path, {
    method,
    credentials: 'same-origin',
    headers: buildHeaders(body !== undefined),
    body: body !== undefined ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  let data = null;
  try {
    data = text ? JSON.parse(text) : {};
  } catch {
    data = { error: text || `请求失败（${res.status}）` };
  }
  if (!res.ok) {
    const err = new Error(data?.error || `请求失败（${res.status}）`);
    err.code = data?.code || 'INTERNAL';
    err.status = res.status;
    throw err;
  }
  return data;
}

function qs(params) {
  const sp = new URLSearchParams();
  for (const [k, v] of Object.entries(params || {})) {
    if (v !== undefined && v !== null && v !== '') sp.set(k, String(v));
  }
  const s = sp.toString();
  return s ? `?${s}` : '';
}

// ---------- REST 接口 ----------
export const api = {
  bootstrap: () => request('GET', '/api/bootstrap'),
  sessions: filter => request('GET', `/api/sessions${qs(filter)}`),
  session: path => request('GET', `/api/session${qs({ path })}`),
  search: params => request('GET', `/api/search${qs(params)}`),
  overview: week => request('GET', `/api/overview${qs({ week })}`),
  storage: () => request('GET', '/api/storage'),
  settings: () => request('GET', '/api/settings'),
  saveSettings: patch => request('PUT', '/api/settings', patch),
  finishOnboard: payload => request('POST', '/api/onboard/finish', payload),
  backup: () => request('POST', '/api/backup', {}),
  clean: (dryRun, mode = 'all') => request('POST', '/api/clean', { dryRun: !!dryRun, mode }),
  renameSession: (path, title) => request('POST', '/api/session/rename', { path, title }),
  restoreSession: (path, overwrite = false, targetDir = '') =>
    request('POST', '/api/session/restore', { path, overwrite, ...(targetDir ? { targetDir } : {}) }),
  deleteSessions: (paths, keepStats = true, purge = false) =>
    request('POST', '/api/session/delete', { paths, keepStats, purge }),
  moveSessions: (paths, to) => request('POST', '/api/session/move', { paths, to }),
  trash: () => request('GET', '/api/trash'),
  restoreTrash: id => request('POST', '/api/trash/restore', { id }),
  purgeTrash: id => request('POST', '/api/trash/purge', { id }),
  forgetStats: id => request('POST', '/api/stats/forget', { id }),
  moveDir: (from, to, moveFolder = false) => request('POST', '/api/dir/move', { from, to, moveFolder }),
  guessDir: path => request('POST', '/api/dir/guess', { path }),
  openFile: (path, cwd = '', reveal = false) => request('POST', '/api/open-file', { path, cwd, reveal }),
  installCLI: () => request('POST', '/api/cli/install', {}),
  checkUpdate: () => request('GET', '/api/update/check'),
  installUpdate: assetUrl => request('POST', '/api/update/install', { assetUrl }),
};

/** 拼装同源安全会话图片代理路径（必传 path 与 id） */
export function mediaUrl(path, id) {
  if (!path || !id) return '';
  return `/api/media${qs({ path, id })}`;
}

/** 拼装同源安全本地光栅图片代理路径（透传 cwd 与 path） */
export function fileImgUrl(cwd, path) {
  if (!path) return '';
  return `/api/file-img${qs({ path, cwd })}`;
}

/** 订阅 SSE 实时事件流（progress / backup_done / sessions_changed / overview_changed） */
export function subscribeEvents(handlers = {}) {
  if (typeof EventSource === 'undefined') {
    return () => {};
  }
  const token = getShellToken();
  const url = `/api/events${token ? `?token=${encodeURIComponent(token)}` : ''}`;
  let es = null;
  let closed = false;
  let retryTimer = 0;

  const connect = () => {
    if (closed) return;
    es = new EventSource(url);
    const events = ['progress', 'backup_done', 'sessions_changed', 'overview_changed'];
    for (const ev of events) {
      es.addEventListener(ev, e => {
        let data = {};
        try { data = e.data ? JSON.parse(e.data) : {}; } catch { /* 忽略 */ }
        handlers[ev]?.(data);
      });
    }
    es.onerror = () => {
      es?.close();
      if (!closed) {
        clearTimeout(retryTimer);
        retryTimer = setTimeout(connect, 3000);
      }
    };
  };
  connect();

  return () => {
    closed = true;
    clearTimeout(retryTimer);
    es?.close();
  };
}
