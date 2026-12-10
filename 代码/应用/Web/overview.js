// 总览（定稿设计稿 设计/总览/改版设计稿.html，口径见 设计/总览/说明.md）。
// 数据来自 echo://app/overview.json（EchoStats.swift 整理）：每个会话每天的我的消息、AI 时长、各模型 Token，和 Git 提交；
// 这里按周汇总、算同期比、按 prices.json 折合美元。点会话交给 Swift 打开。
(function () {
  const $ = (id) => document.getElementById(id);
  const WD = "日一二三四五六";
  const IC = {
    tag: '<svg viewBox="0 0 24 24"><path d="M4 12.6V5.5A1.5 1.5 0 0 1 5.5 4h7.1l7.4 7.4a1.5 1.5 0 0 1 0 2.1l-6.5 6.5a1.5 1.5 0 0 1-2.1 0z"/><circle cx="8.5" cy="8.5" r="1.4"/></svg>',
    chev: '<svg viewBox="0 0 24 24"><path d="m6 9 6 6 6-6"/></svg>',
  };

  // Lane 官方模型供应商 SVG 路径（Claude 太阳花、Gemini 四色渐变星芒、OpenAI 六瓣花）
  const CLAUDE_PATH = "M4.709 15.955l4.72-2.647.08-.23-.08-.128H9.2l-.79-.048-2.698-.073-2.339-.097-2.266-.122-.571-.121L0 11.784l.055-.352.48-.321.686.06 1.52.103 2.278.158 1.652.097 2.449.255h.389l.055-.157-.134-.098-.103-.097-2.358-1.596-2.552-1.688-1.336-.972-.724-.491-.364-.462-.158-1.008.656-.722.881.06.225.061.893.686 1.908 1.476 2.491 1.833.365.304.145-.103.019-.073-.164-.274-1.355-2.446-1.446-2.49-.644-1.032-.17-.619a2.97 2.97 0 01-.104-.729L6.283.134 6.696 0l.996.134.42.364.62 1.414 1.002 2.229 1.555 3.03.456.898.243.832.091.255h.158V9.01l.128-1.706.237-2.095.23-2.695.08-.76.376-.91.747-.492.584.28.48.685-.067.444-.286 1.851-.559 2.903-.364 1.942h.212l.243-.242.985-1.306 1.652-2.064.73-.82.85-.904.547-.431h1.033l.76 1.129-.34 1.166-1.064 1.347-.881 1.142-1.264 1.7-.79 1.36.073.11.188-.02 2.856-.606 1.543-.28 1.841-.315.833.388.091.395-.328.807-1.969.486-2.309.462-3.439.813-.042.03.049.061 1.549.146.662.036h1.622l3.02.225.79.522.474.638-.079.485-1.215.62-1.64-.389-3.829-.91-1.312-.329h-.182v.11l1.093 1.068 2.006 1.81 2.509 2.33.127.578-.322.455-.34-.049-2.205-1.657-.851-.747-1.926-1.62h-.128v.17l.444.649 2.345 3.521.122 1.08-.17.353-.608.213-.668-.122-1.374-1.925-1.415-2.167-1.143-1.943-.14.08-.674 7.254-.316.37-.729.28-.607-.461-.322-.747.322-1.476.389-1.924.315-1.53.286-1.9.17-.632-.012-.042-.14.018-1.434 1.967-2.18 2.945-1.726 1.845-.414.164-.717-.37.067-.662.401-.589 2.388-3.036 1.44-1.882.93-1.086-.006-.158h-.055L4.132 18.56l-1.13.146-.487-.456.061-.746.231-.243 1.908-1.312-.006.006z";
  const GEMINI_PATH = "M20.616 10.835a14.147 14.147 0 01-4.45-3.001 14.111 14.111 0 01-3.678-6.452.503.503 0 00-.975 0 14.134 14.134 0 01-3.679 6.452 14.155 14.155 0 01-4.45 3.001c-.65.28-1.318.505-2.002.678a.502.502 0 000 .975c.684.172 1.35.397 2.002.677a14.147 14.147 0 014.45 3.001 14.112 14.112 0 013.679 6.453.502.502 0 00.975 0c.172-.685.397-1.351.677-2.003a14.145 14.145 0 013.001-4.45 14.113 14.113 0 016.453-3.678.503.503 0 000-.975 13.245 13.245 0 01-2.003-.678z";
  const OPENAI_PATH = "M22.2819 9.8211a5.9847 5.9847 0 0 0-.5157-4.9108 6.0462 6.0462 0 0 0-6.5098-2.9A6.0651 6.0651 0 0 0 4.9807 4.1818a5.9847 5.9847 0 0 0-3.9977 2.9 6.0462 6.0462 0 0 0 .7427 7.0966 5.98 5.98 0 0 0 .511 4.9107 6.051 6.051 0 0 0 6.5146 2.9001A5.9847 5.9847 0 0 0 13.2599 24a6.0557 6.0557 0 0 0 5.7718-4.2058 5.9894 5.9894 0 0 0 3.9977-2.9001 6.0557 6.0557 0 0 0-.7475-7.0729zm-9.022 12.6081a4.4755 4.4755 0 0 1-2.8764-1.0408l.1419-.0804 4.7783-2.7582a.7948.7948 0 0 0 .3927-.6813v-6.7369l2.02 1.1686a.071.071 0 0 1 .038.052v5.5826a4.504 4.504 0 0 1-4.4945 4.4944zm-9.6607-4.1254a4.4708 4.4708 0 0 1-.5346-3.0137l.142.0852 4.783 2.7582a.7712.7712 0 0 0 .7806 0l5.8428-3.3685v2.3324a.0804.0804 0 0 1-.0332.0615L9.74 19.9502a4.4992 4.4992 0 0 1-6.1408-1.6464zM2.3408 7.8956a4.485 4.485 0 0 1 2.3655-1.9728V11.6a.7664.7664 0 0 0 .3879.6765l5.8144 3.3543-2.0201 1.1685a.0757.0757 0 0 1-.071 0l-4.8303-2.7865A4.504 4.504 0 0 1 2.3408 7.872zm16.5963 3.8558L13.1038 8.364 15.1192 7.2a.0757.0757 0 0 1 .071 0l4.8303 2.7913a4.4944 4.4944 0 0 1-.6765 8.1042v-5.6772a.79.79 0 0 0-.407-.667zm2.0107-3.0231l-.142-.0852-4.7735-2.7818a.7759.7759 0 0 0-.7854 0L9.409 9.2297V6.8974a.0662.0662 0 0 1 .0284-.0615l4.8303-2.7866a4.4992 4.4992 0 0 1 6.6802 4.66zM8.3065 12.863l-2.02-1.1638a.0804.0804 0 0 1-.038-.0567V6.0742a4.4992 4.4992 0 0 1 7.3757-3.4537l-.142.0805L8.704 5.459a.7948.7948 0 0 0-.3927.6813zm1.0976-2.3654l2.602-1.4998 2.6069 1.4998v2.9994l-2.5974 1.4997-2.6067-1.4997Z";

  let gradSeq = 0;
  function vendorIcon(vendor) {
    if (vendor === "anthropic") {
      return `<span class="m-ic"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="${CLAUDE_PATH}" fill="#D97757" fill-rule="nonzero"/></svg></span>`;
    }
    if (vendor === "gemini") {
      const id = `gm${++gradSeq}`;
      return `<span class="m-ic"><svg viewBox="0 0 24 24" aria-hidden="true"><defs>`
        + `<linearGradient id="${id}a" gradientUnits="userSpaceOnUse" x1="7" y1="15.5" x2="11" y2="12"><stop stop-color="#08B962"/><stop offset="1" stop-color="#08B962" stop-opacity="0"/></linearGradient>`
        + `<linearGradient id="${id}b" gradientUnits="userSpaceOnUse" x1="8" y1="5.5" x2="11.5" y2="11"><stop stop-color="#F94543"/><stop offset="1" stop-color="#F94543" stop-opacity="0"/></linearGradient>`
        + `<linearGradient id="${id}c" gradientUnits="userSpaceOnUse" x1="3.5" y1="13.5" x2="17.5" y2="12"><stop stop-color="#FABC12"/><stop offset=".46" stop-color="#FABC12" stop-opacity="0"/></linearGradient>`
        + `</defs><path d="${GEMINI_PATH}" fill="#3186FF"/><path d="${GEMINI_PATH}" fill="url(#${id}a)"/><path d="${GEMINI_PATH}" fill="url(#${id}b)"/><path d="${GEMINI_PATH}" fill="url(#${id}c)"/></svg></span>`;
    }
    if (vendor === "openai") {
      return `<span class="m-ic openai"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="${OPENAI_PATH}" fill="currentColor"/></svg></span>`;
    }
    return `<span class="m-ic"><svg viewBox="0 0 24 24" style="stroke:var(--fg-faint);fill:none;stroke-width:1.8" aria-hidden="true"><path d="M12 3 3 7.5 12 12l9-4.5Z"/><path d="m3 12 9 4.5 9-4.5"/><path d="m3 16.5 9 4.5 9-4.5"/></svg></span>`;
  }

  const modelVendor = (n) => {
    if (/^(opus|fable|mythos|sonnet|haiku|claude)/i.test(n)) return "anthropic";
    if (/^gemini/i.test(n)) return "gemini";
    if (/^(gpt|o[134])/i.test(n)) return "openai";
    return "other";
  };

  function assignModelColors(entries) {
    const seq = { anthropic: 0, gemini: 0, openai: 0, other: 0 };
    return entries.map(([name, val]) => {
      const v = modelVendor(name);
      const r = ++seq[v];
      let cVar = "--m-other";
      if (v === "anthropic") cVar = r === 1 ? "--m-claude-1" : r === 2 ? "--m-claude-2" : "--m-claude-3";
      else if (v === "gemini") cVar = r === 1 ? "--m-gemini-1" : "--m-gemini-2";
      else if (v === "openai") cVar = r === 1 ? "--m-openai-1" : "--m-openai-2";
      return { name, val, vendor: v, cVar };
    });
  }

  const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));
  const fmtN = (n) => Math.round(n).toLocaleString("en-US");
  const fmtM = (n) => { const m = n / 1e6; return n > 0 && m < .01 ? "<0.01M" : (m >= 100 ? fmtN(m) : m >= 1 ? m.toFixed(1) : m.toFixed(2)) + "M"; };
  const fmtU = (n) => n >= 10 ? "$" + fmtN(n) : n >= 1 ? "$" + n.toFixed(1) : "$" + n.toFixed(2);
  const md = (d) => `${d.getMonth() + 1}月${d.getDate()}日`;
  const key = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
  const parse = (k) => { const [y, m, d] = k.split("-").map(Number); return new Date(y, m - 1, d); };
  const addDays = (d, n) => new Date(d.getFullYear(), d.getMonth(), d.getDate() + n);
  const wname = (w) => { const e = addDays(w.start, 6); return `${md(w.start)}至${e.getMonth() === w.start.getMonth() ? e.getDate() + "日" : md(e)}`; };
  const hm = (t) => { const d = new Date(t); return `${String(d.getHours()).padStart(2, "0")}:${String(d.getMinutes()).padStart(2, "0")}`; };
  const dur = (ms) => ms >= 3.6e6 ? (ms / 3.6e6).toFixed(1) + " 小时" : Math.max(1, Math.round(ms / 6e4)) + " 分钟";
  const wan = (n) => n >= 1e4 ? (n / 1e4).toFixed(1).replace(/\.0$/, "") + " 万" : fmtN(n);

  const VER = /^(?:[^\s:：]{1,12}[\s:：]+)?v?(\d+\.\d+\.\d+)\b[\s:：,，、-]*/;
  const EFFORT_RE = /-(?:low|medium|high|xhigh)$/i;
  const stripEffort = (id) => String(id || "").replace(EFFORT_RE, "");
  const modelName = (id) => {
    const base = stripEffort(id);
    const m = /^claude-([a-z]+)-(\d+)(?:[-.](\d+))?/i.exec(base);
    if (m) return m[1][0].toUpperCase() + m[1].slice(1) + " " + m[2] + (m[3] && m[3].length < 3 ? "." + m[3] : "");
    const g = /^gpt-([\d.]+)(?:-([a-z]+))?/i.exec(base);
    if (g) return "GPT-" + g[1] + (g[2] ? " " + g[2][0].toUpperCase() + g[2].slice(1) : "");
    const gm = /^gemini-([\d.]+)(?:-([a-z0-9-]+))?/i.exec(base);
    if (gm) return "Gemini " + gm[1] + (gm[2] ? " " + gm[2].split("-").map((w) => w ? w[0].toUpperCase() + w.slice(1) : "").join(" ") : "");
    const go = /^gemini-pro-orchestrator(?:-([a-z0-9-]+))?/i.exec(base);
    if (go) return "Gemini Orchestrator" + (go[1] ? " " + go[1][0].toUpperCase() + go[1].slice(1) : "");
    return base;
  };

  let DATA = null;
  let appF = "";
  let metric = "usd";       // usd | tok（趋势与模型分布共享联动）
  let chartType = "area";   // area | bar
  let prices = {}, TODAY, weeks = [], cur = 0, open = new Set();

  function price(model) {
    const low = String(model || "").toLowerCase();
    const base = stripEffort(low);
    const dashed = base.replace(/(\d)\.(\d)/g, "$1-$2");
    for (const cand of [low, base, dashed]) if (prices[cand]) return prices[cand];
    for (const cand of [low, base, dashed]) {
      let best = null;
      for (const k of Object.keys(prices)) if (cand.startsWith(k) && (!best || k.length > best.length)) best = k;
      if (best) return prices[best];
    }
    return null;
  }

  function cost(model, t) {
    const p = price(model);
    if (!p) return [0, 0, 0, 0];
    return [t[0] * p[0], t[1] * p[1], t[2] * p[2], t[3] * p[0] * 1.25 + t[4] * p[0] * 2].map((x) => x / 1e6);
  }

  function build(data) {
    TODAY = parse(data.today);
    const days = new Map();
    const day = (k) => {
      if (!days.has(k)) days.set(k, { tot: 0, out: 0, usd: 0, msg: 0, ms: 0, lg: 0, sess: [], parts: [0, 0, 0, 0], models: {}, modelToks: {}, apps: {}, appUsd: {}, commits: [] });
      return days.get(k);
    };
    const sessions = data.sessions.filter((s) => !appF || (s.a || "claude") === appF);
    for (const s of sessions) {
      const app = s.a || "claude";
      for (const [k, v] of Object.entries(s.days)) {
        const d = day(k);
        let tot = 0, usd = 0;
        for (const [m, t] of Object.entries(v.k || {})) {
          const c = cost(m, t), u = c.reduce((a, b) => a + b, 0), name = modelName(m);
          const tk = t[0] + t[1] + t[2] + t[3] + t[4];
          tot += tk; d.out += t[1]; usd += u;
          c.forEach((x, i) => (d.parts[i] += x));
          d.models[name] = (d.models[name] || 0) + u;
          d.modelToks[name] = (d.modelToks[name] || 0) + tk;
        }
        d.tot += tot; d.usd += usd; d.msg += v.m; d.ms += v.ms; d.lg = Math.max(d.lg, v.lg);
        if (tot) d.apps[app] = (d.apps[app] || 0) + tot;
        if (usd) d.appUsd[app] = (d.appUsd[app] || 0) + usd;
        if (tot || v.m) d.sess.push({ id: s.id, app, x: !!s.x, t: s.t, p: s.p, dir: s.d || s.p, tot, usd, msg: v.m, ms: v.ms, a: (v.a || 0) * 1000, b: (v.b || 0) * 1000, commits: [] });
      }
    }
    for (const c of data.commits || []) {
      const dt = new Date(c.d), m = VER.exec(c.s);
      day(key(dt)).commits.push({ h: c.h || "", o: c.o || "", full: c.s, p: c.p, s: m ? c.s.slice(m[0].length) || c.s : c.s, ver: m ? m[1] : "", a: c.a, r: c.r, f: c.f, time: +dt });
    }
    for (const d of days.values()) {
      for (const c of d.commits) {
        const hit = c.o && d.sess.find((s) => s.id === c.o);
        if (hit) hit.commits.push(c);
      }
      if (appF) d.commits = d.commits.filter((c) => d.sess.some((s) => s.commits.includes(c)));
    }
    const keys = [...days.keys()].filter((k) => days.get(k).sess.length).sort();
    if (!keys.length) { weeks = []; return; }
    const first = parse(keys[0]), mon = (d) => addDays(d, -((d.getDay() + 6) % 7));
    weeks = [];
    for (let st = mon(first), wi = 0; st <= TODAY; st = addDays(st, 7), wi++) {
      const w = { wi, start: st, days: [], tot: 0, out: 0, usd: 0, msg: 0, ms: 0, lg: 0, commits: 0, add: 0, del: 0, files: new Set(), sids: new Set(), projs: new Set(), parts: [0, 0, 0, 0], models: {}, modelToks: {}, apps: {}, appUsd: {} };
      for (let i = 0; i < 7; i++) {
        const date = addDays(st, i), k = key(date);
        const d = days.get(k) || { tot: 0, out: 0, usd: 0, msg: 0, ms: 0, lg: 0, sess: [], parts: [0, 0, 0, 0], models: {}, modelToks: {}, apps: {}, appUsd: {}, commits: [] };
        const x = { ...d, date, fut: date > TODAY };
        x.sess = [...d.sess].sort((a, b) => b.tot - a.tot);
        w.days.push(x);
        w.tot += d.tot; w.out += d.out; w.usd += d.usd; w.msg += d.msg; w.ms += d.ms; w.lg = Math.max(w.lg, d.lg);
        d.parts.forEach((v, j) => (w.parts[j] += v));
        for (const [m, v] of Object.entries(d.models)) w.models[m] = (w.models[m] || 0) + v;
        for (const [m, v] of Object.entries(d.modelToks)) w.modelToks[m] = (w.modelToks[m] || 0) + v;
        for (const [a, v] of Object.entries(d.apps)) w.apps[a] = (w.apps[a] || 0) + v;
        for (const [a, v] of Object.entries(d.appUsd)) w.appUsd[a] = (w.appUsd[a] || 0) + v;
        d.sess.forEach((s) => { w.sids.add(s.id); w.projs.add(s.p); });
        d.commits.forEach((c) => { w.commits++; w.add += c.a; w.del += c.r; c.f.forEach((f) => w.files.add(f)); });
      }
      weeks.push(w);
    }
  }

  function smoothPath(pts) {
    if (!pts.length) return "";
    let d = `M ${pts[0].x.toFixed(1)} ${pts[0].y.toFixed(1)}`;
    for (let i = 1; i < pts.length; i++) {
      const p0 = pts[i - 1], p1 = pts[i], cx = ((p0.x + p1.x) / 2).toFixed(1);
      d += ` C ${cx} ${p0.y.toFixed(1)}, ${cx} ${p1.y.toFixed(1)}, ${p1.x.toFixed(1)} ${p1.y.toFixed(1)}`;
    }
    return d;
  }

  // 1. 4 张 KPI 英雄卡（带强调绿平滑微面积曲线 + 末端圆点，可点切周）
  const KPI = [
    { l: "Token", f: (w) => w.tot, big: (w) => [fmtM(w.tot), ""], s: (w) => `折合 <em class="usd">${fmtU(w.usd)}</em>` },
    { l: "我的消息", f: (w) => w.msg, big: (w) => [fmtN(w.msg), "条"], s: (w) => `${w.sids.size} 个会话` },
    { l: "AI 时长", f: (w) => w.ms / 3.6e6, big: (w) => [(w.ms / 3.6e6).toFixed(1), "小时"], s: (w) => `最长一轮 ${Math.round(w.lg / 6e4)} 分钟` },
    { l: "Git 提交", f: (w) => w.commits, big: (w) => [fmtN(w.commits), "次"], s: (w) => `<em class="add">+${wan(w.add)}</em> <em class="del">-${wan(w.del)}</em> 行` },
  ];
  const SPAN = 8;
  const DAYF = [(x) => x.tot, (x) => x.msg, (x) => x.ms / 3.6e6, (x) => x.commits.length];
  function upto(w, n, f) { return w.days.slice(0, n).reduce((a, x) => a + f(x), 0); }

  function sparkSvg(win, curW, k, ki) {
    const W = 176, H = 28, padX = 4, padY = 4;
    const vals = win.map(k.f), mx = Math.max(...vals, 1), mn = Math.min(...vals, 0), span = (mx - mn) || 1;
    const pts = win.map((x, i) => ({
      x: padX + (win.length > 1 ? (i / (win.length - 1)) * (W - padX * 2) : (W - padX * 2) / 2),
      y: padY + (1 - (vals[i] - mn) / span) * (H - padY * 2),
      w: x, on: x === curW
    }));
    const dL = smoothPath(pts);
    const dA = `${dL} L ${pts[pts.length - 1].x.toFixed(1)} ${H} L ${pts[0].x.toFixed(1)} ${H} Z`;
    const gid = `sp-${ki}-${++gradSeq}`;
    return `<svg viewBox="0 0 ${W} ${H}" preserveAspectRatio="none"><defs><linearGradient id="${gid}" x1="0" y1="0" x2="0" y2="1"><stop offset="0%" stop-color="var(--area-top)"/><stop offset="100%" stop-color="var(--area-bot)"/></linearGradient></defs><path d="${dA}" fill="url(#${gid})"/><path d="${dL}" fill="none" stroke="var(--line-cur)" stroke-width="1.6"/>${pts.map((p) => `<g class="sp-hit" data-i="${p.w.wi}" data-tip="${esc(wname(p.w))} · ${esc(k.big(p.w).join(" "))}"><circle cx="${p.x.toFixed(1)}" cy="${p.y.toFixed(1)}" r="7" fill="transparent"/>${p.on ? `<circle cx="${p.x.toFixed(1)}" cy="${p.y.toFixed(1)}" r="3.4" fill="var(--bg-card)" stroke="var(--line-cur)" stroke-width="2"/>` : ""}</g>`).join("")}</svg>`;
  }

  function hero() {
    const w = weeks[cur], isNow = cur === weeks.length - 1, prev = weeks.slice(Math.max(0, cur - 4), cur);
    $("wkName").innerHTML = wname(w) + (isNow ? `<span class="now">本周</span>` : "");
    $("next").classList.toggle("off", isNow); $("prev").classList.toggle("off", cur === 0);
    const n = isNow ? w.days.filter((x) => !x.fut).length : 7;
    const from = Math.max(0, cur - SPAN + 1), win = weeks.slice(from, from + SPAN);
    $("kpis").innerHTML = KPI.map((k, ki) => {
      const val = k.f(w), avg = prev.reduce((a, x) => a + upto(x, n, DAYF[ki]), 0) / (prev.length || 1), d = avg ? Math.round((val / avg - 1) * 100) : null;
      const [num, unit] = k.big(w);
      return `<div class="card kpi"><div class="l"><span>${k.l}</span>${d === null ? "" : `<span class="dl ${d >= 0 ? "up" : "down"}" data-tip="比前 ${prev.length} 周同期平均">${d >= 0 ? "+" : "-"}${Math.abs(d)}%</span>`}</div>
        <div class="v">${num}${unit ? `<small>${unit}</small>` : ""}</div><div class="s">${k.s(w)}</div>
        <div class="kpi-spark">${sparkSvg(win, w, k, ki)}</div></div>`;
    }).join("");
  }

  // 本周模型分组（超 5 项或 <1% 折叠为「其他」，确保环形图与堆叠柱图整洁）
  function weekModels(w, isTok) {
    const map = isTok ? w.modelToks : w.models;
    const total = isTok ? (w.tot || 1) : (w.usd || 1);
    const sorted = Object.entries(map || {}).filter((x) => x[1] > 0).sort((a, b) => b[1] - a[1]);
    const kept = [], restList = [];
    sorted.forEach((item, i) => {
      if (i < 5 && item[1] / total >= 0.01) kept.push(item);
      else restList.push(item);
    });
    const restSum = restList.reduce((a, x) => a + x[1], 0);
    const merged = restSum > 0 ? [...kept, ["其他", restSum]] : kept;
    return { list: assignModelColors(merged), keptNames: new Set(kept.map((x) => x[0])), total };
  }

  // 2. 每日趋势卡（默认面积曲线 + 上周灰色虚线对照 + 竖向准星；可切堆叠柱图与美元/Token）
  function trend() {
    const curW = weeks[cur], prevW = cur > 0 ? weeks[cur - 1] : null;
    const effectiveTok = metric === "tok" || (!curW.usd && curW.tot > 0);
    const fmtVal = effectiveTok ? fmtM : fmtU;
    const dayVal = (d) => effectiveTok ? d.tot : d.usd;
    const activeDays = curW.days.filter((d) => !d.fut), nDone = activeDays.length;
    const curSum = activeDays.reduce((a, d) => a + dayVal(d), 0);
    const prevSame = prevW ? prevW.days.slice(0, nDone).reduce((a, d) => a + dayVal(d), 0) : 0;
    const pctVsPrev = prevSame ? Math.round((curSum / prevSame - 1) * 100) : null;

    const { list: order, keptNames } = weekModels(curW, effectiveTok);
    const maxVal = Math.max(...curW.days.map(dayVal), ...(prevW ? prevW.days.map(dayVal) : []), 1);
    const stepBase = effectiveTok ? (maxVal >= 2e8 ? 1e8 : maxVal >= 2e7 ? 1e7 : 1e6) : (maxVal >= 200 ? 100 : maxVal >= 40 ? 20 : 5);
    const yMax = Math.max(stepBase, Math.ceil((maxVal * 1.16) / stepBase) * stepBase);
    const yTicks = [0, 0.5, 1].map((r) => yMax * r);

    const W = 456, H = 180, padL = 42, padR = 14, padT = 14, padB = 26, plotW = W - padL - padR, plotH = H - padT - padB, slotW = plotW / 7;
    const toY = (v) => padT + plotH - (v / yMax) * plotH;

    let svg = `<svg viewBox="0 0 ${W} ${H}">`;
    yTicks.forEach((yv) => {
      const y = toY(yv);
      const lbl = yv === 0 ? "0" : effectiveTok ? fmtM(yv).replace(/\.0M$/, "M") : fmtU(yv);
      svg += `<line x1="${padL}" y1="${y.toFixed(1)}" x2="${W - padR}" y2="${y.toFixed(1)}" stroke="var(--grid-line)" stroke-width="1"/>`;
      svg += `<text x="${padL - 8}" y="${(y + 3.5).toFixed(1)}" text-anchor="end" font-size="10.5" fill="var(--fg-faint)">${lbl}</text>`;
    });

    if (chartType === "area") {
      if (prevW) {
        const pPts = prevW.days.map((d, i) => ({ x: padL + (i + 0.5) * slotW, y: toY(dayVal(d)) }));
        svg += `<path d="${smoothPath(pPts)}" fill="none" stroke="var(--line-prev)" stroke-width="1.5" stroke-dasharray="4 4"/>`;
      }
      const cPts = activeDays.map((d, i) => ({ x: padL + (i + 0.5) * slotW, y: toY(dayVal(d)), d }));
      if (cPts.length) {
        const gid = `ta-${++gradSeq}`, dL = smoothPath(cPts), bY = toY(0).toFixed(1);
        svg += `<defs><linearGradient id="${gid}" x1="0" y1="0" x2="0" y2="1"><stop offset="0%" stop-color="var(--area-top)"/><stop offset="100%" stop-color="var(--area-bot)"/></linearGradient></defs>`;
        if (cPts.length >= 2) svg += `<path d="${dL} L ${cPts[cPts.length - 1].x.toFixed(1)} ${bY} L ${cPts[0].x.toFixed(1)} ${bY} Z" fill="url(#${gid})"/>`;
        if (cPts.length >= 2) svg += `<path d="${dL}" fill="none" stroke="var(--line-cur)" stroke-width="2"/>`;
        cPts.forEach((p) => {
          const isT = +p.d.date === +TODAY;
          svg += `<circle cx="${p.x.toFixed(1)}" cy="${p.y.toFixed(1)}" r="${isT ? 4 : 2.7}" fill="var(--bg-card)" stroke="var(--line-cur)" stroke-width="${isT ? 2.1 : 1.6}"/>`;
        });
      }
      svg += `<line class="crosshair-line" id="ch-line" x1="0" y1="${padT}" x2="0" y2="${toY(0).toFixed(1)}"/>`;
      svg += `<circle class="crosshair-dot" id="ch-dot-prev" cx="0" cy="0" r="3" fill="var(--bg-card)" stroke="var(--line-prev)" stroke-width="1.8"/>`;
      svg += `<circle class="crosshair-dot" id="ch-dot-cur" cx="0" cy="0" r="4.8" fill="var(--line-cur)" stroke="var(--bg-card)" stroke-width="2"/>`;
    } else {
      const barW = 24;
      curW.days.forEach((d, i) => {
        if (d.fut) return;
        const cx = padL + (i + 0.5) * slotW, x = cx - barW / 2;
        const rawMap = effectiveTok ? d.modelToks : d.models;
        const bucket = {};
        for (const [m, v] of Object.entries(rawMap || {})) {
          if (!(v > 0)) continue;
          const k = keptNames.has(m) ? m : "其他";
          bucket[k] = (bucket[k] || 0) + v;
        }
        const segs = order.map((o) => [o, bucket[o.name] || 0]).filter((s) => s[1] > 0);
        let yCur = toY(0);
        segs.forEach(([o, v], si) => {
          const h = Math.max(2.5, (v / yMax) * plotH), yTop = yCur - h, gap = si > 0 ? 1.8 : 0, drawH = Math.max(1.8, h - gap), rx = si === segs.length - 1 ? 4 : 1.5;
          svg += `<rect x="${x.toFixed(1)}" y="${yTop.toFixed(1)}" width="${barW}" height="${drawH.toFixed(1)}" rx="${rx}" fill="var(${o.cVar})"/>`;
          yCur = yTop;
        });
        const tot = dayVal(d);
        if (tot > 0) svg += `<text x="${cx.toFixed(1)}" y="${(yCur - 5).toFixed(1)}" text-anchor="middle" font-size="10" font-weight="500" fill="var(--fg-muted)">${effectiveTok ? fmtM(tot).replace(/\.0M$/, "M") : fmtU(tot)}</text>`;
      });
    }

    curW.days.forEach((d, i) => {
      const cx = padL + (i + 0.5) * slotW, isT = +d.date === +TODAY;
      svg += `<text x="${cx.toFixed(1)}" y="${H - 6}" text-anchor="middle" font-size="11" font-weight="${isT ? "600" : "400"}" fill="${isT ? "var(--accent-text)" : "var(--fg-faint)"}">${isT ? "今天" : `周${WD[d.date.getDay()]}`}</text>`;
      const pd = prevW ? prevW.days[i] : null, cv = dayVal(d), pv = pd ? dayVal(pd) : 0;
      const mMap = effectiveTok ? d.modelToks : d.models;
      const topM = Object.entries(mMap || {}).filter((x) => x[1] > 0).sort((a, b) => b[1] - a[1]).slice(0, 3);
      const tip = [
        `${md(d.date)} · 周${WD[d.date.getDay()]}${d.fut ? "（未到）" : ""}`,
        d.fut ? (pv ? `上周同日：${fmtVal(pv)}` : "尚未发生") : `当日：${cv ? fmtVal(cv) : "无会话"}${pv ? `（上周同日 ${fmtVal(pv)}）` : ""}`,
        ...topM.map(([n, v]) => `· ${n}：${fmtVal(v)}`)
      ].join("\n");
      svg += `<rect class="hit-col" data-t="${d.fut ? "" : +d.date}" data-cx="${cx.toFixed(1)}" data-cy="${d.fut ? "" : toY(cv).toFixed(1)}" data-py="${pd ? toY(pv).toFixed(1) : ""}" data-cv="${d.fut ? "" : fmtVal(cv)}" data-date="${md(d.date)} 周${WD[d.date.getDay()]}" data-tip="${esc(tip)}" x="${(padL + i * slotW).toFixed(1)}" y="${padT}" width="${slotW.toFixed(1)}" height="${plotH}" fill="transparent"/>`;
    });
    svg += `</svg>`;

    const foot = chartType === "area"
      ? `<div class="trend-leg"><span class="tl-item"><i class="tl-line" style="background:var(--line-cur)"></i>${cur === weeks.length - 1 ? "本周" : "所选周"}</span>${prevW ? `<span class="tl-item"><i class="tl-line dashed"></i>上一周对照</span>` : ""}</div><span>点击任意日定位下方明细</span>`
      : `<div class="trend-leg">${order.map((o) => `<span class="tl-item"><i class="tl-dot" style="background:var(${o.cVar})"></i>${esc(o.name)}</span>`).join("")}</div>`;

    $("trend").innerHTML = `<h2><span>每日趋势</span><div class="tools"><span class="seg sm" id="ct-tog"><b data-c="area"${chartType === "area" ? ' class="on"' : ""}>曲线</b><b data-c="bar"${chartType === "bar" ? ' class="on"' : ""}>堆叠</b></span><span class="seg sm" id="m-tog-1"><b data-m="usd"${!effectiveTok ? ' class="on"' : ""}>美元</b><b data-m="tok"${effectiveTok ? ' class="on"' : ""}>Token</b></span></div></h2>
      <div class="trend-summary"><span class="ts-big" id="ts-big">${curSum ? fmtVal(curSum) : "0"}</span><span class="ts-sub" id="ts-sub">${cur === weeks.length - 1 ? `本周已累计 ${nDone} 天` : wname(curW)}</span>${pctVsPrev === null ? "" : `<span class="ts-delta${pctVsPrev < 0 ? " down" : ""}" id="ts-delta">${pctVsPrev >= 0 ? "+" : ""}${pctVsPrev}% 较上周同期</span>`}</div>
      <div class="trend-chart-wrap">${svg}</div><div class="trend-foot">${foot}</div>`;

    const chL = $("ch-line"), dC = $("ch-dot-cur"), dP = $("ch-dot-prev"), tB = $("ts-big"), tS = $("ts-sub"), tD = $("ts-delta");
    const oB = tB.textContent, oS = tS.textContent;
    $("trend").querySelectorAll(".hit-col").forEach((col) => {
      col.onmouseenter = () => {
        if (chL) { chL.setAttribute("x1", col.dataset.cx); chL.setAttribute("x2", col.dataset.cx); chL.style.opacity = "1"; }
        if (dC && col.dataset.cy) { dC.setAttribute("cx", col.dataset.cx); dC.setAttribute("cy", col.dataset.cy); dC.style.opacity = "1"; }
        if (dP && col.dataset.py) { dP.setAttribute("cx", col.dataset.cx); dP.setAttribute("cy", col.dataset.py); dP.style.opacity = "1"; }
        if (col.dataset.cv) { tB.textContent = col.dataset.cv; tS.textContent = col.dataset.date; if (tD) tD.style.visibility = "hidden"; }
      };
      col.onmouseleave = () => {
        if (chL) chL.style.opacity = "0"; if (dC) dC.style.opacity = "0"; if (dP) dP.style.opacity = "0";
        tB.textContent = oB; tS.textContent = oS; if (tD) tD.style.visibility = "";
      };
    });
  }

  // 3. 模型分布卡（10px 纤细环形图 + Lane 官方供应商品牌图标排行，双向悬停联动）
  function donut() {
    const w = weeks[cur];
    const effectiveTok = metric === "tok" || (!w.usd && w.tot > 0);
    const fmtVal = effectiveTok ? fmtM : fmtU;
    if (!w.usd && !w.tot) {
      $("donut").innerHTML = `<h2>模型分布</h2><div class="empty">这周没有会话</div>`;
      return;
    }
    const { list, total } = weekModels(w, effectiveTok);
    const unpriced = !effectiveTok ? Object.entries(w.modelToks || {}).filter(([n, tk]) => tk > 0 && !(w.models[n] > 0)).sort((a, b) => b[1] - a[1]) : [];
    const items = list.map((o) => ({ ...o, pct: o.val / total < 0.01 ? "<1%" : Math.round((o.val / total) * 100) + "%", pctNum: (o.val / total) * 100 }));
    const R = 51, C = 2 * Math.PI * R, gap = items.length > 1 ? 2.8 : 0;
    let offset = 0;
    const arcs = items.map((item, idx) => {
      const len = (item.val / total) * C, dash = Math.max(2, len - gap);
      const html = `<circle class="donut-seg" data-idx="${idx}" cx="63" cy="63" r="${R}" stroke="var(${item.cVar})" stroke-width="10" stroke-dasharray="${dash.toFixed(2)} ${(C - dash).toFixed(2)}" stroke-dashoffset="${(-offset).toFixed(2)}"/>`;
      offset += len; return html;
    }).join("");
    const dVal = effectiveTok ? fmtM(w.tot) : fmtU(w.usd);
    const modelCnt = Object.keys(effectiveTok ? w.modelToks : w.models).filter((k) => (effectiveTok ? w.modelToks[k] : w.models[k]) > 0).length;
    const dLbl = `${modelCnt} 个模型`;

    $("donut").innerHTML = `<h2><span>模型分布</span><div class="tools"><span class="seg sm" id="m-tog-2"><b data-m="usd"${!effectiveTok ? ' class="on"' : ""}>折合美元</b><b data-m="tok"${effectiveTok ? ' class="on"' : ""}>Token</b></span></div></h2>
      <div class="donut-body">
        <div class="donut-wrap"><svg viewBox="0 0 126 126"><circle cx="63" cy="63" r="${R}" fill="none" stroke="var(--bg-subtle)" stroke-width="10"/>${arcs}</svg><div class="donut-center"><span class="dc-val" id="dc-val">${dVal}</span><span class="dc-lbl" id="dc-lbl">${dLbl}</span></div></div>
        <div class="model-list">${items.map((item, idx) => `<div class="m-row" data-idx="${idx}" data-val="${esc(fmtVal(item.val))}" data-lbl="${esc(item.name)} · ${item.pct}"><div class="m-row-top">${vendorIcon(item.vendor)}<span class="mn" title="${esc(item.name)}">${esc(item.name)}</span><span class="mv">${fmtVal(item.val)}</span><span class="mp">${item.pct}</span></div><div class="m-bar-track"><div class="m-bar-fill" style="width:${Math.max(4, Math.min(100, item.pctNum)).toFixed(1)}%;background:var(${item.cVar})"></div></div></div>`).join("")}</div>
      </div>${unpriced.length ? `<div class="unpriced-note">另有暂无单价模型（切换 Token 查看）：${unpriced.map(([n, tk]) => `${esc(n)} ${fmtM(tk)}`).join("、")}</div>` : ""}`;

    const segs = $("donut").querySelectorAll(".donut-seg"), rows = $("donut").querySelectorAll(".m-row"), dcV = $("dc-val"), dcL = $("dc-lbl");
    const focus = (idx) => {
      if (idx === null) { segs.forEach((s) => { s.style.opacity = ""; s.setAttribute("stroke-width", "10"); }); rows.forEach((r) => r.classList.remove("hi", "dim")); dcV.textContent = dVal; dcL.textContent = dLbl; return; }
      segs.forEach((s, i) => { s.style.opacity = i === idx ? "1" : "0.24"; s.setAttribute("stroke-width", i === idx ? "13" : "9"); });
      rows.forEach((r, i) => { r.classList.toggle("hi", i === idx); r.classList.toggle("dim", i !== idx); });
      const r = rows[idx]; if (r) { dcV.textContent = r.dataset.val; dcL.textContent = r.dataset.lbl; }
    };
    segs.forEach((s) => { s.onmouseenter = () => focus(+s.dataset.idx); s.onmouseleave = () => focus(null); });
    rows.forEach((r) => { r.onmouseenter = () => focus(+r.dataset.idx); r.onmouseleave = () => focus(null); });
  }

  // 4. 活跃日历（近 6 个月、31 列、清透强调绿 4 档 + 选中周框 + 今日标识）
  function levels(vals) {
    const v = vals.filter(Boolean).sort((a, b) => a - b), q = (p) => v[Math.floor(v.length * p)];
    return (t) => !t ? 0 : t < q(.25) ? 1 : t < q(.5) ? 2 : t < q(.75) ? 3 : 4;
  }

  function cal() {
    const all = weeks.flatMap((w) => w.days).filter((x) => !x.fut), first = all.find((x) => x.tot) || all.find((x) => x.msg);
    if (!first) { $("cal").innerHTML = `<h2>活跃日历</h2><div class="empty">还没有会话</div>`; return; }
    const days = all.filter((x) => x.date >= first.date), lv = levels(days.map((x) => x.tot)), wk = weeks[cur].days;
    const months = [...new Set(days.map((x) => x.date.getFullYear() * 12 + x.date.getMonth()))].slice(-6);
    let h = `<h2>活跃日历<span class="leg">少<i class="q0"></i><i class="q1"></i><i class="q2"></i><i class="q3"></i><i class="q4"></i>多</span></h2><div class="calwrap"><div class="mcal"><div class="mr hd"><span></span>${[...Array(31)].map((_, d) => `<b>${[1, 5, 10, 15, 20, 25, 31].includes(d + 1) ? d + 1 : ""}</b>`).join("")}</div>`;
    months.forEach((ym) => {
      const y = Math.floor(ym / 12), m = ym % 12, nd = new Date(y, m + 1, 0).getDate();
      h += `<div class="mr"><span>${m + 1}月</span>` + [...Array(31)].map((_, d) => {
        if (d >= nd) return `<i class="c no"></i>`;
        const x = days.find((z) => z.date.getFullYear() === y && z.date.getMonth() === m && z.date.getDate() === d + 1);
        if (!x) return `<i class="c ${new Date(y, m, d + 1) > TODAY ? "no" : "l0"}"></i>`;
        const tip = `${md(x.date)}（周${WD[x.date.getDay()]}）\n${x.tot ? `${fmtM(x.tot)}${x.usd ? ` · 折合 ${fmtU(x.usd)}` : ""} · ${x.sess.length} 个会话` : "没有会话"}`;
        return `<i class="c l${lv(x.tot)}${+x.date === +TODAY ? " today" : ""}" data-t="${+x.date}" data-tip="${esc(tip)}"></i>`;
      }).join("") + (() => {
        const ds = wk.filter((x) => x.date.getFullYear() === y && x.date.getMonth() === m).map((x) => x.date.getDate() - 1);
        return ds.length ? `<span class="wkbox" style="--a:${Math.min(...ds)};--n:${Math.max(...ds) - Math.min(...ds) + 1}"></span>` : "";
      })() + `</div>`;
    });
    $("cal").innerHTML = h + `</div></div>`;
  }

  // 5. 应用与缓存卡（官方应用 logo 排行 + 缓存占比与按用途构成）
  function sideViz() {
    const w = weeks[cur];
    const effectiveTok = metric === "tok" || (!w.usd && w.tot > 0);
    const fmtVal = effectiveTok ? fmtM : fmtU;
    if (!w.usd && !w.tot) {
      $("sideviz").innerHTML = `<h2>应用与缓存</h2><div class="empty">这周没有会话</div>`;
      return;
    }
    const appMap = effectiveTok ? w.apps : w.appUsd;
    const appEntries = appOrder().map((id) => ({ id, title: appName(id), val: appMap[id] || 0 })).filter((x) => x.val > 0).sort((a, b) => b.val - a.val);
    const appTot = appEntries.reduce((a, x) => a + x.val, 0) || 1;
    const showApps = !appF && appEntries.length >= 2;

    const pDefs = [["读缓存", "--part-cr", w.parts[2]], ["写缓存", "--part-cw", w.parts[3]], ["输出", "--part-out", w.parts[1]], ["输入", "--part-in", w.parts[0]]].filter((x) => x[2] > 0).sort((a, b) => b[2] - a[2]);
    const pTot = w.parts.reduce((a, b) => a + b, 0) || 1;
    const cachePct = Math.round(((w.parts[2] + w.parts[3]) / pTot) * 100);

    let html = `<h2><span>${showApps ? "应用与缓存" : "缓存与用途"}</span><span class="note">${effectiveTok ? "按 Token" : "按折合美元"}</span></h2>`;
    if (showApps) {
      html += `<div class="sub-h"><span>按工具应用</span><span style="color:var(--fg-faint);font-weight:400">${appEntries.length} 个来源</span></div>
        <div class="app-bars">${appEntries.map((a) => {
          const pctNum = (a.val / appTot) * 100, pct = pctNum < 1 ? "<1%" : Math.round(pctNum) + "%";
          return `<div class="app-bar-row" data-tip="${esc(a.title)}：${fmtVal(a.val)}（${pct}）"><div class="app-bar-top"><img class="al" src="app-${esc(a.id)}.svg" alt=""><span class="an">${esc(a.title)}</span><span class="av">${fmtVal(a.val)}</span><span class="ap">${pct}</span></div><div class="app-track"><div class="app-fill" style="width:${Math.max(4, pctNum).toFixed(1)}%;background:var(--app-${esc(a.id)})"></div></div></div>`;
        }).join("")}</div>`;
    }
    if (w.usd && pDefs.length) {
      html += `<div class="cache-sec${showApps ? "" : " solo"}"><div class="sub-h"><span>缓存与用途构成</span><span class="cache-pill">缓存占 ${cachePct}%</span></div>
        <div class="cap-bar">${pDefs.map(([n, c, v]) => `<i style="flex:${v};background:var(${c})" data-tip="${esc(n)}：${fmtU(v)}（${Math.round(v / pTot * 100)}%）"></i>`).join("")}</div>
        <div class="cap-grid">${pDefs.map(([n, c, v]) => `<div class="cap-item"><i style="background:var(${c})"></i><span>${esc(n)}</span><b>${fmtU(v)}</b><em>${v / pTot < 0.01 ? "<1" : Math.round(v / pTot * 100)}%</em></div>`).join("")}</div></div>`;
    } else if (!showApps) {
      html += `<div class="empty">暂无折合美元拆分数据</div>`;
    }
    $("sideviz").innerHTML = html;
  }

  // 6. 本周明细（每日会话表：保留全部现有字段、版本号、Git 提交、已删除与删统计）
  const COLS = `<div class="row cols"><span>会话</span><span>Token</span><span>我的消息</span><span>AI 时长</span><span>时间</span><span>Git 提交</span></div>`;
  let hasMultiApp = false;
  function sessRow(s) {
    const cs = [...s.commits].sort((a, b) => b.time - a.time), vs = [];
    cs.forEach((c) => { if (c.ver && !vs.some((v) => v.ver === c.ver)) vs.push(c); });
    const vers = vs.slice(0, 6).map((c) => `<span class="ver"${s.x ? "" : ` data-sid="${esc(s.id)}" data-at="${c.time}" data-ver="${esc(c.ver)}"`} data-tip="${esc(`${c.ver}  ${hm(c.time)} · +${c.a} -${c.r}\n${c.s}${s.x ? "" : "\n点一下跳到会话里这次提交"}`)}">${IC.tag}${c.ver}</span>`).join("") + (vs.length > 6 ? `<span class="more-ver">等 ${vs.length} 个版本</span>` : "");
    const appLogo = hasMultiApp && !appF && s.app ? `<img class="s-app" src="app-${esc(s.app)}.svg" alt="" data-tip="${esc(appName(s.app))}">` : "";
    return `<div class="row sess${s.x ? " gone" : ""}"${s.x ? "" : ` data-id="${esc(s.id)}"`}>
      <div class="name"><div class="line">${appLogo}<span class="title">${esc(s.t)}</span>${s.x ? `<span class="gone-tag">已删除</span><span class="forget" data-forget="${esc(s.id.replace(/^deleted:/, ""))}" data-tip="备份已删除，统计数据仍计入总览">删除统计</span>` : ""}<span class="path">${esc(s.dir)}</span></div>${vers ? `<div class="vers">${vers}</div>` : ""}</div>
      <span class="num strong"${s.usd ? ` data-tip="折合 ${fmtU(s.usd)}"` : ""}>${fmtM(s.tot)}</span><span class="num">${s.msg} 条</span><span class="num">${s.ms ? dur(s.ms) : ""}</span>
      <span class="num faint">${s.a ? `${hm(s.a)}–${hm(s.b)}` : ""}</span>
      <span class="num">${cs.length && s.x ? `${cs.length} 次` : cs.length ? `<a class="link" data-sid="${esc(s.id)}" data-at="${cs[0].time}" data-tip="跳到会话里最近一次提交">${cs.length} 次</a>` : ""}</span>
    </div>`;
  }

  function week() {
    const w = weeks[cur], el = $("week");
    let h = `<h2 class="sec">本周明细<span class="note">${w.projs.size} 个项目 · ${w.sids.size} 个会话 · ${w.commits} 次提交</span></h2>`;
    if (!w.sids.size) { el.innerHTML = h + `<div class="card"><div class="empty">这周没有会话</div></div>`; return; }
    w.days.slice().reverse().forEach((x) => {
      if (x.fut) return;
      const t = +x.date, isToday = t === +TODAY, all = open.has(t);
      const has = x.tot || x.msg, ms = x.sess.reduce((a, s) => a + (s.ms || 0), 0);
      h += `<section class="card day" data-t="${t}"><div class="day-head"><b class="date" data-t="${t}">${md(x.date)} 周${WD[x.date.getDay()]}</b>${isToday ? `<span class="today">今天</span>` : ""}${has ? "" : `<span class="cnt">没有会话</span>`}</div>`;
      if (x.sess.length) {
        const list = all ? x.sess : x.sess.slice(0, 4), rest = x.sess.length - 4;
        h += `<div class="table">${COLS}${list.map(sessRow).join("")}</div>` + (rest > 0 ? `<div class="toggle" data-t="${t}">${all ? "收起" : `还有 ${rest} 个会话`}${IC.chev}</div>` : "")
          + `<div class="row sum"><div class="name"><b>合计</b><span class="cnt">${x.sess.length} 个会话</span></div><span class="num strong" data-tip="折合 ${fmtU(x.usd)}">${fmtM(x.tot)}</span><span class="num">${x.msg} 条</span><span class="num">${ms ? dur(ms) : ""}</span><span></span><span class="num">${x.commits.length ? `${x.commits.length} 次` : ""}</span></div>`;
      }
      h += `</section>`;
    });
    el.innerHTML = h;
  }

  function showDay(t) {
    const wi = weeks.findIndex((w) => w.days.some((x) => +x.date === t));
    if (wi >= 0) cur = wi;
    open.add(t);
    draw();
    const d = document.querySelector(`.day[data-t="${t}"]`);
    if (d) { d.scrollIntoView({ block: "center", behavior: "smooth" }); d.classList.add("flash"); setTimeout(() => d.classList.remove("flash"), 1200); }
  }

  // 应用元数据与动态色板（由 DATA.apps 下发）
  const DEFAULT_APPS = [
    { id: "claude", title: "Claude Code", icon: "app-claude.svg", colorLight: "#D4896A", colorDark: "#D68B6B" },
    { id: "codex", title: "Codex", icon: "app-codex.svg", colorLight: "#6E8BCC", colorDark: "#7491D2" },
    { id: "antigravity", title: "Antigravity", icon: "app-antigravity.svg", colorLight: "#00898A", colorDark: "#4CCACA" },
  ];
  function appList() { return (DATA && Array.isArray(DATA.apps) && DATA.apps.length) ? DATA.apps : DEFAULT_APPS; }
  function appName(id) { const found = appList().find((x) => x.id === id); return found ? found.title : id; }
  function appOrder() { return appList().map((x) => x.id); }
  function syncAppColors() {
    let tag = document.getElementById("echo-app-colors");
    if (!tag) { tag = document.createElement("style"); tag.id = "echo-app-colors"; document.head.appendChild(tag); }
    const list = appList();
    const light = list.map((a) => `--app-${a.id}: ${a.colorLight};`).join(" ");
    const dark = list.map((a) => `--app-${a.id}: ${a.colorDark};`).join(" ");
    const rules = list.map((a) => `.a-${a.id} { background: var(--app-${a.id}); } .tbar i.a-${a.id} { color: var(--on-dark); }`).join("\n");
    tag.textContent = `:root { ${light} }\n@media (prefers-color-scheme: dark) { :root:not(.light):not([data-theme="light"]) { ${dark} } }\n:root.dark, :root[data-theme="dark"] { ${dark} }\n${rules}`;
  }

  // 备份页（完整保留现有功能，同步干净中性灰阶）
  const fmtB = (n) => { if (!n) return "0"; if (n < 1024) return n + " B"; let v = n; for (const u of ["KB", "MB", "GB", "TB"]) { v /= 1024; if (v < 1000 || u === "TB") return (v < 10 ? v.toFixed(1) : Math.round(v)) + " " + u; } };
  let logAll = false, trendBy = "day", logBy = "day";
  const KIND = [["对话消息", "bk-q4"], ["工具调用", "bk-q3"], ["工具结果", "bk-q2"], ["思考过程", "bk-q1"], ["系统记录", "bk-q0"], ["图片和文件", "mute"]];

  function backup() {
    syncAppColors();
    const b = DATA && DATA.backup, el = $("backup");
    if (!(b && b.apps && b.apps.length)) { el.innerHTML = `<div class="card"><div class="empty">还没有备份过</div></div>`; return; }
    const dayOf = (iso) => { const d = new Date(iso); return new Date(d.getFullYear(), d.getMonth(), d.getDate()); };
    const when = b.last ? `上次备份 ${+dayOf(b.last) === +TODAY ? "今天" : md(dayOf(b.last))} ${hm(+new Date(b.last))}` : "还没有备份过";
    const log = b.log || [], sum = (f) => log.reduce((a, x) => a + (x[f] || 0), 0);
    const APPS = appOrder();
    const apps = b.apps.slice().sort((x, y) => {
      const ix = APPS.indexOf(x.app), iy = APPS.indexOf(y.app);
      return (ix < 0 ? 999 : ix) - (iy < 0 ? 999 : iy);
    });
    const src = apps.reduce((a, x) => a + x.src, 0), bak = apps.reduce((a, x) => a + x.bak, 0), saved = Math.max(0, src - bak);
    const sessions = apps.reduce((a, x) => a + x.sessions, 0), gone = apps.reduce((a, x) => a + (x.gone || 0), 0);
    const pctSaved = src ? Math.round(saved / src * 100) : 0;
    const name = appName;
    const card = (l, v, s, cls = "") => `<div class="card kpi bks${cls}"><div class="l">${l}</div><div class="v">${v}</div><div class="s">${s}</div></div>`;
    const split = `<div class="thin">${apps.map((x) => `<i class="a-${x.app}" style="flex:${x.sessions}" data-tip="${name(x.app)} ${fmtN(x.sessions)} 个会话"></i>`).join("")}</div>`
      + `<div class="mini">${apps.map((x) => `<span><i class="a-${x.app}"></i>${name(x.app)} ${fmtN(x.sessions)}</span>`).join("")}</div>`;
    let h = `<div class="kpis bkstats">`
      + card("已备份", `${fmtN(sessions)}<small>个会话</small>`, split)
      + card("已备份容量", fmtB(bak), `原会话 ${fmtB(src)}${gone ? `<br>${fmtN(gone)} 个会话的原文件已清理，仅保留备份` : ""}`)
      + card("累计节省", fmtB(saved), `较原会话减少 ${pctSaved}%`, " win")
      + card("自动清理", `${fmtN(sum("autoDel"))}<small>个会话</small>`, `释放 ${fmtB(sum("autoDelBytes"))}${sum("cleanFreed") ? `<br>清理备份释放 ${fmtB(sum("cleanFreed"))}` : ""}`)
      + `</div>`;

    const top = Math.max(...apps.map((x) => x.src), 1);
    h += `<section class="card"><h2>空间节省<span class="note">${when}</span></h2>` + apps.map((x) => {
      const pct = x.src ? Math.max(0, Math.round((1 - x.bak / x.src) * 100)) : 0;
      return `<div class="bk"><div class="bk-head"><img src="app-${x.app}.svg" alt=""><span>${name(x.app)}</span><span class="cnt">${fmtN(x.sessions)} 个会话</span>
        <span class="sz">${fmtB(x.src)} → <b>${fmtB(x.bak)}</b></span><em>节省 ${fmtB(Math.max(0, x.src - x.bak))} · ${pct}%</em></div>
        <div class="sbar" data-tip="${name(x.app)}：原会话 ${fmtB(x.src)}，备份 ${fmtB(x.bak)}"><i class="src" style="width:${x.src / top * 100}%"></i><i class="bak" style="width:${x.bak / top * 100}%"></i></div></div>`;
    }).join("") + `<div class="legend"><span><i class="mute2"></i>原会话</span><span><i class="bright"></i>备份</span></div></section>`;

    const kinds = (b.kinds || []).filter((k) => k.b > 0), kt = kinds.reduce((a, k) => a + k.b, 0);
    const seg = (parts, total) => `<div class="tbar">${parts.map((p) => { const r = p.v / total * 100; return `<i class="${p.c}" style="flex:${p.v}" data-tip="${p.n} ${fmtB(p.v)}（${r < 1 ? "<1" : Math.round(r)}%）">${r >= 8 ? Math.round(r) + "%" : ""}</i>`; }).join("")}</div>`
      + `<div class="legend grid">${parts.map((p) => `<span><i class="${p.c}"></i>${p.n}<b>${fmtB(p.v)}</b></span>`).join("")}</div>`;
    h += `<section class="card"><h2>备份容量分析<span class="note">共 ${fmtB(bak)}</span></h2>`
      + (kt ? `<div class="use-name">按类型</div>` + seg(kinds.map((k) => ({ n: k.k, v: k.b, c: (KIND.find((x) => x[0] === k.k) || [0, "mute"])[1] })), kt) : "")
      + `<div class="use-name gap">按应用</div>` + seg(apps.filter((x) => x.bak).map((x) => ({ n: name(x.app), v: x.bak, c: "a-" + x.app })), bak || 1)
      + `</section>`;

    const tog = (id, curV) => `<span class="seg sm" data-tog="${id}"><b data-v="day"${curV === "day" ? ' class="on"' : ""}>按天</b><b data-v="month"${curV === "month" ? ' class="on"' : ""}>按月</b></span>`;
    const monthKey = (k) => k.slice(0, 7);
    const thisMonth = monthKey(key(TODAY));
    const buckets = trendBy === "day"
      ? [...Array(30)].map((_, i) => { const d = addDays(TODAY, i - 29); return { k: key(d), label: md(d) }; })
      : [...Array(12)].map((_, i) => { const d = new Date(TODAY.getFullYear(), TODAY.getMonth() - 11 + i, 1); const mk = key(d).slice(0, 7); return { k: mk, label: `${d.getFullYear() === TODAY.getFullYear() ? "" : d.getFullYear() + "年"}${d.getMonth() + 1}月` }; });
    const idx = new Map(buckets.map((x, i) => [x.k, i])), vals = buckets.map(() => ({}));
    for (const s of DATA.sessions || []) {
      if (!s.z) continue;
      const ds = Object.entries(s.days || {}), m = ds.reduce((x, [, v]) => x + (v.m || 0), 0) || ds.length, a = s.a || "claude";
      for (const [k, v] of ds) { const i = idx.get(trendBy === "day" ? k : monthKey(k)); if (i !== undefined) vals[i][a] = (vals[i][a] || 0) + s.z * ((v.m || (m === ds.length ? 1 : 0)) / m); }
    }
    const tot = (d) => APPS.reduce((x, a) => x + (d[a] || 0), 0), mx = Math.max(...vals.map(tot), 1), allT = vals.reduce((x, d) => x + tot(d), 0);
    const used = APPS.filter((a) => vals.some((d) => d[a]));
    const short = (n) => n >= 1073741824 ? (n / 1073741824).toFixed(1) + "G" : n >= 1048576 ? Math.round(n / 1048576) + "M" : n >= 1024 ? Math.round(n / 1024) + "K" : "";
    const tnote = trendBy === "day" ? `近 30 天新增 ${fmtB(allT)}，日均 ${fmtB(allT / 30)}` : `近 12 个月新增 ${fmtB(allT)}，月均 ${fmtB(allT / 12)}`;
    h += `<section class="card"><h2>备份趋势<span class="note">${tnote}</span>${tog("trend", trendBy)}</h2><div class="wkcols${trendBy === "month" ? " months" : ""}">`
      + vals.map((d, i) => { const t = tot(d);
        const tip = `${buckets[i].label}：` + (t ? used.filter((a) => d[a]).map((a) => `${name(a)} ${fmtB(d[a])}`).join("，") : "无新增备份");
        return `<span class="wc" data-tip="${tip}"><span class="st" style="height:${t / mx * 100}%">${t ? `<b>${short(t)}</b>` : ""}${used.slice().reverse().map((a) => d[a] ? `<i class="a-${a}" style="flex:${d[a]}"></i>` : "").join("")}</span></span>`; }).join("")
      + `</div>` + (trendBy === "day"
        ? `<div class="axis30"><span>${buckets[0].label}</span><span>${buckets[15].label}</span><span>今天</span></div>`
        : `<div class="axis12">${buckets.map((x) => `<span>${x.k === thisMonth ? "本月" : x.label}</span>`).join("")}</div>`)
      + (used.length > 1 ? `<div class="legend">${used.map((a) => `<span><i class="a-${a}"></i>${name(a)}</span>`).join("")}</div>` : "") + `</section>`;

    const groupKey = (x) => logBy === "day" ? +dayOf(x.t) : monthKey(key(dayOf(x.t)));
    const byG = new Map();
    for (const x of log) { const k = groupKey(x); byG.set(k, [...(byG.get(k) || []), x]); }
    const groups = [...byG.entries()].sort((a, b2) => (a[0] < b2[0] ? 1 : -1));
    if (groups.length) {
      const list = logAll ? groups : groups.slice(0, 7), unit = logBy === "day" ? "天" : "个月";
      const glabel = (k) => logBy === "day" ? (k === +TODAY ? "今天" : md(new Date(k))) : (k === thisMonth ? "本月" : `${k.slice(0, 4) === String(TODAY.getFullYear()) ? "" : k.slice(0, 4) + "年"}${+k.slice(5)}月`);
      h += `<section class="card bklog"><h2>备份日志<span class="note">共 ${groups.length} ${unit}、${new Set(log.map((x) => x.t)).size} 次</span>${tog("log", logBy)}</h2><div class="row bkrow cols"><span>${logBy === "day" ? "日期" : "月份"}</span><span>次数</span><span>写入</span><span>原 → 备份</span><span>清理释放</span><span>自动清理</span><span>结果</span></div>`
        + list.map(([k, xs]) => {
          const s2 = (f) => xs.reduce((a, x) => a + (x[f] || 0), 0), runs = new Set(xs.map((x) => x.t)).size, failed = s2("failed"), err = (xs.find((x) => x.error) || {}).error;
          const tip = [...new Set(xs.filter((x) => x.app).map((x) => appName(x.app)))].join("、") + (s2("autoDel") ? `；自动清理 ${s2("autoDel")} 个会话，释放 ${fmtB(s2("autoDelBytes"))}` : "") + (s2("cleanFreed") ? `；清理备份释放 ${fmtB(s2("cleanFreed"))}` : "");
          return `<div class="row bkrow"><span class="d" data-tip="${esc(tip)}">${glabel(k)}</span><span class="num">${runs} 次</span>
            <span class="num">${fmtN(s2("written"))} 个文件</span><span class="num">${s2("written") ? `${fmtB(s2("in"))} → ${fmtB(s2("out"))}` : ""}</span>
            <span class="num">${s2("cleanFreed") ? fmtB(s2("cleanFreed")) : ""}</span><span class="num">${s2("autoDel") ? `${s2("autoDel")} 个，${fmtB(s2("autoDelBytes"))}` : ""}</span>
            <span class="num ${failed || err ? "warn" : "ok"}"${err ? ` data-tip="${esc(err)}"` : ""}>${err ? "备份失败" : failed ? `${failed} 个文件备份失败` : "成功"}</span></div>`;
        }).join("")
        + (groups.length > 7 ? `<div class="toggle" id="bkmore">${logAll ? "收起" : `再显示 ${groups.length - 7} ${unit}`}</div>` : "") + `</section>`;
    }
    el.innerHTML = h;
    const more = $("bkmore");
    if (more) more.onclick = () => { logAll = !logAll; backup(); };
    el.querySelectorAll("[data-tog]").forEach((t) => t.onclick = (e) => {
      const b = e.target.closest("b"); if (!b) return;
      if (t.dataset.tog === "trend") trendBy = b.dataset.v; else { logBy = b.dataset.v; logAll = false; }
      backup();
    });
  }

  function draw() {
    const none = !weeks.length;
    $("blank").hidden = !none;
    document.querySelector(".main").classList.toggle("none", none);
    document.querySelector(".page").hidden = none;
    if (none) { $("blank").innerHTML = Blank.html("empty", "还没有会话", "备份完成后，这里按周显示 Token、消息、AI 时长和 Git 提交"); return; }
    const bk = view === "backup";
    document.querySelector(".main").classList.toggle("bkview", bk);
    document.querySelector(".page:not(.bkpage)").hidden = bk;
    $("backup").hidden = !bk;
    document.querySelectorAll("#view b").forEach((x) => x.classList.toggle("on", x.dataset.v === view));
    appPick();
    if (bk) backup(); else { hero(); trend(); donut(); cal(); sideViz(); week(); }
  }

  const GRID = '<svg viewBox="0 0 24 24"><rect x="4" y="4" width="6.5" height="6.5" rx="1.6"/><rect x="13.5" y="4" width="6.5" height="6.5" rx="1.6"/><rect x="4" y="13.5" width="6.5" height="6.5" rx="1.6"/><rect x="13.5" y="13.5" width="6.5" height="6.5" rx="1.6"/></svg>';
  const appIcon = (a) => a ? `<img class="ai" src="app-${a}.svg" alt="">` : GRID;
  function appPick() {
    syncAppColors();
    const el = $("appf"), apps = appOrder().filter((a) => DATA && DATA.sessions && DATA.sessions.some((s) => (s.a || "claude") === a));
    hasMultiApp = apps.length >= 2;
    el.hidden = view === "backup" || apps.length < 2;
    if (el.hidden) return;
    const CK = '<svg class="ck" viewBox="0 0 24 24"><path d="m5 12.5 4.5 4.5L19 7.5"/></svg>';
    el.innerHTML = `<span class="pb${appF ? " filtered" : ""}" data-tip="${appF ? appName(appF) : "全部应用"}">${appIcon(appF)}<svg class="dn" viewBox="0 0 24 24"><path d="m7 10 5 5 5-5"/></svg></span>`
      + `<div class="pmenu" hidden>${["", ...apps].map((a) => `<div class="mi${a === appF ? " on" : ""}" data-a="${a}"><span class="ic">${appIcon(a)}</span><span class="nm">${a ? appName(a) : "全部"}</span>${a === appF ? CK : ""}</div>`).join("")}</div>`;
  }
  $("appf").onclick = (e) => {
    const menu = $("appf").querySelector(".pmenu"), it = e.target.closest(".mi");
    if (it) { appF = it.dataset.a; menu.hidden = true; build(DATA); draw(); return; }
    if (e.target.closest(".pb")) { menu.hidden = !menu.hidden; e.stopPropagation(); }
  };
  document.addEventListener("click", (e) => { const m = document.querySelector("#appf .pmenu"); if (m && !e.target.closest("#appf")) m.hidden = true; });

  let view = "sess";
  $("view").onclick = (e) => { const b = e.target.closest("b"); if (!b || b.dataset.v === view) return; view = b.dataset.v; draw(); };

  function fake() {
    const today = new Date(), sessions = [];
    const titles = ["整理会话的总览页面", "版本需求和更新说明", "目录树和左栏的样式", "备份和同步"];
    titles.forEach((t, i) => {
      const days = {};
      for (let n = 0; n < 56; n++) {
        if ((n + i) % 3 === 2) continue;
        const v = (3 + ((n * 7 + i * 5) % 11)) * 1e6;
        days[key(addDays(today, -n))] = { m: 20 + n % 30, ms: 3.6e6, lg: 9e5, a: 0, b: 0, k: { "claude-opus-5-5": [0, v / 200, v, v / 40, 0] } };
      }
      sessions.push({ id: "skel" + i, t, p: "项目", d: "项目代码/项目", c: "", days });
    });
    return { today: key(today), sessions, commits: [] };
  }

  async function load(keepWeek) {
    const [d, p] = await Promise.all([fetch("overview.json").then((r) => r.json()), fetch("prices.json").then((r) => r.json())]);
    prices = p.models;
    const skel = !d.sessions;
    const page = document.querySelector(".page");
    page.classList.toggle("ui-skel", skel);
    const was = weeks[cur] && +weeks[cur].start;
    DATA = skel ? null : d;
    build(skel ? fake() : d);
    const i = keepWeek && was ? weeks.findIndex((w) => +w.start === was) : -1;
    cur = i >= 0 ? i : weeks.length - 1;
    draw();
  }
  window.echoReload = () => load(true);

  const post = (m) => window.webkit && window.webkit.messageHandlers.echo.postMessage(m);
  const goWeek = (i) => { cur = i; open.clear(); draw(); };
  document.addEventListener("click", (e) => {
    const f = e.target.closest(".forget");
    if (!f) return;
    e.stopPropagation();
    post({ forget: f.dataset.forget });
  }, true);
  $("prev").onclick = () => { if (cur > 0) goWeek(cur - 1); };
  $("next").onclick = () => { if (cur < weeks.length - 1) goWeek(cur + 1); };
  $("kpis").onclick = (e) => { const b = e.target.closest(".sp-hit[data-i]"); if (b) goWeek(+b.dataset.i); };
  $("trend").onclick = (e) => {
    const c = e.target.closest("#ct-tog b"); if (c) { chartType = c.dataset.c; trend(); return; }
    const m = e.target.closest("#m-tog-1 b"); if (m) { metric = m.dataset.m; trend(); donut(); sideViz(); return; }
    const col = e.target.closest(".hit-col[data-t]"); if (col && col.dataset.t) showDay(+col.dataset.t);
  };
  $("donut").onclick = (e) => {
    const m = e.target.closest("#m-tog-2 b");
    if (m) { metric = m.dataset.m; trend(); donut(); sideViz(); }
  };
  $("cal").onclick = (e) => { const c = e.target.closest(".c[data-t]"); if (c) showDay(+c.dataset.t); };
  $("week").onclick = (e) => {
    const j = e.target.closest("[data-at]");
    if (j) { post({ open: j.dataset.sid, at: +j.dataset.at, ver: j.dataset.ver || "" }); return; }
    const t = e.target.closest(".date[data-t], .toggle[data-t]");
    if (t) { const k = +t.dataset.t; open.has(k) ? open.delete(k) : open.add(k); week(); return; }
    const s = e.target.closest(".sess[data-id]");
    if (s) post({ open: s.dataset.id });
  };
  Tip.init(".name .title, .name .path");
  load(false);
})();
