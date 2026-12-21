// L3 使用总览视图：1:1 复刻老回响 overview.js 视觉与交互（无旧备份分页、纯计算复用 overview_calc.js、全语义化可点击与键盘可达）。
import { call, on } from './bus.js';
import { appDisplayName, appIconPath, iconHtml, vendorIconHtml } from './icons.js';
import { api } from './net.js';
import {
  addDays,
  buildOverview,
  calcLevels,
  fmtDur,
  fmtM,
  fmtNum,
  fmtUsd,
  fmtWan,
  modelVendor,
  smoothPath,
  weekModels,
} from './overview_calc.js';
import { getState, setOverviewData } from './state.js';
import { $, blankHtml, esc, formatHM, formatMD, toast } from './ui.js';

const WD = '日一二三四五六';
let appFilter = '';
let metric = 'usd'; // 'usd' | 'tok'
let curWeekIdx = -1;
let expandModels = false;
let appMenuOpen = false;
let gradSeq = 0;
const expandedDays = new Set();
const forgottenLocal = new Set();

function weekLabel(w) {
  const end = addDays(w.start, 6);
  return `${formatMD(w.start)}至${end.getMonth() === w.start.getMonth() ? `${end.getDate()}日` : formatMD(end)}`;
}

function resolveSessionPath(id) {
  if (!id) return '';
  const list = getState().sessionsData.sessions || [];
  const hit = list.find(s => s.path === id || s.id === id || s.sessionId === id);
  return hit ? hit.path : id;
}

function renderOverview() {
  const root = $('viewOverview');
  if (!root) return;
  const { overviewData } = getState();
  if (!overviewData) {
    root.innerHTML = `<section class="ov-main"><div class="ov-head" data-app-drag><h1>总览</h1></div><div class="ov-page ui-skel">`
      + `<div class="kpis">${'<div class="card kpi"><i class="sk" style="width:40%;margin-bottom:10px"></i><i class="sk" style="width:65%;height:26px"></i></div>'.repeat(4)}</div>`
      + `<div class="card"><i class="sk" style="width:30%;margin-bottom:14px"></i><i class="sk" style="width:100%;height:120px"></i></div>`
      + `</div></section>`;
    return;
  }

  const prices = overviewData.prices || {};

  const built = buildOverview(overviewData, {
    app: appFilter,
    prices,
    forgotten: forgottenLocal,
  });
  const { today, weeks, appsPresent } = built;

  if (!weeks.length) {
    root.innerHTML = `<section class="ov-main"><div class="ov-head" data-app-drag><h1>总览</h1></div><div class="ov-page">${blankHtml('empty', '暂无会话', '备份完成后，这里将按周展示 Token、消息、AI 时长与 Git 提交')}</div></section>`;
    return;
  }

  if (curWeekIdx < 0 || curWeekIdx >= weeks.length) curWeekIdx = weeks.length - 1;
  const w = weeks[curWeekIdx];
  const isNow = curWeekIdx === weeks.length - 1;
  const prevW = curWeekIdx > 0 ? weeks[curWeekIdx - 1] : null;
  const prev4 = weeks.slice(Math.max(0, curWeekIdx - 4), curWeekIdx);
  const doneDaysCount = isNow ? w.days.filter(d => !d.fut).length : 7;

  // 1. 顶栏（老回响结构：总览 + 周切换器 + 右侧毛玻璃应用筛选菜单）
  const appFilterHtml = appsPresent.length >= 2
    ? `<div class="appf" id="ovAppf">`
      + `<button class="pb${appFilter ? ' filtered' : ''}" type="button" id="ovAppBtn" aria-haspopup="menu" aria-expanded="${appMenuOpen}" aria-label="按应用筛选">`
      + (appFilter ? `<img class="ai" src="${appIconPath(appFilter)}" alt=""><span>${esc(appDisplayName(appFilter))}</span>` : `${iconHtml('grid')}<span>全部应用</span>`)
      + `${iconHtml('down', 'dn')}</button>`
      + `<div class="pmenu" id="ovAppMenu" role="menu"${appMenuOpen ? '' : ' hidden'}>`
      + `<button class="mi${!appFilter ? ' on' : ''}" type="button" role="menuitemradio" aria-checked="${!appFilter}" data-ov-app=""><span class="ic">${iconHtml('grid')}</span><span class="nm">全部应用</span>${!appFilter ? iconHtml('check', 'ck') : ''}</button>`
      + appsPresent.map(a =>
        `<button class="mi${appFilter === a ? ' on' : ''}" type="button" role="menuitemradio" aria-checked="${appFilter === a}" data-ov-app="${esc(a)}"><span class="ic"><img src="${appIconPath(a)}" alt=""></span><span class="nm">${esc(appDisplayName(a))}</span>${appFilter === a ? iconHtml('check', 'ck') : ''}</button>`
      ).join('')
      + `</div></div>`
    : '';

  const headHtml = `<div class="ov-head" data-app-drag>`
    + `<h1>总览</h1>`
    + `<div class="wk">`
    + `<button class="ib" type="button" id="ovPrevWk" aria-label="上一周"${curWeekIdx === 0 ? ' disabled' : ''}>${iconHtml('left')}</button>`
    + `<span id="ovWkName">${esc(weekLabel(w))}${isNow ? `<span class="now">本周</span>` : ''}</span>`
    + `<button class="ib" type="button" id="ovNextWk" aria-label="下一周"${isNow ? ' disabled' : ''}>${iconHtml('right')}</button>`
    + `</div>`
    + `<div class="ov-head-r">${appFilterHtml}</div>`
    + `</div>`;

  // 2. 四张 KPI 英雄卡 + 8 周青绿迷你柱状图
  const kpiDefs = [
    { l: 'Token', f: x => x.tot, big: x => { const s = fmtM(x.tot); return s.endsWith(' 亿') ? [s.slice(0, -2), '亿'] : [s, '']; }, s: x => `折合 <em class="usd">${fmtUsd(x.usd)}</em>`, dayF: d => d.tot },
    { l: '我的消息', f: x => x.msg, big: x => [fmtNum(x.msg), '条'], s: x => `${x.sids.size} 个会话`, dayF: d => d.msg },
    { l: 'AI 时长', f: x => x.ms / 3.6e6, big: x => [(x.ms / 3.6e6).toFixed(1), '小时'], s: x => `最长一轮 ${Math.round(x.lg / 6e4)} 分钟`, dayF: d => d.ms / 3.6e6 },
    { l: 'Git 提交', f: x => x.commits, big: x => [fmtNum(x.commits), '次'], s: x => `<em class="add">+${fmtWan(x.add)}</em> <em class="del">-${fmtWan(x.del)}</em> 行`, dayF: d => d.commits.length },
  ];
  const fromIdx = Math.max(0, curWeekIdx - 7);
  const winWeeks = weeks.slice(fromIdx, fromIdx + 8);
  const kpisHtml = `<div class="kpis">${kpiDefs.map(k => {
    const val = k.f(w);
    const avg = prev4.length
      ? prev4.reduce((a, pw) => a + pw.days.slice(0, doneDaysCount).reduce((s, d) => s + k.dayF(d), 0), 0) / prev4.length
      : 0;
    const d = avg ? Math.round((val / avg - 1) * 100) : null;
    const mx = Math.max(...winWeeks.map(k.f), 1);
    const [num, unit] = k.big(w);
    return `<div class="card kpi">`
      + `<div class="l"><span>${k.l}</span>${d === null ? '' : `<span class="dl ${d >= 0 ? 'up' : 'down'}" data-tip="比前 ${prev4.length} 周同期平均">${d >= 0 ? '↑' : '↓'} ${Math.abs(d)}%</span>`}</div>`
      + `<div class="v">${num}${unit ? `<small>${unit}</small>` : ''}</div>`
      + `<div class="s">${k.s(w)}</div>`
      + `<div class="spark">${winWeeks.map(x => {
        const hPx = Math.max(3, Math.round((k.f(x) / mx) * 28));
        const tip = `${weekLabel(x)} · ${k.big(x).filter(Boolean).join(' ')}`;
        return `<button class="${x === w ? 'on' : ''}" type="button" data-go-week="${x.wi}" aria-label="切换到 ${esc(tip)}" data-tip="${esc(tip)}"><span style="height:${hPx}px"></span></button>`;
      }).join('')}</div>`
      + `</div>`;
  }).join('')}</div>`;

  // 3. 独立精简「模型分布」单行横条卡
  const wm = weekModels(w, metric);
  const fmtVal = wm.effectiveTok ? fmtM : fmtUsd;
  const shownModels = expandModels && wm.restCount > 0 ? wm.full : wm.list;
  const pctStr = v => (wm.total && v / wm.total < 0.01 ? '<1%' : `${Math.round((v / (wm.total || 1)) * 100)}%`);
  const metricSwitch = (usdLabel = '折合美元') =>
    `<span class="seg sm" role="group" aria-label="用量单位切换">`
    + `<button class="seg-btn${!wm.effectiveTok ? ' on' : ''}" type="button" data-metric="usd">${usdLabel}</button>`
    + `<button class="seg-btn${wm.effectiveTok ? ' on' : ''}" type="button" data-metric="tok">Token</button>`
    + `</span>`;

  let mstripHtml = '';
  if (!w.usd && !w.tot) {
    mstripHtml = `<section class="card mstrip-card"><div class="mstrip-row"><div class="mstrip-title"><h2>模型分布</h2><span class="ms-meta">这周没有会话</span></div></div></section>`;
  } else {
    const itemsHtml = shownModels.map(it => {
      if (!expandModels && it.name === '其他' && wm.restCount > 0) {
        return `<button type="button" class="ms-item ms-more" data-expand-models="1">${vendorIconHtml(it.vendor)}<span class="mn">其他 ${wm.restCount} 个</span><span class="mv">${fmtVal(it.val)}</span><span class="mp">${pctStr(it.val)}</span></button>`;
      }
      return `<div class="ms-item">${vendorIconHtml(it.vendor)}<span class="mn">${esc(it.name)}</span><span class="mv">${fmtVal(it.val)}</span><span class="mp">${pctStr(it.val)}</span></div>`;
    }).join('');
    const collapseBtn = expandModels && wm.restCount > 0
      ? `<button type="button" class="ms-item ms-more" data-expand-models="0"><span class="mp">收起</span></button>`
      : '';
    const unpricedHtml = wm.unpriced.length
      ? `<div class="unpriced-note">`
        + `<span class="unp-label">暂无单价</span>`
        + `<span class="unp-list">${wm.unpriced.map(([n, tk]) => {
          const isUnknown = !n || n === '?';
          const label = isUnknown ? '未识别模型' : n;
          const ic = isUnknown ? '' : vendorIconHtml(modelVendor(n));
          return `<span class="unp-chip">${ic}<span class="unp-name">${esc(label)}</span><span class="unp-val">${fmtM(tk)}</span></span>`;
        }).join('')}</span>`
        + `<button type="button" class="unp-go" data-metric="tok">切到 Token 查看 ›</button>`
        + `</div>`
      : '';
    mstripHtml = `<section class="card mstrip-card"><div class="mstrip-row">`
      + `<div class="mstrip-title"><h2>模型分布</h2><span class="ms-meta">${wm.modelCount} 个</span></div>`
      + `<span class="ms-div"></span>`
      + `<div class="ms-items">${itemsHtml}${collapseBtn}</div>`
      + `<div class="tools">${metricSwitch('折合美元')}</div>`
      + `</div>${unpricedHtml}</section>`;
  }

  // 4. 通栏宽画布「每日趋势」卡（平滑曲线 + 上周虚线 + 悬浮/键盘聚焦动态准星读数 + 点击定位）
  const dayVal = d => (wm.effectiveTok ? d.tot : d.usd);
  const activeDays = w.days.filter(d => !d.fut);
  const nDone = activeDays.length;
  const curSum = activeDays.reduce((a, d) => a + dayVal(d), 0);
  const prevSame = prevW ? prevW.days.slice(0, nDone).reduce((a, d) => a + dayVal(d), 0) : 0;
  const pctVsPrev = prevSame ? Math.round((curSum / prevSame - 1) * 100) : null;
  const maxVal = Math.max(...w.days.map(dayVal), ...(prevW ? prevW.days.map(dayVal) : []), 1);
  const stepBase = wm.effectiveTok ? (maxVal >= 2e9 ? 5e8 : maxVal >= 2e8 ? 1e8 : maxVal >= 2e7 ? 1e7 : 1e6) : (maxVal >= 200 ? 100 : maxVal >= 40 ? 20 : 5);
  const yMax = Math.max(stepBase, Math.ceil((maxVal * 1.16) / stepBase) * stepBase);

  const W = 852;
  const H = 164;
  const padL = 44;
  const padR = 14;
  const padT = 14;
  const padB = 24;
  const plotW = W - padL - padR;
  const plotH = H - padT - padB;
  const slotW = plotW / 7;
  const toY = v => padT + plotH - (v / yMax) * plotH;

  let svg = `<svg viewBox="0 0 ${W} ${H}" aria-label="每日趋势曲线图">`;
  for (const r of [0, 0.5, 1]) {
    const yv = yMax * r;
    const y = toY(yv);
    const lbl = yv === 0 ? '0' : (wm.effectiveTok ? fmtM(yv).replace(/\.0M$/, 'M') : fmtUsd(yv));
    svg += `<line x1="${padL}" y1="${y.toFixed(1)}" x2="${W - padR}" y2="${y.toFixed(1)}" stroke="var(--grid-line)" stroke-width="1"/>`;
    svg += `<text x="${padL - 8}" y="${(y + 3.5).toFixed(1)}" text-anchor="end" font-size="10.5" fill="var(--fg-faint)">${lbl}</text>`;
  }
  if (prevW) {
    const pPts = prevW.days.map((d, i) => ({ x: padL + (i + 0.5) * slotW, y: toY(dayVal(d)) }));
    svg += `<path d="${smoothPath(pPts)}" fill="none" stroke="var(--line-prev)" stroke-width="1.5" stroke-dasharray="4 4"/>`;
  }
  const cPts = activeDays.map((d, i) => ({ x: padL + (i + 0.5) * slotW, y: toY(dayVal(d)), d }));
  if (cPts.length) {
    const gid = `ta-${++gradSeq}`;
    const dL = smoothPath(cPts);
    const bY = toY(0).toFixed(1);
    const dA = `${dL} L ${cPts[cPts.length - 1].x.toFixed(1)} ${bY} L ${cPts[0].x.toFixed(1)} ${bY} Z`;
    svg += `<defs><linearGradient id="${gid}" x1="0" y1="0" x2="0" y2="1"><stop offset="0%" stop-color="var(--area-top)"/><stop offset="100%" stop-color="var(--area-bot)"/></linearGradient></defs>`;
    if (cPts.length >= 2) {
      svg += `<path class="trend-area" d="${dA}" fill="url(#${gid})"/>`;
      svg += `<path class="trend-line" d="${dL}" pathLength="100" fill="none" stroke="var(--line-cur)" stroke-width="2"/>`;
    }
    for (const p of cPts) {
      const isT = +p.d.date === +today;
      if (isT) svg += `<circle class="trend-pulse" cx="${p.x.toFixed(1)}" cy="${p.y.toFixed(1)}" r="4"/>`;
      svg += `<circle cx="${p.x.toFixed(1)}" cy="${p.y.toFixed(1)}" r="${isT ? 4 : 2.7}" fill="var(--bg-card)" stroke="var(--line-cur)" stroke-width="${isT ? 2.1 : 1.6}"/>`;
    }
  }
  svg += `<line class="crosshair-line" id="ch-line" x1="0" y1="${padT}" x2="0" y2="${toY(0).toFixed(1)}"/>`;
  svg += `<circle class="crosshair-dot" id="ch-dot-prev" cx="0" cy="0" r="3" fill="var(--bg-card)" stroke="var(--line-prev)" stroke-width="1.8"/>`;
  svg += `<circle class="crosshair-dot" id="ch-dot-cur" cx="0" cy="0" r="4.8" fill="var(--line-cur)" stroke="var(--bg-card)" stroke-width="2"/>`;

  w.days.forEach((d, i) => {
    const cx = padL + (i + 0.5) * slotW;
    const isT = +d.date === +today;
    svg += `<text x="${cx.toFixed(1)}" y="${H - 5}" text-anchor="middle" font-size="11" font-weight="${isT ? '600' : '400'}" fill="${isT ? 'var(--accent-text)' : 'var(--fg-faint)'}">${isT ? '今天' : `周${WD[d.date.getDay()]}`}</text>`;
    const pd = prevW ? prevW.days[i] : null;
    const cv = dayVal(d);
    const pv = pd ? dayVal(pd) : 0;
    const mMap = wm.effectiveTok ? d.modelToks : d.models;
    const topM = Object.entries(mMap || {}).filter(x => x[1] > 0).sort((a, b) => b[1] - a[1]).slice(0, 3);
    const tip = [
      `${formatMD(d.date)} · 周${WD[d.date.getDay()]}${d.fut ? '（未到）' : ''}`,
      d.fut ? (pv ? `上周同日：${fmtVal(pv)}` : '尚未发生') : `当日：${cv ? fmtVal(cv) : '无会话'}${pv ? `（上周同日 ${fmtVal(pv)}）` : ''}`,
      ...topM.map(([n, v]) => `· ${n}：${fmtVal(v)}`),
    ].join('\n');
    svg += `<rect class="hit-col" tabindex="0" role="button" aria-label="${esc(tip.replace(/\n/g, '，'))}" data-t="${d.fut ? '' : +d.date}" data-cx="${cx.toFixed(1)}" data-cy="${d.fut ? '' : toY(cv).toFixed(1)}" data-py="${pd ? toY(pv).toFixed(1) : ''}" data-cv="${d.fut ? '' : fmtVal(cv)}" data-date="${formatMD(d.date)} 周${WD[d.date.getDay()]}" data-tip="${esc(tip)}" x="${(padL + i * slotW).toFixed(1)}" y="${padT}" width="${slotW.toFixed(1)}" height="${plotH}" fill="transparent"/>`;
  });
  svg += `</svg>`;

  const trendHtml = `<section class="card trend-card" id="ovTrend">`
    + `<div class="trend-top"><h2>每日趋势</h2>`
    + `<div class="trend-summary"><span class="ts-big" id="ts-big">${curSum ? fmtVal(curSum) : '0'}</span><span class="ts-sub" id="ts-sub">${isNow ? `本周已累计 ${nDone} 天` : weekLabel(w)}</span>${pctVsPrev === null ? '' : `<span class="ts-delta${pctVsPrev < 0 ? ' down' : ''}" id="ts-delta">${pctVsPrev >= 0 ? '+' : ''}${pctVsPrev}% 较上周同期</span>`}</div>`
    + `<div class="tools">${metricSwitch('美元')}</div></div>`
    + `<div class="trend-chart-wrap">${svg}</div>`
    + `<div class="trend-foot"><div class="trend-leg"><span class="tl-item"><i class="tl-line" style="background:var(--line-cur)"></i>${isNow ? '本周' : '所选周'}</span>${prevW ? `<span class="tl-item"><i class="tl-line dashed"></i>上一周对照</span>` : ''}</div><span>点击任意日定位下方明细</span></div>`
    + `</section>`;

  // 5. 活跃日历（近 6 个月、31 列）
  const allPast = weeks.flatMap(x => x.days).filter(x => !x.fut);
  const firstActive = allPast.find(x => x.tot) || allPast.find(x => x.msg);
  let calHtml = '';
  if (!firstActive) {
    calHtml = `<section class="card"><h2>活跃日历</h2><div class="empty">还没有会话</div></section>`;
  } else {
    const calDays = allPast.filter(x => x.date >= firstActive.date);
    const lv = calcLevels(calDays.map(x => x.tot));
    const months = [...new Set(calDays.map(x => x.date.getFullYear() * 12 + x.date.getMonth()))].slice(-6);
    const dayMap = new Map(calDays.map(d => [`${d.date.getFullYear()}-${d.date.getMonth()}-${d.date.getDate()}`, d]));

    let rows = `<div class="mr hd"><span></span>${Array.from({ length: 31 }, (_, d) => `<b>${[1, 5, 10, 15, 20, 25, 31].includes(d + 1) ? d + 1 : ''}</b>`).join('')}</div>`;
    for (const ym of months) {
      const y = Math.floor(ym / 12);
      const m = ym % 12;
      const nd = new Date(y, m + 1, 0).getDate();
      const cells = Array.from({ length: 31 }, (_, d) => {
        if (d >= nd) return `<i class="c no" aria-hidden="true"></i>`;
        const x = dayMap.get(`${y}-${m}-${d + 1}`);
        if (!x) return `<i class="c ${new Date(y, m, d + 1) > today ? 'no' : 'l0'}" aria-hidden="true"></i>`;
        const tip = `${formatMD(x.date)}（周${WD[x.date.getDay()]}）\n${x.tot ? `${fmtM(x.tot)}${x.usd ? ` · 折合 ${fmtUsd(x.usd)}` : ''} · ${x.sess.length} 个会话` : '没有会话'}`;
        return `<button type="button" class="c l${lv(x.tot)}${+x.date === +today ? ' today' : ''}" data-t="${+x.date}" data-tip="${esc(tip)}" aria-label="${esc(tip.replace(/\n/g, '，'))}"></button>`;
      }).join('');
      const ds = w.days.filter(x => x.date.getFullYear() === y && x.date.getMonth() === m).map(x => x.date.getDate() - 1);
      const wkbox = ds.length ? `<span class="wkbox" style="--a:${Math.min(...ds)};--n:${Math.max(...ds) - Math.min(...ds) + 1}"></span>` : '';
      rows += `<div class="mr"><span>${m + 1}月</span>${cells}${wkbox}</div>`;
    }
    calHtml = `<section class="card"><h2>活跃日历<span class="leg">少<i class="q0"></i><i class="q1"></i><i class="q2"></i><i class="q3"></i><i class="q4"></i>多</span></h2><div class="calwrap"><div class="mcal">${rows}</div></div></section>`;
  }

  // 6. 应用与缓存双栏卡
  let sideVizHtml = '';
  if (w.usd || w.tot) {
    const appMap = wm.effectiveTok ? w.apps : w.appUsd;
    const appEntries = appsPresent
      .map(id => ({ id, title: appDisplayName(id), val: appMap[id] || 0 }))
      .filter(x => x.val > 0)
      .sort((a, b) => b.val - a.val);
    const appTot = appEntries.reduce((a, x) => a + x.val, 0) || 1;
    const showApps = !appFilter && appEntries.length >= 2;

    const pDefs = [
      ['读缓存', '--part-cr', w.parts[2]],
      ['写缓存', '--part-cw', w.parts[3]],
      ['输出', '--part-out', w.parts[1]],
      ['输入', '--part-in', w.parts[0]],
    ].filter(x => x[2] > 0).sort((a, b) => b[2] - a[2]);
    const pTot = w.parts.reduce((a, b) => a + b, 0) || 1;
    const cachePct = Math.round(((w.parts[2] + w.parts[3]) / pTot) * 100);

    let inner = '';
    if (showApps) {
      inner += `<div><div class="sub-h"><span>按工具应用</span><span style="color:var(--fg-faint);font-weight:400">${appEntries.length} 个来源</span></div>`
        + `<div class="app-bars">${appEntries.map(a => {
          const pctNum = (a.val / appTot) * 100;
          const pct = pctNum < 1 ? '<1%' : `${Math.round(pctNum)}%`;
          return `<div class="app-bar-row" data-tip="${esc(`${a.title}：${fmtVal(a.val)}（${pct}）`)}">`
            + `<div class="app-bar-top"><img class="al" src="${appIconPath(a.id)}" alt=""><span class="an">${esc(a.title)}</span><span class="av">${fmtVal(a.val)}</span><span class="ap">${pct}</span></div>`
            + `<div class="app-track"><div class="app-fill" style="width:${Math.max(4, pctNum).toFixed(1)}%;background:var(--app-${esc(a.id)},var(--accent))"></div></div>`
            + `</div>`;
        }).join('')}</div></div>`;
    }
    if (w.usd && pDefs.length) {
      inner += `<div class="cache-sec${showApps ? '' : ' solo'}"><div class="sub-h"><span>缓存与用途构成</span><span class="cache-pill">缓存占 ${cachePct}%</span></div>`
        + `<div class="cap-bar">${pDefs.map(([n, c, v]) => `<i style="flex:${v};background:var(${c})" data-tip="${esc(`${n}：${fmtUsd(v)}（${Math.round((v / pTot) * 100)}%）`)}"></i>`).join('')}</div>`
        + `<div class="cap-grid">${pDefs.map(([n, c, v]) => `<div class="cap-item"><i style="background:var(${c})"></i><span>${esc(n)}</span><b>${fmtUsd(v)}</b><em>${v / pTot < 0.01 ? '<1' : Math.round((v / pTot) * 100)}%</em></div>`).join('')}</div></div>`;
    }
    if (inner) {
      sideVizHtml = `<section class="card"><h2><span>${showApps ? '应用与缓存' : '缓存与用途'}</span><span class="note">${wm.effectiveTok ? '按 Token' : '按折合美元'}</span></h2><div class="sideviz-grid${showApps && w.usd && pDefs.length ? '' : ' solo'}">${inner}</div></section>`;
    }
  }

  // 7. 本周明细（每日独立卡片）
  const hasMultiApp = appsPresent.length > 1;
  const colsHtml = `<div class="row cols"><span>会话</span><span>Token</span><span>我的消息</span><span>AI 时长</span><span>时间</span><span>Git 提交</span></div>`;
  const renderSessRow = s => {
    const cs = [...s.commits].sort((a, b) => b.time - a.time);
    const vs = [];
    for (const c of cs) {
      if (c.ver && !vs.some(v => v.ver === c.ver)) vs.push(c);
    }
    const versHtml = vs.slice(0, 6).map(c =>
      `<button type="button" class="ver"${s.x ? ' disabled' : ` data-open-sid="${esc(s.id)}" data-at="${c.time}" data-ver="${esc(c.ver)}"`} data-tip="${esc(`${c.ver}  ${formatHM(c.time)} · +${c.a} -${c.r}\n${c.s}${s.x ? '' : '\n点一下跳到会话里这次提交'}`)}">${iconHtml('tag')}${esc(c.ver)}</button>`
    ).join('') + (vs.length > 6 ? `<span class="more-ver">等 ${vs.length} 个版本</span>` : '');
    const appLogo = hasMultiApp && !appFilter && s.app ? `<img class="s-app" src="${appIconPath(s.app)}" alt="" data-tip="${esc(appDisplayName(s.app))}">` : '';
    const forgetId = s.id.replace(/^deleted:/, '');

    return `<div class="row sess${s.x ? ' gone' : ''}"${s.x ? '' : ` data-row-sid="${esc(s.id)}"`}>`
      + `<div class="name"><div class="line">${appLogo}`
      + (s.x
        ? `<span class="title">${esc(s.t)}</span><span class="gone-tag">已删除</span><button type="button" class="forget" data-forget="${esc(forgetId)}" data-tip="备份已删除，点击后不再计入总览">删除统计</button>`
        : `<button type="button" class="title" data-open-sid="${esc(s.id)}">${esc(s.t)}</button>`)
      + `<span class="path">${esc(s.dir)}</span></div>${versHtml ? `<div class="vers">${versHtml}</div>` : ''}</div>`
      + `<span class="num strong"${s.usd ? ` data-tip="折合 ${fmtUsd(s.usd)}"` : ''}>${fmtM(s.tot)}</span>`
      + `<span class="num">${s.msg} 条</span>`
      + `<span class="num">${s.ms ? fmtDur(s.ms) : ''}</span>`
      + `<span class="num faint">${s.a ? `${formatHM(s.a)}–${formatHM(s.b)}` : ''}</span>`
      + `<span class="num">${cs.length && s.x ? `${cs.length} 次` : cs.length ? `<button type="button" class="link" data-open-sid="${esc(s.id)}" data-at="${cs[0].time}" data-tip="跳到会话里最近一次提交">${cs.length} 次</button>` : ''}</span>`
      + `</div>`;
  };

  let weekHtml = `<section class="ov-week" id="ovWeek"><h2 class="sec">本周明细<span class="note">${w.projs.size} 个项目 · ${w.sids.size} 个会话 · ${w.commits} 次提交</span></h2>`;
  if (!w.sids.size) {
    weekHtml += `<div class="card"><div class="empty">这周没有会话</div></div>`;
  } else {
    for (const x of w.days.slice().reverse()) {
      if (x.fut) continue;
      const t = +x.date;
      const isToday = t === +today;
      const isOpen = expandedDays.has(t);
      const has = x.tot || x.msg;
      const ms = x.sess.reduce((a, s) => a + (s.ms || 0), 0);
      weekHtml += `<section class="card day" data-day-t="${t}"><div class="day-head"><span class="date">${formatMD(x.date)} 周${WD[x.date.getDay()]}</span>${isToday ? `<span class="today">今天</span>` : ''}${has ? '' : `<span class="cnt">没有会话</span>`}</div>`;
      if (x.sess.length) {
        const list = isOpen ? x.sess : x.sess.slice(0, 4);
        const rest = x.sess.length - 4;
        weekHtml += `<div class="table">${colsHtml}${list.map(renderSessRow).join('')}</div>`
          + (rest > 0 ? `<button type="button" class="toggle" data-toggle-day="${t}">${isOpen ? '收起' : `还有 ${rest} 个会话`}${iconHtml('down')}</button>` : '')
          + `<div class="row sum"><div class="name"><b>合计</b><span class="cnt">${x.sess.length} 个会话</span></div><span class="num strong" data-tip="折合 ${fmtUsd(x.usd)}">${fmtM(x.tot)}</span><span class="num">${x.msg} 条</span><span class="num">${ms ? fmtDur(ms) : ''}</span><span></span><span class="num">${x.commits.length ? `${x.commits.length} 次` : ''}</span></div>`;
      }
      weekHtml += `</section>`;
    }
  }
  weekHtml += `</section>`;

  root.innerHTML = `<section class="ov-main">${headHtml}<div class="ov-page">${kpisHtml}${mstripHtml}${trendHtml}${calHtml}${sideVizHtml}${weekHtml}</div></section>`;

  // 绑定趋势图悬浮 & 键盘聚焦动态准星读数
  const trendEl = root.querySelector('#ovTrend');
  if (trendEl) {
    const chL = trendEl.querySelector('#ch-line');
    const dC = trendEl.querySelector('#ch-dot-cur');
    const dP = trendEl.querySelector('#ch-dot-prev');
    const tB = trendEl.querySelector('#ts-big');
    const tS = trendEl.querySelector('#ts-sub');
    const tD = trendEl.querySelector('#ts-delta');
    const origB = tB?.textContent || '';
    const origS = tS?.textContent || '';
    const activateCol = col => {
      if (chL) { chL.setAttribute('x1', col.dataset.cx); chL.setAttribute('x2', col.dataset.cx); chL.style.opacity = '1'; }
      if (dC && col.dataset.cy) { dC.setAttribute('cx', col.dataset.cx); dC.setAttribute('cy', col.dataset.cy); dC.style.opacity = '1'; }
      if (dP && col.dataset.py) { dP.setAttribute('cx', col.dataset.cx); dP.setAttribute('cy', col.dataset.py); dP.style.opacity = '1'; }
      if (col.dataset.cv && tB && tS) {
        tB.textContent = col.dataset.cv;
        tS.textContent = col.dataset.date;
        if (tD) tD.style.visibility = 'hidden';
      }
    };
    const clearCol = () => {
      if (chL) chL.style.opacity = '0';
      if (dC) dC.style.opacity = '0';
      if (dP) dP.style.opacity = '0';
      if (tB) tB.textContent = origB;
      if (tS) tS.textContent = origS;
      if (tD) tD.style.visibility = '';
    };
    trendEl.querySelectorAll('.hit-col').forEach(col => {
      col.addEventListener('mouseenter', () => activateCol(col));
      col.addEventListener('mouseleave', clearCol);
      col.addEventListener('focus', () => activateCol(col));
      col.addEventListener('blur', clearCol);
      col.addEventListener('keydown', e => {
        if ((e.key === 'Enter' || e.key === ' ') && col.dataset.t) {
          e.preventDefault();
          jumpToDay(Number(col.dataset.t), weeks);
        }
      });
    });
  }

  function jumpToDay(ts, wkList) {
    const wi = wkList.findIndex(wk => wk.days.some(d => +d.date === ts));
    if (wi >= 0 && wi !== curWeekIdx) {
      curWeekIdx = wi;
      expandedDays.add(ts);
      renderOverview().then(() => scrollFlashDay(ts));
    } else {
      expandedDays.add(ts);
      renderOverview().then(() => scrollFlashDay(ts));
    }
  }

  function scrollFlashDay(ts) {
    const card = root.querySelector(`.day[data-day-t="${ts}"]`);
    if (!card) return;
    card.scrollIntoView({ behavior: 'smooth', block: 'start' });
    card.classList.remove('flash');
    void card.offsetWidth;
    card.classList.add('flash');
    setTimeout(() => card.classList.remove('flash'), 1200);
  }

  // 事件绑定
  root.querySelector('#ovPrevWk')?.addEventListener('click', () => {
    if (curWeekIdx > 0) {
      curWeekIdx--;
      renderOverview();
    }
  });
  root.querySelector('#ovNextWk')?.addEventListener('click', () => {
    if (curWeekIdx < weeks.length - 1) {
      curWeekIdx++;
      renderOverview();
    }
  });
  root.querySelector('#ovAppBtn')?.addEventListener('click', e => {
    e.stopPropagation();
    appMenuOpen = !appMenuOpen;
    const menu = root.querySelector('#ovAppMenu');
    if (menu) menu.hidden = !appMenuOpen;
    e.currentTarget.setAttribute('aria-expanded', String(appMenuOpen));
  });
  root.querySelectorAll('[data-ov-app]').forEach(btn => {
    btn.addEventListener('click', () => {
      appFilter = btn.dataset.ovApp || '';
      appMenuOpen = false;
      curWeekIdx = -1;
      renderOverview();
    });
  });
  root.querySelectorAll('[data-go-week]').forEach(btn => {
    btn.addEventListener('click', () => {
      curWeekIdx = Number(btn.dataset.goWeek);
      renderOverview();
    });
  });
  root.querySelectorAll('[data-metric]').forEach(btn => {
    btn.addEventListener('click', () => {
      metric = btn.dataset.metric === 'tok' ? 'tok' : 'usd';
      renderOverview();
    });
  });
  root.querySelectorAll('[data-expand-models]').forEach(btn => {
    btn.addEventListener('click', () => {
      expandModels = btn.dataset.expandModels === '1';
      renderOverview();
    });
  });
  root.querySelectorAll('.hit-col[data-t], .mr .c[data-t]').forEach(el => {
    el.addEventListener('click', () => {
      if (el.dataset.t) jumpToDay(Number(el.dataset.t), weeks);
    });
  });
  root.querySelectorAll('[data-toggle-day]').forEach(btn => {
    btn.addEventListener('click', () => {
      const t = Number(btn.dataset.toggleDay);
      if (expandedDays.has(t)) expandedDays.delete(t);
      else expandedDays.add(t);
      renderOverview();
    });
  });
  root.querySelectorAll('[data-forget]').forEach(btn => {
    btn.addEventListener('click', async e => {
      e.stopPropagation();
      const id = btn.dataset.forget;
      if (!id) return;
      const ok = await call('dialog:confirm', {
        title: '从总览移除统计',
        message: '该会话的备份已删除。移除后，其历史用量不再计入本机总览统计。',
        confirmText: '删除统计',
        danger: true,
      });
      if (!ok) return;
      try {
        await api.forgetStats(id);
        forgottenLocal.add(id);
        toast('已移除该会话的统计');
        renderOverview();
      } catch (err) {
        toast(err?.message || '无法移除统计');
      }
    });
  });
  root.querySelectorAll('[data-open-sid]').forEach(btn => {
    btn.addEventListener('click', e => {
      e.stopPropagation();
      const path = resolveSessionPath(btn.dataset.openSid);
      const at = btn.dataset.at ? Number(btn.dataset.at) : 0;
      const ver = btn.dataset.ver || '';
      call('app:openSession', path, { at, ver });
    });
  });
  root.querySelectorAll('[data-row-sid]').forEach(row => {
    row.addEventListener('click', e => {
      if (e.target.closest('button, a')) return;
      const path = resolveSessionPath(row.dataset.rowSid);
      call('app:openSession', path);
    });
  });
}

let overviewReqSeq = 0;

export async function loadOverview() {
  const seq = ++overviewReqSeq;
  try {
    const data = await api.overview();
    if (seq !== overviewReqSeq) return;
    setOverviewData(data);
  } catch (err) {
    if (seq !== overviewReqSeq) return;
    const root = $('viewOverview');
    if (root) {
      root.innerHTML = `<section class="ov-main"><div class="ov-head" data-app-drag><h1>总览</h1></div><div class="ov-page">${blankHtml('error', '无法加载总览数据', err?.message || '请稍后重试')}</div></section>`;
    }
  }
}

export function initOverview() {
  document.addEventListener('click', e => {
    if (appMenuOpen && !e.target.closest('#ovAppf')) {
      appMenuOpen = false;
      const menu = $('ovAppMenu');
      if (menu) menu.hidden = true;
      $('ovAppBtn')?.setAttribute('aria-expanded', 'false');
    }
  });
  on('state:overview', () => renderOverview());
  on('state:view', ({ view }) => {
    if (view === 'overview') renderOverview();
  });
}
