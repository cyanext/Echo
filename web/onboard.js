// L3 引导与首次启动准备进度页：1:1 复刻 EchoOnboarding.swift（零外框纯画布、440px 严格对齐、四项核心亮点原句、只调一次 /api/onboard/finish）。
import { call, on } from './bus.js';
import { appDisplayName, appIconPath, brandMarkHtml, iconHtml } from './icons.js';
import { api } from './net.js';
import { canPickFolder, pickFolder, setLaunchAtLogin } from './shell.js';
import { getState, setOnboardMode } from './state.js';
import { $, esc, toast } from './ui.js';

let step = 0; // 0 = 第 1 步，1 = 第 2 步
let submitting = false;

let draft = {
  sources: { claude: true, codex: true, antigravity: true },
  backupDir: '',
  backupDirLabel: '',
  autoCleanClaude: false,
  autoCleanCodex: false,
  cleanDays: 30,
  backupHours: 1,
  launchAtLogin: true,
};

// 严格原句，一字不改
const HIGHLIGHTS = [
  { icon: 'icloudCheck', title: '自动备份', desc: '精简存储节省空间，自动留存历史' },
  { icon: 'search', title: '全局检索', desc: '支持页面与 AI 查找，快速定位原话' },
  { icon: 'undo', title: '跨机续聊', desc: '一键恢复历史会话，跨电脑继续对话' },
  { icon: 'chartBar', title: '数据分析', desc: '统计 Token 用量与 Git 提交记录' },
];

const CLEAN_DAY_OPTS = [
  [30, '30 天'],
  [60, '60 天'],
  [90, '90 天'],
  [180, '180 天'],
];

const BACKUP_HOUR_OPTS = [
  [1, '每小时'],
  [6, '每 6 小时'],
  [24, '每天'],
];

function friendlyBackupName(dir, label) {
  const s = String(dir || '');
  const l = String(label || '');
  if (s.includes('com~apple~CloudDocs') || l.includes('iCloud')) return 'iCloud 云盘';
  if (/\/Documents(\/|$)/i.test(s) || l.includes('文稿')) return '本机文稿';
  const base = s.replace(/\/+$/, '').split('/').filter(Boolean).pop();
  return base || '本地备份目录';
}

function abbreviatePath(dir, label) {
  const s = String(dir || '');
  if (!s) return label || '~/Documents/回响备份';
  return s.replace(/^\/Users\/[^/]+/, '~').replace(/^\/home\/[^/]+/, '~');
}

function highlightsHtml() {
  return `<div class="ob-highlights">${HIGHLIGHTS.map(h =>
    `<div class="ob-hl-item">`
    + `<span class="ob-hl-ic">${iconHtml(h.icon)}</span>`
    + `<div class="ob-hl-text"><strong>${esc(h.title)}</strong><p>${esc(h.desc)}</p></div>`
    + `</div>`
  ).join('')}</div>`;
}

function syncDraftFromState() {
  const { bootstrap, settings } = getState();
  const cfg = settings || bootstrap?.config || {};
  const srcs = bootstrap?.sources || [];
  draft = {
    sources: {
      claude: cfg.sources?.claude ?? (srcs.find(s => s.id === 'claude')?.enabled ?? true),
      codex: cfg.sources?.codex ?? (srcs.find(s => s.id === 'codex')?.enabled ?? true),
      antigravity: cfg.sources?.antigravity ?? (srcs.find(s => s.id === 'antigravity')?.enabled ?? true),
    },
    backupDir: cfg.backupDir || bootstrap?.backupDir || '~/Documents/回响备份',
    backupDirLabel: cfg.backupDirLabel || bootstrap?.backupDirLabel || '',
    autoCleanClaude: cfg.autoClean ?? false,
    autoCleanCodex: cfg.autoCleanCodex ?? false,
    cleanDays: cfg.cleanDays || 30,
    backupHours: cfg.backupHours || 1,
    launchAtLogin: bootstrap?.needsOnboard ? true : (cfg.launchAtLogin ?? true),
  };
}

function renderStep1(root) {
  const { bootstrap } = getState();
  const detected = new Map((bootstrap?.sources || []).map(s => [s.id, s]));
  const appIds = ['claude', 'codex', 'antigravity'];
  const enabledCount = appIds.filter(id => draft.sources[id]).length;
  const isCloud = String(draft.backupDir).includes('com~apple~CloudDocs') || String(draft.backupDirLabel).includes('iCloud');

  root.innerHTML = `<div class="ob-body">`
    + `<div class="ob-brand">`
    + brandMarkHtml(34)
    + `<h1 class="ob-title">欢迎使用回响</h1>`
    + `<p class="ob-sub">你和 AI 聊过的，回响都记得</p>`
    + `</div>`

    + `<div class="ob-content">`
    + `<p class="ob-sec-title">备份来源</p>`
    + `<div class="ob-src-list">${appIds.map(id => {
      const info = detected.get(id);
      const installed = info ? !!info.detected : true;
      const on = !!draft.sources[id];
      const dim = !(installed && on);
      return `<button class="ob-src-row${dim ? ' dim' : ''}" type="button" role="checkbox" aria-checked="${on}" data-src="${id}">`
        + `<img class="ob-src-ic" src="${appIconPath(id)}" alt="">`
        + `<span class="ob-src-main"><span class="ob-src-name">${esc(appDisplayName(id))}</span><span class="ob-src-state">${installed ? '已就绪' : '未安装'}</span></span>`
        + `<span class="ob-check${on ? ' on' : ''}">${iconHtml(on ? 'checkCircle' : 'circle')}</span>`
        + `</button>`;
    }).join('')}</div>`

    + `<p class="ob-sec-title gap-lg">备份位置</p>`
    + `<div class="ob-loc-row">`
    + `<span class="ob-loc-ic">${iconHtml(isCloud ? 'icloud' : 'folder')}</span>`
    + `<div class="ob-loc-text">`
    + `<span class="ob-loc-name">${esc(friendlyBackupName(draft.backupDir, draft.backupDirLabel))}</span>`
    + `<span class="ob-loc-path" title="${esc(draft.backupDir)}">${esc(abbreviatePath(draft.backupDir, draft.backupDirLabel))}</span>`
    + `</div>`
    + `<button class="ob-text-btn" type="button" id="obPickDirBtn">更改…</button>`
    + `</div>`
    + `</div>`

    + `<div class="ob-footer">`
    + `<div class="ob-steps-ind">`
    + `<div class="ob-dots" aria-hidden="true"><span class="ob-dot active"></span><span class="ob-dot"></span></div>`
    + `<span class="ob-step-txt">第 1 步，共 2 步</span>`
    + `</div>`
    + `<button class="ob-primary-btn" type="button" id="obNextBtn"${enabledCount === 0 ? ' disabled' : ''}>下一步</button>`
    + `</div>`

    + highlightsHtml()
    + `</div>`;

  root.querySelectorAll('[data-src]').forEach(btn => {
    btn.addEventListener('click', () => {
      const id = btn.dataset.src;
      draft.sources[id] = !draft.sources[id];
      renderStep1(root);
    });
  });

  root.querySelector('#obPickDirBtn')?.addEventListener('click', async () => {
    if (canPickFolder()) {
      const picked = await pickFolder(draft.backupDir);
      if (picked) {
        draft.backupDir = picked;
        draft.backupDirLabel = '';
        renderStep1(root);
      }
      return;
    }
    const manual = await call('dialog:rename', {
      title: '更改备份位置',
      current: draft.backupDir,
      placeholder: '输入备份文件夹完整路径',
    });
    if (manual) {
      draft.backupDir = manual;
      draft.backupDirLabel = '';
      renderStep1(root);
    }
  });

  root.querySelector('#obNextBtn')?.addEventListener('click', () => {
    step = 1;
    render();
  });
}

function renderStep2(root) {
  const anyClean = draft.autoCleanClaude || draft.autoCleanCodex;

  root.innerHTML = `<div class="ob-body">`
    + `<div class="ob-brand">`
    + brandMarkHtml(34)
    + `<h1 class="ob-title">配置清理与备份</h1>`
    + `<p class="ob-sub">默认保留所有原始会话，随时可在设置中调整</p>`
    + `</div>`

    + `<div class="ob-content">`
    + `<p class="ob-sec-title">自动清理非活跃原会话</p>`
    + `<p class="ob-sec-note">仅清理已完整备份的旧会话并移至废纸篓，需要续聊时可一键恢复</p>`
    + `<div class="ob-pref-list">`
    + `<div class="ob-clean-row">`
    + `<img class="ob-clean-ic" src="${appIconPath('claude')}" alt="">`
    + `<span class="ob-clean-name">Claude Code</span>`
    + `<button class="switch" type="button" role="switch" aria-checked="${draft.autoCleanClaude}" aria-label="自动清理 Claude Code 非活跃会话" id="obCleanClaude"></button>`
    + `</div>`
    + `<div class="ob-clean-row">`
    + `<img class="ob-clean-ic" src="${appIconPath('codex')}" alt="">`
    + `<span class="ob-clean-name">Codex</span>`
    + `<button class="switch" type="button" role="switch" aria-checked="${draft.autoCleanCodex}" aria-label="自动清理 Codex 非活跃会话" id="obCleanCodex"></button>`
    + `</div>`
    + `<div class="ob-sub-row${anyClean ? '' : ' disabled'}">`
    + `<span class="ob-sub-label">非活跃期限</span>`
    + `<div class="ob-choice${anyClean ? '' : ' disabled'}" role="group" aria-label="非活跃期限">${CLEAN_DAY_OPTS.map(([val, lbl]) =>
      `<button class="ob-choice-btn${draft.cleanDays === val ? ' on' : ''}" type="button" data-days="${val}"${anyClean ? '' : ' disabled'}>${lbl}</button>`
    ).join('')}</div>`
    + `</div>`
    + `</div>`

    + `<p class="ob-sec-title gap-md">后台运行</p>`
    + `<div class="ob-pref-list spacious">`
    + `<div class="ob-run-row">`
    + `<span class="ob-run-title">备份频率</span>`
    + `<div class="ob-choice" role="group" aria-label="备份频率">${BACKUP_HOUR_OPTS.map(([val, lbl]) =>
      `<button class="ob-choice-btn${draft.backupHours === val ? ' on' : ''}" type="button" data-hours="${val}">${lbl}</button>`
    ).join('')}</div>`
    + `</div>`
    + `<div class="ob-run-row">`
    + `<div class="ob-run-text"><span class="ob-run-title">开机自动启动</span><span class="ob-run-desc">登录系统后在菜单栏静默运行，持续保存新对话</span></div>`
    + `<button class="switch" type="button" role="switch" aria-checked="${draft.launchAtLogin}" aria-label="开机自动启动" id="obLaunch"></button>`
    + `</div>`
    + `</div>`
    + `</div>`

    + `<div class="ob-footer">`
    + `<div class="ob-steps-ind">`
    + `<div class="ob-dots" aria-hidden="true"><span class="ob-dot"></span><span class="ob-dot active"></span></div>`
    + `<span class="ob-step-txt">第 2 步，共 2 步</span>`
    + `</div>`
    + `<div class="ob-btns">`
    + `<button class="ob-back-btn" type="button" id="obBackBtn">上一步</button>`
    + `<button class="ob-primary-btn wide" type="button" id="obFinishBtn"${submitting ? ' disabled' : ''}>${submitting ? '正在准备…' : '开始使用'}</button>`
    + `</div>`
    + `</div>`

    + highlightsHtml()
    + `</div>`;

  root.querySelector('#obCleanClaude')?.addEventListener('click', () => {
    draft.autoCleanClaude = !draft.autoCleanClaude;
    renderStep2(root);
  });

  root.querySelector('#obCleanCodex')?.addEventListener('click', () => {
    draft.autoCleanCodex = !draft.autoCleanCodex;
    renderStep2(root);
  });

  root.querySelectorAll('[data-days]').forEach(btn => {
    btn.addEventListener('click', () => {
      draft.cleanDays = Number(btn.dataset.days) || 30;
      renderStep2(root);
    });
  });

  root.querySelectorAll('[data-hours]').forEach(btn => {
    btn.addEventListener('click', () => {
      draft.backupHours = Number(btn.dataset.hours) || 1;
      renderStep2(root);
    });
  });

  root.querySelector('#obLaunch')?.addEventListener('click', () => {
    draft.launchAtLogin = !draft.launchAtLogin;
    renderStep2(root);
  });

  root.querySelector('#obBackBtn')?.addEventListener('click', () => {
    step = 0;
    render();
  });

  root.querySelector('#obFinishBtn')?.addEventListener('click', async () => {
    if (submitting) return;
    submitting = true;
    renderStep2(root);
    try {
      // 同步开机自启给原生外壳（浏览器下为无操作）
      await setLaunchAtLogin(draft.launchAtLogin).catch(() => {});
      // 只调用一次 POST /api/onboard/finish（服务端会自动触发首次备份，严禁重复调用 POST /api/backup）
      await api.finishOnboard({
        sources: { ...draft.sources },
        backupDir: draft.backupDir,
        launchAtLogin: draft.launchAtLogin,
        autoClean: draft.autoCleanClaude,
        cleanDays: draft.cleanDays,
        autoCleanCodex: draft.autoCleanCodex,
        cleanDaysCodex: draft.cleanDays,
        backupHours: draft.backupHours,
      });
      submitting = false;
      setOnboardMode('progress');
    } catch (err) {
      submitting = false;
      toast(err?.message || '无法保存初始化设置');
      renderStep2(root);
    }
  });
}

function stageStepIndex(phase, running, pct) {
  if (!running && pct >= 100) return 3;
  const p = String(phase || '').toLowerCase();
  if (p === 'done' || p === 'ready') return 3;
  if (p === 'index' || p === 'indexing' || p === 'overview') return 2;
  if (p === 'backup' || p === 'slim' || p === 'copy') return 1;
  return 0;
}

function renderProgress(root) {
  if (!root) return;
  const { progress } = getState();
  const total = Number(progress.total) || 0;
  const done = Number(progress.done) || 0;
  const pct = total > 0
    ? Math.max(4, Math.min(100, Math.round((done / total) * 100)))
    : (progress.phase === 'done' ? 100 : 12);
  const sIdx = stageStepIndex(progress.phase, progress.running, pct);

  const stageNames = ['扫描来源', '备份与精简', '建立索引'];
  const titleText = sIdx >= 3
    ? '准备就绪'
    : sIdx === 2
      ? '正在建立全文与总览索引'
      : sIdx === 1
        ? '正在备份并精简会话'
        : '正在扫描本机 AI 会话';
  const detailText = progress.label || (sIdx >= 3 ? '即将进入回响' : '处理中…');

  const stagesHtml = stageNames.map((label, i) => {
    const isDone = sIdx > i;
    const isActive = sIdx === i;
    const sep = i > 0 ? `<span class="ob-stage-sep">${iconHtml('right')}</span>` : '';
    const marker = isDone
      ? `<span class="ob-stage-ck">${iconHtml('checkCircle')}</span>`
      : `<span class="ob-stage-dot"></span>`;
    return `${sep}<span class="ob-stage${isDone ? ' done' : ''}${isActive ? ' active' : ''}">${marker}<span>${label}</span></span>`;
  }).join('');

  root.innerHTML = `<div class="ob-body">`
    + `<div class="ob-brand">`
    + brandMarkHtml(36)
    + `<h1 class="ob-title prog">正在准备你的回响</h1>`
    + `</div>`
    + `<div class="ob-stages" aria-label="准备阶段">${stagesHtml}</div>`
    + `<div class="ob-prog-track" role="progressbar" aria-valuenow="${pct}" aria-valuemin="0" aria-valuemax="100">`
    + `<div class="ob-prog-fill" style="width:${pct}%"></div>`
    + `</div>`
    + `<div class="ob-prog-status">`
    + `<span class="ob-prog-title">${esc(titleText)}</span>`
    + `<span class="ob-prog-detail">${pct}% · ${esc(detailText)}</span>`
    + `</div>`
    + `<button class="ob-skip-btn" type="button" id="obSkipBtn">后台继续，先进入</button>`
    + highlightsHtml()
    + `</div>`;

  root.querySelector('#obSkipBtn')?.addEventListener('click', () => {
    setOnboardMode('');
    call('app:enterMain');
  });
}

export function render() {
  const root = $('onboard');
  if (!root) return;
  const { onboardMode } = getState();
  if (!onboardMode) {
    root.hidden = true;
    root.innerHTML = '';
    return;
  }
  root.hidden = false;
  if (onboardMode === 'progress') {
    renderProgress(root);
    return;
  }
  if (step === 0) renderStep1(root);
  else renderStep2(root);
}

export function initOnboard() {
  on('state:bootstrap', syncDraftFromState);
  on('state:onboard', mode => {
    if (mode === 'wizard') {
      step = 0;
      submitting = false;
      syncDraftFromState();
    }
    render();
  });
  on('state:progress', () => {
    if (getState().onboardMode === 'progress') renderProgress($('onboard'));
  });
}
