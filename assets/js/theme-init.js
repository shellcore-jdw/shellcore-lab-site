// Runs in <head> before first paint: apply the saved colour theme ("light", "dark"; absent = follow the OS).
try {
  const t = localStorage.getItem('theme');
  if (t === 'light' || t === 'dark') document.documentElement.dataset.theme = t;
} catch (e) { /* storage blocked: follow the OS */ }
