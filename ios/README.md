# Vintage Snap for iOS

Real photos through Vintage Click's simulated vintage lenses and film stocks:
the iOS port of [Vintage Snap](https://github.com/timfennell/vintage-snap)
(Android). Swift, SwiftUI, Metal, AVFoundation. Early work: see `docs/PLAN.md`.

## Build

Open `VintageSnap.xcodeproj` in Xcode 26, choose your team under Signing, and run on an iPhone.

From the command line (on Tim's Mac, Xcode lives in a disk image on Mike 1;
`scripts/xcode_env.sh` mounts it and sets `DEVELOPER_DIR`):

    eval "$(scripts/xcode_env.sh)"
    xcodebuild -project VintageSnap.xcodeproj -scheme VintageSnap \
      -destination 'generic/platform=iOS' -derivedDataPath /Volumes/XcodeDisk/DerivedData/VintageSnap \
      CODE_SIGNING_ALLOWED=NO build

`VintageSnap/VC` holds sources copied from Vintage Click (`scripts/sync_vc.sh`
compares them with VC; `scripts/typecheck_vc.sh` checks them without Xcode).

## Installing a test build (no App Store)

Vintage Snap is GitHub-only: there is no App Store or TestFlight build. A release is an
unsigned `.ipa` (`scripts/build_ipa.sh`) that you sign with your own Apple ID when you install it:

1. Install a sideloading tool on your computer: **AltStore** (altstore.io), **SideStore** or
   **Sideloadly**.
2. Open the `.ipa` from the GitHub release with it and sign in with your Apple ID; it signs the
   app for your phone and installs it.
3. On the iPhone: Settings › General › VPN & Device Management › trust your Apple ID; for a
   developer-signed app iOS also asks to turn on Developer Mode (Settings › Privacy & Security).
4. A free Apple ID's signature lasts 7 days: refresh it in the tool (AltStore can do it over
   Wi-Fi) or reinstall. Free IDs can have only a few sideloaded apps at once.

The depth models (Depth Anything V2 Small, Apache-2.0; Metric3D v2 ViT-Small, BSD-2) are
compiled into the app at build time from `scripts/convert_depth.py` / `convert_metric3d.py`
output (`scripts/bundle_models.sh`), so the `.ipa` is about 190 MB. ML upres uses Real-ESRGAN's
realesr-general-x4v3 (BSD-3-Clause, `licenses/Real-ESRGAN-BSD-3-Clause.txt`), converted by
`scripts/convert_upres.py`.

## Licence

Relensed images are computational photographs and may be flagged by AI detectors

GPL-3.0 (`LICENSE`). Jost is under the SIL Open Font License (`licenses/Jost-OFL.txt`).
