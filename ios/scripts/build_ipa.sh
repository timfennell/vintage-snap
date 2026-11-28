#!/bin/zsh
# Builds an unsigned Release .ipa for GitHub releases (no Apple developer account: users
# sideload it with AltStore, SideStore or Sideloadly, which sign it with their own Apple ID).
#   scripts/build_ipa.sh            -> /Volumes/XcodeDisk/build/VintageSnap-<version>.ipa
set -e
cd "$(dirname "$0")/.."
eval "$(scripts/xcode_env.sh)"
OUT=${OUT:-/Volumes/XcodeDisk/build}
DD=/Volumes/XcodeDisk/DerivedData/VintageSnapRelease
mkdir -p "$OUT"
xcodebuild -project VintageSnap.xcodeproj -scheme VintageSnap -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$DD" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build | grep -E 'error|BUILD' || true
APP="$DD/Build/Products/Release-iphoneos/Vintage Snap.app"
[[ -d "$APP" ]] || { echo "no app built"; exit 1; }
VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Info.plist")
STAGE=$(mktemp -d)
mkdir -p "$STAGE/Payload"
cp -R "$APP" "$STAGE/Payload/"
IPA="$OUT/VintageSnap-$VERSION.ipa"
rm -f "$IPA"
(cd "$STAGE" && zip -qry "$IPA" Payload)
rm -r "$STAGE"
echo "built $IPA ($(du -h "$IPA" | cut -f1))"
