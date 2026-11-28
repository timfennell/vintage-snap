# Vintage Click sources (vendored)

Copied unmodified from `~/Documents/splat_camera/Sources/SplatCamera` at the
commit in `VC_REVISION`, so the lenses, film stocks, filters, flare rows and
camera maths match the game exactly. Don't edit these files: put iOS additions
in `VintageSnap/Optics/` as extensions, and run `scripts/sync_vc.sh` to see
what changed in VC since the last copy (`--copy` takes the new versions).

`VCShims.swift` defines the few names these files take from VC's other sources
(`tungsten` from Lights.swift).
