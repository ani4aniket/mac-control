// Light or dark. The page follows the phone or computer until someone taps the sun or moon; this browser then remembers it.
// Loaded in the head, so the page never flashes in the other colour.
{
  const root = document.documentElement, system = matchMedia('(prefers-color-scheme: dark)');
  const chosen = () => { try { return localStorage.theme; } catch { return null; } };
  const paint = (theme) => {
    root.dataset.theme = theme || (system.matches ? 'dark' : 'light');
    const dark = root.dataset.theme === 'dark', b = document.getElementById('theme');
    document.querySelectorAll('meta[name=theme-color]').forEach((m) => { m.content = dark ? '#111113' : '#ffffff'; });
    if (b) b.setAttribute('aria-label', dark ? 'Use light mode' : 'Use dark mode');
  };
  paint(chosen());
  system.addEventListener('change', () => paint(chosen()));
  document.addEventListener('DOMContentLoaded', () => paint(root.dataset.theme));
  document.addEventListener('click', (e) => {
    if (!e.target.closest('#theme')) return;
    const next = root.dataset.theme === 'dark' ? 'light' : 'dark';
    // choosing what the device already uses means following it again
    try { if ((next === 'dark') === system.matches) localStorage.removeItem('theme'); else localStorage.theme = next; } catch {}
    paint(next);
  });
}
