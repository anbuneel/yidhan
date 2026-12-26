#!/usr/bin/env bash
# Runs KeystoreBiometricStoreTest on the one connected emulator (not a phone): sets a PIN, adds a
# fingerprint through Settings, and touches the emulated sensor while the tests show prompts.
# Use a throwaway emulator. Run from android/, after:
#   ./gradlew :app:assembleDebug :app:assembleDebugAndroidTest
set -euo pipefail

PIN=1111
CLASS=com.yidhan.app.biometric.KeystoreBiometricStoreTest
sdk=$(adb shell getprop ro.build.version.sdk | tr -d '\r')

enrolled() { adb shell dumpsys fingerprint | grep -o '"count":[0-9]*' | head -1 | cut -d: -f2; }

screen() { adb exec-out uiautomator dump /dev/tty 2>/dev/null | sed 's/<node/\n<node/g' || true; }

# Taps the first control whose text is one of $1.
tap() {
  local bounds
  bounds=$(grep -iE "text=\"($1)\"" <<<"$2" | grep -oE 'bounds="\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]"' | head -1 | grep -oE '[0-9]+' | tr '\n' ' ') || true
  [ -n "$bounds" ] || return 1
  read -r x1 y1 x2 y2 <<<"$bounds"
  adb shell input tap $(((x1 + x2) / 2)) $(((y1 + y2) / 2))
}

# Adds fingerprint number $1, by pressing whatever Settings shows until the count goes up.
enrol() {
  local action=android.settings.FINGERPRINT_ENROLL before now shown
  before=$(enrolled); before=${before:-0}
  if [ "$sdk" -ge 30 ]; then
    action=android.settings.BIOMETRIC_ENROLL
    # It closes at once when a fingerprint is already there.
    if [ "$before" -gt 0 ]; then action=android.settings.FINGERPRINT_SETTINGS; fi
  fi
  # Or the page from last time comes back.
  adb shell am force-stop com.android.settings
  adb shell am start -W -a "$action" >/dev/null
  for _ in $(seq 60); do
    now=$(enrolled)
    if [ "${now:-0}" -gt "$before" ]; then
      echo "Fingerprints: $now"
      adb shell input keyevent HOME
      return
    fi
    shown=$(screen)
    if grep -q 'password="true"' <<<"$shown"; then
      adb shell input text "$PIN" && adb shell input keyevent ENTER
    else
      tap 'I agree|Agree|More|Next|Continue|Start|Add fingerprint|Add another fingerprint|Fingerprint Unlock|Pixel Imprint' "$shown" || true
      adb emu finger touch "$1" >/dev/null
      sleep 0.4
      adb emu finger remove >/dev/null
    fi
    sleep 0.6
  done
  echo "No fingerprint was added. On screen:" >&2
  grep -oE 'text="[^"]+"' <<<"$shown" >&2 || true
  return 1
}

run() {
  local output
  output=$(adb shell am instrument -w -e class "$CLASS#$1" com.yidhan.app.test/androidx.test.runner.AndroidJUnitRunner)
  echo "$output"
  grep -q '^OK (1 test)' <<<"$output"
}

adb install -r -t app/build/outputs/apk/debug/app-debug.apk
adb install -r -t app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk
adb shell locksettings set-pin "$PIN"
enrol 1

# Touches the sensor every two seconds while a prompt may be up.
(while sleep 2; do adb emu finger touch 1; sleep 0.3; adb emu finger remove; done) >/dev/null 2>&1 &
touches=$!
trap 'kill $touches 2>/dev/null || true' EXIT
run storesOpensAndDeletes
run step1Stores
run step2OpensAfterAColdStart
kill $touches

if [ "$sdk" -eq 28 ]; then
  # Android 9 notices a new fingerprint by the sensor's own number (getAuthenticatorId), and
  # that emulator's sensor keeps the same one.
  echo "Skipped on Android 9: a new fingerprint destroys the key"
else
  enrol 2
  run step3ANewFingerprintDestroyedTheKey
fi
echo "All passed on API $sdk"
