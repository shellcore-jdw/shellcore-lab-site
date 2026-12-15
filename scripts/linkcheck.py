#!/usr/bin/env python3
"""Check internal links, #fragments and images in the built site (public/). Stdlib only."""
import os, sys
from html.parser import HTMLParser
from urllib.parse import urlsplit, unquote

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'public')

class Page(HTMLParser):
    def __init__(self):
        super().__init__(); self.ids = set(); self.refs = []
    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if a.get('id'): self.ids.add(a['id'])
        for k in ('href', 'src'):
            if a.get(k): self.refs.append((tag, a[k]))

def target(base_dir, path):
    p = os.path.normpath(os.path.join(ROOT, path.lstrip('/')) if path.startswith('/') else os.path.join(base_dir, path))
    if os.path.isdir(p): p = os.path.join(p, 'index.html')
    return p

pages = {}
for d, _, files in os.walk(ROOT):
    for f in files:
        if f.endswith('.html'):
            fp = os.path.join(d, f); pg = Page()
            with open(fp, encoding='utf-8') as fh: pg.feed(fh.read())
            pages[os.path.normpath(fp)] = pg
errors = 0
for fp, pg in pages.items():
    for tag, ref in pg.refs:
        u = urlsplit(ref)
        if u.scheme or u.netloc or ref.startswith(('mailto:', 'tel:', 'data:')): continue
        dest = target(os.path.dirname(fp), unquote(u.path)) if u.path else fp
        rel = os.path.relpath(fp, ROOT)
        if not os.path.exists(dest):
            print(f'BROKEN  {rel}: <{tag}> {ref}'); errors += 1; continue
        if u.fragment and dest.endswith('.html'):
            ids = pages[dest].ids if dest in pages else set()
            if u.fragment not in ids:
                print(f'NO-ID   {rel}: {ref}'); errors += 1
print(f'linkcheck: {len(pages)} pages, {errors} problem(s)')
sys.exit(1 if errors else 0)
