// 纯渲染模块：跨供应商工具归一化、工具调用汇总摘要、统一步骤卡片、噪音工具折叠、长文本折叠卡片。
// 兼容 Claude Code、Codex 与 Antigravity。
import {
  editPairs,
  editStat,
  escapeHtml as esc,
  highlight,
  langOf,
  parseApplyPatch,
  renderDiff,
  renderPatchDiff,
  renderWriteCode,
} from './diff.js';
import { CLEANED, chipsText } from './markdown.js';
import { picPillHtml, picsGridHtml } from './refs.js';

const STEP_ICONS = {
  terminal: '<svg class="st-ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 19h8"/><path d="m4 17 6-6-6-6"/></svg>',
  eye: '<svg class="st-ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M2.062 12.348a1 1 0 0 1 0-.696 10.75 10.75 0 0 1 19.876 0 1 1 0 0 1 0 .696 10.75 10.75 0 0 1-19.876 0"/><circle cx="12" cy="12" r="3"/></svg>',
  edit: '<svg class="st-ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 3H5a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2v-7"/><path d="M18.375 2.625a1 1 0 0 1 3 3l-9.013 9.014a2 2 0 0 1-.853.505l-2.873.84a.5.5 0 0 1-.62-.62l.84-2.873a2 2 0 0 1 .506-.852z"/></svg>',
  search: '<svg class="st-ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="11" cy="11" r="7.5"/><path d="m21 21-4.35-4.35"/></svg>',
  globe: '<svg class="st-ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="9.5"/><path d="M12 2.5a14 14 0 0 0 0 19 14 14 0 0 0 0-19"/><path d="M2.5 12h19"/></svg>',
  bot: '<svg class="st-ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 8V4H8"/><rect width="16" height="12" x="4" y="8" rx="2"/><path d="M2 14h2M20 14h2M15 13v2M9 13v2"/></svg>',
  list: '<svg class="st-ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 6h.01M3 12h.01M3 18h.01M8 6h13M8 12h13M8 18h13"/></svg>',
  ask: '<svg class="st-ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="9.5"/><path d="M9.2 9.5a3 2.5 0 0 1 5.6 0c0 1.8-2 2-2.8 3.2"/><path d="M12 17h.01"/></svg>',
  think: '<svg class="st-ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 3a7 7 0 0 0-4.5 12.35c.6.5 1 1.2 1.1 2h6.8c.1-.8.5-1.5 1.1-2A7 7 0 0 0 12 3z"/><path d="M9.5 21h5"/></svg>',
  tool: '<svg class="st-ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M14.7 6.3a1 1 0 0 0 0 1.4l1.6 1.6a1 1 0 0 0 1.4 0l3.1-3.1a6 6 0 0 1-7.9 7.9l-7.2 7.2a1.5 1.5 0 0 1-2.1-2.1l7.2-7.2a6 6 0 0 1 7.9-7.9z"/></svg>',
  file: '<svg class="fold-ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M6 21a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h7.5L19 8.5V19a2 2 0 0 1-2 2z"/><path d="M13.5 3v5.5H19"/><path d="M8.5 13h7M8.5 17h5"/></svg>',
  sys: '<svg class="fold-ic" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="8"/><path d="M12 11v5M12 8h.01"/></svg>',
  chev: '<svg class="chev" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m9 6 6 6-6 6"/></svg>',
  stepChev: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m6 9 6 6 6-6"/></svg>',
  chevDown: '<svg class="fold-chev" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m6 9 6 6 6-6"/></svg>',
};

const QUIET_TOOLS = new Set([
  'ToolSearch', 'ListAgents', 'TodoWrite', 'TaskCreate', 'TaskUpdate', 'TaskList',
  'TaskGet', 'TaskOutput', 'TaskStop', 'Monitor', 'ScheduleWakeup', 'EnterPlanMode',
  'update_plan', 'tool_search', 'write_stdin',
  'update_steps', 'manage_task', 'manage_subagents', 'define_subagent', 'schedule',
]);

const EDIT_TOOLS = new Set([
  'Edit', 'MultiEdit', 'NotebookEdit',
  'edit_file', 'apply_patch', 'replace_file_content', 'multi_replace_file_content',
]);
const WRITE_TOOLS = new Set(['Write', 'write_file', 'write_to_file']);
const BASH_TOOLS = new Set(['Bash', 'exec_command', 'shell', 'shell_command', 'exec', 'run_command']);
const READ_TOOLS = new Set(['Read', 'read_file', 'view_file', 'view_file_outline', 'view_code_item', 'view_image']);
const SEARCH_TOOLS = new Set(['Grep', 'Glob', 'grep', 'grep_files', 'ripgrep', 'find_files', 'glob', 'list_dir', 'grep_search', 'find_by_name']);
const WEB_TOOLS = new Set(['WebSearch', 'WebFetch', 'web_search', 'web_fetch', 'fetch_url', 'search_web', 'read_url_content']);
const AGENT_TOOLS = new Set(['Agent', 'Task', 'invoke_subagent', 'run_workflow', 'swarm']);
const MSG_TOOLS = new Set(['SendMessage', 'send_message']);
const ASK_TOOLS = new Set(['AskUserQuestion', 'ask_question', 'request_user_input']);

const base = p => String(p == null ? '' : p).split('/').filter(Boolean).pop() || '';
const firstLine = s => String(s == null ? '' : s).split('\n').find(l => l.trim()) || '';

function fileOf(b) {
  const x = b?.input || {};
  return String(x.file_path || x.notebook_path || x.path || x.Path || x.TargetFile || x.AbsolutePath || '');
}

function commandOf(b) {
  const x = b?.input || {};
  if (typeof x.command === 'string') return x.command;
  if (typeof x.cmd === 'string') return x.cmd;
  if (typeof x.CommandLine === 'string') return x.CommandLine;
  if (Array.isArray(x.command)) return x.command.join(' ');
  if (typeof x.input === 'string' && b.name === 'exec') return x.input;
  return '';
}

function patchTextOf(b) {
  const x = b?.input || {};
  if (typeof x.input === 'string') return x.input;
  if (typeof x.patch === 'string') return x.patch;
  return '';
}

function patchFilesOf(b) {
  const raw = patchTextOf(b);
  return raw ? parseApplyPatch(raw).map(f => f.moveTo || f.path).filter(Boolean) : [];
}

export function normalizeTool(b) {
  const name = b?.name || '';
  const x = b?.input || {};
  const cleaned = typeof x['已清理'] === 'string';

  if (WRITE_TOOLS.has(name)) {
    const f = fileOf(b);
    return { kind: 'write', icon: 'edit', title: f ? `写入 ${base(f)}` : '写入文件', sub: f && f !== base(f) ? f : '', file: f, quiet: false };
  }
  if (EDIT_TOOLS.has(name)) {
    if (name === 'apply_patch') {
      const files = cleaned ? [] : patchFilesOf(b);
      const title = files.length > 1 ? `修改 ${base(files[0])} 等 ${files.length} 个文件` : (files.length === 1 ? `修改 ${base(files[0])}` : '修改文件');
      return { kind: 'edit', icon: 'edit', title, sub: files.length === 1 && files[0] !== base(files[0]) ? files[0] : '', files, quiet: false };
    }
    const f = fileOf(b);
    return { kind: 'edit', icon: 'edit', title: f ? `修改 ${base(f)}` : '修改文件', sub: f && f !== base(f) ? f : '', file: f, quiet: false };
  }
  if (BASH_TOOLS.has(name)) {
    const cmd = commandOf(b);
    const desc = x.toolSummary || x.description || firstLine(cmd);
    return { kind: 'bash', icon: 'terminal', title: desc ? String(desc).slice(0, 140) : '执行命令', sub: x.description || x.toolSummary ? firstLine(cmd).slice(0, 120) : '', command: cmd, quiet: false };
  }
  if (READ_TOOLS.has(name)) {
    const f = fileOf(b);
    return { kind: 'read', icon: 'eye', title: f ? `读取 ${base(f)}` : '读取文件', sub: f && f !== base(f) ? f : '', file: f, quiet: false };
  }
  if (SEARCH_TOOLS.has(name)) {
    const q = x.pattern || x.Pattern || x.Query || x.query || x.path || x.DirectoryPath || x.SearchPath || x.SearchDirectory || '';
    const isFind = name === 'Glob' || name === 'glob' || name === 'find_files' || name === 'find_by_name' || name === 'list_dir';
    const verb = name === 'list_dir' ? '查看目录' : (isFind ? '查找' : '搜索');
    return { kind: 'search', icon: 'search', title: q ? `${verb} ${String(q).slice(0, 120)}` : `${verb}文件`, sub: '', quiet: false };
  }
  if (WEB_TOOLS.has(name)) {
    const isFetch = name === 'WebFetch' || name === 'web_fetch' || name === 'fetch_url' || name === 'read_url_content';
    const q = isFetch ? (x.url || x.Url || '') : (x.query || x.Query || '');
    return { kind: 'web', icon: 'globe', title: q ? `${isFetch ? '读取网页' : '搜索网页'}：${String(q).slice(0, 120)}` : (isFetch ? '读取网页' : '搜索网页'), sub: '', quiet: false };
  }
  if (AGENT_TOOLS.has(name)) {
    const desc = x.description || x.Description || x.Role || x.subagent_type || x.TypeName || '';
    return { kind: 'agent', icon: 'bot', title: desc ? `子代理：${String(desc).slice(0, 120)}` : '调用子代理', sub: '', quiet: false };
  }
  if (name === 'Skill') {
    const sk = x.skill || '';
    return { kind: 'skill', icon: 'list', title: sk ? `使用技能 ${sk}` : '使用技能', sub: '', skill: sk, quiet: false };
  }
  if (MSG_TOOLS.has(name)) {
    const to = x.to || x.Recipient || '';
    return { kind: 'message', icon: 'bot', title: to ? `发消息给「${to}」` : '发送消息', sub: '', to, quiet: false };
  }
  if (ASK_TOOLS.has(name)) {
    const q = x.questions?.[0]?.question || x.question || '';
    return { kind: 'ask', icon: 'ask', title: q ? `提问：${String(q).slice(0, 120)}` : '提问', sub: '', quiet: false };
  }
  if (name === 'ExitPlanMode') {
    return { kind: 'plan', icon: 'list', title: '提交计划', sub: '', quiet: false };
  }
  if (QUIET_TOOLS.has(name)) {
    const quietLabels = {
      TodoWrite: '更新清单',
      update_plan: '更新计划',
      update_steps: '更新步骤',
      ToolSearch: '加载工具',
      tool_search: '加载工具',
      ListAgents: '列出会话',
      Monitor: '等待后台任务',
      TaskStop: '停止后台任务',
      EnterPlanMode: '进入计划模式',
      manage_task: '管理后台任务',
      manage_subagents: '管理子代理',
      define_subagent: '定义子代理',
      schedule: '设置定时提醒',
      write_stdin: '向终端写入输入',
    };
    return { kind: 'quiet', icon: 'list', title: quietLabels[name] || name, sub: '', quiet: true };
  }
  if (name.startsWith('mcp__')) {
    const parts = name.split('__');
    const server = parts[1] || name;
    const tool = parts.slice(2).join('：') || '';
    const val = firstLine(Object.values(x).find(v => typeof v === 'string') || '');
    return { kind: 'mcp', icon: 'tool', title: `${server}${tool ? '：' + tool : ''}`, sub: val.slice(0, 100), server, quiet: false };
  }
  const fallbackVal = cleaned ? '' : firstLine(Object.values(x).find(v => typeof v === 'string') || '');
  return { kind: 'other', icon: 'tool', title: name || '工具调用', sub: fallbackVal.slice(0, 120), quiet: false };
}

export function summarizeTools(tools) {
  const files = new Set();
  const reads = new Set();
  const skills = new Set();
  const peers = new Set();
  const external = new Map();
  let commands = 0;
  let searches = 0;
  let web = 0;
  let agents = 0;
  let asks = 0;
  let anonFile = 0;
  let anonRead = 0;

  for (const b of tools) {
    const info = normalizeTool(b);
    if (info.kind === 'edit' || info.kind === 'write') {
      if (info.files?.length) info.files.forEach(f => files.add(f));
      else files.add(info.file || `#edit_${++anonFile}`);
    } else if (info.kind === 'bash') {
      commands++;
    } else if (info.kind === 'read') {
      reads.add(info.file || `#read_${++anonRead}`);
    } else if (info.kind === 'search') {
      searches++;
    } else if (info.kind === 'web') {
      web++;
    } else if (info.kind === 'agent') {
      agents++;
    } else if (info.kind === 'skill') {
      if (info.skill) skills.add(info.skill);
    } else if (info.kind === 'message') {
      peers.add(info.to || `#peer_${peers.size + 1}`);
    } else if (info.kind === 'ask') {
      asks++;
    } else if (!info.quiet && info.kind !== 'plan') {
      const key = info.kind === 'mcp' ? info.server : (b.name || '工具');
      external.set(key, (external.get(key) || 0) + 1);
    }
  }

  const namedSkills = [...skills].filter(Boolean);
  return [
    files.size && `修改 ${files.size} 个文件`,
    commands && `执行 ${commands} 条命令`,
    reads.size && `读取 ${reads.size} 个文件`,
    searches && `搜索 ${searches} 次`,
    web && `查阅网页 ${web} 次`,
    agents && `${agents} 个子代理`,
    peers.size && `给 ${peers.size} 个会话发消息`,
    namedSkills.length && `使用技能 ${namedSkills.slice(0, 2).join('、')}${namedSkills.length > 2 ? ` 等 ${namedSkills.length} 个` : ''}`,
    asks && `提问 ${asks} 次`,
    ...[...external].map(([k, n]) => `调用 ${k} ${n} 次`),
  ].filter(Boolean).join('，');
}

export function summarizeSteps(steps) {
  const tools = steps.filter(b => b.kind === 'tool');
  const thinking = steps.length - tools.length;
  const toolText = summarizeTools(tools);
  if (toolText) return thinking ? `思考过程 · ${toolText}` : toolText;
  if (thinking && tools.length) return `思考过程 · ${tools.length} 步辅助操作`;
  if (thinking) return '思考过程';
  return tools.length ? `${tools.length} 步辅助操作` : '';
}

function isQuietStep(b) {
  if (!b || b.kind !== 'tool') return false;
  if (b._kid || b.isError) return false;
  return QUIET_TOOLS.has(b.name || '');
}

function renderStatHtml(stat) {
  if (!stat || (!stat.plus && !stat.minus)) return '';
  return `<span class="step-stat">${stat.plus ? `<span class="plus">+${stat.plus}</span>` : ''}${stat.minus ? `<span class="minus">−${stat.minus}</span>` : ''}</span>`;
}

function renderStep(b, index, opts = {}) {
  const kid = b._kid ? ` id="${esc(b._kid)}"` : '';
  const chev = `<span class="step-chevron">${STEP_ICONS.stepChev}</span>`;
  if (b.kind === 'thinking' && b.cleaned) {
    return `<li class="step thinking"><div class="static">${STEP_ICONS.think}<span class="step-text"><span class="name">思考过程</span> <span class="cleaned">已清理 · ${esc(b.cleaned)}</span></span></div></li>`;
  }
  if (b.kind === 'thinking') {
    const preview = firstLine(b.text).slice(0, 140);
    return `<li class="step thinking"><details data-i="${index}"><summary>${STEP_ICONS.think}<span class="step-text"><span class="name">思考过程</span>${preview ? `<span class="desc">${esc(preview)}</span>` : ''}${chev}</span></summary><div class="io"></div></details></li>`;
  }
  const info = normalizeTool(b);
  const stat = (info.kind === 'edit' || info.kind === 'write') ? editStat(b) : null;
  const icon = STEP_ICONS[info.icon] || STEP_ICONS.tool;
  const cls = `step tool${b.isError ? ' error' : ''}${b._kid ? ' commit' : ''}${info.quiet ? ' quiet' : ''}`;
  const picPill = b.pics?.length && opts.picUrl
    ? `<span class="step-pic-wrap">${picPillHtml(0, opts.picUrl(b.pics[0].id))}</span>`
    : '';
  return `<li class="${cls}"${kid}><details data-i="${index}"><summary>${icon}<span class="step-text"><span class="name">${esc(info.title)}</span>${info.sub ? `<span class="desc">${esc(info.sub)}</span>` : ''}${renderStatHtml(stat)}${chev}</span>${picPill}</summary><div class="io"></div></details></li>`;
}

export function renderSteps(steps, allocIndex, opts = {}) {
  const sumText = summarizeSteps(steps);
  const normal = [];
  const quiet = [];
  for (const b of steps) {
    if (isQuietStep(b)) quiet.push(b);
    else normal.push(b);
  }
  const useQuietFold = quiet.length > 0 && normal.length > 0;
  const mainItems = (useQuietFold ? normal : steps).map(b => renderStep(b, allocIndex(b), opts)).join('');
  const quietHtml = useQuietFold
    ? `<li class="step-quiet-wrap"><details class="step-quiet"><summary>${STEP_ICONS.chev}<span>另有 ${quiet.length} 步辅助操作</span></summary><ol class="step-list quiet-list">${quiet.map(b => renderStep(b, allocIndex(b), opts)).join('')}</ol></details></li>`
    : '';
  return `<details class="steps"><summary>${STEP_ICONS.chev}<span class="sum">${esc(sumText)}</span></summary><ol class="step-list">${mainItems}${quietHtml}</ol></details>`;
}

function renderLongPre(raw, lang = '') {
  const s = String(raw == null ? '' : raw);
  const lines = s.split('\n');
  const MAX_LINES = 400;
  const MAX_CHARS = 32000;
  const bodyOf = txt => (lang ? `<code>${highlight(txt, lang)}</code>` : chipsText(txt));
  if (lines.length <= MAX_LINES && s.length <= MAX_CHARS) {
    return `<pre${lang ? ' class="step-code"' : ''}>${bodyOf(s)}</pre>`;
  }
  const head = lines.length > MAX_LINES ? lines.slice(0, MAX_LINES).join('\n') : s.slice(0, MAX_CHARS);
  const tail = lines.length > MAX_LINES ? lines.slice(MAX_LINES).join('\n') : s.slice(MAX_CHARS);
  const remainDesc = lines.length > MAX_LINES ? `剩余 ${lines.length - MAX_LINES} 行` : `剩余 ${tail.length} 字`;
  return `<pre${lang ? ' class="step-code"' : ''}>${bodyOf(head)}</pre>`
    + `<details class="step-more"><summary>展开${remainDesc}</summary><pre${lang ? ' class="step-code"' : ''}>${bodyOf(tail)}</pre></details>`;
}

export function renderStepBody(b, opts = {}) {
  if (!b) return '';
  if (b.kind === 'thinking') return chipsText(b.text);

  const x = b.input || {};
  const result = b.result == null ? null : String(b.result);
  const info = normalizeTool(b);
  const parts = [];

  if (typeof x['已清理'] === 'string') {
    parts.push(`<div class="label">输入</div><div class="cleaned-row">${chipsText(`[已清理：${x['已清理']}]`)}</div>`);
  } else if (info.kind === 'edit') {
    if (b.name === 'apply_patch') {
      const rendered = renderPatchDiff(patchTextOf(b));
      if (rendered) parts.push(rendered);
      else parts.push(`<div class="label">补丁</div>${renderLongPre(patchTextOf(b))}`);
    } else {
      const pairs = editPairs(b);
      const file = fileOf(b);
      if (file) parts.push(`<div class="label">${esc(file)}</div>`);
      if (pairs?.length) parts.push(renderDiff(pairs, file));
      else parts.push(renderLongPre(JSON.stringify(x, null, 2), 'json'));
    }
  } else if (info.kind === 'write') {
    const file = fileOf(b);
    const content = x.content ?? x.Content ?? '';
    if (file) parts.push(`<div class="label">${esc(file)}</div>`);
    parts.push(renderWriteCode(content, file));
  } else if (info.kind === 'bash') {
    const cmd = commandOf(b);
    parts.push(`<div class="label">命令</div>${renderLongPre(cmd, 'bash')}`);
  } else if (info.kind === 'read') {
    const file = fileOf(b);
    if (file) parts.push(`<div class="label">${esc(file)}</div>`);
  } else if (info.kind === 'ask' && Array.isArray(x.questions) && x.questions.length) {
    const qs = x.questions.map(q => {
      const optsList = (q.options || []).map((o, idx) => `${idx + 1}. ${typeof o === 'string' ? o : (o.label || '')}`).join('\n');
      return `${q.question || ''}${optsList ? '\n' + optsList : ''}`;
    }).join('\n\n');
    parts.push(`<div class="label">提问</div><pre>${esc(qs)}</pre>`);
  } else {
    const jsonStr = JSON.stringify(x, null, 2);
    parts.push(`<div class="label">输入</div>${renderLongPre(jsonStr, 'json')}`);
  }

  if (b.pics?.length && opts.picUrl) {
    const items = b.pics.map((p, i) => ({ src: opts.picUrl(p.id), w: p.w, h: p.h, name: `图片 ${i + 1}` }));
    parts.push(`<div class="label">图片</div>${picsGridHtml(items)}`);
  }

  if (result != null) {
    const outLabel = b.isError ? '输出（出错）' : '输出';
    const trimmed = result.trim();
    const wholeCleaned = /^\[已清理：[^，\]]+，原 [^\]]+\]$|^\[(图片|文件)已移除\]$/.test(trimmed);
    if (wholeCleaned) {
      parts.push(`<div class="label">${outLabel}</div><div class="cleaned-row">${chipsText(trimmed)}</div>`);
      return parts.join('');
    }
    CLEANED.lastIndex = 0;
    const hasCleaned = CLEANED.test(result);
    if (info.kind === 'read' && !b.isError && !hasCleaned) {
      const lang = langOf(fileOf(b));
      if (lang) {
        parts.push(`<div class="label">${outLabel}</div>${renderLongPre(result, lang)}`);
        return parts.join('');
      }
    }
    parts.push(`<div class="label">${outLabel}</div>${renderLongPre(result)}`);
  } else if (!parts.length) {
    parts.push('<div class="label">输出</div><pre>（无输出）</pre>');
  }
  return parts.join('');
}

export function isLongUserText(text) {
  const s = String(text == null ? '' : text);
  return s.length > 900 || s.split('\n').length > 16;
}

export function isLongSystemText(text) {
  const s = String(text == null ? '' : text);
  return s.length > 120 || s.includes('\n');
}

function formatLen(text) {
  const s = String(text == null ? '' : text);
  const lines = s.split('\n').length;
  const chars = s.length >= 1000 ? `${(s.length / 1000).toFixed(1)}k 字` : `${s.length} 字`;
  return lines > 1 ? `${lines} 行 · ${chars}` : chars;
}

function foldSummary(text, kind) {
  const raw = String(text == null ? '' : text).trim();
  if (kind === 'system') {
    const lines = raw.split('\n').map(l => l.trim()).filter(Boolean);
    const meaningful = lines.find(l => !/^<[a-zA-Z0-9_-]+>$/.test(l)) || lines[0] || '系统提示';
    const tag = raw.match(/^<([a-zA-Z0-9_-]+)>/);
    const clean = meaningful.replace(/^<\/?[a-zA-Z0-9_-]+>/, '').replace(/<\/[a-zA-Z0-9_-]+>$/, '').trim();
    if (tag && clean && clean !== tag[1]) return `${tag[1]}：${clean}`.slice(0, 120);
    return (clean || meaningful).slice(0, 120);
  }
  return (raw.split('\n').map(l => l.trim()).find(Boolean) || '').slice(0, 120);
}

export function renderFoldedCard(text, kind) {
  const s = String(text == null ? '' : text);
  const summary = foldSummary(s, kind);
  const meta = formatLen(s);
  const icon = kind === 'system' ? STEP_ICONS.sys : STEP_ICONS.file;
  return `<div class="folded${kind ? ' folded-' + kind : ''}">`
    + `<button class="fold-head" type="button" aria-expanded="false">${icon}<span class="fold-summary">${esc(summary)}</span><span class="fold-meta">${esc(meta)}</span>${STEP_ICONS.chevDown}</button>`
    + `<div class="fold-body">${chipsText(s.trim())}</div>`
    + `</div>`;
}
