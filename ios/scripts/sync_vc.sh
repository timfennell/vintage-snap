#!/bin/zsh
# Compare the vendored Vintage Click sources with VC's latest commit.
#   scripts/sync_vc.sh          list what changed
#   scripts/sync_vc.sh --copy   take VC's committed versions and record the revision
set -e
cd "$(dirname "$0")/.."
VC=${VC:-$HOME/Documents/splat_camera}
DEST=VintageSnap/VC
OLD=$(cat $DEST/VC_REVISION)
NEW=$(git -C "$VC" rev-parse HEAD)
FILES=(Lens FilmStock Filters CameraBody SpectraData DNG Exif)
echo "vendored at $OLD, VC at $NEW"
for f in $FILES; do
    if ! git -C "$VC" show "HEAD:Sources/SplatCamera/$f.swift" | cmp -s - "$DEST/$f.swift"; then
        echo "changed: $f.swift"
        [[ $1 == --copy ]] && git -C "$VC" show "HEAD:Sources/SplatCamera/$f.swift" > "$DEST/$f.swift"
    fi
done
[[ $1 == --copy ]] && echo $NEW > $DEST/VC_REVISION
exit 0
