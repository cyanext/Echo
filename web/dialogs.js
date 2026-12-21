// L3 弹窗与浮层模块：确认弹窗、重命名/移动/目录查找弹窗、恢复到本机弹窗、图片灯箱、上下文弹出菜单。
import { provideAll } from './bus.js';
import { iconHtml } from './icons.js';
import { api } from './net.js';
import { canPickFolder, pickFolder } from './shell.js';
import { $, esc, toast } from './ui.js';

let activeSheetCleanup = null;
let lastFocusedBeforeSheet = null;
let lbState = { path: '', cwd: '', prevFocus: null };

function closeSheet() {
  const sheet = $('sheet');
  if (!sheet || sheet.hidden) return;
  sheet.hidden = true;
  if (activeSheetCleanup) {
    const fn = activeSheetCleanup;
    activeSheetCleanup = null;
    fn();
  }
  const card = $('sheetCard');
  if (card) card.innerHTML = '';
  if (lastFocusedBeforeSheet && typeof lastFocusedBeforeSheet.focus === 'function') {
    lastFocusedBeforeSheet.focus();
  }
  lastFocusedBeforeSheet = null;
}

function openSheet(html, onBind) {
  closeSheet();
  const sheet = $('sheet');
  const card = $('sheetCard');
  if (!sheet || !card) return;
  lastFocusedBeforeSheet = document.activeElement;
  card.innerHTML = html;
  sheet.hidden = false;

  const onKey = e => {
    if (e.key === 'Escape') {
      e.preventDefault();
      closeSheet();
    }
  };
  const onBackdrop = e => {
    if (e.target === sheet) closeSheet();
  };
  document.addEventListener('keydown', onKey);
  sheet.addEventListener('click', onBackdrop);
  activeSheetCleanup = () => {
    document.removeEventListener('keydown', onKey);
    sheet.removeEventListener('click', onBackdrop);
  };

  card.querySelector('.sheet-close-btn')?.addEventListener('click', closeSheet);
  onBind?.(card, closeSheet);
  const autoFocus = card.querySelector('input, button.primary, button');
  (autoFocus || card).focus();
}

function openPromiseSheet({ title, bodyHtml, cancelValue = null, onBind }) {
  return new Promise(resolve => {
    let settled = false;
    const finish = val => {
      if (settled) return;
      settled = true;
      resolve(val);
    };
    const commit = (close, val) => {
      settled = true;
      close();
      resolve(val);
    };
    openSheet(
      `<div class="sheet-head"><strong>${esc(title)}</strong><button class="icon-btn sheet-close-btn" type="button" aria-label="关闭">${iconHtml('close')}</button></div>${bodyHtml}`,
      (card, close) => {
        const origCleanup = activeSheetCleanup;
        activeSheetCleanup = () => {
          origCleanup?.();
          finish(cancelValue);
        };
        card.querySelector('#dlgCancel')?.addEventListener('click', () => {
          close();
          finish(cancelValue);
        });
        onBind?.(card, close, commit);
      }
    );
  });
}

function confirmDialog({ title = '确认操作', message = '', confirmText = '确认', cancelText = '取消', danger = false, checkbox = '' }) {
  return openPromiseSheet({
    title,
    cancelValue: checkbox ? { ok: false, checked: false } : false,
    bodyHtml: (message ? `<p class="sheet-note">${esc(message)}</p>` : '')
      + (checkbox ? `<label class="sheet-check"><input type="checkbox" id="dlgCheck" checked><span>${esc(checkbox)}</span></label>` : '')
      + `<div class="sheet-actions">`
      + `<button class="btn ghost" type="button" id="dlgCancel">${esc(cancelText)}</button>`
      + `<button class="btn ${danger ? 'danger' : 'primary'}" type="button" id="dlgOk">${esc(confirmText)}</button>`
      + `</div>`,
    onBind(card, close, commit) {
      card.querySelector('#dlgOk')?.addEventListener('click', () => {
        const checked = !!card.querySelector('#dlgCheck')?.checked;
        commit(close, checkbox ? { ok: true, checked } : true);
      });
    },
  });
}

function renameDialog({ title = '重命名会话', current = '', placeholder = '输入新名称' }) {
  return openPromiseSheet({
    title,
    bodyHtml: `<form class="rename-form" id="renameForm">`
      + `<input class="sheet-field" id="renameInput" type="text" value="${esc(current)}" placeholder="${esc(placeholder)}" autocomplete="off">`
      + `<div class="sheet-actions">`
      + `<button class="btn ghost" type="button" id="dlgCancel">取消</button>`
      + `<button class="btn primary" type="submit">保存</button>`
      + `</div></form>`,
    onBind(card, close, commit) {
      const input = card.querySelector('#renameInput');
      if (input) {
        input.focus();
        input.select();
      }
      card.querySelector('#renameForm')?.addEventListener('submit', e => {
        e.preventDefault();
        const val = (input?.value || '').trim();
        if (!val) {
          toast('名称不能为空');
          return;
        }
        commit(close, val);
      });
    },
  });
}

function moveDirDialog({ from = '' }) {
  return openPromiseSheet({
    title: '移动文件夹归属',
    bodyHtml: `<p class="sheet-note">将「${esc(from)}」下的历史会话迁移到目标文件夹。</p>`
      + `<form class="rename-form" id="moveDirForm">`
      + `<div style="display:flex;gap:8px;align-items:center">`
      + `<input class="sheet-field" id="moveDirTo" type="text" value="${esc(from)}" placeholder="目标文件夹路径" autocomplete="off">`
      + (canPickFolder() ? `<button class="btn" type="button" id="moveDirPick">更改…</button>` : '')
      + `</div>`
      + `<label class="sheet-check"><input type="checkbox" id="moveRealFolder"><span>同时移动磁盘上的真实文件夹</span></label>`
      + `<div class="sheet-actions">`
      + `<button class="btn ghost" type="button" id="dlgCancel">取消</button>`
      + `<button class="btn primary" type="submit">确定移动</button>`
      + `</div></form>`,
    onBind(card, close, commit) {
      const input = card.querySelector('#moveDirTo');
      card.querySelector('#moveDirPick')?.addEventListener('click', async () => {
        const picked = await pickFolder(input?.value || from);
        if (picked && input) input.value = picked;
      });
      card.querySelector('#moveDirForm')?.addEventListener('submit', e => {
        e.preventDefault();
        const to = (input?.value || '').trim();
        if (!to || to === from) {
          toast('请输入不同的目标路径');
          return;
        }
        commit(close, { from, to, moveFolder: !!card.querySelector('#moveRealFolder')?.checked });
      });
    },
  });
}

function guessDirDialog({ path = '' }) {
  return openPromiseSheet({
    title: '查找已改名的文件夹',
    bodyHtml: `<p class="sheet-note">正在为「${esc(path)}」检索可能的新位置…</p>`
      + `<div class="guess-list" id="guessList"></div>`
      + `<div class="sheet-actions"><button class="btn ghost" type="button" id="dlgCancel">取消</button></div>`,
    async onBind(card, close, commit) {
      const listEl = card.querySelector('#guessList');
      const noteEl = card.querySelector('.sheet-note');
      try {
        const res = await api.guessDir(path);
        const cands = res?.candidates || [];
        if (!cands.length) {
          if (noteEl) noteEl.textContent = '未找到匹配的候选文件夹，可手动使用「移动文件夹」指定路径。';
          return;
        }
        if (noteEl) noteEl.textContent = '选择改名或移动后的新文件夹：';
        if (listEl) {
          listEl.innerHTML = cands.map(c =>
            `<button class="guess-item" type="button" data-to="${esc(c.path)}">`
            + `<span class="guess-name">${esc(c.name || c.path)}</span>`
            + `<span class="guess-path">${esc(c.path)}</span>`
            + `</button>`
          ).join('');
          listEl.addEventListener('click', e => {
            const btn = e.target.closest('.guess-item');
            if (btn) commit(close, btn.dataset.to);
          });
        }
      } catch (err) {
        if (noteEl) noteEl.textContent = err?.message || '无法查找候选文件夹';
      }
    },
  });
}

function restoreSessionDialog({ title = '', local = false }) {
  return confirmDialog({
    title: '恢复到本机',
    message: local
      ? `确定将「${title}」从备份写回本机应用目录？如需覆盖现有记录请确认。`
      : `确定将来自其他电脑的「${title}」恢复到本机应用目录？直接恢复会导致两台电脑同时续聊并产生分叉。`,
    confirmText: '恢复到本机',
    cancelText: '取消',
    checkbox: '若本机已有同名记录则覆盖',
  });
}

// ---------- 大图灯箱 ----------
function openLightbox({ src, name = '图片', path = '', cwd = '', local = false }) {
  if (!src) return;
  const lb = $('lightbox');
  const img = $('lbImg');
  const tip = $('uiTip');
  if (tip) tip.hidden = true;
  if (!lb || !img) return;

  lbState = { path: path || '', cwd: cwd || '', prevFocus: document.activeElement };
  const nameEl = $('lbName');
  const revealBtn = $('lbReveal');
  if (nameEl) nameEl.textContent = name || '图片';
  if (revealBtn) revealBtn.hidden = !(local && lbState.path);

  img.classList.remove('zoomed');
  img.alt = name || '图片';
  img.onerror = () => {
    closeLightbox();
    toast('无法加载图片，文件可能已被移动或删除');
  };
  img.src = src;
  lb.hidden = false;
  $('lbClose')?.focus();
}

function closeLightbox() {
  const lb = $('lightbox');
  if (!lb || lb.hidden) return;
  lb.hidden = true;
  const img = $('lbImg');
  if (img) img.removeAttribute('src');
  if (lbState.prevFocus && typeof lbState.prevFocus.focus === 'function') {
    lbState.prevFocus.focus();
  }
  lbState = { path: '', cwd: '', prevFocus: null };
}

// ---------- 浮动上下文菜单 ----------
let activeMenuCleanup = null;
function closeMenu() {
  const layer = $('popLayer');
  if (layer) {
    layer.hidden = true;
    layer.innerHTML = '';
  }
  if (activeMenuCleanup) {
    const fn = activeMenuCleanup;
    activeMenuCleanup = null;
    fn();
  }
}

function openMenu(anchorOrPoint, items) {
  closeMenu();
  const layer = $('popLayer');
  if (!layer || !items?.length) return;

  const menu = document.createElement('div');
  menu.className = 'pop-menu';
  menu.setAttribute('role', 'menu');

  for (const it of items) {
    if (it.sep) {
      const sep = document.createElement('div');
      sep.className = 'pop-sep';
      sep.setAttribute('role', 'separator');
      menu.appendChild(sep);
      continue;
    }
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = `pop-item${it.danger ? ' danger' : ''}`;
    btn.setAttribute('role', 'menuitem');
    if (it.disabled) btn.disabled = true;
    btn.innerHTML = `${it.icon ? iconHtml(it.icon) : ''}<span>${esc(it.label)}</span>`;
    btn.addEventListener('click', () => {
      closeMenu();
      it.onClick?.();
    });
    menu.appendChild(btn);
  }

  layer.innerHTML = '';
  layer.appendChild(menu);
  layer.hidden = false;

  const rect = anchorOrPoint?.getBoundingClientRect
    ? anchorOrPoint.getBoundingClientRect()
    : { left: anchorOrPoint?.x || 16, right: anchorOrPoint?.x || 16, top: anchorOrPoint?.y || 16, bottom: anchorOrPoint?.y || 16 };

  const mw = menu.offsetWidth;
  const mh = menu.offsetHeight;
  let left = rect.right - mw;
  if (left < 8) left = rect.left;
  if (left + mw > window.innerWidth - 8) left = window.innerWidth - mw - 8;
  let top = rect.bottom + 6;
  if (top + mh > window.innerHeight - 8) top = Math.max(8, rect.top - mh - 6);

  menu.style.left = `${Math.round(Math.max(8, left))}px`;
  menu.style.top = `${Math.round(Math.max(8, top))}px`;

  const onKey = e => {
    if (e.key === 'Escape') {
      e.preventDefault();
      closeMenu();
    }
  };
  const onBackdrop = e => {
    if (e.target === layer) closeMenu();
  };
  document.addEventListener('keydown', onKey);
  layer.addEventListener('click', onBackdrop);
  activeMenuCleanup = () => {
    document.removeEventListener('keydown', onKey);
    layer.removeEventListener('click', onBackdrop);
  };
  menu.querySelector('button:not(:disabled)')?.focus();
}

export function initDialogs() {
  $('lbClose')?.addEventListener('click', closeLightbox);
  $('lbStage')?.addEventListener('click', e => {
    const img = $('lbImg');
    if (e.target === img) img?.classList.toggle('zoomed');
    else closeLightbox();
  });
  $('lbReveal')?.addEventListener('click', async () => {
    if (!lbState.path) return;
    try {
      const res = await api.openFile(lbState.path, lbState.cwd, true);
      if (res?.notice) toast(res.notice);
    } catch (err) {
      toast(err?.message || '无法定位文件');
    }
  });
  document.addEventListener('keydown', e => {
    if (e.key === 'Escape' && !$('lightbox')?.hidden) closeLightbox();
  });

  provideAll({
    'dialog:confirm': confirmDialog,
    'dialog:rename': renameDialog,
    'dialog:moveDir': moveDirDialog,
    'dialog:guessDir': guessDirDialog,
    'dialog:restoreSession': restoreSessionDialog,
    'dialog:lightbox': openLightbox,
    'dialog:menu': openMenu,
  });
}
