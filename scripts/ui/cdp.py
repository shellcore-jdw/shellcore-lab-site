#!/usr/bin/env python3
"""Minimal Chrome DevTools Protocol driver (stdlib only) for testing the local Hugo preview.
Only ever talks to 127.0.0.1. Usage: python3 -I cdp.py <script.json-ish steps in this file>"""
import base64, json, os, re, shutil, socket, struct, subprocess, sys, tempfile, time

HEADLESS = '/usr/lib64/chromium-browser/headless_shell'
BASE = 'http://127.0.0.1:1313'


class WS:
    def __init__(self, url):
        m = re.match(r'ws://([^:/]+):(\d+)(/.*)', url)
        host, port, path = m.group(1), int(m.group(2)), m.group(3)
        assert host in ('127.0.0.1', 'localhost')
        self.s = socket.create_connection((host, port))
        key = base64.b64encode(os.urandom(16)).decode()
        self.s.sendall((f'GET {path} HTTP/1.1\r\nHost: {host}:{port}\r\nUpgrade: websocket\r\n'
                        f'Connection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n').encode())
        buf = b''
        while b'\r\n\r\n' not in buf:
            buf += self.s.recv(4096)
        assert b' 101 ' in buf.split(b'\r\n')[0], buf[:200]
        self.rest = buf.split(b'\r\n\r\n', 1)[1]

    def _recv(self, n):
        while len(self.rest) < n:
            d = self.s.recv(1 << 20)
            if not d:
                raise EOFError
            self.rest += d
        out, self.rest = self.rest[:n], self.rest[n:]
        return out

    def send(self, text):
        data = text.encode()
        hdr = bytearray([0x81])
        n = len(data)
        if n < 126:
            hdr.append(0x80 | n)
        elif n < 65536:
            hdr.append(0x80 | 126); hdr += struct.pack('>H', n)
        else:
            hdr.append(0x80 | 127); hdr += struct.pack('>Q', n)
        mask = os.urandom(4)
        hdr += mask
        self.s.sendall(bytes(hdr) + bytes(b ^ mask[i % 4] for i, b in enumerate(data)))

    def recv(self):
        msg = b''
        while True:
            b1, b2 = self._recv(2)
            n = b2 & 0x7f
            if n == 126:
                n = struct.unpack('>H', self._recv(2))[0]
            elif n == 127:
                n = struct.unpack('>Q', self._recv(8))[0]
            payload = self._recv(n)
            op = b1 & 0x0f
            if op in (0x1, 0x0):
                msg += payload
                if b1 & 0x80:
                    return msg.decode()
            elif op == 0x9:
                pass


class Browser:
    def __init__(self):
        self.prof = tempfile.mkdtemp(prefix='cdp-prof-', dir=os.environ.get('SCRATCH', '/tmp'))
        self.p = subprocess.Popen([HEADLESS, '--headless', '--disable-gpu', '--hide-scrollbars', '--no-first-run',
                                   f'--user-data-dir={self.prof}', '--remote-debugging-address=127.0.0.1',
                                   '--remote-debugging-port=0', 'about:blank'],
                                  stderr=subprocess.PIPE, stdout=subprocess.DEVNULL, text=True)
        url = None
        t0 = time.time()
        while time.time() - t0 < 20:
            line = self.p.stderr.readline()
            m = re.search(r'DevTools listening on (ws://\S+)', line)
            if m:
                url = m.group(1); break
        assert url, 'no devtools url'
        port = int(re.match(r'ws://[^:]+:(\d+)', url).group(1))
        import urllib.request
        targets = json.load(urllib.request.urlopen(f'http://127.0.0.1:{port}/json/list'))
        page = [t for t in targets if t['type'] == 'page'][0]
        self.ws = WS(page['webSocketDebuggerUrl'])
        self.id = 0
        self.events = []
        for d in ('Page', 'Runtime', 'Log'):
            self.cmd(f'{d}.enable')

    def cmd(self, method, **params):
        self.id += 1
        my = self.id
        self.ws.send(json.dumps({'id': my, 'method': method, 'params': params}))
        while True:
            m = json.loads(self.ws.recv())
            if m.get('id') == my:
                if 'error' in m:
                    raise RuntimeError(f'{method}: {m["error"]}')
                return m.get('result', {})
            self.events.append(m)

    def drain(self, secs=0.3):
        self.ws.s.settimeout(secs)
        try:
            while True:
                self.events.append(json.loads(self.ws.recv()))
        except (socket.timeout, TimeoutError):
            pass
        finally:
            self.ws.s.settimeout(None)

    def errors(self):
        out = []
        for e in self.events:
            m, p = e.get('method'), e.get('params', {})
            if m == 'Runtime.exceptionThrown':
                d = p['exceptionDetails']
                out.append('EXC ' + (d.get('exception', {}).get('description') or d.get('text', ''))[:300])
            elif m == 'Runtime.consoleAPICalled' and p['type'] in ('error', 'warning', 'assert'):
                out.append('CONSOLE ' + ' '.join(str(a.get('value', a.get('description', ''))) for a in p['args'])[:300])
            elif m == 'Log.entryAdded' and p['entry']['level'] in ('error', 'warning'):
                out.append('LOG ' + p['entry']['text'][:300] + ' ' + p['entry'].get('url', ''))
        self.events = []
        return out

    def viewport(self, w, h, mobile=False):
        self.cmd('Emulation.setDeviceMetricsOverride', width=w, height=h, deviceScaleFactor=1, mobile=mobile)

    def scheme(self, s):
        self.cmd('Emulation.setEmulatedMedia', features=[{'name': 'prefers-color-scheme', 'value': s}])

    def go(self, path):
        self.cmd('Page.navigate', url=BASE + path)
        t0 = time.time()
        while time.time() - t0 < 15:
            if self.js('document.readyState') == 'complete':
                break
            time.sleep(0.1)
        self.drain(0.5)

    def js(self, expr):
        r = self.cmd('Runtime.evaluate', expression=expr, awaitPromise=True, returnByValue=True)
        if 'exceptionDetails' in r:
            raise RuntimeError(r['exceptionDetails'].get('exception', {}).get('description', r['exceptionDetails']))
        return r['result'].get('value')

    def key(self, key, code=None, text=None, mods=0, kc=0):
        base = dict(key=key, code=code or key, modifiers=mods, windowsVirtualKeyCode=kc)
        self.cmd('Input.dispatchKeyEvent', type='keyDown' if text else 'rawKeyDown', text=text or '', **base)
        self.cmd('Input.dispatchKeyEvent', type='keyUp', **base)
        self.drain(0.2)

    def type(self, s):
        for ch in s:
            self.cmd('Input.dispatchKeyEvent', type='char', text=ch)
        self.drain(0.3)

    def click(self, selector):
        box = self.js(f'(()=>{{const e=document.querySelector({json.dumps(selector)}); if(!e) return null; '
                      f'const r=e.getBoundingClientRect(); return [r.x+r.width/2, r.y+r.height/2]}})()')
        assert box, f'no element {selector}'
        for t in ('mousePressed', 'mouseReleased'):
            self.cmd('Input.dispatchMouseEvent', type=t, x=box[0], y=box[1], button='left', clickCount=1)
        self.drain(0.4)

    def shot(self, path, full=False):
        params = {'format': 'png'}
        if full:
            h = self.js('document.documentElement.scrollHeight')
            w = self.js('document.documentElement.clientWidth')
            params.update(captureBeyondViewport=True, clip={'x': 0, 'y': 0, 'width': w, 'height': h, 'scale': 1})
        data = self.cmd('Page.captureScreenshot', **params)['data']
        open(path, 'wb').write(base64.b64decode(data))

    def close(self):
        try:
            self.p.terminate(); self.p.wait(5)
        finally:
            shutil.rmtree(self.prof, ignore_errors=True)
