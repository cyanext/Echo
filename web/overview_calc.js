// L2 纯函数计算层：总览周切分、模型分布、美元/Token 切换、活跃日历分档、已删除统计合并与遗忘过滤。
// 零 DOM 依赖，可直接由 tests/overview_test.mjs 单测。

const VER_RE = /^(?:[^\s:：]{1,12}[\s:：]+)?v?(\d+\.\d+\.\d+)\b[\s:：,，、-]*/;
const EFFORT_RE = /-(?:low|medium|high|xhigh)$/i;

const stripEffort = id => String(id || '').replace(EFFORT_RE, '');

export function modelVendor(name) {
  if (/^(opus|fable|mythos|sonnet|haiku|claude)/i.test(name)) return 'anthropic';
  if (/^gemini/i.test(name)) return 'gemini';
  if (/^(gpt|o[134])/i.test(name)) return 'openai';
  return 'other';
}

export function modelName(id) {
  const base = stripEffort(id);
  const m = /^claude-([a-z]+)-(\d+)(?:[-.](\d+))?/i.exec(base);
  if (m) return m[1][0].toUpperCase() + m[1].slice(1) + ' ' + m[2] + (m[3] && m[3].length < 3 ? '.' + m[3] : '');
  const g = /^gpt-([\d.]+)(?:-([a-z]+))?/i.exec(base);
  if (g) return 'GPT-' + g[1] + (g[2] ? ' ' + g[2][0].toUpperCase() + g[2].slice(1) : '');
  const gm = /^gemini-([\d.]+)(?:-([a-z0-9-]+))?/i.exec(base);
  if (gm) return 'Gemini ' + gm[1] + (gm[2] ? ' ' + gm[2].split('-').map(w => (w ? w[0].toUpperCase() + w.slice(1) : '')).join(' ') : '');
  const go = /^gemini-pro-orchestrator(?:-([a-z0-9-]+))?/i.exec(base);
  if (go) return 'Gemini Orchestrator' + (go[1] ? ' ' + go[1][0].toUpperCase() + go[1].slice(1) : '');
  return base;
}

function assignModelColors(entries) {
  const seq = { anthropic: 0, gemini: 0, openai: 0, other: 0 };
  return entries.map(([name, val]) => {
    const v = modelVendor(name);
    const r = ++seq[v];
    let cVar = '--m-other';
    if (v === 'anthropic') cVar = r === 1 ? '--m-claude-1' : r === 2 ? '--m-claude-2' : '--m-claude-3';
    else if (v === 'gemini') cVar = r === 1 ? '--m-gemini-1' : '--m-gemini-2';
    else if (v === 'openai') cVar = r === 1 ? '--m-openai-1' : '--m-openai-2';
    return { name, val, vendor: v, cVar };
  });
}

export function priceOf(model, prices = {}) {
  const low = String(model || '').toLowerCase();
  const base = stripEffort(low);
  const dashed = base.replace(/(\d)\.(\d)/g, '$1-$2');
  for (const cand of [low, base, dashed]) {
    if (prices[cand]) return prices[cand];
  }
  for (const cand of [low, base, dashed]) {
    let best = null;
    for (const k of Object.keys(prices)) {
      if (cand.startsWith(k) && (!best || k.length > best.length)) best = k;
    }
    if (best) return prices[best];
  }
  return null;
}

export function calcCost(model, tokens, prices = {}) {
  const p = priceOf(model, prices);
  if (!p || !Array.isArray(tokens)) return [0, 0, 0, 0];
  const t0 = tokens[0] || 0;
  const t1 = tokens[1] || 0;
  const t2 = tokens[2] || 0;
  const t3 = tokens[3] || 0;
  const t4 = tokens[4] || 0;
  return [
    (t0 * p[0]) / 1e6,
    (t1 * p[1]) / 1e6,
    (t2 * p[2]) / 1e6,
    (t3 * p[0] * 1.25 + t4 * p[0] * 2) / 1e6,
  ];
}

function dateKey(d) {
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
}

function parseDateKey(k) {
  const [y, m, d] = String(k || '').split('-').map(Number);
  return new Date(y, (m || 1) - 1, d || 1);
}

export function addDays(d, n) {
  return new Date(d.getFullYear(), d.getMonth(), d.getDate() + n);
}

function mondayOf(d) {
  return addDays(d, -((d.getDay() + 6) % 7));
}

function createDayBucket() {
  return {
    tot: 0, out: 0, usd: 0, msg: 0, ms: 0, lg: 0,
    sess: [], parts: [0, 0, 0, 0],
    models: {}, modelToks: {}, apps: {}, appUsd: {}, commits: [],
  };
}

/** 合并活跃会话与已删除统计，并过滤本机已遗忘 tombstone */
export function mergeSessionsWithDeleted(data, forgottenIds = []) {
  const forgotten = new Set(Array.isArray(forgottenIds) ? forgottenIds : [...forgottenIds]);
  const seen = new Set();
  const merged = [];
  const pushOne = (s, forceGone) => {
    if (!s || !s.id) return;
    const rawId = String(s.id).replace(/^deleted:/, '');
    const gone = forceGone || !!s.x || String(s.id).startsWith('deleted:');
    if (gone && (forgotten.has(rawId) || forgotten.has(s.id))) return;
    if (seen.has(s.id)) return;
    seen.add(s.id);
    merged.push({ ...s, x: gone });
  };
  for (const s of data?.sessions || []) pushOne(s, false);
  for (const s of data?.deleted || []) pushOne(s, true);
  return merged;
}

/** 将总览原始数据按周一至周日切分汇总为 weeks 列表 */
export function buildOverview(data, opts = {}) {
  const appFilter = opts.app || '';
  const prices = opts.prices || data?.prices || {};
  const forgotten = opts.forgotten || [];
  const todayStr = data?.today || dateKey(new Date());
  const today = parseDateKey(todayStr);

  const days = new Map();
  const ensureDay = k => {
    if (!days.has(k)) days.set(k, createDayBucket());
    return days.get(k);
  };

  const allSessions = mergeSessionsWithDeleted(data, forgotten);
  const sessions = allSessions.filter(s => !appFilter || (s.a || 'claude') === appFilter);

  for (const s of sessions) {
    const app = s.a || 'claude';
    for (const [k, v] of Object.entries(s.days || {})) {
      const d = ensureDay(k);
      let tot = 0;
      let usd = 0;
      for (const [m, t] of Object.entries(v.k || {})) {
        const c = calcCost(m, t, prices);
        const u = c[0] + c[1] + c[2] + c[3];
        const tk = (t[0] || 0) + (t[1] || 0) + (t[2] || 0) + (t[3] || 0) + (t[4] || 0);
        const name = modelName(m);
        tot += tk;
        d.out += t[1] || 0;
        usd += u;
        for (let i = 0; i < 4; i++) d.parts[i] += c[i];
        d.models[name] = (d.models[name] || 0) + u;
        d.modelToks[name] = (d.modelToks[name] || 0) + tk;
      }
      d.tot += tot;
      d.usd += usd;
      d.msg += v.m || 0;
      d.ms += v.ms || 0;
      d.lg = Math.max(d.lg, v.lg || 0);
      if (tot) d.apps[app] = (d.apps[app] || 0) + tot;
      if (usd) d.appUsd[app] = (d.appUsd[app] || 0) + usd;
      if (tot || v.m) {
        d.sess.push({
          id: s.id,
          app,
          x: !!s.x,
          t: s.t || '未命名会话',
          p: s.p || '',
          dir: s.d || s.p || '',
          tot,
          usd,
          msg: v.m || 0,
          ms: v.ms || 0,
          a: (v.a || 0) * 1000,
          b: (v.b || 0) * 1000,
          commits: [],
        });
      }
    }
  }

  // Git 提交按日期归入对应天和会话（不再依赖已废弃的 commits[].f 字段）
  for (const c of data?.commits || []) {
    const dt = new Date(c.d);
    if (Number.isNaN(+dt)) continue;
    const m = VER_RE.exec(c.s || '');
    const entry = {
      h: c.h || '',
      o: c.o || '',
      full: c.s || '',
      p: c.p || '',
      s: m ? String(c.s).slice(m[0].length) || c.s : (c.s || ''),
      ver: m ? m[1] : '',
      a: c.a || 0,
      r: c.r || 0,
      time: +dt,
    };
    ensureDay(dateKey(dt)).commits.push(entry);
  }

  for (const d of days.values()) {
    for (const c of d.commits) {
      const hit = c.o && d.sess.find(s => s.id === c.o);
      if (hit) hit.commits.push(c);
    }
    if (appFilter) {
      d.commits = d.commits.filter(c => d.sess.some(s => s.commits.includes(c)));
    }
  }

  const activeKeys = [...days.keys()].filter(k => days.get(k).sess.length > 0).sort();
  if (!activeKeys.length) {
    return { today, weeks: [], appsPresent: [] };
  }

  const first = parseDateKey(activeKeys[0]);
  const weeks = [];
  for (let st = mondayOf(first), wi = 0; st <= today; st = addDays(st, 7), wi++) {
    const w = {
      ...createDayBucket(),
      wi,
      start: st,
      days: [],
      commits: 0,
      add: 0,
      del: 0,
      sids: new Set(),
      projs: new Set(),
    };
    delete w.sess;
    for (let i = 0; i < 7; i++) {
      const date = addDays(st, i);
      const k = dateKey(date);
      const d = days.get(k) || createDayBucket();
      const x = { ...d, date, fut: date > today };
      x.sess = [...d.sess].sort((a, b) => b.tot - a.tot);
      w.days.push(x);
      w.tot += d.tot;
      w.out += d.out;
      w.usd += d.usd;
      w.msg += d.msg;
      w.ms += d.ms;
      w.lg = Math.max(w.lg, d.lg);
      for (let j = 0; j < 4; j++) w.parts[j] += d.parts[j];
      for (const [m, v] of Object.entries(d.models)) w.models[m] = (w.models[m] || 0) + v;
      for (const [m, v] of Object.entries(d.modelToks)) w.modelToks[m] = (w.modelToks[m] || 0) + v;
      for (const [a, v] of Object.entries(d.apps)) w.apps[a] = (w.apps[a] || 0) + v;
      for (const [a, v] of Object.entries(d.appUsd)) w.appUsd[a] = (w.appUsd[a] || 0) + v;
      for (const s of d.sess) {
        w.sids.add(s.id);
        if (s.p) w.projs.add(s.p);
      }
      for (const c of d.commits) {
        w.commits++;
        w.add += c.a;
        w.del += c.r;
      }
    }
    weeks.push(w);
  }

  const appsPresent = [...new Set(allSessions.map(s => s.a || 'claude'))];
  return { today, weeks, appsPresent };
}

/** 计算单周模型分布（支持美元/Token 切换，超 5 项或 <1% 归入「其他」） */
export function weekModels(w, metric = 'usd') {
  const effectiveTok = metric === 'tok' || (!(w?.usd > 0) && (w?.tot > 0));
  const map = effectiveTok ? (w?.modelToks || {}) : (w?.models || {});
  const total = effectiveTok ? (w?.tot || 0) : (w?.usd || 0);
  const safeTotal = total || 1;
  const sorted = Object.entries(map).filter(([, v]) => v > 0).sort((a, b) => b[1] - a[1]);
  const kept = [];
  const restList = [];
  sorted.forEach((item, i) => {
    if (i < 5 && item[1] / safeTotal >= 0.01) kept.push(item);
    else restList.push(item);
  });
  const restSum = restList.reduce((acc, [, v]) => acc + v, 0);
  const merged = restSum > 0 ? [...kept, ['其他', restSum]] : kept;
  const unpriced = !effectiveTok
    ? Object.entries(w?.modelToks || {}).filter(([n, tk]) => tk > 0 && !(w?.models?.[n] > 0)).sort((a, b) => b[1] - a[1])
    : [];
  return {
    effectiveTok,
    list: assignModelColors(merged),
    full: assignModelColors(sorted),
    restCount: restList.length,
    total,
    modelCount: sorted.length,
    unpriced,
  };
}

/** 计算活跃日历 0..4 四档热度函数 */
export function calcLevels(vals) {
  const v = vals.filter(x => x > 0).sort((a, b) => a - b);
  if (!v.length) return () => 0;
  const q = p => v[Math.min(v.length - 1, Math.floor(v.length * p))];
  return t => (!t ? 0 : t < q(0.25) ? 1 : t < q(0.5) ? 2 : t < q(0.75) ? 3 : 4);
}

/** 平滑三次贝塞尔 SVG 折线路径 */
export function smoothPath(pts) {
  if (!pts.length) return '';
  let d = `M ${pts[0].x.toFixed(1)} ${pts[0].y.toFixed(1)}`;
  for (let i = 1; i < pts.length; i++) {
    const p0 = pts[i - 1];
    const p1 = pts[i];
    const cx = ((p0.x + p1.x) / 2).toFixed(1);
    d += ` C ${cx} ${p0.y.toFixed(1)}, ${cx} ${p1.y.toFixed(1)}, ${p1.x.toFixed(1)} ${p1.y.toFixed(1)}`;
  }
  return d;
}

export const fmtNum = n => Math.round(Number(n) || 0).toLocaleString('en-US');
export const fmtM = n => {
  const num = Number(n) || 0;
  if (num >= 99_950_000) {
    const yi = num / 1e8;
    return (yi >= 1000 ? fmtNum(yi) : yi.toFixed(1).replace(/\.0$/, '')) + ' 亿';
  }
  const m = num / 1e6;
  if (num > 0 && m < 0.01) return '<0.01M';
  return (m >= 1 ? m.toFixed(1) : m.toFixed(2)) + 'M';
};
export const fmtUsd = n => {
  const num = Number(n) || 0;
  return num >= 10 ? '$' + fmtNum(num) : num >= 1 ? '$' + num.toFixed(1) : '$' + num.toFixed(2);
};
export const fmtWan = n => (n >= 1e4 ? (n / 1e4).toFixed(1).replace(/\.0$/, '') + ' 万' : fmtNum(n));
export const fmtDur = ms => (ms >= 3.6e6 ? (ms / 3.6e6).toFixed(1) + ' 小时' : Math.max(1, Math.round(ms / 6e4)) + ' 分钟');
