// Set the saved appearance before the first paint, including on the setup page.
(() => {
  const root = document.documentElement;
  const preference = 'imforward.theme';
  const system = matchMedia('(prefers-color-scheme: dark)');
  let theme;
  try { theme = localStorage.getItem(preference); } catch {}

  function apply() {
    const dark = theme ? theme === 'dark' : system.matches;
    root.dataset.theme = dark ? 'dark' : 'light';
    document.querySelector('meta[name="theme-color"]').content = dark ? '#111820' : '#ffffff';
    for (const button of document.querySelectorAll('.theme-toggle')) {
      button.title = dark ? 'Switch to light mode' : 'Switch to dark mode';
      button.setAttribute('aria-label', button.title);
    }
  }

  apply();
  system.addEventListener('change', apply);
  document.addEventListener('DOMContentLoaded', () => {
    apply();
    for (const button of document.querySelectorAll('.theme-toggle')) {
      button.addEventListener('click', () => {
        theme = root.dataset.theme === 'dark' ? 'light' : 'dark';
        try { localStorage.setItem(preference, theme); } catch {}
        apply();
      });
    }
  });
})();
