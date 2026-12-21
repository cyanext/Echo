// L2 状态层：集中管理应用状态与受控读写接口，变更通过 bus 广播。
import { emit } from './bus.js';

const state = {
  bootstrap: null,
  settings: null,
  sessionsData: { loaded: false, computers: [], apps: [], dirs: [], months: [], allComputers: [], allApps: [], allMonths: [], sessions: [] },
  filters: { computer: '', app: '', datePreset: '', from: '', until: '', q: '' },
  activeView: 'overview', // 'overview' | 'session' | 'trash'
  currentSessionPath: '',
  overviewData: null,
  storageData: null,
  trashItems: [],
  sidebarTrashMode: false,
  lastBackupAt: '',
  progress: { running: false, phase: 'idle', done: 0, total: 0, label: '已就绪' },
  settingsOpen: false,
  settingsTab: 'general', // 'general' | 'storage'
  onboardMode: '', // '' | 'wizard' | 'progress'
};

export function getState() {
  return state;
}

export function setBootstrap(data) {
  state.bootstrap = data;
  if (data?.config) state.settings = { ...(state.settings || {}), ...data.config };
  state.progress = {
    running: !!data?.running,
    phase: data?.progress?.phase || 'idle',
    done: data?.progress?.done || 0,
    total: data?.progress?.total || 0,
    label: data?.progress?.label || '',
  };
  emit('state:bootstrap', state.bootstrap);
}

export function setSettings(settings) {
  state.settings = settings ? { ...(state.settings || {}), ...settings } : null;
  emit('state:settings', state.settings);
}

function extractMonths(list) {
  const set = new Set();
  for (const s of list || []) {
    const raw = s?.end || s?.start;
    if (!raw) continue;
    const d = new Date(raw);
    if (Number.isNaN(+d)) continue;
    set.add(`m${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}`);
  }
  return [...set];
}

export function setSessionsData(data, opts = {}) {
  const list = Array.isArray(data) ? data : (data?.sessions || []);
  const compSet = new Set();
  const appSet = new Set();
  const dirSet = new Set();
  for (const s of list) {
    if (s?.computer) compSet.add(s.computer);
    if (s?.app) appSet.add(s.app);
    if (s?.cwd) dirSet.add(s.cwd);
  }
  const computers = Array.isArray(data) ? [...compSet] : (data?.computers || [...compSet]);
  const apps = Array.isArray(data) ? [...appSet] : (data?.apps || [...appSet]);
  const dirs = Array.isArray(data) ? [...dirSet] : (data?.dirs || [...dirSet]);
  const months = extractMonths(list);

  const prev = state.sessionsData || {};
  const unfiltered = !!opts.unfiltered;
  const allComputers = unfiltered
    ? computers
    : [...new Set([...(prev.allComputers || []), ...computers])];
  const allApps = unfiltered
    ? apps
    : [...new Set([...(prev.allApps || []), ...apps])];
  const allMonths = unfiltered
    ? months
    : [...new Set([...(prev.allMonths || []), ...months])];

  state.sessionsData = {
    loaded: true,
    computers,
    apps,
    dirs,
    months,
    allComputers,
    allApps,
    allMonths,
    sessions: list,
  };
  emit('state:sessions', state.sessionsData);
}

export function setFilters(patch) {
  state.filters = { ...state.filters, ...patch };
  emit('state:filters', state.filters);
}

export function setActiveView(view, opts = {}) {
  state.activeView = view;
  if (opts.sessionPath !== undefined) state.currentSessionPath = opts.sessionPath;
  emit('state:view', { view, ...opts });
}

export function setOverviewData(data) {
  state.overviewData = data;
  emit('state:overview', data);
}

export function setStorageData(data) {
  state.storageData = data;
  emit('state:storage', data);
}

export function setTrashItems(items) {
  state.trashItems = Array.isArray(items) ? items : [];
  emit('state:trash', state.trashItems);
}

export function setSidebarTrashMode(on) {
  state.sidebarTrashMode = !!on;
  emit('state:sidebarTrashMode', state.sidebarTrashMode);
}

export function setLastBackupAt(iso) {
  state.lastBackupAt = iso || '';
  emit('state:lastBackupAt', state.lastBackupAt);
}

export function setProgress(patch) {
  state.progress = { ...state.progress, ...patch };
  emit('state:progress', state.progress);
}

export function setSettingsOpen(open, tab) {
  state.settingsOpen = !!open;
  if (tab) state.settingsTab = tab;
  emit('state:settingsOpen', { open: state.settingsOpen, tab: state.settingsTab });
}

export function setOnboardMode(mode) {
  state.onboardMode = mode || '';
  emit('state:onboard', state.onboardMode);
}
