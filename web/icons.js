// 图标库：回响双色错位图标、三竖条品牌声波徽标、线性图标与模型供应商矢量标志。

const ICONS = {
  menu: '<path d="M4 6h16M4 12h16M4 18h16"/>',
  search: '<circle cx="11" cy="11" r="7.5"/><path d="m21 21-4.35-4.35"/>',
  filter: '<path d="M3 6h18M7 12h10M10 18h4"/>',
  grid: '<rect x="3.5" y="3.5" width="7" height="7" rx="1.5"/><rect x="13.5" y="3.5" width="7" height="7" rx="1.5"/><rect x="3.5" y="13.5" width="7" height="7" rx="1.5"/><rect x="13.5" y="13.5" width="7" height="7" rx="1.5"/>',
  settings: '<path d="M14 17H5M19 7h-9"/><circle cx="17" cy="17" r="3"/><circle cx="7" cy="7" r="3"/>',
  trash: '<path d="M3 6h18"/><path d="M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6"/><path d="M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2"/><path d="M10 11v6M14 11v6"/>',
  close: '<path d="M18 6 6 18M6 6l12 12"/>',
  left: '<path d="m15 18-6-6 6-6"/>',
  right: '<path d="m9 18 6-6-6-6"/>',
  twist: '<path d="m10 8 4 4-4 4"/>',
  down: '<path d="m6 9 6 6 6-6"/>',
  more: '<circle cx="12" cy="12" r="1" fill="currentColor"/><circle cx="19" cy="12" r="1" fill="currentColor"/><circle cx="5" cy="12" r="1" fill="currentColor"/>',
  folder: '<path d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z"/>',
  icloud: '<path d="M17.5 19H9a7 7 0 1 1 6.71-9h1.79a4.5 4.5 0 1 1 0 9Z"/>',
  icloudCheck: '<path d="M17.5 19H9a7 7 0 1 1 6.71-9h1.79a4.5 4.5 0 1 1 0 9Z"/><path d="m9.5 13.5 2 2 4-4"/>',
  copy: '<rect x="8" y="8" width="12" height="12" rx="2.5"/><path d="M16 8V6.5A2.5 2.5 0 0 0 13.5 4h-7A2.5 2.5 0 0 0 4 6.5v7A2.5 2.5 0 0 0 6.5 16H8"/>',
  check: '<path d="m5 12.5 4.5 4.5L19 7.5"/>',
  checkCircle: '<circle cx="12" cy="12" r="10" fill="currentColor" stroke="none"/><path d="m8.2 12.2 2.6 2.6 5.2-5.4" stroke="var(--primary-fg)" stroke-width="2.1"/>',
  circle: '<circle cx="12" cy="12" r="9.2"/>',
  edit: '<path d="M12 3H5a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2v-7"/><path d="M18.375 2.625a1 1 0 0 1 3 3l-9.013 9.014a2 2 0 0 1-.853.505l-2.873.84a.5.5 0 0 1-.62-.62l.84-2.873a2 2 0 0 1 .506-.852z"/>',
  restore: '<path d="M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8"/><path d="M3 3v5h5"/>',
  undo: '<path d="M9 14 4 9l5-5"/><path d="M4 9h10.5a5.5 5.5 0 0 1 5.5 5.5 5.5 5.5 0 0 1-5.5 5.5H11"/>',
  refresh: '<path d="M21 12a9 9 0 1 1-9-9c2.52 0 4.93 1 6.74 2.74L21 8"/><path d="M21 3v5h-5"/>',
  move: '<path d="m15 10 5 5-5 5"/><path d="M4 4v7a4 4 0 0 0 4 4h12"/>',
  branch: '<circle cx="6.5" cy="5.5" r="2"/><circle cx="6.5" cy="18.5" r="2"/><circle cx="17.5" cy="8.5" r="2"/><path d="M6.5 7.5v9M17.5 10.5c0 4-5 3.5-9.6 6.6"/>',
  msgs: '<path d="M4.5 16V6.5A2 2 0 0 1 6.5 4.5h8A2 2 0 0 1 16.5 6.5v5a2 2 0 0 1-2 2H8z"/><path d="M19.5 9.5v10l-3-2.5h-6.5a2 2 0 0 1-2-2"/>',
  list: '<path d="M3 6h.01M3 12h.01M3 18h.01M8 6h13M8 12h13M8 18h13"/>',
  tag: '<path d="M4 12.6V5.5A1.5 1.5 0 0 1 5.5 4h7.1l7.4 7.4a1.5 1.5 0 0 1 0 2.1l-6.5 6.5a1.5 1.5 0 0 1-2.1 0z"/><circle cx="8.5" cy="8.5" r="1.4"/>',
  terminal: '<path d="M12 19h8"/><path d="m4 17 6-6-6-6"/>',
  laptop: '<rect x="3" y="4" width="18" height="12" rx="2"/><path d="M2 20h20"/>',
  chartBar: '<path d="M5 20V14"/><path d="M12 20V6"/><path d="M19 20V10"/>',
  sys: '<circle cx="12" cy="12" r="9"/><path d="M12 11v5M12 8h.01"/>',
  alertCircle: '<circle cx="12" cy="12" r="9"/><path d="M12 8v4M12 16h.01"/>',
  sliders: '<path d="M4 7h10M18 7h2M4 17h4M12 17h8"/><circle cx="16" cy="7" r="2"/><circle cx="10" cy="17" r="2"/>',
  external: '<path d="M15 3h6v6"/><path d="M10 14 21 3"/><path d="M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6"/>',
};

export function iconHtml(name, cls = '') {
  const body = ICONS[name] || ICONS.list;
  const c = cls ? ` class="${cls}"` : '';
  return `<svg${c} viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${body}</svg>`;
}

export function icon(name, cls = '') {
  const tpl = document.createElement('template');
  tpl.innerHTML = iconHtml(name, cls);
  return tpl.content.firstElementChild;
}

/** 1:1 复刻老回响 EchoDuotoneIcon（框内错位局部填色线性图标：home / search / calendar） */
export function duotoneIconHtml(kind, active = false, size = 18) {
  const cls = `echo-duo${active ? ' active' : ''}`;
  let fillPart = '';
  let strokePart = '';
  if (kind === 'home') {
    fillPart = '<path class="duo-fill" d="M11.2 20.2V15.4Q11.2 14.1 12.5 14.1H14.9Q16.2 14.1 16.2 15.4V20.2Z"/>';
    strokePart = '<path class="duo-stroke" d="M4 10.5L12 4L20 10.5V18.8Q20 20.8 18 20.8H6Q4 20.8 4 18.8Z"/>'
      + '<path class="duo-stroke" d="M9.5 20.8V14.6Q9.5 13.3 10.8 13.3H13.2Q14.5 13.3 14.5 14.6V20.8"/>';
  } else if (kind === 'search') {
    fillPart = '<circle class="duo-fill" cx="11.8" cy="11.8" r="3.3"/>';
    strokePart = '<circle class="duo-stroke" cx="10.5" cy="10.5" r="6"/><path class="duo-stroke" d="M15 15L19.5 19.5"/>';
  } else if (kind === 'calendar') {
    fillPart = '<rect class="duo-fill" x="13.2" y="13.4" width="6" height="5.8" rx="1.6"/>';
    strokePart = '<rect class="duo-stroke" x="3.5" y="5.5" width="17" height="15" rx="2.5"/>'
      + '<path class="duo-stroke" d="M3.5 10.2H20.5M8.2 3.5V7M15.8 3.5V7"/>';
  }
  return `<svg class="${cls}" width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" aria-hidden="true">${fillPart}${strokePart}</svg>`;
}

function renderThreeBarMark(cls, height, wRatio, gapRatio, h2Ratio, h3Ratio, attrs) {
  const w = +(height * wRatio).toFixed(2);
  const gap = +(height * gapRatio).toFixed(2);
  const totalW = +(w * 3 + gap * 2).toFixed(2);
  const h1 = +height.toFixed(2);
  const h2 = +(height * h2Ratio).toFixed(2);
  const h3 = +(height * h3Ratio).toFixed(2);
  const y2 = +((height - h2) / 2).toFixed(2);
  const y3 = +((height - h3) / 2).toFixed(2);
  const rx = +(w / 2).toFixed(2);
  const x2 = +(w + gap).toFixed(2);
  const x3 = +((w + gap) * 2).toFixed(2);
  return `<svg class="${cls}" width="${totalW}" height="${height}" viewBox="0 0 ${totalW} ${height}" aria-hidden="true">`
    + `<rect ${attrs[0]} x="0" y="0" width="${w}" height="${h1}" rx="${rx}"/>`
    + `<rect ${attrs[1]} x="${x2}" y="${y2}" width="${w}" height="${h2}" rx="${rx}"/>`
    + `<rect ${attrs[2]} x="${x3}" y="${y3}" width="${w}" height="${h3}" rx="${rx}"/>`
    + `</svg>`;
}

/** 1:1 复刻老回响 EchoBrandMark（裸露三竖条回响声波矢量徽标，无底框无阴影） */
export function brandMarkHtml(height = 34) {
  return renderThreeBarMark('echo-brand-mark', height, 0.27, 0.16, 0.7, 0.42, ['class="bm-1"', 'class="bm-2"', 'class="bm-3"']);
}

/** 1:1 复刻老回响 EchoLogoMark（底栏右下角三竖条淡灰小标志） */
export function logoMarkHtml(height = 14) {
  return renderThreeBarMark('echo-logo-mark', height, 100 / 440, 46 / 440, 300 / 440, 170 / 440, [
    'fill="currentColor"',
    'fill="currentColor" opacity="0.75"',
    'fill="currentColor" opacity="0.5"',
  ]);
}

const APP_META = {
  claude: { id: 'claude', name: 'Claude Code', icon: 'assets/app-claude.svg' },
  codex: { id: 'codex', name: 'Codex', icon: 'assets/app-codex.svg' },
  antigravity: { id: 'antigravity', name: 'Antigravity', icon: 'assets/app-antigravity.svg' },
};

function appMeta(id) {
  const k = String(id || 'claude').toLowerCase();
  return APP_META[k] || { id: k, name: id || '未知应用', icon: 'assets/app-claude.svg' };
}

export function appIconPath(id) {
  return appMeta(id).icon;
}

export function appDisplayName(id) {
  return appMeta(id).name;
}

const CLAUDE_PATH = 'M4.709 15.955l4.72-2.647.08-.23-.08-.128H9.2l-.79-.048-2.698-.073-2.339-.097-2.266-.122-.571-.121L0 11.784l.055-.352.48-.321.686.06 1.52.103 2.278.158 1.652.097 2.449.255h.389l.055-.157-.134-.098-.103-.097-2.358-1.596-2.552-1.688-1.336-.972-.724-.491-.364-.462-.158-1.008.656-.722.881.06.225.061.893.686 1.908 1.476 2.491 1.833.365.304.145-.103.019-.073-.164-.274-1.355-2.446-1.446-2.49-.644-1.032-.17-.619a2.97 2.97 0 01-.104-.729L6.283.134 6.696 0l.996.134.42.364.62 1.414 1.002 2.229 1.555 3.03.456.898.243.832.091.255h.158V9.01l.128-1.706.237-2.095.23-2.695.08-.76.376-.91.747-.492.584.28.48.685-.067.444-.286 1.851-.559 2.903-.364 1.942h.212l.243-.242.985-1.306 1.652-2.064.73-.82.85-.904.547-.431h1.033l.76 1.129-.34 1.166-1.064 1.347-.881 1.142-1.264 1.7-.79 1.36.073.11.188-.02 2.856-.606 1.543-.28 1.841-.315.833.388.091.395-.328.807-1.969.486-2.309.462-3.439.813-.042.03.049.061 1.549.146.662.036h1.622l3.02.225.79.522.474.638-.079.485-1.215.62-1.64-.389-3.829-.91-1.312-.329h-.182v.11l1.093 1.068 2.006 1.81 2.509 2.33.127.578-.322.455-.34-.049-2.205-1.657-.851-.747-1.926-1.62h-.128v.17l.444.649 2.345 3.521.122 1.08-.17.353-.608.213-.668-.122-1.374-1.925-1.415-2.167-1.143-1.943-.14.08-.674 7.254-.316.37-.729.28-.607-.461-.322-.747.322-1.476.389-1.924.315-1.53.286-1.9.17-.632-.012-.042-.14.018-1.434 1.967-2.18 2.945-1.726 1.845-.414.164-.717-.37.067-.662.401-.589 2.388-3.036 1.44-1.882.93-1.086-.006-.158h-.055L4.132 18.56l-1.13.146-.487-.456.061-.746.231-.243 1.908-1.312-.006.006z';
const GEMINI_PATH = 'M20.616 10.835a14.147 14.147 0 01-4.45-3.001 14.111 14.111 0 01-3.678-6.452.503.503 0 00-.975 0 14.134 14.134 0 01-3.679 6.452 14.155 14.155 0 01-4.45 3.001c-.65.28-1.318.505-2.002.678a.502.502 0 000 .975c.684.172 1.35.397 2.002.677a14.147 14.147 0 014.45 3.001 14.112 14.112 0 013.679 6.453.502.502 0 00.975 0c.172-.685.397-1.351.677-2.003a14.145 14.145 0 013.001-4.45 14.113 14.113 0 016.453-3.678.503.503 0 000-.975 13.245 13.245 0 01-2.003-.678z';
const OPENAI_PATH = 'M22.2819 9.8211a5.9847 5.9847 0 0 0-.5157-4.9108 6.0462 6.0462 0 0 0-6.5098-2.9A6.0651 6.0651 0 0 0 4.9807 4.1818a5.9847 5.9847 0 0 0-3.9977 2.9 6.0462 6.0462 0 0 0 .7427 7.0966 5.98 5.98 0 0 0 .511 4.9107 6.051 6.051 0 0 0 6.5146 2.9001A5.9847 5.9847 0 0 0 13.2599 24a6.0557 6.0557 0 0 0 5.7718-4.2058 5.9894 5.9894 0 0 0 3.9977-2.9001 6.0557 6.0557 0 0 0-.7475-7.0729zm-9.022 12.6081a4.4755 4.4755 0 0 1-2.8764-1.0408l.1419-.0804 4.7783-2.7582a.7948.7948 0 0 0 .3927-.6813v-6.7369l2.02 1.1686a.071.071 0 0 1 .038.052v5.5826a4.504 4.504 0 0 1-4.4945 4.4944zm-9.6607-4.1254a4.4708 4.4708 0 0 1-.5346-3.0137l.142.0852 4.783 2.7582a.7712.7712 0 0 0 .7806 0l5.8428-3.3685v2.3324a.0804.0804 0 0 1-.0332.0615L9.74 19.9502a4.4992 4.4992 0 0 1-6.1408-1.6464zM2.3408 7.8956a4.485 4.485 0 0 1 2.3655-1.9728V11.6a.7664.7664 0 0 0 .3879.6765l5.8144 3.3543-2.0201 1.1685a.0757.0757 0 0 1-.071 0l-4.8303-2.7865A4.504 4.504 0 0 1 2.3408 7.872zm16.5963 3.8558L13.1038 8.364 15.1192 7.2a.0757.0757 0 0 1 .071 0l4.8303 2.7913a4.4944 4.4944 0 0 1-.6765 8.1042v-5.6772a.79.79 0 0 0-.407-.667zm2.0107-3.0231l-.142-.0852-4.7735-2.7818a.7759.7759 0 0 0-.7854 0L9.409 9.2297V6.8974a.0662.0662 0 0 1 .0284-.0615l4.8303-2.7866a4.4992 4.4992 0 0 1 6.6802 4.66zM8.3065 12.863l-2.02-1.1638a.0804.0804 0 0 1-.038-.0567V6.0742a4.4992 4.4992 0 0 1 7.3757-3.4537l-.142.0805L8.704 5.459a.7948.7948 0 0 0-.3927.6813zm1.0976-2.3654l2.602-1.4998 2.6069 1.4998v2.9994l-2.5974 1.4997-2.6067-1.4997Z';

let gradSeq = 0;

export function vendorIconHtml(vendor) {
  if (vendor === 'anthropic') {
    return `<span class="m-ic"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="${CLAUDE_PATH}" fill="#D97757" fill-rule="nonzero"/></svg></span>`;
  }
  if (vendor === 'gemini') {
    const id = `gm${++gradSeq}`;
    return `<span class="m-ic"><svg viewBox="0 0 24 24" aria-hidden="true"><defs>`
      + `<linearGradient id="${id}a" gradientUnits="userSpaceOnUse" x1="7" y1="15.5" x2="11" y2="12"><stop stop-color="#08B962"/><stop offset="1" stop-color="#08B962" stop-opacity="0"/></linearGradient>`
      + `<linearGradient id="${id}b" gradientUnits="userSpaceOnUse" x1="8" y1="5.5" x2="11.5" y2="11"><stop stop-color="#F94543"/><stop offset="1" stop-color="#F94543" stop-opacity="0"/></linearGradient>`
      + `<linearGradient id="${id}c" gradientUnits="userSpaceOnUse" x1="3.5" y1="13.5" x2="17.5" y2="12"><stop stop-color="#FABC12"/><stop offset=".46" stop-color="#FABC12" stop-opacity="0"/></linearGradient>`
      + `</defs><path d="${GEMINI_PATH}" fill="#3186FF"/><path d="${GEMINI_PATH}" fill="url(#${id}a)"/><path d="${GEMINI_PATH}" fill="url(#${id}b)"/><path d="${GEMINI_PATH}" fill="url(#${id}c)"/></svg></span>`;
  }
  if (vendor === 'openai') {
    return `<span class="m-ic openai"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="${OPENAI_PATH}" fill="currentColor"/></svg></span>`;
  }
  return `<span class="m-ic"><svg viewBox="0 0 24 24" fill="none" stroke="var(--fg-faint)" stroke-width="1.8" aria-hidden="true"><path d="M12 3 3 7.5 12 12l9-4.5Z"/><path d="m3 12 9 4.5 9-4.5"/><path d="m3 16.5 9 4.5 9-4.5"/></svg></span>`;
}
