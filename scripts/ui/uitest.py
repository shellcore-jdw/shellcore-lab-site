#!/usr/bin/env python3
"""UI tests for the site preview. Run: SCRATCH=<scratch dir> python3 -I scripts/ui/uitest.py scripts/ui <shots dir> [pages.json]
(needs the local preview server on 127.0.0.1:1313 and chromium-headless)"""
import json, sys, time
sys.path.insert(0, sys.argv[1])
from cdp import Browser

S = sys.argv[2]
b = Browser()
ok = lambda c, m: print(('PASS ' if c else 'FAIL ') + m)
try:
    # every page: no JS errors, no horizontal overflow at phone width, no layout escaping
    pages = json.loads(open(sys.argv[3]).read()) if len(sys.argv) > 3 else ['/']
    for w, h, mob in ((1440, 900, False), (390, 844, True)):
        b.viewport(w, h, mob)
        bad = []
        for p in pages:
            b.go(p)
            errs = b.errors()
            ov = b.js('document.documentElement.scrollWidth - document.documentElement.clientWidth')
            if errs or ov > 1:
                bad.append((p, ov, errs[:2]))
        ok(not bad, f'{len(pages)} pages at {w}px: no JS errors, no sideways page scroll' + (f' -> {bad[:5]}' if bad else ''))

    # desktop: page does not jump on load; sidebar shows current page
    b.viewport(1100, 900)
    b.go('/build/appendix-d-progress-tracker/')
    ok(b.js('window.scrollY') == 0, 'page not scrolled on load (sidebar keeps current item in view by itself)')
    ok(b.js('(()=>{const s=document.querySelector("#sidebar"),a=s.querySelector("[aria-current=page]");'
            'const r=a.getBoundingClientRect(),q=s.getBoundingClientRect();return r.top>=q.top&&r.bottom<=q.bottom})()'),
       'current page visible in the sidebar')

    # family design: dark only, self-hosted fonts, dot grid, rail, author photo and LinkedIn
    b.viewport(1440, 900); b.go('/build/phase-6-recovery/')
    ok(b.js('getComputedStyle(document.body).backgroundColor') == 'rgb(5, 7, 15)', 'Shellcore background colour')
    ok(b.js('getComputedStyle(document.body,"::before").backgroundSize') == '28px 28px', 'dot grid present')
    ok(b.js('document.fonts.check("16px Inter") && document.fonts.check("16px \'JetBrains Mono\'")') and
       b.js('[...document.fonts].filter(f=>f.status=="loaded").length') >= 2, 'Inter and JetBrains Mono load from this site')
    ok(b.js('getComputedStyle(document.querySelector("#sidebar")).position') == 'fixed', 'navigation rail fixed on desktop')
    b.go('/about/')
    ok(b.js('!!document.querySelector(".author-card img").naturalWidth'), 'About page shows the photo')
    ok(b.js('[...document.querySelectorAll("a")].some(a=>a.href.includes("linkedin.com/in/"))'), 'About page links LinkedIn')
    b.shot(f'{S}/ui-about.png')

    # outline scroll-spy
    b.go('/build/phase-6-recovery/')
    b.js('document.getElementById(document.querySelectorAll(".prose h2[id]")[3].id).scrollIntoView()')
    time.sleep(0.6); b.drain(0.2)
    cur = b.js('(document.querySelector("[data-toc] a[aria-current]")||{}).textContent')
    want = b.js('document.querySelectorAll(".prose h2[id]")[3].textContent.replace(/#$/,"")')
    ok(cur and cur.strip() == want.strip(), f'outline highlights section being read: {cur!r} vs {want!r}')

    # copy button
    b.cmd('Browser.grantPermissions', permissions=['clipboardReadWrite', 'clipboardSanitizedWrite'], origin='http://127.0.0.1:1313')
    b.go('/build/phase-6-recovery/')
    b.js('window.scrollTo(0,0)')
    b.click('figure.code .copy')
    clip = b.js('navigator.clipboard.readText()')
    want = b.js('document.querySelector("figure.code pre").innerText.replace(/\\n$/,"")')
    ok(clip == want, f'copy button copies the code ({len(clip or "")} chars)')
    ok(b.js('document.querySelector("figure.code .copy .copy-label").textContent') == 'Copied', 'copy button says Copied')

    # search via "/" key
    b.go('/lab/')
    b.key('/', 'Slash', '/', kc=191)
    ok(b.js('document.querySelector("dialog.search").open'), '"/" opens search')
    ok(b.js('document.querySelector("#search-input").value') == '', '"/" is not typed into the search box')
    b.type('krbtgt')
    time.sleep(0.5)
    res = b.js('[...document.querySelectorAll(".sr")].map(a=>a.querySelector(".sr-title").textContent)')
    ok(res and 'krbtgt' in res[0].lower(), f'search "krbtgt" first result: {res[:3]}')
    b.shot(f'{S}/ui-search.png')
    b.key('ArrowDown', kc=40)
    ok(b.js('document.querySelectorAll(".sr")[1].getAttribute("aria-selected")') == 'true', 'arrow down moves selection')
    b.key('Escape', kc=27)
    ok(not b.js('document.querySelector("dialog.search").open'), 'Esc closes search')
    b.key('k', 'KeyK', mods=2, kc=75)
    ok(b.js('document.querySelector("dialog.search").open'), 'Ctrl+K opens search')
    b.type('usn rollback'); time.sleep(0.4)
    b.key('Enter', text='\r', kc=13); time.sleep(1.0); b.drain(0.5)
    ok('phase-6' in b.js('location.pathname') and b.js('location.hash'), f'Enter opens result: {b.js("location.pathname+location.hash")}')

    # phone: drawer
    b.viewport(390, 844, True)
    b.go('/build/phase-4-policy/')
    ok(b.js('!document.querySelector(".nav-toggle").hidden'), 'menu button visible on phone')
    ok(b.js('getComputedStyle(document.querySelector("#sidebar")).visibility') == 'hidden', 'sidebar hidden on phone')
    b.click('.nav-toggle'); time.sleep(0.4)
    ok(b.js('document.body.classList.contains("nav-open") && getComputedStyle(document.querySelector("#sidebar")).visibility=="visible"'), 'menu opens the drawer')
    b.shot(f'{S}/ui-phone-drawer.png')
    b.key('Escape', kc=27); time.sleep(0.3)
    ok(b.js('!document.body.classList.contains("nav-open")'), 'Esc closes the drawer')
    b.click('.toc-inline summary'); time.sleep(0.2)
    ok(b.js('document.querySelector(".toc-inline").open'), 'inline outline opens on phone')
    b.shot(f'{S}/ui-phone-toc.png')

    # footer
    b.viewport(1440, 900)
    b.go('/lessons/')
    b.js('window.scrollTo(0, document.documentElement.scrollHeight)'); time.sleep(0.3)
    b.shot(f'{S}/ui-footer.png')
    b.viewport(390, 844, True); b.go('/lessons/')
    b.js('window.scrollTo(0, document.documentElement.scrollHeight)'); time.sleep(0.3)
    b.shot(f'{S}/ui-footer-phone.png')
    b.viewport(390, 844, True); b.go('/')
    b.shot(f'{S}/ui-home-phone.png', full=True)
    # progress tracker persists; 404 page; diagrams use the site palette
    b.viewport(1440, 900); b.scheme('light')
    b.go('/build/appendix-d-progress-tracker/')
    b.js('localStorage.clear()'); b.go('/build/appendix-d-progress-tracker/')
    b.click('.prose li.task input'); b.go('/build/appendix-d-progress-tracker/')
    ok(b.js('document.querySelector(".tracker-count").textContent').startswith('1 of'), 'tracker tick survives a reload')
    b.js('localStorage.clear()')
    b.go('/no-such-page/'); b.errors()
    ok(b.js('document.title').startswith('404'), '404 page served for a missing URL')
    b.go('/findings/')
    ok(b.js('getComputedStyle(document.querySelector(".dg .box")).fill') == 'rgb(16, 20, 31)', 'diagrams use the site palette')
    # phone: Wrap appears only on overflowing code, applies to all, and is remembered
    b.viewport(390, 844, True); b.go('/build/phase-6-recovery/')
    n_over = b.js('document.querySelectorAll("figure.code.overflows").length')
    n_btn = b.js('[...document.querySelectorAll(".wrap-toggle")].filter(x=>!x.hidden).length')
    ok(n_over > 0 and n_over == n_btn, f'Wrap button on exactly the {n_over} overflowing blocks')
    b.js('document.querySelector("figure.code.overflows .wrap-toggle").click()')
    ok(b.js('document.querySelectorAll("figure.code.wrapped").length') == n_over, 'Wrap applies to every long block')
    b.go('/build/phase-6-recovery/')
    ok(b.js('document.querySelectorAll("figure.code.wrapped").length') == n_over, 'Wrap choice remembered')
    ok(b.js('document.documentElement.scrollWidth <= document.documentElement.clientWidth'), 'no sideways page scroll with wrap on')
    b.shot(f'{S}/ui-phone-wrap.png')
    b.js('localStorage.removeItem("codewrap")')
    # light mode: optional, remembered, dark stays the default
    b.viewport(1440, 900); b.js('localStorage.clear()'); b.go('/findings/')
    ok(b.js('document.documentElement.dataset.theme') in (None, ''), 'dark is the default')
    b.js('document.querySelector("#sidebar [data-theme-toggle]").click()')
    ok(b.js('getComputedStyle(document.body).backgroundColor') == 'rgb(247, 248, 251)', 'Light mode button switches to light')
    b.go('/lab/')
    ok(b.js('document.documentElement.dataset.theme') == 'light', 'light mode remembered on the next page')
    b.shot(f'{S}/ui-light-lab.png')
    b.go('/build/phase-6-recovery/'); b.shot(f'{S}/ui-light-doc.png')
    b.js('document.querySelector("#sidebar [data-theme-toggle]").click()')
    ok(b.js('getComputedStyle(document.body).backgroundColor') == 'rgb(5, 7, 15)', 'Dark mode button switches back')
    b.js('localStorage.clear()')
    # home diagram: every segment links to its page
    b.go('/')
    hrefs = b.js('[...document.querySelectorAll(".hero-map a.dg-node")].map(a=>a.getAttribute("href"))')
    ok(hrefs == ['/firewall/', '/build/phase-5-services/', '/lab/#networks', '/audit/', '/build/phase-7-attack/'], f'diagram segments link to pages: {hrefs}')
    ok(b.js('(()=>{const h=document.querySelector(".intro-title");return Math.round(h.getBoundingClientRect().height/parseFloat(getComputedStyle(h).lineHeight))})()') == 2, 'hero headline on two lines')
    print('leftover errors:', b.errors())
finally:
    b.close()
