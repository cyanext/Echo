// 纯逻辑层单测：覆盖 overview_calc.js、refs.js、markdown.js 外链图片拦截、diff.js、steps.js、sidebar_tree.js 与 chat_index.js
import test from 'node:test';
import assert from 'node:assert/strict';

import {
  buildOverview,
  calcCost,
  calcLevels,
  fmtM,
  mergeSessionsWithDeleted,
  modelName,
  priceOf,
  smoothPath,
  weekModels,
} from '../web/overview_calc.js';
import { cleanedHtml, fileLinkPath, filePath, findPaths, midCut, splitPics } from '../web/refs.js';
import { isAllowedImgSrc, render as renderMd, sanitize } from '../web/markdown.js';
import { editStat, lineDiff, parseApplyPatch, renderPatchDiff } from '../web/diff.js';
import { normalizeTool, renderStepBody, summarizeSteps, summarizeTools } from '../web/steps.js';
import { highlightPlainText } from '../web/ui.js';
import { fileImgUrl, mediaUrl } from '../web/net.js';
import { isWindowsShell, shouldTriggerWinDrag, WIN_DRAG_SKIP } from '../web/shell.js';
import {
  buildDirTree,
  computeDateRange,
  dateFullLabel,
  dateShortLabel,
  dirContainsPath,
  normalizeDirKey,
  parentFolderHint,
  shortRole,
} from '../web/sidebar_tree.js';
import {
  extractKeyPoints,
  findPartOccurrences,
  firstSentence,
  summaryLine,
  turnSearchText,
} from '../web/chat_index.js';

const PRICES = {
  'claude-opus-5-5': [4, 20, 0.2],
  'claude-sonnet-5-5': [2, 10, 0.1],
  'claude-haiku-5-5': [0.1, 0.5, 0.01],
  'gpt-6-sol': [2, 10, 0.2],
  'gemini-4-neon': [2, 12, 0.2],
};

test('overview_calc: 周切分、Git 提交归属与按应用筛选', () => {
  const data = {
    today: '2026-12-14', // 周一
    prices: PRICES,
    sessions: [
      {
        id: 's1',
        a: 'claude',
        t: '架构设计',
        p: 'echo',
        d: 'code/echo',
        days: {
          '2026-12-08': { m: 10, ms: 1800e3, lg: 300e3, k: { 'claude-opus-5-5': [1e6, 2e5, 5e6, 0, 0] } },
          '2026-12-14': { m: 6, ms: 900e3, lg: 180e3, k: { 'claude-sonnet-5-5': [5e5, 1e5, 1e6, 0, 0] } },
        },
      },
      {
        id: 's2',
        a: 'codex',
        t: '索引优化',
        p: 'echo',
        d: 'code/echo',
        days: {
          '2026-12-14': { m: 5, ms: 600e3, lg: 120e3, k: { 'gpt-6-sol': [5e5, 1e5, 0, 0, 0] } },
        },
      },
    ],
    commits: [
      { h: 'abc1234', o: 's1', d: '2026-12-14T10:00:00Z', p: 'echo', s: 'v1.2.0 完成 Web 重构', a: 400, r: 80 },
    ],
  };

  const all = buildOverview(data);
  assert.equal(all.weeks.length, 2, '跨两周的数据应切分为 2 周');
  assert.equal(all.weeks[0].msg, 10);
  assert.equal(all.weeks[1].msg, 11);
  assert.equal(all.weeks[1].commits, 1);
  assert.equal(all.weeks[1].add, 400);
  assert.equal(all.weeks[1].del, 80);

  const monday = all.weeks[1].days[0];
  const s1Row = monday.sess.find(s => s.id === 's1');
  assert.equal(s1Row.commits.length, 1);
  assert.equal(s1Row.commits[0].ver, '1.2.0');

  const onlyCodex = buildOverview(data, { app: 'codex' });
  assert.equal(onlyCodex.weeks.length, 1);
  assert.equal(onlyCodex.weeks[0].msg, 5);
  assert.equal(onlyCodex.weeks[0].commits, 0);
});

test('overview_calc: 模型占比、超 5 项归并「其他」与美元/Token 切换', () => {
  const week = {
    usd: 100,
    tot: 20_000_000,
    models: {
      'Opus 5.5': 50,
      'Sonnet 5.5': 25,
      'GPT-6 Sol': 12,
      'Gemini 4 Neon': 8,
      'Haiku 5.5': 3,
      'Model-6': 1.5,
      'Tiny-Model': 0.5,
    },
    modelToks: {
      'Opus 5.5': 8_000_000,
      'Sonnet 5.5': 5_000_000,
      'GPT-6 Sol': 3_000_000,
      'Gemini 4 Neon': 2_000_000,
      'Haiku 5.5': 1_000_000,
      'Model-6': 500_000,
      'Tiny-Model': 300_000,
      'Local-Unpriced': 200_000,
    },
  };

  const usdView = weekModels(week, 'usd');
  assert.equal(usdView.effectiveTok, false);
  assert.equal(usdView.list.length, 6, '前 5 项 + 归并的「其他」');
  assert.equal(usdView.list[5].name, '其他');
  assert.equal(usdView.restCount, 2);
  assert.equal(usdView.unpriced.length, 1);
  assert.equal(usdView.unpriced[0][0], 'Local-Unpriced');

  const tokView = weekModels(week, 'tok');
  assert.equal(tokView.effectiveTok, true);
  assert.equal(tokView.total, 20_000_000);
  assert.equal(tokView.unpriced.length, 0);

  // 无美元折算时自动回退到 Token 视图
  const noPriceWeek = { usd: 0, tot: 1_000_000, models: {}, modelToks: { 'Local-Model': 1_000_000 } };
  const fallback = weekModels(noPriceWeek, 'usd');
  assert.equal(fallback.effectiveTok, true);
  assert.equal(fallback.list[0].name, 'Local-Model');
});

test('overview_calc: 已删除统计合并与本机遗忘 tombstone 过滤', () => {
  const raw = {
    today: '2026-12-14',
    prices: PRICES,
    sessions: [
      { id: 'live-1', a: 'claude', t: '活跃会话', p: 'echo', days: { '2026-12-14': { m: 4, ms: 600e3, lg: 120e3, k: {} } } },
    ],
    deleted: [
      { id: 'deleted:old-1', a: 'claude', t: '已删会话 1', p: 'echo', days: { '2026-12-14': { m: 3, ms: 300e3, lg: 60e3, k: {} } } },
      { id: 'deleted:old-2', a: 'codex', t: '已删会话 2', p: 'echo', days: { '2026-12-14': { m: 2, ms: 200e3, lg: 60e3, k: {} } } },
    ],
  };

  const merged = mergeSessionsWithDeleted(raw);
  assert.equal(merged.length, 3);
  assert.equal(merged.filter(s => s.x).length, 2);

  const afterForget = buildOverview(raw, { forgotten: ['old-1'] });
  assert.equal(afterForget.weeks[0].msg, 6, '遗忘 old-1 后仅保留 live-1(4) + old-2(2)');
  assert.equal(afterForget.weeks[0].sids.has('deleted:old-1'), false);
  assert.equal(afterForget.weeks[0].sids.has('deleted:old-2'), true);
});

test('overview_calc: 价格匹配、费用计算、名称格式化与分档工具', () => {
  assert.deepEqual(priceOf('claude-opus-5-5-high', PRICES), [4, 20, 0.2]);
  const c = calcCost('claude-opus-5-5', [1e6, 5e5, 1e6, 1e6, 0], PRICES);
  assert.equal(Number(c[0].toFixed(2)), 4);
  assert.equal(Number(c[1].toFixed(2)), 10);
  assert.equal(Number(c[2].toFixed(2)), 0.2);
  assert.equal(Number(c[3].toFixed(2)), 5);
  assert.equal(modelName('claude-opus-5-5-high'), 'Opus 5.5');
  assert.equal(modelName('gpt-6-sol'), 'GPT-6 Sol');
  assert.equal(modelName('gemini-4-neon'), 'Gemini 4 Neon');

  const lv = calcLevels([10, 20, 30, 40, 50, 60, 70, 80]);
  assert.equal(lv(0), 0);
  assert.equal(lv(80), 4);
  assert.match(smoothPath([{ x: 0, y: 10 }, { x: 20, y: 30 }]), /^M 0\.0 10\.0 C /);

  assert.equal(fmtM(5000), '<0.01M');
  assert.equal(fmtM(450_000), '0.45M');
  assert.equal(fmtM(88_200_000), '88.2M');
  assert.equal(fmtM(99_960_000), '1 亿');
  assert.equal(fmtM(100_000_000), '1 亿');
  assert.equal(fmtM(6_820_000_000), '68.2 亿');
  assert.equal(fmtM(11_445_000_000), '114.5 亿');
  assert.equal(fmtM(120_000_000_000), '1,200 亿');
});

test('refs.js: 路径识别、file:// 转换、图片切分与清理胶囊', () => {
  assert.equal(filePath('web/css/tokens.css:42'), 'web/css/tokens.css');
  assert.equal(filePath('https://example.com/a.png'), null);
  assert.equal(fileLinkPath('file:///Users/demo/a%20b/readme.md#L10'), '/Users/demo/a b/readme.md');

  const found = findPaths('请查看 /Users/demo/project/app.js 和 web/main.js，跳过 example.com/test.js');
  assert.deepEqual(found.map(x => x.path), ['/Users/demo/project/app.js', 'web/main.js']);

  const parts = splitPics('第一张 [Image #1] 和第二张 [Image #2]', 2);
  assert.deepEqual(parts, [
    { text: '第一张 ' },
    { pic: 0 },
    { text: ' 和第二张 ' },
    { pic: 1 },
  ]);

  assert.equal(midCut('short.txt', 22), 'short.txt');
  assert.ok(midCut('very_long_file_name_for_testing_truncation.markdown', 20).includes('…'));
  assert.match(cleanedHtml('图片', '2.4 MB'), /ref-cleaned/);
});

test('markdown.js: 严格拦截外链图片 SSRF，仅放行同源代理路径', () => {
  assert.equal(isAllowedImgSrc('/api/media?token=abc&id=1'), true);
  assert.equal(isAllowedImgSrc('/api/file-img?token=abc&path=%2Ftmp%2Fa.png'), true);
  assert.equal(isAllowedImgSrc('https://evil.example/tracker.png'), false);
  assert.equal(isAllowedImgSrc('http://127.0.0.1:8080/ssrf.png'), false);
  assert.equal(isAllowedImgSrc('//evil.example/a.png'), false);
  assert.equal(isAllowedImgSrc('javascript:alert(1)'), false);
  assert.equal(isAllowedImgSrc('data:image/svg+xml,<svg/>'), false);

  const mdBlocked = renderMd('正文\n\n![恶意图](https://evil.example/pixel.gif)\n\n![安全图](/api/media?id=pic1)');
  assert.doesNotMatch(mdBlocked, /<img[^>]+evil\.example/i, '外链 Markdown 图片不得渲染为 <img>');
  assert.match(mdBlocked, /已拦截外链图片：恶意图/);
  assert.match(mdBlocked, /<img src="\/api\/media\?id=pic1" alt="安全图">/);

  // 无 DOMPurify 环境必须硬降级为纯文本转义（零未净化 HTML 放行）
  const rawHtmlEscaped = sanitize('<p>hi</p><img src="https://attacker.test/x.png" alt="leak"><img src="/api/file-img?path=ok.png" alt="ok">');
  assert.doesNotMatch(rawHtmlEscaped, /<img/i, '无 DOMPurify 时必须硬降级转义全部标签');
  assert.match(rawHtmlEscaped, /&lt;img/);

  // 真实浏览器中 DOMPurify 3.x 是带 .sanitize 方法的函数（typeof === 'function'）
  const fakeDomPurifyFn = () => {};
  fakeDomPurifyFn.sanitize = s => s;
  globalThis.DOMPurify = fakeDomPurifyFn;
  try {
    const rawHtmlBlocked = sanitize('<p>hi <code>ok</code></p><img src="https://attacker.test/x.png" alt="leak"><img src="/api/file-img?path=ok.png" alt="ok">');
    assert.doesNotMatch(rawHtmlBlocked, /<img[^>]+attacker\.test/i, '原始 HTML 外链 <img> 必须被 sanitize 拦截');
    assert.match(rawHtmlBlocked, /<p>hi <code>ok<\/code><\/p>/, '函数形态 DOMPurify 必须正常放行合法 HTML 标签');
    assert.match(rawHtmlBlocked, /已拦截外链图片：leak/);
    assert.match(rawHtmlBlocked, /<img src="\/api\/file-img\?path=ok\.png" alt="ok">/);
  } finally {
    delete globalThis.DOMPurify;
  }
});

test('diff.js 与 steps.js: 规范标点、工具汇总与文案校验', () => {
  const diff = lineDiff('a\nb\nc', 'a\nx\nc');
  assert.deepEqual(diff, [[' ', 'a'], ['-', 'b'], ['+', 'x'], [' ', 'c']]);

  const patch = '*** Begin Patch\n*** Update File: web/main.js\n@@\n-old\n+new\n@@\n-a\n+b\n*** End Patch';
  const parsed = parseApplyPatch(patch);
  assert.equal(parsed.length, 1);
  const renderedPatch = renderPatchDiff(patch);
  assert.doesNotMatch(renderedPatch, /···/, 'Diff 省略行不得使用非标三个中点');
  assert.match(renderedPatch, /…/);

  assert.deepEqual(editStat({ kind: 'tool', name: 'Edit', input: { old_string: 'a\nb', new_string: 'a\nc\nd' } }), { plus: 2, minus: 1 });

  const sum = summarizeTools([
    { kind: 'tool', name: 'Edit', input: { file_path: 'web/main.js' } },
    { kind: 'tool', name: 'Bash', input: { command: 'node --test' } },
    { kind: 'tool', name: 'read_file', input: { Path: '/tmp/a.txt' } },
  ]);
  assert.equal(sum, '修改 1 个文件，执行 1 条命令，读取 1 个文件');
  assert.equal(summarizeSteps([{ kind: 'thinking', text: 'abc' }]), '思考过程');
  assert.equal(normalizeTool({ name: 'run_command', input: { toolSummary: '运行测试' } }).title, '运行测试');
  assert.match(renderStepBody({ kind: 'tool', name: 'Read', input: {} }), /（无输出）/);
});

test('ui.js & net.js: 搜索高亮不劈碎 HTML 实体、图片代理路径必传参数', () => {
  // 搜索 amp/quot/lt 不得破坏转义后的 &amp; / &quot; / &lt;
  const h1 = highlightPlainText('A & B < "C" > amp', 'amp');
  assert.equal(h1, 'A &amp; B &lt; &quot;C&quot; &gt; <mark>amp</mark>');
  const h2 = highlightPlainText('a < b & c', 'lt');
  assert.equal(h2, 'a &lt; b &amp; c');
  const h3 = highlightPlainText('say "quot" & more', 'quot');
  assert.equal(h3, 'say &quot;<mark>quot</mark>&quot; &amp; more');

  // mediaUrl 必传 path 与 id
  assert.equal(mediaUrl('', 'pic1'), '');
  assert.equal(mediaUrl('Mac/claude/s1.jsonl', 'pic1'), '/api/media?path=Mac%2Fclaude%2Fs1.jsonl&id=pic1');
  // fileImgUrl 透传 cwd
  assert.equal(fileImgUrl('/Users/demo/proj', 'a.png'), '/api/file-img?path=a.png&cwd=%2FUsers%2Fdemo%2Fproj');
});

test('sidebar_tree.js: 隐藏目录折叠、多级目录树构建与日期筛选范围', () => {
  // .worktrees 折叠回上级项目目录；空路径归入未分类
  assert.equal(normalizeDirKey('/Users/demo/code/echo/.worktrees/feat-1/'), '/Users/demo/code/echo');
  assert.equal(normalizeDirKey('/Users/demo/Desktop/'), '/Users/demo/Desktop');
  assert.equal(normalizeDirKey(''), '未分类');

  // 2024 年 2 月闰年按 29 天截止
  assert.deepEqual(computeDateRange('m2024-02'), { from: '2024-02-01', until: '2024-02-29' });
  assert.equal(dateShortLabel('m2024-02'), '2月');
  assert.equal(dateFullLabel('m2024-02'), '2024年2月');
  assert.equal(shortRole('assistant'), 'AI');
  assert.equal(shortRole('user'), '我');
  assert.equal(parentFolderHint('/Users/demo/Desktop/note'), '桌面');

  // 父子目录自动嵌套且不折叠进家目录
  const roots = buildDirTree([
    { path: 's1', cwd: '/Users/demo/code/echo', end: '2026-04-01T10:00:00Z' },
    { path: 's2', cwd: '/Users/demo/code/echo/web', end: '2026-04-03T10:00:00Z' },
    { path: 's3', cwd: '/Users/demo/Desktop', end: '2026-04-02T10:00:00Z' },
  ]);
  assert.equal(roots.length, 2);
  assert.equal(roots[0].path, '/Users/demo/code/echo');
  assert.equal(roots[0].count, 2);
  assert.equal(roots[0].children.length, 1);
  assert.equal(roots[0].children[0].name, 'web');
  assert.equal(dirContainsPath(roots[0], 's2'), true);
  assert.equal(roots[1].name, '桌面');
});

test('chat_index.js: 要点提取与页内纯文本定位', () => {
  assert.equal(firstSentence('第一句搞定。第二句忽略'), '第一句搞定');
  assert.match(summaryLine('<system-reminder>ignore</system-reminder>Summary:\n1. **修复了路径拼接与校验问题**'), /修复了路径拼接与校验问题/);

  const turns = [
    { role: 'user', text: '请把搜索接口的排序和去重修复一下', ts: '2026-04-01T10:00:00Z' },
    {
      role: 'assistant',
      ts: '2026-04-01T10:01:00Z',
      blocks: [
        { kind: 'text', text: '已完成排序与去重修复。' },
        { kind: 'tool', commit: 'v1.2.0 修复搜索排序', ver: 'v1.2.0' },
      ],
    },
    { role: 'summary', trigger: 'manual', text: 'Summary:\n整理阶段性修改并准备发布', ts: '2026-04-01T10:05:00Z' },
  ];

  const keys = extractKeyPoints(turns);
  assert.equal(keys.length, 2);
  assert.equal(keys[0].id, 'k0');
  assert.equal(keys[0].kind, 'commit');
  assert.equal(keys[0].ver, '1.2.0');
  assert.equal(keys[0].label, '修复搜索排序');
  assert.equal(keys[1].id, 'k1');
  assert.equal(keys[1].kind, 'compact');
  assert.equal(keys[1].sub, '请把搜索接口的排序和去重修复一下');

  assert.equal(turnSearchText(turns[1]), '已完成排序与去重修复。');
  const hits = findPartOccurrences([
    { part: 0, text: 'hello world hello', ts: 100 },
    { part: 1, text: 'no match', ts: 200 },
    { part: 2, text: 'say hello again', ts: 300 },
  ], 'HELLO');
  assert.deepEqual(hits, [
    { part: 0, occ: 0, ts: 100 },
    { part: 0, occ: 1, ts: 100 },
    { part: 2, occ: 0, ts: 300 },
  ]);
});

test('shell.js: Windows 无边框外壳识别与顶栏拖拽过滤', () => {
  const prevWin = globalThis.window;
  try {
    globalThis.window = { __echoKind: 'windows' };
    assert.equal(isWindowsShell(), true);
    const dragTarget = { closest: sel => (sel === '[data-app-drag]' ? {} : null) };
    const btnTarget = { closest: sel => (sel === '[data-app-drag]' || sel === WIN_DRAG_SKIP ? {} : null) };
    assert.equal(shouldTriggerWinDrag({ button: 0, target: dragTarget }), true);
    assert.equal(shouldTriggerWinDrag({ button: 2, target: dragTarget }), false);
    assert.equal(shouldTriggerWinDrag({ button: 0, target: btnTarget }), false);

    globalThis.window = { __echoKind: 'mac' };
    assert.equal(isWindowsShell(), false);
    assert.equal(shouldTriggerWinDrag({ button: 0, target: dragTarget }), false);
  } finally {
    if (prevWin === undefined) delete globalThis.window;
    else globalThis.window = prevWin;
  }
});
