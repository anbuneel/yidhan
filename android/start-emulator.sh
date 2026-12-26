#!/usr/bin/env bash
# Downloads a system image, starts an emulator with it and no window, and returns once Android
# has started. CI uses it (.github/workflows/android.yml); it works on any Linux PC with KVM.
#
#   ./start-emulator.sh 'system-images;android-28;default;x86_64'
set -euo pipefail
image=$1
shift # The rest goes to the emulator.
tools="$ANDROID_HOME/cmdline-tools/latest/bin"
adb="$ANDROID_HOME/platform-tools/adb"
# Both tools read it. Left alone they can disagree on the folder, as on GitHub's runners.
export ANDROID_AVD_HOME="${ANDROID_AVD_HOME:-$HOME/.android/avd}"
mkdir -p "$ANDROID_AVD_HOME"

# "yes" is stopped when sdkmanager ends, which pipefail would report as a failure.
(yes || true) | "$tools/sdkmanager" --install "$image" emulator > /dev/null
echo no | "$tools/avdmanager" create avd --force --name yidhan --package "$image" --device pixel_2

"$ANDROID_HOME/emulator/emulator" -avd yidhan -no-window -no-audio -no-boot-anim -no-snapshot \
    -gpu swiftshader_indirect "$@" > emulator.log 2>&1 &
emulator=$!

for _ in $(seq 300); do
    if [ "$("$adb" shell getprop sys.boot_completed 2> /dev/null | tr -d '\r')" = 1 ]; then
        "$adb" shell getprop ro.build.version.sdk
        exit 0
    fi
    kill -0 "$emulator" 2> /dev/null || break
    sleep 1
done
echo "The emulator did not start. The end of its log:" >&2
tail -40 emulator.log >&2
exit 1
