import re, subprocess, sys, time, html
def sh(*a, t=120):
    try: return subprocess.run(['adb', *a], capture_output=True, text=True, timeout=t).stdout
    except subprocess.TimeoutExpired: return 'TIMEOUT'
def note(title, text):
    text = text[:6000].replace('%', '%25').replace('\r', '').replace('\n', '%0A')
    print(f'::notice title={title}::{text}', flush=True)
def nodes():
    sh('shell', 'rm', '-f', '/sdcard/d.xml')
    out = sh('shell', 'uiautomator', 'dump', '--windows', '/sdcard/d.xml')
    x = sh('shell', 'cat', '/sdcard/d.xml')
    if '<node' not in x:
        sh('shell', 'uiautomator', 'dump', '/sdcard/d.xml'); x = sh('shell', 'cat', '/sdcard/d.xml')
    found = []
    for m in re.finditer(r'<node [^>]*>', x):
        a = dict(re.findall(r'([\w-]+)="([^"]*)"', m[0]))
        b = list(map(int, re.findall(r'\d+', a.get('bounds', '')))) or [0]*4
        found.append((html.unescape(a.get('text', '')), html.unescape(a.get('content-desc', '')), a.get('package', ''), ((b[0]+b[2])//2, (b[1]+b[3])//2), b))
    return found
def tap(p): sh('shell', 'input', 'tap', str(p[0]), str(p[1]))
def saved(ns): return next((n[0] for n in ns if n[0].startswith(('<h1>', 'Not changed', '(composing)'))), None)

print(sh('install', '-r', 'android/app/build/outputs/apk/debug/app-debug.apk'))
sh('logcat', '-c')
sh('shell', 'am', 'start', '-n', 'com.yidhan.app/.gallery.GalleryActivity', '--ez', 'EditorSelfCheck', 'true')
log = ''
runs = []
for r in range(3):
    sh('shell', 'am', 'force-stop', 'com.yidhan.app'); sh('logcat', '-c')
    sh('shell', 'am', 'start', '-n', 'com.yidhan.app/.gallery.GalleryActivity', '--ez', 'EditorSelfCheck', 'true')
    for _ in range(60):
        time.sleep(3)
        log = sh('logcat', '-d', '-v', 'raw', '-s', 'EditorSelfCheck', 'AndroidRuntime')
        if 'DONE' in log or 'FATAL' in log: break
    runs.append('\n'.join(l for l in log.splitlines() if 'PASS' not in l))
note('selfcheck', '\n====\n'.join(runs))

def typing():
    sh('shell', 'am', 'force-stop', 'com.yidhan.app')
    sh('shell', 'am', 'start', '-n', 'com.yidhan.app/.gallery.GalleryActivity'); time.sleep(5)
    ns = nodes(); tap(next(n[3] for n in ns if n[0] == 'Editor')); time.sleep(4)
    ns = nodes(); b = next(n for n in ns if 'A heading' in n[0])[4]
    tap((b[2] - 60, b[1] + 90)); time.sleep(6)
    ns = nodes(); keys = {}
    for n in ns:
        if 'inputmethod' in n[2] and n[1]: keys.setdefault(n[1].lower(), n[3])
    guessed = 'q' not in keys
    if guessed:
        for y, x0, row in ((1719, 59, 'qwertyuiop'), (1857, 112, 'asdfghjkl'), (1995, 219, 'zxcvbnm')):
            for i, c in enumerate(row): keys[c] = (x0 + int(i * 106.8), y)
        keys['space'] = (540, 2137)
    seen = []
    def look(what):
        ns = nodes()
        seen.append(what + ': ' + str(saved(ns)) + ' / ' + next((n[0] for n in ns if n[0].startswith('A heading')), '')[:60].replace('\n', '|'))
    def word(w):
        for c in w: tap(keys[c]); time.sleep(.3)
    tap(keys['space']); word('see'); look('see'); tap(keys['space']); time.sleep(1)
    for bold in ('teh', 'recieve'):
        ns = nodes(); tap(next(n[3] for n in ns if n[0] == 'B')); time.sleep(1)
        word(bold); look('typed ' + bold); tap(keys['space']); time.sleep(1.5); look('space')
        ns = nodes(); tap(next(n[3] for n in ns if n[0] == 'B')); time.sleep(1)
        word('ok'); tap(keys['space']); time.sleep(1)
    look('end')
    for i in range(4):
        ns = nodes(); u = [n[3] for n in ns if n[0] == 'Undo']
        if u: tap(u[0]); time.sleep(1); look(f'undo {i + 1}')
    note('typing, keys guessed' if guessed else 'typing', '\n'.join(seen))
try: typing()
except Exception as e: note('typing failed', repr(e))
sys.exit(0 if all('failed=0' in r for r in runs) else 1)
