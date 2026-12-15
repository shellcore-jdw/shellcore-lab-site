// Site behaviour. Plain JS, no dependencies. Everything here is an enhancement: the site works without it.
const $ = (s, r = document) => r.querySelector(s);
const $$ = (s, r = document) => Array.from(r.querySelectorAll(s));
const root = document.documentElement;

/* ---------- optional light mode (dark is the default), remembered in this browser ---------- */
const syncTheme = () => {
  const light = root.dataset.theme === 'light';
  $$('[data-theme-toggle]').forEach(b => {
    b.setAttribute('aria-pressed', String(light));
    const label = light ? 'Dark mode' : 'Light mode';
    const t = b.querySelector('span'); if (t) t.textContent = label;
    if (b.hasAttribute('aria-label')) b.setAttribute('aria-label', label);
  });
};
$$('[data-theme-toggle]').forEach(b => b.addEventListener('click', () => {
  const light = root.dataset.theme !== 'light';
  if (light) root.dataset.theme = 'light'; else delete root.dataset.theme;
  try { light ? localStorage.setItem('theme', 'light') : localStorage.removeItem('theme'); } catch (e) {}
  syncTheme();
}));
syncTheme();

/* ---------- sidebar drawer (small screens) ---------- */
const sidebar = $('#sidebar');
const navToggle = $('.nav-toggle');
const navClose = $('.nav-close');
const scrim = $('[data-nav-scrim]');
if (sidebar && navToggle) {
  const mq = window.matchMedia('(max-width: 1023px)');
  const openNav = open => {
    document.body.classList.toggle('nav-open', open);
    navToggle.setAttribute('aria-expanded', String(open));
    if (scrim) scrim.hidden = !open;
    if (open) {
      // The drawer is still hidden in this frame; move focus once it is shown.
      const target = sidebar.querySelector('[aria-current="page"]') || navClose || sidebar;
      requestAnimationFrame(() => requestAnimationFrame(() => target.focus({ preventScroll: false })));
    } else if (mq.matches) navToggle.focus();
  };
  const applyMq = () => {
    navToggle.hidden = !mq.matches;
    if (navClose) navClose.hidden = !mq.matches;
    if (mq.matches) sidebar.setAttribute('inert', ''); else { sidebar.removeAttribute('inert'); openNav(false); }
  };
  navToggle.addEventListener('click', () => { sidebar.removeAttribute('inert'); openNav(true); });
  navClose && navClose.addEventListener('click', () => { openNav(false); sidebar.setAttribute('inert', ''); });
  scrim && scrim.addEventListener('click', () => { openNav(false); sidebar.setAttribute('inert', ''); });
  document.addEventListener('keydown', e => {
    if (!document.body.classList.contains('nav-open')) return;
    if (e.key === 'Escape') { openNav(false); sidebar.setAttribute('inert', ''); return; }
    if (e.key === 'Tab') {
      // keep focus inside the open drawer
      const f = $$('a[href], button:not([disabled]), summary, [tabindex]:not([tabindex="-1"])', sidebar).filter(el => el.offsetParent !== null);
      if (!f.length) return;
      const first = f[0], last = f[f.length - 1];
      if (!sidebar.contains(document.activeElement)) { e.preventDefault(); first.focus(); }
      else if (e.shiftKey && document.activeElement === first) { e.preventDefault(); last.focus(); }
      else if (!e.shiftKey && document.activeElement === last) { e.preventDefault(); first.focus(); }
    }
  });
  mq.addEventListener('change', applyMq);
  applyMq();
  // keep the current page visible in a long sidebar
  const cur = sidebar.querySelector('[aria-current="page"]');
  if (cur && !mq.matches) {
    // scroll only the sidebar, never the page
    const top = cur.offsetTop - sidebar.clientHeight / 2 + cur.offsetHeight / 2;
    if (cur.offsetTop + cur.offsetHeight > sidebar.clientHeight) sidebar.scrollTop = Math.max(0, top);
  }
}

/* ---------- "On this page": highlight the section being read ---------- */
const tocBox = $('.toc-sticky');
if (tocBox) {
  const more = () => tocBox.classList.toggle('more', tocBox.scrollTop + tocBox.clientHeight < tocBox.scrollHeight - 4);
  more(); tocBox.addEventListener('scroll', more, { passive: true }); window.addEventListener('resize', more);
}
const tocLinks = $$('[data-toc] a');
if (tocLinks.length && 'IntersectionObserver' in window) {
  const byId = new Map(tocLinks.map(a => [decodeURIComponent(a.hash.slice(1)), a]));
  const heads = $$('.prose h2[id], .prose h3[id]').filter(h => byId.has(h.id));
  let active = null;
  const visible = new Set();
  const pick = () => {
    let best = null;
    for (const h of heads) { if (visible.has(h)) { best = h; break; } }
    if (!best) { // nothing in view: last heading above the viewport
      for (const h of heads) { if (h.getBoundingClientRect().top < 120) best = h; }
    }
    if (best && best !== active) {
      tocLinks.forEach(a => a.removeAttribute('aria-current'));
      const a = byId.get(best.id); a.setAttribute('aria-current', 'location');
      active = best;
      const rail = a.closest('.toc-sticky');
      if (rail) { const r = a.getBoundingClientRect(), rr = rail.getBoundingClientRect(); if (r.top < rr.top || r.bottom > rr.bottom) rail.scrollTop += r.top - rr.top - rr.height / 3; }
    }
  };
  const io = new IntersectionObserver(es => { es.forEach(e => e.isIntersecting ? visible.add(e.target) : visible.delete(e.target)); pick(); },
    { rootMargin: '-72px 0px -60% 0px' });
  heads.forEach(h => io.observe(h));
}

/* ---------- copy buttons on code blocks ---------- */
if (navigator.clipboard) {
  $$('figure.code').forEach(fig => {
    const btn = $('.copy', fig); const code = $('pre code', fig) || $('pre', fig);
    if (!btn || !code) return;
    btn.hidden = false;
    btn.addEventListener('click', async () => {
      try {
        await navigator.clipboard.writeText(code.innerText.replace(/\n$/, ''));
        btn.classList.add('done'); $('.copy-label', btn).textContent = 'Copied';
        setTimeout(() => { btn.classList.remove('done'); $('.copy-label', btn).textContent = 'Copy'; }, 1800);
      } catch (e) { $('.copy-label', btn).textContent = 'Press Ctrl+C'; }
    });
  });
}

/* ---------- search ---------- */
const dlg = $('dialog.search');
if (dlg) {
  const input = $('#search-input', dlg), out = $('#search-results', dlg);
  let index = null, loading = null, sel = -1, results = [];
  const groupName = { start: 'Start here', runbook: 'Runbook', audit: 'The audit', log: 'Log' };
  const load = () => loading || (loading = fetch(dlg.dataset.index).then(r => r.json()).then(d => {
    index = d.map(p => ({ ...p, tl: p.t.toLowerCase(), dl: (p.d || '').toLowerCase(), cl: (p.c || '').toLowerCase(),
      hl: (p.h || []).map(h => ({ ...h, l: h.t.toLowerCase() })) }));
  }).catch(() => { out.innerHTML = '<p class="search-empty">Search index could not be loaded.</p>'; }));
  const esc = s => s.replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
  const mark = (s, terms) => { let h = esc(s); terms.forEach(t => { if (t.length > 1) h = h.replace(new RegExp(`(${t.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')})`, 'gi'), '<mark>$1</mark>'); }); return h; };
  function search(q) {
    const terms = q.toLowerCase().split(/\s+/).filter(Boolean);
    if (!terms.length || !index) return [];
    const res = [];
    for (const p of index) {
      let score = 0, head = null, ok = true;
      for (const t of terms) {
        let s = 0;
        if (p.tl.includes(t)) s += p.tl.startsWith(t) ? 40 : 25;
        const h = p.hl.find(h => h.l.includes(t)); if (h) { s += 12; head = head || h; }
        if (p.dl.includes(t)) s += 6;
        const n = p.cl.split(t).length - 1; if (n) s += Math.min(10, 2 + Math.log2(n + 1) * 2);
        if (!s) { ok = false; break; } score += s;
      }
      if (!ok) continue;
      if (p.tl.includes(terms.join(' '))) score += 30;
      if (p.cl.includes(terms.join(' ')) && terms.length > 1) score += 15;
      const i = p.cl.indexOf(terms[0]); let snip = p.d || '';
      if (i >= 0) { const a = Math.max(0, i - 70); snip = (a ? '…' : '') + p.c.slice(a, i + 150).trim() + '…'; }
      res.push({ p, score, head, snip });
    }
    return res.sort((a, b) => b.score - a.score).slice(0, 12).map(r => ({ ...r, terms }));
  }
  function render() {
    const q = input.value.trim();
    if (!q) { out.innerHTML = ''; results = []; sel = -1; return; }
    results = search(q); sel = results.length ? 0 : -1;
    out.innerHTML = results.length ? results.map((r, i) =>
      `<a role="option" id="sr-${i}" class="sr" href="${r.p.u}${r.head ? '#' + encodeURIComponent(r.head.id) : ''}"${i === 0 ? ' aria-selected="true"' : ''}>
        <span class="sr-group">${esc(groupName[r.p.g] || '')}</span>
        <span class="sr-title">${mark(r.p.t, r.terms)}${r.head ? ` <span class="sr-head">› ${mark(r.head.t, r.terms)}</span>` : ''}</span>
        <span class="sr-snip">${mark(r.snip, r.terms)}</span></a>`).join('')
      : `<p class="search-empty">No results for “${esc(q)}”.</p>`;
    input.setAttribute('aria-activedescendant', sel >= 0 ? 'sr-0' : '');
  }
  function move(d) {
    const items = $$('.sr', out); if (!items.length) return;
    items[sel] && items[sel].removeAttribute('aria-selected');
    sel = (sel + d + items.length) % items.length;
    items[sel].setAttribute('aria-selected', 'true'); items[sel].scrollIntoView({ block: 'nearest' });
    input.setAttribute('aria-activedescendant', items[sel].id);
  }
  let slashAt = 0;
  let opener = null;
  const open = () => { if (!dlg.open) { opener = document.activeElement; dlg.showModal(); load().then(render); input.select(); } };
  dlg.addEventListener('close', () => {
    // give focus back to what opened search, or to a visible Search button
    const back = (opener && opener !== document.body && opener.isConnected) ? opener
      : $$('[data-search-open]').find(b => b.offsetParent !== null);
    if (back) back.focus();
  });
  // Some automation sends the '/' character separately after the key press; drop it if it lands right after opening.
  input.addEventListener('beforeinput', e => { if (e.data === '/' && Date.now() - slashAt < 250) e.preventDefault(); });
  const close = () => dlg.open && dlg.close();
  input.addEventListener('input', () => (index ? render() : load().then(render)));
  input.addEventListener('keydown', e => {
    if (e.key === 'Escape') { e.preventDefault(); close(); }
    else if (e.key === 'ArrowDown') { e.preventDefault(); move(1); }
    else if (e.key === 'ArrowUp') { e.preventDefault(); move(-1); }
    else if (e.key === 'Enter') { const a = $$('.sr', out)[sel]; if (a) { e.preventDefault(); close(); location.href = a.href; } }
  });
  out.addEventListener('click', e => { if (e.target.closest('.sr')) close(); });
  $$('[data-search-open]').forEach(b => b.addEventListener('click', open));
  $('[data-search-close]', dlg).addEventListener('click', close);
  dlg.addEventListener('click', e => { if (e.target === dlg) close(); });
  document.addEventListener('keydown', e => {
    const typing = /^(INPUT|TEXTAREA|SELECT)$/.test(e.target.tagName) || e.target.isContentEditable;
    if ((e.key === '/' && !typing && !e.ctrlKey && !e.metaKey && !e.altKey) || (e.key.toLowerCase() === 'k' && (e.ctrlKey || e.metaKey))) {
      e.preventDefault(); if (e.key === '/') slashAt = Date.now(); open();
    }
  });
}

/* ---------- diagrams on phones: fit first, zoom on request ---------- */
$$('.dg-zoom').forEach(btn => {
  const pan = btn.previousElementSibling;
  if (!pan || !pan.classList.contains('dg-pan')) return;
  btn.hidden = false;
  btn.addEventListener('click', () => {
    const on = pan.classList.toggle('zoomed');
    btn.setAttribute('aria-pressed', String(on));
    btn.textContent = on ? 'Fit to screen' : 'Zoom in to read the labels';
    if (on) pan.scrollLeft = (pan.scrollWidth - pan.clientWidth) / 2;
  });
});

/* ---------- runbook checkpoints: give each read-only checkbox its item's text as a name ---------- */
$$('.prose li > input[type="checkbox"]').forEach(b => {
  if (!b.hasAttribute('aria-label')) b.setAttribute('aria-label', (b.closest('li').textContent || '').trim().slice(0, 120));
});

/* ---------- progress tracker: tick boxes, remembered in this browser ---------- */
const tracker = $('.prose[data-tracker]');
if (tracker) {
  const boxes = $$('input[type="checkbox"]', tracker);
  const key = 'tracker:' + tracker.dataset.tracker;
  let state = [];
  try { const saved = JSON.parse(localStorage.getItem(key) || 'null'); if (saved && saved.n === boxes.length) state = saved.v; } catch (e) {}
  const bar = document.createElement('div');
  bar.className = 'tracker-bar';
  bar.innerHTML = '<div class="tracker-head"><strong class="tracker-count"></strong><span class="tracker-note">Saved in this browser only.</span>' +
    '<button type="button" class="tracker-reset">Reset</button></div><div class="tracker-meter" role="progressbar" aria-label="Progress" aria-valuemin="0"><span></span></div>';
  tracker.prepend(bar);
  const meter = $('.tracker-meter', bar);
  const update = () => {
    const done = boxes.filter(b => b.checked).length;
    $('.tracker-count', bar).textContent = `${done} of ${boxes.length} done (${Math.round(done * 100 / boxes.length)}%)`;
    meter.setAttribute('aria-valuemax', boxes.length); meter.setAttribute('aria-valuenow', done);
    $('span', meter).style.width = (done * 100 / boxes.length) + '%';
  };
  const save = () => { try { localStorage.setItem(key, JSON.stringify({ n: boxes.length, v: boxes.map(b => b.checked) })); } catch (e) {} };
  boxes.forEach((b, i) => {
    b.disabled = false;
    if (typeof state[i] === 'boolean') b.checked = state[i];
    const li = b.closest('li'); if (li) li.classList.add('task');
    b.setAttribute('aria-label', (li ? li.textContent : '').trim().slice(0, 120));
    b.addEventListener('change', () => { save(); update(); });
  });
  $('.tracker-reset', bar).addEventListener('click', () => {
    if (!confirm('Clear all ticks on this page?')) return;
    boxes.forEach(b => { b.checked = false; }); try { localStorage.removeItem(key); } catch (e) {} update();
  });
  update();
}

/* ---------- long code lines: offer "Wrap" only where a block overflows; one setting for all ---------- */
const codeFigs = $$('figure.code');
if (codeFigs.length) {
  let wrapAll = false;
  try { wrapAll = localStorage.getItem('codewrap') === '1'; } catch (e) {}
  const apply = () => codeFigs.forEach(f => {
    const pre = $('pre', f), btn = $('.wrap-toggle', f);
    if (!pre || !btn) return;
    f.classList.remove('wrapped');
    const over = pre.scrollWidth > pre.clientWidth + 2;
    f.classList.toggle('overflows', over);
    btn.hidden = !over;
    if (over && wrapAll) f.classList.add('wrapped');
    btn.setAttribute('aria-pressed', String(over && wrapAll));
  });
  codeFigs.forEach(f => { const btn = $('.wrap-toggle', f); btn && btn.addEventListener('click', () => {
    wrapAll = !wrapAll; try { localStorage.setItem('codewrap', wrapAll ? '1' : '0'); } catch (e) {}
    apply();
  }); });
  apply();
  let t; window.addEventListener('resize', () => { clearTimeout(t); t = setTimeout(apply, 150); });
}

/* ---------- tables that scroll sideways fade at the edge with more to see ---------- */
{
  const fade = w => {
    const max = w.scrollWidth - w.clientWidth;
    w.classList.toggle('fade-r', max > 2 && w.scrollLeft < max - 2);
    w.classList.toggle('fade-l', max > 2 && w.scrollLeft > 2);
  };
  const wraps = $$('.table-wrap');
  wraps.forEach(w => { fade(w); w.addEventListener('scroll', () => fade(w), { passive: true }); });
  window.addEventListener('resize', () => wraps.forEach(fade));
}
