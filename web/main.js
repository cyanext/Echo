// L4 装配入口：事件接线、SSE 实时事件流防抖订阅、视图路由与首屏初始化。
import { provideAll } from './bus.js';
import { initChat } from './chat.js';
import { initDialogs } from './dialogs.js';
import { api, subscribeEvents } from './net.js';
import { initOnboard } from './onboard.js';
import { initOverview, loadOverview } from './overview.js';
import { initSettings, openSettings } from './settings.js';
import { setRuntimeToken } from './shell.js';
import { initSidebar } from './sidebar.js';
import {
  getState,
  setActiveView,
  setBootstrap,
  setLastBackupAt,
  setOnboardMode,
  setProgress,
  setSessionsData,
  setTrashItems,
} from './state.js';
import { $, debounce, initUi, setMenu, toast, toggleDesktopSidebar } from './ui.js';

function updateMobileBar(view, opts = {}) {
  const titleEl = $('pageTitle');
  const subEl = $('pageSubtitle');
  if (!titleEl || !subEl) return;

  if (view === 'overview') {
    titleEl.textContent = '总览';
    subEl.textContent = getState().bootstrap?.computer || '';
  } else if (view === 'trash') {
    titleEl.textContent = '最近删除';
    subEl.textContent = `${getState().trashItems.length} 个会话`;
  } else if (view === 'session') {
    const sess = getState().sessionsData.sessions.find(s => s.path === opts.sessionPath);
    titleEl.textContent = sess?.title || '会话详情';
    subEl.textContent = sess?.dir || '';
  }
}

function switchView(view, opts = {}) {
  const map = {
    overview: $('viewOverview'),
    session: $('viewSession'),
    trash: $('viewTrash'),
  };
  for (const [k, el] of Object.entries(map)) {
    if (el) el.hidden = k !== view;
  }
  updateMobileBar(view, opts);
  setActiveView(view, opts);
}

let sessionsReqSeq = 0;

async function reloadSessions() {
  const seq = ++sessionsReqSeq;
  try {
    const { filters } = getState();
    const unfiltered = !filters.computer && !filters.app && !filters.from && !filters.until;
    const data = await api.sessions({
      computer: filters.computer,
      app: filters.app,
      from: filters.from,
      until: filters.until,
    });
    if (seq !== sessionsReqSeq) return;
    setSessionsData(data, { unfiltered });
    const st = getState();
    if (st.activeView === 'session' && st.currentSessionPath) {
      const still = (st.sessionsData.sessions || []).find(s => s.path === st.currentSessionPath);
      if (still) {
        updateMobileBar('session', { sessionPath: st.currentSessionPath });
      } else if (unfiltered) {
        switchView('overview');
      }
    }
  } catch (err) {
    if (seq !== sessionsReqSeq) return;
    toast(err?.message || '无法加载会话列表');
  }
}

async function reloadTrash() {
  try {
    const data = await api.trash();
    setTrashItems(data?.items || []);
  } catch {
    setTrashItems([]);
  }
}

async function triggerBackup() {
  try {
    setProgress({ running: true, phase: 'scan', done: 0, total: 0, label: '正在备份…' });
    await api.backup();
    toast('已开始后台备份');
  } catch (err) {
    setProgress({ running: false, phase: 'idle', label: '备份失败' });
    toast(err?.message || '无法启动备份');
  }
}

async function enterMain() {
  // 首帧立即切入总览与侧栏骨架屏，绝不因后台备份或大库统计阻塞导致整页白屏
  switchView('overview');
  await Promise.all([reloadSessions(), reloadTrash(), loadOverview()]);
}

function wireNavigation() {
  $('menuBtn')?.addEventListener('click', () => {
    if (window.innerWidth < 768) {
      const app = $('app');
      setMenu(!app?.classList.contains('menu'));
    } else {
      toggleDesktopSidebar();
    }
  });
  $('scrim')?.addEventListener('click', () => setMenu(false));
}

function wireEvents() {
  // 对紧邻的 backup_done + sessions_changed + overview_changed 合并防抖（300ms），避免双倍全量重刷
  let needSessions = false;
  let needOverview = false;
  const flushReload = debounce(() => {
    const tasks = [];
    if (needSessions) {
      needSessions = false;
      tasks.push(reloadSessions());
    }
    if (needOverview) {
      needOverview = false;
      tasks.push(loadOverview());
    }
    if (tasks.length) Promise.all(tasks);
  }, 300);

  subscribeEvents({
    progress(data) {
      setProgress({
        running: true,
        phase: data.phase || 'backup',
        done: data.done || 0,
        total: data.total || 0,
        label: data.label || '正在备份…',
      });
    },
    async backup_done(data = {}) {
      const ok = data.ok !== false;
      setProgress({
        running: false,
        phase: ok ? 'done' : 'error',
        done: ok ? 100 : 0,
        total: 100,
        label: ok ? '备份完成' : (data.error || '备份失败'),
      });
      if (ok) setLastBackupAt(new Date().toISOString());

      const { onboardMode } = getState();
      if (onboardMode === 'progress') {
        setTimeout(async () => {
          if (getState().onboardMode === 'progress') {
            setOnboardMode('');
            await enterMain();
          }
        }, 350);
      } else {
        needSessions = true;
        needOverview = true;
        flushReload();
      }

      if (ok) {
        toast('备份与索引已完成');
      } else {
        toast(data.error ? `备份失败：${data.error}` : '备份过程中出现错误');
      }
    },
    sessions_changed() {
      needSessions = true;
      flushReload();
    },
    overview_changed() {
      needOverview = true;
      flushReload();
    },
  });
}

async function boot() {
  initUi();
  initDialogs();
  initOnboard();
  initSidebar();
  initChat();
  initOverview();
  initSettings();
  wireNavigation();

  provideAll({
    'app:openSession': (path, opts = {}) => switchView('session', { sessionPath: path, ...opts }),
    'app:openOverview': () => switchView('overview'),
    'app:openTrash': async () => {
      await reloadTrash();
      switchView('trash');
    },
    'app:openSettings': tab => openSettings(tab || 'general'),
    'app:reloadSessions': reloadSessions,
    'app:reloadOverview': loadOverview,
    'app:reloadTrash': reloadTrash,
    'app:triggerBackup': triggerBackup,
    'app:enterMain': enterMain,
  });

  wireEvents();

  try {
    const bootData = await api.bootstrap();
    if (bootData?.token) setRuntimeToken(bootData.token);
    setBootstrap(bootData);
    if (bootData.config?.theme && window.echoTheme) {
      window.echoTheme.set(bootData.config.theme);
    }
    if (bootData.needsOnboard) {
      setOnboardMode('wizard');
      return;
    }
    await enterMain();
  } catch (err) {
    toast(err?.message || '无法连接回响本地服务');
    switchView('overview');
  }
}

boot();
