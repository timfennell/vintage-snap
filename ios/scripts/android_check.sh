#!/bin/zsh
# Runs the Android app's test hooks on one negative and pulls the results for comparison
# with the iOS port (VS_DUMP). Restarts Vintage Snap on the Android phone: ask Tim first.
#   scripts/android_check.sh R001_F01_154320
set -e
NEG=${1:?negative name}
D="/Volumes/Mike 1/vintage_snap_ios/test_roll/compare"
DEV=/sdcard/Android/data/app.vintagesnap/files/tests
run() {
    adb logcat -c
    adb shell am start -S -n app.vintagesnap/app.relens.ui.MainActivity --es $1 $NEG >/dev/null
    for i in {1..90}; do sleep 2; adb logcat -d | grep -q "$1 $NEG" && break; done
    adb logcat -d | grep "$1 $NEG"
}
run rawdev
adb pull $DEV/rawdev_$NEG.f16 "$D/android_$NEG.f16" >/dev/null
run depthtest
for f in depth metric jbu; do adb pull $DEV/${f}_$NEG.f32 "$D/android_${f}_$NEG.f32" >/dev/null 2>&1 || true; done
adb pull $DEV/depth_$NEG.f32.json "$D/android_depth_$NEG.f32.json" >/dev/null
# The relensed picture after the gather (35 mm f/1.4 at the test roll's crop, focus at the centre).
# Arguments with spaces go through the phone's shell: quote them inside the one string.
adb logcat -c
adb shell "am start -S -n app.vintagesnap/app.relens.ui.MainActivity --es redevelop $NEG --es lens 'Kor 35mm' --ef f 1.4 --ef crop 1.4583333 --ez dumpgather true --ez noplate true" >/dev/null
for i in {1..90}; do sleep 2; adb logcat -d | grep -q "redevelop $NEG" && break; done
adb pull $DEV/lens_$NEG.f16 "$D/android_lens_$NEG.f16" >/dev/null
adb pull $DEV/lens_$NEG.f16.json "$D/android_lens_$NEG.f16.json" >/dev/null
echo "pulled into $D"
