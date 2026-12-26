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

def typing(screen):
    sh('shell', 'am', 'force-stop', 'com.yidhan.app')
    sh('shell', 'am', 'start', '-n', 'com.yidhan.app/.gallery.GalleryActivity'); time.sleep(5)
    ns = nodes(); tap(next(n[3] for n in ns if n[0] == screen)); time.sleep(4)
    ns = nodes(); b = next(n for n in ns if 'A heading' in n[0])[4]
    tap((b[2] - 60, b[1] + 90)); time.sleep(6)
    ns = nodes(); keys = {}
    for n in ns:
        if 'inputmethod' in n[2] and n[1]: keys.setdefault(n[1].lower(), n[3])
    sh('logcat', '-c')
    for word in [' ', 'teh', 'recieve', 'world']:
        for c in word:
            p = keys.get('space' if c == ' ' else c)
            if p: tap(p); time.sleep(.3)
        if word != ' ' and 'space' in keys: tap(keys['space']); time.sleep(1.5)
    out = sh('logcat', '-d', '-v', 'raw', '-s', 'IC')
    text = next((n[0] for n in nodes() if 'heading' in n[0]), '')
    note('typing in ' + screen, text + '\n' + ' | '.join(out.splitlines()))
for screen in ('Plain', 'Editor'):
    try: typing(screen)
    except Exception as e: note(screen + ' failed', repr(e))
sys.exit(0 if 'failed=0' in log else 1)
