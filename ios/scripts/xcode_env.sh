#!/bin/zsh
# Xcode lives in an APFS disk image on Mike 1 (Mike 1 itself is exFAT, which can't hold Xcode).
# Mount it if needed and print the DEVELOPER_DIR to use:
#   eval "$(scripts/xcode_env.sh)"; xcodebuild ...
# When Mike 1 drops off USB for a moment (it has, when a phone is plugged in), the image stays
# attached but unmounted ("no mountable file systems"): detach that stale attachment and retry.
set -e
IMG="/Volumes/Mike 1/XcodeDisk.sparsebundle"
if [[ ! -d /Volumes/XcodeDisk ]]; then
    if ! hdiutil attach -quiet "$IMG" 2>/dev/null; then
        stale=$(hdiutil info | awk -v img="$IMG" '$0 ~ "image-path *: " img {f=1} f && /^\/dev\/disk[0-9]+[ \t]/ {print $1; exit}')
        [[ -n "$stale" ]] && hdiutil detach -quiet "$stale" >&2 || true
        sleep 1
        hdiutil attach -quiet "$IMG"
    fi
fi
APP=$(ls -d /Volumes/XcodeDisk/Xcode*.app | head -1)
echo "export DEVELOPER_DIR=\"$APP/Contents/Developer\""
