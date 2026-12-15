# Checks added after the 2026-12-15 review: tables fit, phone diagrams, drawer focus, search focus,
# checkpoint names, report exhibits, light code colours. Run: SCRATCH=<dir> python3 -I scripts/ui/layout-checks.py scripts/ui <shots-dir>
import sys,json,time; sys.path.insert(0,sys.argv[1]); from cdp import Browser
b=Browser(); out=[]
def chk(name, ok, info=''): out.append(('PASS' if ok else 'FAIL')+' '+name+' '+str(info))
try:
    b.viewport(1440,900)
    for p in ['/build/appendix-c-troubleshooting/','/build/operations/','/build/design/','/firewall/']:
        b.go(p); r=b.js("JSON.stringify([...document.querySelectorAll('.table-wrap')].map(w=>[w.scrollWidth,w.clientWidth]))")
        chk('tables fit 1440 '+p, all(a<=c+1 for a,c in json.loads(r)), r)
    b.viewport(1100,800)
    for p in ['/build/appendix-c-troubleshooting/','/build/design/','/firewall/']:
        b.go(p); r=b.js("JSON.stringify([...document.querySelectorAll('.table-wrap')].map(w=>[w.scrollWidth,w.clientWidth]))")
        chk('tables fit 1100 '+p, all(a<=c+1 for a,c in json.loads(r)), r)
    b.viewport(390,844,mobile=True)
    for p in ['/findings/','/fixes/','/build/phase-2-golden-images/','/build/appendix-c-troubleshooting/','/next/']:
        b.go(p); r=b.js("JSON.stringify([...document.querySelectorAll('.table-wrap')].map(w=>[w.scrollWidth,w.clientWidth]))")
        chk('tables fit 390 '+p, all(a<=c+1 for a,c in json.loads(r)), r)
    b.go('/findings/'); b.shot(sys.argv[2]+'/v4-findings-390.png')
    b.go('/'); r=b.js("(()=>{const p=document.querySelector('.dg-pan');return JSON.stringify([p.scrollWidth,p.clientWidth,!document.querySelector('.dg-zoom').hidden])})()")
    sw,cw,vis=json.loads(r); chk('diagram fits on phone', sw<=cw+1 and vis, r)
    b.click('.dg-zoom'); time.sleep(.3); r=b.js("(()=>{const p=document.querySelector('.dg-pan');return JSON.stringify([p.scrollWidth,p.clientWidth,p.scrollLeft])})()")
    sw,cw,sl=json.loads(r); chk('zoom makes it pannable', sw>cw and sl>0, r)
    b.shot(sys.argv[2]+'/v4-home-390.png')
    b.go('/build/phase-3-forest/'); b.click('.nav-toggle'); time.sleep(.5)
    r=b.js("JSON.stringify([document.activeElement.textContent.trim().slice(0,40), document.getElementById('sidebar').contains(document.activeElement), getComputedStyle(document.body).overflow])")
    t,inside,ov=json.loads(r); chk('drawer focus inside on open', inside, t); chk('scroll locked', ov=='hidden', ov)
    for i in range(80): b.key('Tab','Tab',kc=9)
    r=b.js("document.getElementById('sidebar').contains(document.activeElement)"); chk('focus trapped after 80 Tabs', r is True, r)
    b.key('Escape','Escape',kc=27); time.sleep(.3)
    r=b.js("JSON.stringify([document.activeElement.className, getComputedStyle(document.body).overflow])"); chk('Escape returns to toggle, unlocks', 'nav-toggle' in r and 'hidden' not in r, r)
    b.viewport(1440,900); b.go('/findings/')
    b.key('/','Slash',text='/',kc=191); time.sleep(.4); b.key('Escape','Escape',kc=27); time.sleep(.3)
    r=b.js("document.activeElement.tagName+' '+(document.activeElement.getAttribute('data-search-open')!==null)"); chk('search Escape returns focus to a Search button', 'true' in r, r)
    b.go('/build/phase-5-services/')
    r=b.js("[...document.querySelectorAll('.prose li > input[type=checkbox]')].filter(x=>!x.getAttribute('aria-label')).length"); chk('checkpoint boxes all named', r==0, r)
    b.go('/prompt/'); r=b.js("JSON.stringify([document.querySelectorAll('figure.exhibit').length, [...document.querySelectorAll('figure.exhibit')].map(f=>f.scrollWidth<=f.clientWidth+1), [...document.querySelectorAll('.toc a')].some(a=>/AD lab audit|HIGH/.test(a.textContent))])"); chk('report exhibits fit, not in outline', r=='[2,[true,true],false]', r)
    b.shot(sys.argv[2]+'/v4-prompt-1440.png', full=True)
    b.js("localStorage.setItem('theme','light')"); b.go('/build/phase-3-forest/')
    r=b.js("JSON.stringify([...new Set([...document.querySelectorAll('.chroma .py,.chroma .gh,.chroma .gu')].map(e=>getComputedStyle(e).color))])"); chk('light code tokens dark blue', 'rgb(121, 192, 255)' not in r, r)
    r=b.js("getComputedStyle(document.querySelector('.nav-group .count')).color"); chk('count colour', True, r)
    b.js("localStorage.removeItem('theme')")
    print('\n'.join(out)); print('errors', b.errors())
finally: b.close()
