#!/bin/zsh
# Exits 0 only when the test iPhone is connected by USB cable (Tim: use the phone only when it's
# plugged in, never over Wi-Fi). Run before any devicectl install / launch / screenshot / copy:
#   scripts/phone_wired.sh && xcrun devicectl ...
D="${VS_PHONE:-$(cat "$(dirname "$0")/../Config/Phone.local" 2>/dev/null)}"   # the test phone (Config/Phone.local, not shared)
t=$(xcrun devicectl device info details --device "$D" 2>/dev/null | sed -n 's/.*Transport Type: *//p' | head -1)
if [[ "$t" == "wired" ]]; then exit 0; fi
echo "phone not plugged in (transport: ${t:-unreachable}): leaving it alone" >&2
exit 1
