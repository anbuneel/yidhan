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
for _ in range(60):
    time.sleep(3)
    log = sh('logcat', '-d', '-v', 'raw', '-s', 'EditorSelfCheck', 'AndroidRuntime')
    if 'DONE' in log or 'FATAL' in log: break
note('selfcheck', log)
try:
    note('ime', sh('shell', 'settings', 'get', 'secure', 'default_input_method'))
    sh('shell', 'am', 'force-stop', 'com.yidhan.app')
    sh('shell', 'am', 'start', '-n', 'com.yidhan.app/.gallery.GalleryActivity'); time.sleep(5)
    ns = nodes(); tap(next(n[3] for n in ns if n[0] == 'Editor')); time.sleep(4)
    ns = nodes(); field = next(n for n in ns if 'A heading' in n[0])
    b = field[4]; tap((b[0] + (b[2]-b[0])//2, b[1] + 90)); time.sleep(8)
    ns = nodes()
    note('keyboard nodes', '\n'.join(f'{n[0]!r} {n[1]!r} {n[2]} {n[4]}' for n in ns if n[2] != 'com.yidhan.app')[:5000])
    keys = {}
    for n in ns:
        if n[2] == 'com.yidhan.app' or n[2] == 'com.android.systemui': continue
        for label in (n[0], n[1]):
            if label: keys.setdefault(label.lower(), n[3])
    steps = []
    for word in ['helo', 'teh', 'world']:
        for c in word:
            if c in keys: tap(keys[c]); time.sleep(.3)
        steps.append(f'after {word}: {saved(nodes())}')
        space = keys.get('space') or keys.get(' ')
        if space: tap(space); time.sleep(1)
        steps.append(f'after space: {saved(nodes())}')
    note('typed with the keyboard', '\n'.join(steps))
except Exception as e:
    note('keyboard failed', repr(e))
sys.exit(0 if 'failed=0' in log else 1)
