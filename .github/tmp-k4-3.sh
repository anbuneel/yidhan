mkdir -p shots
shot() { adb exec-out screencap -p > "shots/$1.png"; adb shell uiautomator dump --windows /sdcard/d.xml >/dev/null 2>&1 || adb shell uiautomator dump /sdcard/d.xml; adb pull /sdcard/d.xml "shots/$1.xml" >/dev/null; }
find() { python3 - "$1" "$2" <<'P'
import re,sys
s=open(f"shots/{sys.argv[1]}.xml").read()
m=re.search(r'text="%s"[^>]*?bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"'%re.escape(sys.argv[2]),s)
a=list(map(int,m.groups())); print((a[0]+a[2])//2,(a[1]+a[3])//2)
P
}
adb install -r android/app/build/outputs/apk/debug/app-debug.apk
adb logcat -c
adb shell am start -n com.yidhan.app/.gallery.GalleryActivity --ez EditorSelfCheck true
for i in $(seq 1 60); do sleep 3; adb logcat -d -s EditorSelfCheck AndroidRuntime > shots/selfcheck.txt; grep -q -E 'DONE|FATAL' shots/selfcheck.txt && break; done
cat shots/selfcheck.txt
shot selfcheck
adb shell settings get secure default_input_method | tee shots/ime.txt
adb shell am force-stop com.yidhan.app
adb shell am start -n com.yidhan.app/.gallery.GalleryActivity; sleep 5
shot gallery
adb shell input tap $(find gallery Editor); sleep 3
shot editor
adb shell input tap 540 900; sleep 6
shot keyboard
adb shell dumpsys window windows | grep -A25 InputMethod > shots/ime-window.txt
grep -q 'passed=10 failed=0' shots/selfcheck.txt
