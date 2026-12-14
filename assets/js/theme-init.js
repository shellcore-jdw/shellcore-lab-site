// Runs before first paint: apply a saved light-mode choice. Dark is the default.
try { if (localStorage.getItem('theme') === 'light') document.documentElement.dataset.theme = 'light'; } catch (e) {}
