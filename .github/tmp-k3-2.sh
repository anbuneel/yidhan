#!/bin/bash
# Temporary: what the screen capture and the app switcher show of the app.
mkdir -p shots
ui() { adb exec-out uiautomator dump /dev/tty 2>/dev/null | grep -o 'text="[^"]\+"\|content-desc="[^"]\+"' | sort -u | tr '\n' ' '; echo; }
shot() { adb exec-out screencap -p > "shots/$1.png"; python3 -c "
import sys
from PIL import Image
i=Image.open('shots/$1.png').convert('RGB'); c=i.getcolors(1<<24); print('SHOT $1', i.size, 'colours', len(c), 'most common', sorted(c)[-3:])"; }
pip install -q pillow
adb install -r android/app/build/outputs/apk/debug/app-debug.apk
adb logcat -c
shot launcher-control
adb shell am start -W -n com.yidhan.app/.MainActivity; sleep 5
echo "== main"; ui; shot main
adb shell am start -W -n com.yidhan.app/.gallery.GalleryActivity; sleep 5
tap() { # finds a node by its text and taps its middle, scrolling down until it shows
  for i in 1 2 3 4 5 6 7 8; do
    b=$(adb exec-out uiautomator dump /dev/tty 2>/dev/null | grep -o "\(text\|content-desc\)=\"$1\"[^>]*bounds=\"[^\"]*\"" | head -1 | grep -o '\[[0-9]*,[0-9]*\]\[[0-9]*,[0-9]*\]')
    if [ -n "$b" ]; then
      read -r x1 y1 x2 y2 <<< "$(echo "$b" | tr -c '0-9\n' ' ')"
      adb shell input tap $(((x1+x2)/2)) $(((y1+y2)/2)); sleep 3; echo "tapped $1"; return
    fi
    adb shell input swipe 300 900 300 400 300; sleep 1
  done; echo "NOT FOUND $1"; }
tap 'Library: notes'
echo "== library"; ui; shot library
echo "== windows"; adb shell dumpsys window windows | grep -E 'Window #|fl=' | grep -A1 'com.yidhan'
tap 'Refresh, lock or sign out'
echo "== menu"; ui; shot menu
echo "== windows with the menu"; adb shell dumpsys window windows | grep -E 'Window #|fl=' | grep -A1 'yidhan\|PopupWindow\|Popup'
adb shell input keyevent KEYCODE_BACK; sleep 1
adb shell input keyevent KEYCODE_APP_SWITCH; sleep 4
echo "== switcher"; ui; shot switcher
echo "== crashes"; adb logcat -d -b crash | tail -40
true
