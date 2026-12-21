// L2 纯逻辑模块：会话要点提取、页内搜索纯文本提取与逐处命中定位（零 DOM 依赖）。

const RECAP_GAP = 2 * 3600e3;
const RECAP_NEAR = 3600e3;

export function firstSentence(s) {
  const clean = String(s || '').replace(/\s+/g, ' ').trim();
  const m = clean.match(/^.+?[。；;!！?？]/);
  return (m ? m[0] : clean).replace(/[。；;]$/, '').slice(0, 80);
}

export function summaryLine(text) {
  let t = String(text || '').replace(/<system-reminder>[\s\S]*?<\/system-reminder>/g, '').replace(/<[^>]+>/g, '');
  const at = t.search(/Summary:/);
  if (at >= 0) t = t.slice(at + 8);
  const clean = x => x.replace(/^[\s#>*\-•\d.、)）]+/, '').replace(/\*\*/g, '').trim();
  const good = x => x.length >= 10 && !/[:：]$/.test(x) && !/This session is being continued|^(Primary Request and Intent|主要需求和意图|Analysis)$/i.test(x);
  return (t.split('\n').map(clean).find(good) || '').slice(0, 80);
}

/** 从 turns 稳定提取要点（含精确 {id, turn} 锚点） */
export function extractKeyPoints(turns) {
  const found = [];
  let lastAsk = '';
  let lastShort = '';
  let lastRecap = null;
  const used = new Set();

  (turns || []).forEach((t, i) => {
    if (t.role === 'recap') { lastRecap = { t, i }; return; }
    if (t.role === 'user' && !/^\//.test(String(t.text || '').trim())) {
      const x = String(t.text || '').replace(/\s+/g, ' ').trim();
      if (x.length >= 10) lastAsk = x;
      else if (!lastAsk) lastShort = x;
    } else if (t.role === 'summary' && (t.trigger === 'manual' || !t.trigger)) {
      const r = lastRecap && t.ts && lastRecap.t.ts && (new Date(t.ts) - new Date(lastRecap.t.ts) <= RECAP_NEAR) ? lastRecap : null;
      if (r) used.add(r.i);
      found.push({
        obj: t,
        turn: i,
        kind: 'compact',
        ts: t.ts,
        label: '手动压缩',
        sub: r ? firstSentence(r.t.text) : lastAsk || lastShort || summaryLine(t.text),
        full: r ? r.t.text : '',
      });
      lastAsk = '';
      lastShort = '';
    } else if (t.role === 'assistant') {
      (t.blocks || []).forEach(b => {
        if (b.commit) {
          const ver = b.ver ? String(b.ver).replace(/^v/i, '') : null;
          const rawLabel = String(b.commit).trim();
          const cleanLabel = ver
            ? rawLabel.replace(new RegExp(`^v?${ver.replace(/\./g, '\\.')}[\\s:：—–-]*`, 'i'), '').trim() || rawLabel
            : rawLabel;
          found.push({ obj: b, turn: i, kind: 'commit', ts: t.ts, label: cleanLabel, ver });
        }
      });
    }
  });

  const recaps = (turns || []).map((t, i) => (t.role === 'recap' ? { t, i } : null)).filter(Boolean);
  recaps.forEach((r, n) => {
    const next = recaps[n + 1];
    const lastOfRun = !next || !r.t.ts || !next.t.ts || (new Date(next.t.ts) - new Date(r.t.ts) > RECAP_GAP);
    if (lastOfRun && !used.has(r.i)) {
      found.push({ obj: r.t, turn: r.i, kind: 'recap', ts: r.t.ts, label: firstSentence(r.t.text), full: r.t.text });
    }
  });

  found.sort((a, b) => a.turn - b.turn);
  const anyVer = found.some(k => k.ver);
  const last = new Map();
  const first = new Map();
  let curVer = null;
  found.forEach((k, i) => {
    if (k.kind !== 'commit') return;
    if (k.ver) { curVer = k.ver; if (!first.has(k.ver)) first.set(k.ver, k.label); }
    if (curVer) last.set(curVer, i);
  });
  const at = new Map([...last].map(([v, i]) => [i, v]));
  const keys = found.filter((k, i) => k.kind !== 'commit' || !anyVer || at.has(i));
  keys.forEach(k => {
    if (k.kind === 'commit' && anyVer) {
      k.ver = at.get(found.indexOf(k));
      k.label = first.get(k.ver);
    }
  });
  keys.forEach((k, n) => {
    k.id = 'k' + n;
    k.obj._kid = k.id;
    delete k.obj;
  });
  return keys;
}

/** 提取某条 turn 的可搜索纯文本（内存索引，不触碰 DOM） */
export function turnSearchText(t) {
  if (!t) return '';
  if (t.role === 'user' || t.role === 'command' || t.role === 'recap' || t.role === 'summary') return String(t.text || '');
  if (t.role === 'assistant') {
    return (t.blocks || [])
      .filter(b => b.kind === 'text' && b.text)
      .map(b => b.text)
      .join('\n');
  }
  return '';
}

/** 在已索引的分段纯文本中按 (part, occ) 列出全部关键词出现位置 */
export function findPartOccurrences(partSearchTexts, query) {
  const lower = String(query || '').trim().toLowerCase();
  if (!lower) return [];
  const out = [];
  for (const item of partSearchTexts || []) {
    if (!item?.text) continue;
    let pos = 0;
    let occ = 0;
    while ((pos = item.text.indexOf(lower, pos)) !== -1) {
      out.push({ part: item.part, occ: occ++, ts: item.ts || 0 });
      pos += lower.length;
    }
  }
  return out;
}
