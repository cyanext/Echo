// 纯渲染模块：Markdown 渲染（marked + DOMPurify）、外链图片 SSRF 拦截、文件药丸与图片卡片、代码语法高亮、[已清理] 占位胶囊。
import { escapeHtml as esc, highlight, langNamed } from './diff.js';
import { baseName, cleanedHtml, fileLinkPath, filePath, filePillHtml, glue, isPicture, picsGridHtml } from './refs.js';

export const CLEANED = /\[已清理：([^，\]]+)，原 ([^\]]+)\]|\[(图片|文件)已移除\]/g;

export function chips(html) {
  return String(html == null ? '' : html).replace(CLEANED, (_, kind, size, old) => {
    const k = kind || old;
    return cleanedHtml(k, size);
  });
}

/** 先在原始纯文本上切分清理占位再逐段转义，杜绝双重 HTML 转义 */
export function chipsText(raw) {
  const text = String(raw == null ? '' : raw);
  let out = '';
  let last = 0;
  CLEANED.lastIndex = 0;
  let m;
  while ((m = CLEANED.exec(text)) !== null) {
    if (m.index > last) out += esc(text.slice(last, m.index));
    out += cleanedHtml(m[1] || m[3], m[2]);
    last = m.index + m[0].length;
  }
  if (last < text.length) out += esc(text.slice(last));
  return out;
}

export const COPY_SVG = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="8" y="8" width="12" height="12" rx="2.5"/><path d="M16 8V6.5A2.5 2.5 0 0 0 13.5 4h-7A2.5 2.5 0 0 0 4 6.5v7A2.5 2.5 0 0 0 6.5 16H8"/></svg>';
export const CHECK_SVG = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m5 12.5 4.5 4.5L19 7.5"/></svg>';

/** 仅放行同源受控图片代理端点（/api/media、/api/file-img）、光栅 data:image/* 与 blob:，禁止外链与 SVG XSS */
export function isAllowedImgSrc(src) {
  const s = String(src == null ? '' : src).trim();
  if (!s) return false;
  if (/^\/api\/(?:media|file-img)(?:[/?#]|$)/.test(s)) return true;
  if (/^blob:/i.test(s)) return true;
  if (/^data:image\/(?:png|jpe?g|gif|webp|bmp|heic);base64,/i.test(s)) return true;
  return false;
}

function blockedImageHtml(alt, href) {
  const label = alt ? `：${esc(alt)}` : '';
  return `<span class="ext-img-blocked" data-blocked-src="${esc(href || '')}">[已拦截外链图片${label}]</span>`;
}

let markedInstance = null;
function getMarked() {
  if (markedInstance) return markedInstance;
  const M = globalThis.marked?.Marked;
  if (!M) return null;
  markedInstance = new M({
    gfm: true,
    renderer: {
      html(token) {
        return esc(token && (token.text != null ? token.text : token.raw));
      },
      code({ text, lang }) {
        const cleanLang = String(lang == null ? '' : lang).trim().split(/\s+/)[0];
        const body = String(text == null ? '' : text).replace(/\n$/, '');
        return `<pre><code data-lang="${esc(cleanLang)}">${esc(body)}</code></pre>\n`;
      },
      image({ href, title, text }) {
        if (!isAllowedImgSrc(href)) {
          return blockedImageHtml(text, href);
        }
        const t = title ? ` title="${esc(title)}"` : '';
        return `<img src="${esc(href)}" alt="${esc(text || '')}"${t}>`;
      },
      link({ href, title, tokens }) {
        const fp = fileLinkPath(href);
        if (fp) return `<code>${esc(fp)}</code>`;
        const body = this.parser.parseInline(tokens);
        const h = String(href == null ? '' : href).trim();
        if (!/^(?:https?:|mailto:)/i.test(h)) {
          return body;
        }
        const t = title ? ` title="${esc(title)}"` : '';
        return `<a href="${esc(h)}"${t}>${body}</a>`;
      },
    },
  });
  return markedInstance;
}

/** 兜底剥离非白名单 <img> 标签（用于无 DOMPurify 的单测环境与二次防护） */
function stripExternalImagesFromHtml(html) {
  return String(html == null ? '' : html).replace(/<img\b([^>]*)>/gi, (full, attrs) => {
    const srcM = /\bsrc\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/i.exec(attrs);
    const altM = /\balt\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/i.exec(attrs);
    const src = (srcM && (srcM[1] ?? srcM[2] ?? srcM[3])) || '';
    const alt = (altM && (altM[1] ?? altM[2] ?? altM[3])) || '';
    if (isAllowedImgSrc(src)) return full;
    return blockedImageHtml(alt, src);
  });
}

let purifyHooked = false;
export function sanitize(rawHtml) {
  // DOMPurify 3.x 在浏览器中导出的是可调用工厂函数（typeof === 'function'）并挂载 .sanitize/.addHook
  const dp = globalThis.DOMPurify;
  const purify = dp && typeof dp.sanitize === 'function' ? dp : null;
  if (!purify) {
    return esc(rawHtml);
  }
  if (!purifyHooked && typeof purify.addHook === 'function') {
    purifyHooked = true;
    purify.addHook('afterSanitizeAttributes', node => {
      if (node && node.tagName === 'IMG') {
        const src = node.getAttribute('src') || '';
        if (!isAllowedImgSrc(src)) {
          const alt = node.getAttribute('alt') || '';
          const span = node.ownerDocument.createElement('span');
          span.className = 'ext-img-blocked';
          span.textContent = `[已拦截外链图片${alt ? '：' + alt : ''}]`;
          node.replaceWith(span);
        }
      }
    });
  }
  const clean = purify.sanitize(rawHtml, {
    FORBID_TAGS: ['style', 'form', 'input', 'button', 'textarea', 'select', 'iframe', 'video', 'audio', 'svg', 'math', 'link', 'meta'],
    FORBID_ATTR: ['style', 'id', 'name'],
  });
  return stripExternalImagesFromHtml(clean);
}

function htmlToNode(html) {
  const tpl = document.createElement('template');
  tpl.innerHTML = html;
  return tpl.content.firstElementChild;
}

function applyChipsToDom(container) {
  const walker = document.createTreeWalker(container, NodeFilter.SHOW_TEXT, {
    acceptNode: n => {
      if (!n.nodeValue || !CLEANED.test(n.nodeValue)) return NodeFilter.FILTER_REJECT;
      CLEANED.lastIndex = 0;
      const p = n.parentElement;
      if (p && p.closest('button, .cleaned, .ref')) return NodeFilter.FILTER_REJECT;
      return NodeFilter.FILTER_ACCEPT;
    },
  });
  const nodes = [];
  while (walker.nextNode()) nodes.push(walker.currentNode);
  for (const node of nodes) {
    const text = node.nodeValue;
    const frag = document.createDocumentFragment();
    let last = 0;
    CLEANED.lastIndex = 0;
    let m;
    while ((m = CLEANED.exec(text)) !== null) {
      if (m.index > last) frag.appendChild(document.createTextNode(text.slice(last, m.index)));
      const kind = m[1] || m[3];
      const size = m[2];
      const el = htmlToNode(cleanedHtml(kind, size));
      if (el) frag.appendChild(el);
      last = m.index + m[0].length;
    }
    if (last < text.length) frag.appendChild(document.createTextNode(text.slice(last)));
    node.replaceWith(frag);
  }
}

/** 简单纯文本兜底：在无 marked 的 Node 环境中也把 Markdown 图片语法走同源白名单拦截 */
function fallbackMarkdown(text) {
  const safe = esc(text).replace(/!\[([^\]]*)\]\(([^)\s]+)(?:\s+"[^"]*")?\)/g, (_, alt, href) => {
    if (isAllowedImgSrc(href)) return `<img src="${href}" alt="${alt}">`;
    return blockedImageHtml(alt, href);
  });
  return `<p>${chips(safe).replace(/\n/g, '<br>')}</p>`;
}

export function render(src, opts = {}) {
  const text = String(src == null ? '' : src);
  const md = getMarked();
  if (!md) {
    return `<div class="md">${fallbackMarkdown(text)}</div>`;
  }
  const cleanHtml = sanitize(md.parse(text, { gfm: true }));

  if (typeof document === 'undefined') {
    return `<div class="md">${chips(cleanHtml)}</div>`;
  }

  const box = document.createElement('div');
  box.className = 'md';
  box.innerHTML = cleanHtml;

  for (const a of box.querySelectorAll('a')) {
    a.target = '_blank';
    a.rel = 'noopener noreferrer';
  }

  // 二次防御：DOM 层再次校验所有 <img> 仅允许同源代理路径
  for (const img of [...box.querySelectorAll('img')]) {
    const s = img.getAttribute('src') || '';
    if (!isAllowedImgSrc(s)) {
      const span = document.createElement('span');
      span.className = 'ext-img-blocked';
      const alt = img.getAttribute('alt') || '';
      span.textContent = `[已拦截外链图片${alt ? '：' + alt : ''}]`;
      img.replaceWith(span);
    }
  }

  // 行内代码识别为文件路径时替换为文件药丸与融合图片卡片
  const shots = new Map();
  const clickable = !!opts.local;
  for (const c of [...box.querySelectorAll('code')]) {
    if (c.closest('pre')) continue;
    const fp = filePath(c.textContent);
    if (!fp) continue;
    const isImg = !fp.endsWith('/') && isPicture(fp);
    const picSrc = isImg && clickable && opts.fileImgUrl ? opts.fileImgUrl(fp) : '';
    const pill = htmlToNode(filePillHtml(fp, baseName(fp), {
      dir: fp.endsWith('/'),
      clickable,
      picSrc,
    }));
    if (!pill) continue;
    c.replaceWith(pill);
    if (!picSrc) continue;
    pill.dataset.picPill = '1';
    const block = pill.closest('p, li, blockquote, td, th, h1, h2, h3, h4, h5, h6') || pill;
    if (!shots.has(block)) shots.set(block, []);
    const list = shots.get(block);
    if (!list.some(x => x.path === fp)) list.push({ path: fp, src: picSrc, name: baseName(fp) });
  }

  const PURE_PIC_PUNCT = /[\s,，.。;；:：、/·•\-—–~～|()（）[\]【】「」『』《》〈〉"'“”‘’]/g;
  const TRAIL_PIC_SEP = /^[\s,，.。;；、/·•\-—–~～|()（）[\]【】「」『』《》〈〉"'“”‘’]+$/;
  const isPurePicBlock = block => {
    if (!block || !block.matches('p, li')) return false;
    const clone = block.cloneNode(true);
    const pills = clone.querySelectorAll('.ref[data-pic-pill="1"]');
    if (!pills.length) return false;
    for (const r of pills) r.remove();
    for (const br of clone.querySelectorAll('br')) br.remove();
    if (clone.querySelector('.ref, a, code, img, ul, ol, pre, table, blockquote, hr')) return false;
    return clone.textContent.replace(PURE_PIC_PUNCT, '') === '';
  };
  const stripTrailingPicPills = block => {
    if (!block || !block.matches('p, li')) return;
    const kids = [...block.childNodes];
    let idx = kids.length - 1;
    let cut = kids.length;
    let removed = 0;
    while (idx >= 0) {
      const n = kids[idx];
      if (n.nodeType === 1 && n.matches?.('.ref[data-pic-pill="1"]')) {
        removed++;
        cut = idx;
        idx--;
        continue;
      }
      if (n.nodeType === 1 && n.tagName === 'BR') { idx--; continue; }
      if (n.nodeType === 3 && (!n.data || TRAIL_PIC_SEP.test(n.data))) { idx--; continue; }
      break;
    }
    if (!removed) return;
    for (let i = kids.length - 1; i >= cut; i--) kids[i].remove();
    while (block.lastChild) {
      const n = block.lastChild;
      if (n.nodeType === 1 && n.tagName === 'BR') { n.remove(); continue; }
      if (n.nodeType === 3) {
        const trimmed = n.data.replace(/[\s\u00a0]+$/g, '');
        if (!trimmed) { n.remove(); continue; }
        n.data = trimmed;
      }
      break;
    }
  };

  for (const [block, items] of shots) {
    const pure = isPurePicBlock(block);
    let keptPills = null;
    if (!pure) {
      stripTrailingPicPills(block);
      keptPills = new Set([...block.querySelectorAll('.ref[data-pic-pill="1"]')].map(r => r.dataset.path));
    }
    const enriched = items.map(it => ({ ...it, inlinePill: !!(keptPills && keptPills.has(it.path)) }));
    const grid = htmlToNode(picsGridHtml(enriched));
    if (!grid) continue;
    if (pure) {
      if (block.matches('li')) block.replaceChildren(grid);
      else block.replaceWith(grid);
    } else if (block.matches('li, td, th')) {
      block.append(grid);
    } else {
      block.after(grid);
    }
  }
  for (const r of box.querySelectorAll('.ref[data-pic-pill]')) delete r.dataset.picPill;

  applyChipsToDom(box);
  glue(box);

  for (const pre of box.querySelectorAll('pre')) {
    const code = pre.querySelector(':scope > code');
    const rawLang = code ? (code.getAttribute('data-lang') || '') : '';
    const lang = rawLang ? langNamed(rawLang) : '';
    if (code && lang) {
      code.innerHTML = highlight(code.textContent, lang);
    }
    const wrap = document.createElement('div');
    wrap.className = 'code';
    const btn = document.createElement('button');
    btn.className = 'code-copy';
    btn.type = 'button';
    btn.dataset.tip = rawLang ? `复制 ${rawLang} 代码` : '复制代码';
    btn.setAttribute('aria-label', rawLang ? `复制 ${rawLang} 代码` : '复制代码');
    btn.innerHTML = COPY_SVG;
    pre.replaceWith(wrap);
    wrap.append(pre, btn);
  }

  for (const table of box.querySelectorAll('table')) {
    const wrap = document.createElement('div');
    wrap.className = 'table-wrap';
    table.replaceWith(wrap);
    wrap.appendChild(table);
  }

  return box.outerHTML;
}
