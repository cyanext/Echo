// L3 设置模块：1:1 复刻 EchoSettings.swift（通用 | 存储 两分页，开机自启桥接 shell.setLaunchAtLogin，原总览备份占用合并进存储页）。
import { call, on } from './bus.js';
import { appDisplayName, appIconPath } from './icons.js';
import { api } from './net.js';
import { canPickFolder, openExternal, pickFolder, revealInFinder, setLaunchAtLogin } from './shell.js';
import { getState, setSettings, setSettingsOpen, setStorageData } from './state.js';
import { $, esc, formatBytes, formatRelativeTime, toast } from './ui.js';

let cleanPreview = null;
let cleanError = '';
let cleanSuccess = '';
let loadingStorage = false;
let lastFocusedBeforeSettings = null;
let settingsReqSeq = 0;
let storageReqSeq = 0;
const SAFE_APP_IDS = new Set(['claude', 'codex', 'antigravity']);

const CLEAN_DAYS_OPTIONS = [30, 60, 90, 180];
const BACKUP_HOURS_OPTIONS = [
  [1, '每小时'],
  [6, '每 6 小时'],
  [24, '每天'],
];
const KEEP_OPTIONS = [
  [-1, '永久保留'],
  [90, '保留 90 天'],
  [30, '保留 30 天'],
  [7, '保留 7 天'],
  [0, '不备份'],
];

const KEEP_ROWS = [
  { key: 'message', title: '对话消息', note: '用户消息与 AI 回复正文', color: 'var(--st-msg)', locked: true },
  { key: 'keepToolUse', title: '工具调用', note: '始终保留 Git 提交与合并命令', color: 'var(--st-tool-use)', def: 30 },
  { key: 'keepToolResult', title: '工具结果', note: '', color: 'var(--st-tool-res)', def: 30 },
  { key: 'keepThinking', title: '思考过程', note: '浏览时读取原会话', color: 'var(--st-think)', def: 0 },
  { key: 'keepSystem', title: '系统记录', note: '保留标题、重命名、压缩摘要与用量', color: 'var(--st-sys)', def: 0 },
  { key: 'keepMedia', title: '图片和文件', note: '会话里的截图、PDF 和生成的图片', color: 'var(--st-media)', def: 0 },
];

async function updateSetting(patch, silent = false) {
  // 先乐观合并客户端状态，确保扩展字段也即时反馈
  const prev = getState().settings || {};
  setSettings({ ...prev, ...patch });
  try {
    const updated = await api.saveSettings(patch);
    setSettings({ ...prev, ...patch, ...updated });
    if (patch.theme && window.echoTheme) {
      window.echoTheme.set(patch.theme);
    }
    if (!silent) toast('设置已保存');
  } catch (err) {
    setSettings(prev);
    toast(err?.message || '无法保存设置');
  }
}

async function fetchStorage() {
  const seq = ++storageReqSeq;
  loadingStorage = true;
  renderSettings();
  try {
    const data = await api.storage();
    if (seq !== storageReqSeq) return;
    setStorageData(data);
  } catch (err) {
    if (seq !== storageReqSeq) return;
    toast(err?.message || '无法读取存储占用');
  } finally {
    if (seq === storageReqSeq) {
      loadingStorage = false;
      renderSettings();
    }
  }
}

function renderBarAndLegend(items, total, colorFn) {
  if (!items.length || !total) return '';
  return `<div class="st-bar">${items.map(it =>
    `<span style="flex:${Math.max(1, it.bytes)};background:${colorFn(it)}" data-tip="${esc(`${it.label}：${formatBytes(it.bytes)}${it.sessions ? ` · ${it.sessions} 个会话` : ''}`)}"></span>`
  ).join('')}</div>`
    + `<div class="st-legend">${items.map(it =>
      `<span class="st-leg-item">`
      + `<i class="st-leg-dot" style="background:${colorFn(it)}"></i>`
      + `<span class="st-leg-name">${esc(it.label)}</span>`
      + `<span class="st-leg-val">${formatBytes(it.bytes)}${it.sessions ? `（${it.sessions}）` : ''}</span>`
      + `</span>`
    ).join('')}</div>`;
}

function renderGeneralTab(cfg) {
  const { bootstrap, lastBackupAt } = getState();
  const theme = cfg.theme || window.echoTheme?.get() || 'system';
  const hours = Number(cfg.backupHours) || 1;
  const rawVer = bootstrap?.version || '1.0.0';
  const verText = rawVer === 'dev' ? '开发版' : (rawVer.startsWith('v') ? rawVer : `v${rawVer}`);
  const backupNote = lastBackupAt ? `上次备份：${formatRelativeTime(lastBackupAt)}` : '后台按设定频率自动备份';

  return `<div class="set-stack">`
    + `<div class="set-field">`
    + `<label class="set-field-label" for="setComputerName">电脑名</label>`
    + `<input class="set-input" id="setComputerName" type="text" value="${esc(cfg.computerName || bootstrap?.computer || '')}" placeholder="输入这台电脑的名称" autocomplete="off">`
    + `<span class="set-field-hint">两台电脑用不同的名字，备份各放一个文件夹</span>`
    + `</div>`

    + `<div class="set-field">`
    + `<span class="set-field-label">备份位置</span>`
    + `<div class="set-path-row">`
    + `<span class="set-path-val" title="${esc(cfg.backupDir || '')}">${esc(cfg.backupDirLabel || cfg.backupDir || '~/Documents/回响备份')}</span>`
    + `<button class="btn sm" type="button" id="setPickDir">选择…</button>`
    + `</div>`
    + `<span class="set-field-hint">放在 iCloud 同步的文件夹里，两台电脑都能看到全部会话</span>`
    + `</div>`

    + `<div class="set-row">`
    + `<div class="set-row-text"><span class="set-row-title">备份频率</span><span class="set-row-note" id="setLastBackupNote">${esc(backupNote)}</span></div>`
    + `<div class="set-row-ctrl"><select class="set-select" id="setBackupHours" aria-label="备份频率">${BACKUP_HOURS_OPTIONS.map(([v, lbl]) =>
      `<option value="${v}"${hours === v ? ' selected' : ''}>${lbl}</option>`
    ).join('')}</select></div>`
    + `</div>`

    + `<div class="set-row">`
    + `<div class="set-row-text"><span class="set-row-title">主题</span></div>`
    + `<div class="set-row-ctrl"><select class="set-select" id="setTheme" aria-label="主题">`
    + `<option value="system"${theme === 'system' ? ' selected' : ''}>跟随系统</option>`
    + `<option value="light"${theme === 'light' ? ' selected' : ''}>浅色</option>`
    + `<option value="dark"${theme === 'dark' ? ' selected' : ''}>深色</option>`
    + `</select></div>`
    + `</div>`

    + `<div class="set-row">`
    + `<div class="set-row-text"><span class="set-row-title">开机自动启动</span><span class="set-row-note">在后台备份，不弹窗口</span></div>`
    + `<div class="set-row-ctrl"><button class="switch" type="button" role="switch" aria-checked="${!!cfg.launchAtLogin}" aria-label="开机自动启动" id="setLaunch"></button></div>`
    + `</div>`

    + `<div class="set-row">`
    + `<div class="set-row-text"><span class="set-row-title">自动检查更新</span><span class="set-row-note">当前版本 ${esc(verText)}，有新版本时提示</span></div>`
    + `<div class="set-row-ctrl">`
    + `<button class="btn sm" type="button" id="btnCheckUpdate">检查更新</button>`
    + `<button class="switch" type="button" role="switch" aria-checked="${cfg.autoUpdate !== false}" aria-label="自动检查更新" id="setAutoUpdate"></button>`
    + `</div>`
    + `</div>`

    + `<div class="set-row">`
    + `<div class="set-row-text"><span class="set-row-title">命令行工具 ech</span><span class="set-row-note">${esc(
      cfg.cliInstalled
        ? (cfg.cliInPath ? '已安装 ech 和配套的 skill' : '已安装到 ~/.local/bin/ech。该目录不在终端的 PATH 中，AI 会用完整路径调用')
        : 'AI 可通过 ech 查询以往会话、按时间列出会话和提交'
    )}</span></div>`
    + `<div class="set-row-ctrl"><button class="btn sm" type="button" id="btnInstallCLI">${cfg.cliInstalled ? '重新安装' : '安装'}</button></div>`
    + `</div>`
    + `</div>`;
}

function renderStorageTab(cfg) {
  const { storageData, bootstrap } = getState();
  if (loadingStorage && !storageData) {
    return `<div class="ui-skel"><i class="sk" style="width:35%;height:18px;margin-bottom:14px"></i><i class="sk" style="width:100%;height:14px;margin-bottom:18px"></i><i class="sk" style="width:100%;height:84px"></i></div>`;
  }

  const origin = storageData?.origin || { totalBytes: 0, byApp: [] };
  const backup = storageData?.backup || { totalBytes: 0, byApp: [], byComputer: [], dir: cfg.backupDir || '' };
  const sources = cfg.sources || { claude: true, codex: true, antigravity: true };
  const autoCleanClaude = cfg.autoClean ?? storageData?.autoClean ?? false;
  const cleanDaysClaude = Number(cfg.cleanDays || storageData?.cleanDays || 30);
  const autoCleanCodex = cfg.autoCleanCodex ?? storageData?.autoCleanCodex ?? false;
  const cleanDaysCodex = Number(cfg.cleanDaysCodex || storageData?.cleanDaysCodex || cleanDaysClaude);

  const compName = cfg.computerName || bootstrap?.computer || '本机';
  const backupDir = backup.dir || cfg.backupDir || '';
  const backupDirShort = backupDir.split('/').filter(Boolean).pop() || '回响备份';

  // 按应用对比原文件与备份体积（节省比例）
  const originMap = new Map((origin.byApp || []).map(x => [x.app, x]));
  const backupMap = new Map((backup.byApp || []).map(x => [x.app, x]));
  const appIds = ['claude', 'codex', 'antigravity'];

  const saveRowsHtml = appIds.map(id => {
    const orig = originMap.get(id);
    const bak = backupMap.get(id);
    if (!orig?.bytes && !bak?.bytes) return '';
    const srcB = orig?.bytes || 0;
    const bakB = bak?.bytes || 0;
    const pct = srcB > bakB && srcB > 0 ? Math.round(((srcB - bakB) / srcB) * 100) : 0;
    return `<div class="st-save-row">`
      + `<span class="st-save-name">${esc(appDisplayName(id))}</span>`
      + `<span class="st-save-nums">原 ${formatBytes(srcB)} → 备份 ${formatBytes(bakB)}</span>`
      + (pct > 0 ? `<span class="st-save-pct">省 ${pct}%</span>` : '')
      + `</div>`;
  }).filter(Boolean).join('');

  const toAppUsageItems = list => (list || []).filter(x => x.bytes > 0).map(x => ({
    id: x.app,
    label: x.name || appDisplayName(x.app),
    bytes: x.bytes,
    sessions: x.sessions,
  }));
  const backupAppItems = toAppUsageItems(backup.byApp);

  const compColors = ['var(--accent)', 'var(--app-codex)', 'var(--app-claude)', 'var(--fg-faint)'];
  const compItems = (backup.byComputer || []).filter(x => x.bytes > 0).map((x, i) => ({
    label: x.computer || '本机',
    bytes: x.bytes,
    sessions: x.sessions,
    color: compColors[i % compColors.length],
  }));

  const appColor = it => (SAFE_APP_IDS.has(it?.id) ? `var(--app-${it.id}, var(--accent))` : 'var(--accent)');
  const kindColors = {
    message: 'var(--st-msg)',
    toolUse: 'var(--st-tool-use)',
    toolResult: 'var(--st-tool-res)',
    thinking: 'var(--st-think)',
    system: 'var(--st-sys)',
    media: 'var(--st-media)',
  };
  const byKind = (backup.byKind || []).filter(x => x.bytes > 0).map(x => ({
    label: x.label,
    bytes: x.bytes,
    color: kindColors[x.kind] || 'var(--fg-faint)',
  }));
  const kindTotal = byKind.reduce((s, x) => s + x.bytes, 0);

  // 备份存储块（合并原总览「备份」分布 + 保留老回响按内容类型分段占用条）
  const backupBlock = `<section class="st-block">`
    + `<div class="st-block-head">`
    + `<div class="st-block-top"><h3>备份存储</h3><span class="st-block-sum">共 ${formatBytes(backup.totalBytes)}</span></div>`
    + `<div class="st-block-sub-row">`
    + `<span class="st-block-sub" title="${esc(backupDir)}">${esc(compName)} · ${esc(backupDirShort)}</span>`
    + (backupDir ? `<button class="st-link-btn" type="button" id="btnOpenBackupDir">打开备份文件夹</button>` : '')
    + `</div></div>`
    + (saveRowsHtml ? `<div class="st-save-list">${saveRowsHtml}</div>` : '')
    + (backupAppItems.length
      ? renderBarAndLegend(backupAppItems, backup.totalBytes, appColor)
      : `<div class="st-bar"></div><div class="st-legend"><span class="st-leg-val">尚未生成备份数据</span></div>`)
    + (compItems.length
      ? `<div class="st-comp-wrap"><div class="st-sub-cap">按电脑分布</div>${renderBarAndLegend(compItems, backup.totalBytes, it => it.color)}</div>`
      : '')
    + (byKind.length
      ? `<div class="st-comp-wrap"><div class="st-sub-cap">按内容类型</div>${renderBarAndLegend(byKind, kindTotal, it => it.color)}</div>`
      : '')

    // 保留期限设置
    + `<div class="st-keep-head"><span>类型</span><span>保留期限</span></div>`
    + KEEP_ROWS.map(r => {
      const val = r.locked ? -1 : (cfg[r.key] ?? r.def ?? 0);
      return `<div class="st-keep-row">`
        + `<i class="st-leg-dot" style="background:${r.color}"></i>`
        + `<div class="set-row">`
        + `<div class="set-row-text"><span class="set-row-title">${r.title}</span>${r.note ? `<span class="set-row-note">${r.note}</span>` : ''}</div>`
        + `<div class="set-row-ctrl">`
        + (r.locked
          ? `<select class="set-select" disabled aria-label="对话消息保留期限"><option selected>永久保留</option></select>`
          : `<select class="set-select" data-keep-key="${r.key}" aria-label="${r.title}保留期限">${KEEP_OPTIONS.map(([v, lbl]) =>
              `<option value="${v}"${Number(val) === v ? ' selected' : ''}>${lbl}</option>`
            ).join('')}</select>`)
        + `</div></div></div>`;
    }).join('')

    // 立即清理卡片
    + `<div class="st-clean-box">`
    + `<div class="st-clean-info">`
    + `<span class="st-clean-main">${
      cleanPreview
        ? (cleanPreview.files > 0
          ? `按当前设置可清理 <strong>${cleanPreview.files} 个文件</strong>，释放 <strong>${formatBytes(cleanPreview.bytes || 0)}</strong>`
          : '暂无可清理的非活跃原会话')
        : '按保留期限与自动清理策略释放磁盘空间'
    }</span>`
    + (cleanSuccess
      ? `<span class="st-clean-sub ok">${esc(cleanSuccess)}</span>`
      : cleanError
        ? `<span class="st-clean-sub err">${esc(cleanError)}</span>`
        : `<span class="st-clean-sub">仅清理已完整备份的原会话并移到废纸篓</span>`)
    + `</div>`
    + `<div class="st-clean-acts">`
    + `<button class="btn sm" type="button" id="btnCalcClean">估算空间</button>`
    + `<button class="btn sm primary" type="button" id="btnRunClean">立即清理</button>`
    + `</div></div>`
    + `</section>`;

  // 本机原文件占用与来源卡片
  const originAppItems = toAppUsageItems(origin.byApp);

  const sourcesBlock = `<section class="st-block">`
    + `<div class="st-block-head">`
    + `<div class="st-block-top"><h3>来源与本机原文件</h3><span class="st-block-sum">共 ${formatBytes(origin.totalBytes)}</span></div>`
    + `<div class="st-block-sub-row"><span class="st-block-sub">勾选要备份的应用，并按应用配置非活跃原会话自动清理</span><button class="st-link-btn" type="button" id="btnRefreshStorage">重新统计</button></div>`
    + `</div>`
    + (originAppItems.length ? renderBarAndLegend(originAppItems, origin.totalBytes, appColor) : '')
    + `<div class="st-source-list">${appIds.map(id => {
      const orig = originMap.get(id);
      const on = !!sources[id];
      const meta = orig && (orig.sessions || orig.bytes)
        ? `${orig.sessions || 0} 个会话 · ${formatBytes(orig.bytes || 0)}`
        : '暂无本机原会话';
      const supportsAutoClean = id === 'claude' || id === 'codex';
      const acOn = id === 'claude' ? autoCleanClaude : autoCleanCodex;
      const acDays = id === 'claude' ? cleanDaysClaude : cleanDaysCodex;

      return `<div class="st-source-card">`
        + `<div class="st-source-head">`
        + `<img class="st-source-ic" src="${appIconPath(id)}" alt="">`
        + `<div class="st-source-meta"><span class="st-source-name">${esc(appDisplayName(id))}</span><span class="st-source-desc">${esc(meta)}</span></div>`
        + `<button class="switch" type="button" role="switch" aria-checked="${on}" aria-label="备份 ${esc(appDisplayName(id))}" data-set-src="${id}"></button>`
        + `</div>`
        + (on && supportsAutoClean
          ? `<div class="st-source-body">`
            + `<div class="set-row"><div class="set-row-text"><span class="set-row-title">自动清理非活跃会话</span><span class="set-row-note">仅清理已完整备份的会话并移到废纸篓</span></div>`
            + `<div class="set-row-ctrl"><button class="switch" type="button" role="switch" aria-checked="${!!acOn}" aria-label="${esc(appDisplayName(id))} 自动清理" data-ac-app="${id}"></button></div></div>`
            + `<div class="set-row"><div class="set-row-text"><span class="set-row-title">非活跃期限</span></div>`
            + `<div class="set-row-ctrl"><select class="set-select" data-ac-days="${id}"${acOn ? '' : ' disabled'} aria-label="${esc(appDisplayName(id))} 非活跃期限">${CLEAN_DAYS_OPTIONS.map(d =>
                `<option value="${d}"${acDays === d ? ' selected' : ''}>${d} 天</option>`
              ).join('')}</select></div></div>`
            + (acOn && orig?.cleanableCount > 0
              ? `<div class="st-cleanable-note">按当前设置将清理 <strong>${orig.cleanableCount} 个会话</strong>，释放 ${formatBytes(orig.cleanableBytes || 0)}</div>`
              : '')
            + `</div>`
          : '')
        + `</div>`;
    }).join('')}</div>`
    + `</section>`;

  return `<div class="st-sections">${backupBlock}${sourcesBlock}</div>`;
}

function renderSettings() {
  const panel = $('settings');
  const page = $('settingsPage');
  const titleEl = $('settingsTitle');
  const seg = $('settingsSeg');
  if (!panel || !page) return;

  const { settingsOpen, settingsTab, settings, bootstrap } = getState();
  panel.hidden = !settingsOpen;
  if (!settingsOpen) return;

  // 若用户正在输入框内编辑，不整页重绘以避免摧毁焦点与输入法组字
  const active = document.activeElement;
  if (active && page.contains(active) && (active.tagName === 'INPUT' || active.tagName === 'TEXTAREA') && page.dataset.renderedTab === settingsTab) {
    const noteEl = page.querySelector('#setLastBackupNote');
    const { lastBackupAt } = getState();
    if (noteEl && lastBackupAt) noteEl.textContent = `上次备份：${formatRelativeTime(lastBackupAt)}`;
    return;
  }

  if (titleEl) titleEl.textContent = settingsTab === 'storage' ? '存储' : '通用';
  seg?.querySelectorAll('[data-set-tab]').forEach(btn => {
    const on = btn.dataset.setTab === settingsTab;
    btn.classList.toggle('on', on);
    btn.setAttribute('aria-selected', String(on));
  });

  const cfg = settings || bootstrap?.config || {};
  page.dataset.renderedTab = settingsTab;
  page.innerHTML = settingsTab === 'storage' ? renderStorageTab(cfg) : renderGeneralTab(cfg);

  if (settingsTab === 'general') {
    const nameInput = page.querySelector('#setComputerName');
    const saveCompName = () => {
      const next = (nameInput?.value || '').trim();
      if (next && next !== (cfg.computerName || '')) {
        updateSetting({ computerName: next });
      }
    };
    nameInput?.addEventListener('blur', saveCompName);
    nameInput?.addEventListener('keydown', e => {
      if (e.key === 'Enter') {
        e.preventDefault();
        saveCompName();
        nameInput.blur();
      }
    });

    page.querySelector('#setPickDir')?.addEventListener('click', async () => {
      if (canPickFolder()) {
        const picked = await pickFolder(cfg.backupDir || '');
        if (picked) updateSetting({ backupDir: picked });
        return;
      }
      const manual = await call('dialog:rename', {
        title: '选择备份位置',
        current: cfg.backupDir || '',
        placeholder: '输入备份文件夹完整路径',
      });
      if (manual) updateSetting({ backupDir: manual });
    });

    page.querySelector('#setBackupHours')?.addEventListener('change', e => {
      updateSetting({ backupHours: Number(e.target.value) || 1 });
    });

    page.querySelector('#setTheme')?.addEventListener('change', e => {
      const choice = e.target.value;
      if (window.echoTheme) window.echoTheme.set(choice);
      updateSetting({ theme: choice });
    });

    page.querySelector('#setLaunch')?.addEventListener('click', async () => {
      const next = !cfg.launchAtLogin;
      try {
        await setLaunchAtLogin(next);
      } catch (err) {
        toast(err?.message || '无法更新开机自启状态');
      }
      await updateSetting({ launchAtLogin: next });
    });

    page.querySelector('#setAutoUpdate')?.addEventListener('click', () => {
      updateSetting({ autoUpdate: cfg.autoUpdate === false });
    });

    page.querySelector('#btnCheckUpdate')?.addEventListener('click', async e => {
      const btn = e.currentTarget;
      btn.disabled = true;
      btn.textContent = '检查中…';
      try {
        const res = await api.checkUpdate();
        if (!res?.hasUpdate) {
          toast(`已是最新版本 v${res?.current || cfg.version || ''}`);
          return;
        }
        const notes = String(res.notes || '').slice(0, 420);
        const ans = await call('dialog:confirm', {
          title: `发现新版本 v${res.latest}`,
          message: `当前版本 v${res.current}${notes ? `\n\n${notes}` : ''}`,
          confirmText: res.canInstall ? '立即更新' : '前往下载',
        });
        if (!ans?.ok) return;
        if (res.canInstall && res.assetUrl) {
          toast('正在下载并验证安装包…', 4000);
          const inst = await api.installUpdate(res.assetUrl);
          if (inst?.ok) toast('安装包校验通过，正在更新并重启…', 4000);
          else if (inst?.openUrl) openExternal(inst.openUrl);
        } else if (res.htmlUrl) {
          openExternal(res.htmlUrl);
        }
      } catch (err) {
        toast(err?.message || '检查更新失败，请稍后再试');
      } finally {
        btn.disabled = false;
        btn.textContent = '检查更新';
      }
    });

    page.querySelector('#btnInstallCLI')?.addEventListener('click', async e => {
      const btn = e.currentTarget;
      btn.disabled = true;
      btn.textContent = '安装中…';
      try {
        const res = await api.installCLI();
        setSettings({ ...(getState().settings || {}), cliInstalled: !!res?.cliInstalled, cliInPath: !!res?.cliInPath });
        toast('已安装 ech 和配套的 skill');
        renderSettings();
      } catch (err) {
        toast(err?.message || '安装命令行工具失败');
        btn.disabled = false;
        btn.textContent = cfg.cliInstalled ? '重新安装' : '安装';
      }
    });
  } else {
    page.querySelector('#btnOpenBackupDir')?.addEventListener('click', async () => {
      const dir = getState().storageData?.backup?.dir || cfg.backupDir || '';
      if (!dir) return;
      const done = await revealInFinder(dir);
      if (!done) {
        api.openFile(dir, '', true).catch(err => toast(err?.message || '无法打开备份文件夹'));
      }
    });

    page.querySelectorAll('[data-keep-key]').forEach(sel => {
      sel.addEventListener('change', e => {
        updateSetting({ [sel.dataset.keepKey]: Number(e.target.value) });
      });
    });

    page.querySelectorAll('[data-set-src]').forEach(btn => {
      btn.addEventListener('click', () => {
        const id = btn.dataset.setSrc;
        const cur = cfg.sources || { claude: true, codex: true, antigravity: true };
        updateSetting({ sources: { ...cur, [id]: !cur[id] } });
      });
    });

    page.querySelectorAll('[data-ac-app]').forEach(btn => {
      btn.addEventListener('click', () => {
        const app = btn.dataset.acApp;
        if (app === 'claude') updateSetting({ autoClean: !cfg.autoClean });
        else updateSetting({ autoCleanCodex: !cfg.autoCleanCodex });
      });
    });

    page.querySelectorAll('[data-ac-days]').forEach(sel => {
      sel.addEventListener('change', e => {
        const val = Number(e.target.value) || 30;
        if (sel.dataset.acDays === 'claude') updateSetting({ cleanDays: val });
        else updateSetting({ cleanDaysCodex: val });
      });
    });

    page.querySelector('#btnRefreshStorage')?.addEventListener('click', fetchStorage);

    page.querySelector('#btnCalcClean')?.addEventListener('click', async e => {
      const btn = e.currentTarget;
      btn.disabled = true;
      btn.textContent = '计算中…';
      cleanError = '';
      cleanSuccess = '';
      try {
        cleanPreview = await api.clean(true);
      } catch (err) {
        cleanError = err?.message || '无法估算可释放空间';
      } finally {
        renderSettings();
      }
    });

    page.querySelector('#btnRunClean')?.addEventListener('click', async () => {
      const res = await call('dialog:confirm', {
        title: '立即清理',
        message: '将按当前设置清理超过保留期限的备份冗余内容与已备份的非活跃原会话（原文件将移到废纸篓，对话消息始终保留）。确定继续？',
        confirmText: '立即清理',
      });
      if (!res?.ok) return;
      cleanError = '';
      cleanSuccess = '';
      try {
        const out = await api.clean(false, 'all');
        const errCnt = Array.isArray(out?.errors) ? out.errors.length : 0;
        if (errCnt) {
          cleanError = `有 ${errCnt} 个文件清理失败`;
        } else {
          cleanSuccess = `已清理 ${out?.files || 0} 个文件，释放 ${formatBytes(out?.bytes || 0)}`;
        }
        cleanPreview = null;
        await fetchStorage();
      } catch (err) {
        cleanError = err?.message || '清理失败，请稍后重试';
        renderSettings();
      }
    });
  }
}

export async function openSettings(tab = 'general') {
  lastFocusedBeforeSettings = document.activeElement;
  cleanPreview = null;
  cleanError = '';
  cleanSuccess = '';
  const seq = ++settingsReqSeq;
  setSettingsOpen(true, tab);
  try {
    const latest = await api.settings();
    if (seq !== settingsReqSeq || !getState().settingsOpen) return;
    setSettings(latest);
  } catch {
    // 沿用已有缓存配置
  }
  if (tab === 'storage') fetchStorage();
  if (!document.activeElement || !$('settingsPage')?.contains(document.activeElement)) {
    $('settingsCard')?.focus();
  }
}

function closeSettings() {
  if (!getState().settingsOpen) return;
  setSettingsOpen(false);
  if (lastFocusedBeforeSettings && typeof lastFocusedBeforeSettings.focus === 'function') {
    lastFocusedBeforeSettings.focus();
  }
  lastFocusedBeforeSettings = null;
}

export function initSettings() {
  $('settingsClose')?.addEventListener('click', closeSettings);
  $('settingsBack')?.addEventListener('click', closeSettings);
  $('settings')?.addEventListener('click', e => {
    if (e.target === $('settings')) closeSettings();
  });

  $('settingsSeg')?.addEventListener('click', e => {
    const btn = e.target.closest('[data-set-tab]');
    if (!btn) return;
    const nextTab = btn.dataset.setTab;
    setSettingsOpen(true, nextTab);
    if (nextTab === 'storage') fetchStorage();
  });

  document.addEventListener('keydown', e => {
    if (e.key === 'Escape' && getState().settingsOpen) {
      e.preventDefault();
      closeSettings();
    }
  });

  on('state:settingsOpen', renderSettings);
  on('state:settings', renderSettings);
  on('state:storage', renderSettings);
  on('state:lastBackupAt', iso => {
    if (!getState().settingsOpen || getState().settingsTab !== 'general') return;
    const noteEl = $('settingsPage')?.querySelector('#setLastBackupNote');
    if (noteEl && iso) {
      noteEl.textContent = `上次备份：${formatRelativeTime(iso)}`;
    }
  });
}
