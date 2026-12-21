// L2 纯逻辑模块：侧栏日期筛选、目录路径规整与多级文件夹目录树构建（零 DOM 依赖，便于独立单测）。

export const DATE_PRESETS = [
  { id: '', label: '全部时间', short: '全部时间' },
  { id: '7d', label: '近 7 天', short: '近 7 天' },
  { id: '30d', label: '近 30 天', short: '近 30 天' },
  { id: '90d', label: '近 90 天', short: '近 90 天' },
];

const SYS_DIR_NAMES = {
  Desktop: '桌面',
  Documents: '文稿',
  Downloads: '下载',
};

export function computeDateRange(preset) {
  if (!preset) return { from: '', until: '' };
  if (preset.startsWith('m')) {
    const m = /^m(\d{4})-(\d{2})$/.exec(preset);
    if (m) {
      const y = Number(m[1]);
      const mon = Number(m[2]);
      const lastDay = new Date(y, mon, 0).getDate();
      return {
        from: `${y}-${String(mon).padStart(2, '0')}-01`,
        until: `${y}-${String(mon).padStart(2, '0')}-${String(lastDay).padStart(2, '0')}`,
      };
    }
  }
  const days = preset === '7d' ? 7 : preset === '30d' ? 30 : preset === '90d' ? 90 : 0;
  if (!days) return { from: '', until: '' };
  const d = new Date(Date.now() - days * 86400e3);
  return {
    from: `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`,
    until: '',
  };
}

export function dateShortLabel(preset) {
  if (!preset) return '全部时间';
  if (preset.startsWith('m')) {
    const m = /^m(\d{4})-(\d{2})$/.exec(preset);
    if (m) return `${Number(m[2])}月`;
  }
  const hit = DATE_PRESETS.find(p => p.id === preset);
  return hit ? hit.short : '全部时间';
}

export function dateFullLabel(preset) {
  if (!preset) return '全部时间';
  if (preset.startsWith('m')) {
    const m = /^m(\d{4})-(\d{2})$/.exec(preset);
    if (m) return `${m[1]}年${Number(m[2])}月`;
  }
  const hit = DATE_PRESETS.find(p => p.id === preset);
  return hit ? hit.label : '全部时间';
}

export function sessionTimeMs(s) {
  const t = Date.parse(s?.end || s?.start || '');
  return Number.isNaN(t) ? 0 : t;
}

export function shortRole(role) {
  switch (String(role || '').toLowerCase()) {
    case 'user':
    case '我':
      return '我';
    case 'assistant':
    case 'ai':
      return 'AI';
    case 'recap':
      return '回顾';
    case 'summary':
      return '压缩';
    case 'command':
      return '命令';
    case 'tool':
      return '工具';
    default:
      return role || 'AI';
  }
}

/** 折叠 .worktrees 等以点号开头的子目录回上一级项目 */
export function normalizeDirKey(cwd) {
  const raw = (cwd || '').replace(/\/+$/, '');
  if (!raw) return '未分类';
  if (!raw.startsWith('/')) return raw;
  const segs = raw.split('/').filter(Boolean);
  const dotIdx = segs.findIndex((seg, i) => i >= 3 && seg.startsWith('.'));
  if (dotIdx >= 3) return '/' + segs.slice(0, dotIdx).join('/');
  return raw;
}

/** 构造多级文件夹目录树（公共前缀嵌套、不折叠进家目录、按最近使用排序） */
export function buildDirTree(sessions) {
  const byDir = new Map();
  for (const s of sessions || []) {
    const key = normalizeDirKey(s.cwd);
    if (!byDir.has(key)) byDir.set(key, []);
    byDir.get(key).push(s);
  }

  for (const list of byDir.values()) {
    list.sort((a, b) => sessionTimeMs(b) - sessionTimeMs(a));
  }

  const paths = [...byDir.keys()].sort((a, b) => a.length - b.length);
  const nodes = new Map();
  const roots = [];

  for (const p of paths) {
    const list = byDir.get(p) || [];
    const base = p === '未分类' ? '未分类' : (p.split('/').filter(Boolean).pop() || p);
    const node = {
      path: p,
      name: SYS_DIR_NAMES[base] || base,
      sessions: list,
      children: [],
      count: list.length,
      latest: list.length ? sessionTimeMs(list[0]) : 0,
      missing: list.some(s => s.dirMissing && (s.cwd || '').replace(/\/+$/, '') === p),
    };
    nodes.set(p, node);

    let parentNode = null;
    if (p.startsWith('/')) {
      let cur = p;
      while (cur.lastIndexOf('/') > 0) {
        cur = cur.slice(0, cur.lastIndexOf('/'));
        const segs = cur.split('/').filter(Boolean);
        if (segs.length <= 2 && (segs[0] === 'Users' || segs[0] === 'home')) {
          break;
        }
        if (nodes.has(cur)) {
          parentNode = nodes.get(cur);
          break;
        }
      }
    }
    if (parentNode) parentNode.children.push(node);
    else roots.push(node);
  }

  function finalize(node) {
    let total = node.sessions.length;
    let latest = node.latest;
    for (const c of node.children) {
      finalize(c);
      total += c.count;
      if (c.latest > latest) latest = c.latest;
    }
    node.count = total;
    node.latest = latest;
  }

  for (const r of roots) finalize(r);
  roots.sort((a, b) => b.latest - a.latest);
  return roots;
}

export function parentFolderHint(dirPath) {
  if (!dirPath || !dirPath.startsWith('/')) return '';
  const segs = dirPath.split('/').filter(Boolean);
  if (segs.length < 2) return '';
  const parent = segs[segs.length - 2];
  return SYS_DIR_NAMES[parent] || parent;
}

export function dirContainsPath(node, sessPath) {
  if (!sessPath) return false;
  if (node.sessions.some(s => s.path === sessPath)) return true;
  return node.children.some(c => dirContainsPath(c, sessPath));
}
