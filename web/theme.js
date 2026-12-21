// 同步主题初始化：在首屏绘制前决定 data-theme，避免深浅色闪烁。
// 支持 system（跟随系统）、light（浅色）、dark（深色）三档，持久化于 localStorage['echo.theme']。
(() => {
  const KEY = 'echo.theme';
  const media = typeof matchMedia === 'function' ? matchMedia('(prefers-color-scheme: dark)') : null;
  const root = document.documentElement;

  const choice = () => {
    try {
      const v = localStorage.getItem(KEY);
      return v === 'light' || v === 'dark' ? v : 'system';
    } catch {
      return 'system';
    }
  };

  function apply() {
    const c = choice();
    const dark = c === 'dark' || (c === 'system' && !!media?.matches);
    root.dataset.theme = dark ? 'dark' : 'light';
    const meta = document.querySelector('meta[name="theme-color"]');
    if (meta) meta.setAttribute('content', dark ? '#18191d' : '#ffffff');
  }

  media?.addEventListener('change', apply);
  addEventListener('storage', e => {
    if (e.key === KEY) apply();
  });

  Object.defineProperty(window, 'echoTheme', {
    value: Object.freeze({
      get: choice,
      dark: () => root.dataset.theme === 'dark',
      set(v) {
        try {
          if (v === 'light' || v === 'dark') localStorage.setItem(KEY, v);
          else localStorage.removeItem(KEY);
        } catch {
          // 隐私模式下忽略存储错误，仍立即切换当前页面主题
        }
        apply();
        dispatchEvent(new CustomEvent('echothemechange', { detail: { choice: choice(), dark: root.dataset.theme === 'dark' } }));
      },
    }),
  });

  apply();
})();
