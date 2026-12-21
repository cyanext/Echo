// 前端架构静态门禁单测：零循环依赖、四层单向边界、外壳唯一门面、事件总线完整性与安全/无障碍卫生门禁
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const WEB_DIR = path.join(ROOT, 'web');

const jsFiles = fs.readdirSync(WEB_DIR).filter(f => f.endsWith('.js')).sort();
const sources = new Map(jsFiles.map(f => [f, fs.readFileSync(path.join(WEB_DIR, f), 'utf8')]));

/** 剥离块注释与单行注释，保留换行符数量以便输出准确行号 */
function stripComments(src) {
  let out = '';
  let i = 0;
  let quote = '';
  while (i < src.length) {
    const ch = src[i];
    const next = src[i + 1];
    if (quote) {
      out += ch;
      if (ch === '\\' && i + 1 < src.length) {
        out += src[i + 1];
        i += 2;
        continue;
      }
      if (ch === quote) quote = '';
      i++;
      continue;
    }
    if (ch === '/' && next === '/') {
      while (i < src.length && src[i] !== '\n') i++;
      continue;
    }
    if (ch === '/' && next === '*') {
      i += 2;
      while (i < src.length && !(src[i] === '*' && src[i + 1] === '/')) {
        if (src[i] === '\n') out += '\n';
        i++;
      }
      i += 2;
      continue;
    }
    if (ch === "'" || ch === '"' || ch === '`') {
      quote = ch;
      out += ch;
      i++;
      continue;
    }
    out += ch;
    i++;
  }
  return out;
}

/** 解析单个 ES 模块中所有指向 web/*.js 的静态 import / export ... from 边 */
function parseLocalDeps(src) {
  const clean = stripComments(src);
  const deps = new Set();
  const re = /(?:^|[;\n])\s*(?:import|export)\s+(?:[\s\S]*?\s+from\s+)?['"]\.\/([^'"]+\.js)['"]/g;
  let m;
  while ((m = re.exec(clean))) deps.add(m[1]);
  return [...deps];
}

const graph = new Map(jsFiles.map(f => [f, parseLocalDeps(sources.get(f))]));

test('web/*.js 静态依赖图零循环依赖（0 cycles）', () => {
  let idx = 0;
  const index = new Map();
  const low = new Map();
  const onStack = new Set();
  const stack = [];
  const sccs = [];

  function dfs(v) {
    index.set(v, idx);
    low.set(v, idx);
    idx++;
    stack.push(v);
    onStack.add(v);
    for (const w of graph.get(v) || []) {
      if (!graph.has(w)) continue;
      if (!index.has(w)) {
        dfs(w);
        low.set(v, Math.min(low.get(v), low.get(w)));
      } else if (onStack.has(w)) {
        low.set(v, Math.min(low.get(v), index.get(w)));
      }
    }
    if (low.get(v) === index.get(v)) {
      const comp = [];
      while (true) {
        const w = stack.pop();
        onStack.delete(w);
        comp.push(w);
        if (w === v) break;
      }
      if (comp.length > 1 || (graph.get(v) || []).includes(v)) {
        sccs.push(comp.sort());
      }
    }
  }

  for (const f of jsFiles) {
    if (!index.has(f)) dfs(f);
  }
  assert.deepEqual(
    sccs,
    [],
    `检测到前端循环依赖强连通分量：\n${sccs.map(c => '  - ' + c.join(' <-> ')).join('\n')}`
  );
});

test('L1→L2→L3→L4 四层单向边界校验', () => {
  const L1 = new Set(['bus.js', 'shell.js', 'net.js', 'ui.js', 'icons.js']);
  const L2 = new Set(['state.js', 'fileicons.js', 'refs.js', 'diff.js', 'markdown.js', 'steps.js', 'overview_calc.js', 'sidebar_tree.js', 'chat_index.js']);
  const L3 = new Set(['dialogs.js', 'onboard.js', 'sidebar.js', 'chat.js', 'overview.js', 'settings.js']);
  const L4 = new Set(['main.js']);
  const standalone = new Set(['theme.js']);

  // 确保每个 web/*.js 均已明确归层
  for (const f of jsFiles) {
    assert.ok(
      L1.has(f) || L2.has(f) || L3.has(f) || L4.has(f) || standalone.has(f),
      `发现未归层模块：${f}`
    );
  }

  const violations = [];
  for (const f of L1) {
    for (const dep of graph.get(f) || []) {
      if (!L1.has(dep)) violations.push(`L1(${f}) 不得依赖非 L1 模块 ${dep}`);
    }
  }
  for (const f of L2) {
    for (const dep of graph.get(f) || []) {
      if (L3.has(dep) || L4.has(dep)) violations.push(`L2(${f}) 不得依赖高层模块 ${dep}`);
    }
  }
  for (const f of L3) {
    for (const dep of graph.get(f) || []) {
      if (L4.has(dep)) violations.push(`L3(${f}) 不得依赖 L4 装配模块 ${dep}`);
      if (L3.has(dep)) violations.push(`L3(${f}) 应经 bus.js 解耦，不得直接依赖平级视图 ${dep}`);
    }
  }
  assert.deepEqual(violations, [], `四层架构边界违规：\n${violations.join('\n')}`);
});

test('外壳唯一门面：仅 web/shell.js 可直接读写 window.__echo* 与原生桥接句柄', () => {
  const leaks = [];
  const forbidden = /\b(?:window|globalThis)\.__echo\w*|\bwebkit\??\.messageHandlers\b|\bchrome\??\.webview\b/;
  for (const f of jsFiles) {
    if (f === 'shell.js') continue;
    const lines = stripComments(sources.get(f)).split('\n');
    lines.forEach((line, i) => {
      if (forbidden.test(line)) {
        leaks.push(`${f}:${i + 1}: ${line.trim()}`);
      }
    });
  }
  assert.deepEqual(leaks, [], `检测到外壳桥接泄漏（应统一收口至 web/shell.js）：\n${leaks.join('\n')}`);
});

test('事件总线 bus.call() 注册完整性校验', () => {
  const provided = new Set();
  const called = new Map();

  for (const f of jsFiles) {
    const clean = stripComments(sources.get(f));
    for (const m of clean.matchAll(/\bprovide\(\s*['"]([^'"]+)['"]/g)) {
      provided.add(m[1]);
    }
    for (const m of clean.matchAll(/\bprovideAll\(\s*\{([\s\S]*?)\n\s*\}\)/g)) {
      for (const km of m[1].matchAll(/['"]([^'"]+)['"]\s*:/g)) {
        provided.add(km[1]);
      }
    }
    if (f !== 'bus.js') {
      for (const m of clean.matchAll(/\bcall\(\s*['"]([^'"]+)['"]/g)) {
        const key = m[1];
        if (!called.has(key)) called.set(key, []);
        called.get(key).push(f);
      }
    }
  }

  const missing = [];
  for (const [key, callers] of called) {
    if (!provided.has(key)) {
      missing.push(`${key} (调用方: ${[...new Set(callers)].join(', ')})`);
    }
  }
  assert.deepEqual(missing, [], `bus.call() 缺少对应 provide 注册：\n${missing.join('\n')}`);
});

test('CSP、无障碍焦点环、层级与脱敏卫生门禁', () => {
  const indexHtml = fs.readFileSync(path.join(WEB_DIR, 'index.html'), 'utf8');
  assert.match(indexHtml, /http-equiv="Content-Security-Policy"/, 'web/index.html 必须包含 CSP meta');
  assert.match(indexHtml, /default-src 'none'/, 'CSP 必须设置 default-src none');
  assert.match(indexHtml, /script-src 'self'/, 'CSP 必须限制 script-src self');
  assert.match(indexHtml, /img-src 'self' data:/, 'CSP 必须限制 img-src 仅允许同源与 data:');

  const tokensCss = fs.readFileSync(path.join(WEB_DIR, 'css', 'tokens.css'), 'utf8');
  const baseCss = fs.readFileSync(path.join(WEB_DIR, 'css', 'base.css'), 'utf8');
  assert.match(baseCss, /:focus-visible/, 'base.css 必须包含全局 :focus-visible 规则');
  assert.match(tokensCss, /\[data-theme="dark"\]/, 'tokens.css 必须支持 [data-theme="dark"]');

  const tipZ = Number(/--z-tip:\s*(\d+)/.exec(tokensCss)?.[1] || 0);
  const viewerZ = Number(/--z-viewer:\s*(\d+)/.exec(tokensCss)?.[1] || 0);
  assert.ok(viewerZ > tipZ && tipZ > 0, `灯箱层级 --z-viewer(${viewerZ}) 必须严格高于悬浮提示 --z-tip(${tipZ})`);

  // chat.js 严禁出现同步全量渲染 drawAll 与死分支 m.trash
  const chatSrc = stripComments(sources.get('chat.js'));
  assert.doesNotMatch(chatSrc, /\bdrawAll\s*\(/, 'chat.js 不得调用同步 drawAll() 阻塞大对话搜索');
  assert.doesNotMatch(chatSrc, /\bm\.trash\b/, 'chat.js 不得残留死分支 m.trash');

  // net.js 严禁包含生产假数据 mock；shell.js 不得包含死函数 postNative
  const netSrc = stripComments(sources.get('net.js'));
  assert.doesNotMatch(netSrc, /\bmockRequest\b|\bisMockMode\b/, 'web/net.js 不得包含生产 Mock 假数据');
  const shellSrc = stripComments(sources.get('shell.js'));
  assert.doesNotMatch(shellSrc, /\bpostNative\b/, 'web/shell.js 不得残留死函数 postNative');

  // onboard.js 点击开始使用不得重复调用 api.backup()
  const onboardSrc = stripComments(sources.get('onboard.js'));
  assert.doesNotMatch(onboardSrc, /\bapi\.backup\s*\(/, 'onboard.js 只应调用一次 POST /api/onboard/finish，不得重复调 api.backup()');

  // 检查 web/assets 下不含旧遗留图标
  const assetFiles = fs.readdirSync(path.join(WEB_DIR, 'assets'));
  assert.ok(!assetFiles.includes('app-workbuddy.svg'), 'web/assets 不应包含 app-workbuddy.svg');
  assert.ok(!assetFiles.includes('logo-claudecode.svg'), 'web/assets 不应包含 logo-claudecode.svg');

  // 扫描全部 web 源码，确认无旧遗留/内部词条残留
  const cssFiles = fs.readdirSync(path.join(WEB_DIR, 'css')).map(f => path.join('css', f));
  const checkPaths = ['index.html', ...jsFiles, ...cssFiles];
  const banned = [
    /app-workbuddy/i,
    /workbuddy/i,
    /伙伴云/,
    /EchoHandoff/i,
    /cleanupPeriodDays/,
  ];
  const hits = [];
  for (const rel of checkPaths) {
    const content = fs.readFileSync(path.join(WEB_DIR, rel), 'utf8');
    for (const re of banned) {
      if (re.test(content)) hits.push(`${rel} 命中禁用词 ${re}`);
    }
  }
  assert.deepEqual(hits, [], `检测到禁用残留：\n${hits.join('\n')}`);
});

test('令牌防撞名、深色双态对称、首屏无瀑布与弹窗样式门禁', () => {
  const indexHtml = fs.readFileSync(path.join(WEB_DIR, 'index.html'), 'utf8');
  assert.doesNotMatch(indexHtml, /href="app\.css"/, 'index.html 不得经 app.css @import 走二级样式瀑布');
  assert.match(indexHtml, /href="css\/tokens\.css"/, 'index.html 必须平铺声明 css/tokens.css');
  assert.match(indexHtml, /rel="modulepreload"/, 'index.html 必须为关键模块声明 modulepreload');
  assert.match(indexHtml, /vendor\/purify\.min\.js"\s+defer/, 'vendor 脚本必须带 defer 不阻塞首屏解析');

  const tokensCss = fs.readFileSync(path.join(WEB_DIR, 'css', 'tokens.css'), 'utf8');
  assert.match(tokensCss, /--hit:\s*44px;/, '--hit 必须专用于 44px 触控热区尺寸');
  assert.match(tokensCss, /--hit-bg:\s*#ffe58f;/, '浅色高亮底色必须使用 --hit-bg 避免与 --hit 撞名');
  assert.doesNotMatch(tokensCss, /--hit:\s*#/, '--hit 严禁再被颜色值覆盖');

  // 校验深色属性块完整（theme.js 首屏同步写 data-theme，不再重复拷贝 @media 深色块）
  const extractVars = block => new Set([...block.matchAll(/(--[a-z0-9-]+)\s*:/gi)].map(m => m[1]));
  const attrBlock = /:root\[data-theme="dark"\]\s*\{([\s\S]*?)\n\}/.exec(tokensCss)?.[1] || '';
  const attrVars = extractVars(attrBlock);
  assert.ok(attrVars.size > 100, `深色属性块令牌数量异常：${attrVars.size}`);
  assert.doesNotMatch(tokensCss, /@media\s*\(prefers-color-scheme:\s*dark\)/, 'tokens.css 不得重复拷贝 @media (prefers-color-scheme: dark) 令牌块');

  const sheetCss = fs.readFileSync(path.join(WEB_DIR, 'css', 'sheet.css'), 'utf8');
  assert.match(sheetCss, /\.rename-form\s*\{/, 'sheet.css 必须定义 .rename-form 弹性间距');
  const layoutCss = fs.readFileSync(path.join(WEB_DIR, 'css', 'layout.css'), 'utf8');
  assert.match(layoutCss, /\.win-ctrl-close:hover\s*\{/, 'layout.css 必须定义 Windows 无边框关闭按钮悬停态');
  assert.match(layoutCss, /\.win\.win-max\s+\.win-ctrl\s+\.win-ic-restore/, 'layout.css 必须支持最大化/还原图标切换');

  // 静态核对命名导入与目标模块导出一致，且禁止在未导入 chips 时调用 chips(
  const exportsByFile = new Map();
  for (const f of jsFiles) {
    const clean = stripComments(sources.get(f));
    const names = new Set();
    for (const m of clean.matchAll(/export\s+(?:async\s+)?(?:function|const|let|var|class)\s+([A-Za-z_$][\w$]*)/g)) {
      names.add(m[1]);
    }
    for (const m of clean.matchAll(/export\s*\{([^}]+)\}/g)) {
      for (const seg of m[1].split(',')) {
        const asM = /\bas\s+([A-Za-z_$][\w$]*)/.exec(seg);
        const raw = seg.trim().split(/\s+/)[0];
        if (asM) names.add(asM[1]);
        else if (raw) names.add(raw);
      }
    }
    exportsByFile.set(f, names);
  }
  const importErrs = [];
  for (const f of jsFiles) {
    const clean = stripComments(sources.get(f));
    for (const m of clean.matchAll(/import\s*\{([^}]+)\}\s*from\s*['"]\.\/([^'"]+\.js)['"]/g)) {
      const target = m[2];
      const exp = exportsByFile.get(target) || new Set();
      for (const seg of m[1].split(',')) {
        const name = seg.trim().split(/\s+as\s+/)[0].trim();
        if (name && !exp.has(name)) importErrs.push(`${f} 导入了 ${target} 未导出的 ${name}`);
      }
    }
    if (f !== 'markdown.js' && /\bchips\s*\(/.test(clean) && !/\bimport\b[^;]*\bchips\b/.test(clean)) {
      importErrs.push(`${f} 调用了未导入的 chips()`);
    }
  }
  assert.deepEqual(importErrs, [], `模块导入导出不匹配：\n${importErrs.join('\n')}`);
});
