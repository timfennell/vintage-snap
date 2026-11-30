# Vintage Snap for iOS: plan (draft for Tim's approval, 2026-11-20)

A native iOS port of Vintage Snap (Android, `~/Documents/relens_android`, v0.1.1):
real photos through Vintage Click's simulated lenses and film, with the camera
body as the interface. Swift, SwiftUI, Metal, AVFoundation, Core ML, ARKit. GPL-3.0.

## Target and toolchain

- **Test phone: iPhone 13** (Tim, 2026-11-20): A15 with a 16-core Neural
  Engine, 4 GB RAM, wide 26 mm-equivalent 12 MP (f/1.6, sensor-shift
  stabilisation) + ultra-wide 13 mm 12 MP. No LiDAR, no ProRAW, no telephoto,
  no 48 MP sensor. Runs the latest iOS (26).
  Lens framing on it: the 13 mm ultra-wide (f36 about 13) for 16-24 mm lenses,
  the wide (f36 about 26) for 26 mm and up. At 4032 px across, an 85 mm crop
  leaves about 1.0 MP (borderline), and 105 mm and up fall below 1 MP and are
  hidden, unless the minimum drops for this phone (Tim decides after seeing
  prints). The real field-of-view numbers get measured in milestone 0.
  The phone isn't connected to this Mac yet. Xcode pairs with a phone once
  over USB, and after that it can use it over Wi-Fi.
- **Xcode 27.2 (iOS 27.2 SDK)** is installed in an APFS disk image on Mike 1
  (`XcodeDisk.sparsebundle`, mounted at `/Volumes/XcodeDisk`), because Mike 1
  is exFAT and the internal disk has 14 GB free. Build output goes in the
  image too. `scripts/xcode_env.sh` mounts it and sets `DEVELOPER_DIR`
  (no `xcode-select`). The skeleton builds cleanly (2026-11-20).
  The iOS Simulator runtime (~8 GB) is optional: the simulator has no camera,
  so it only helps with UI work.
- **Without the phone (from 2026-11-20): Mac Catalyst.** The same target
  runs natively on Tim's Mac ("Vintage Snap.app" for Mac Catalyst, signed to
  run locally), with no simulator runtime needed. Metal, Core ML (on the M-series Neural
  Engine) and SwiftUI are the real thing. The camera isn't (the Mac has no back cameras), so
  milestone 1 adds a **test roll**: still photos with depth and RAW DNGs fed
  through the same pipeline in place of the live camera. It lives at
  `/Volumes/Mike 1/vintage_snap_ios/test_roll` (private photos, never in the repo):
  246 Android camera DNGs with raw metadata, phone JPEGs, ultra-wide light maps,
  Android prints to compare against, and ARCore parallax sets with poses.
  CIRAWFilter decodes the Android DNGs as they are (checked 2026-11-20).
  **The Metal RAW developer matches Android's** on the same negative (Android's
  `--es rawdev` hook vs `VS_DUMP`, `scripts/compare_rawdev.py`): mean difference
  0.00008, worst 0.008, PSNR 69 dB, i.e. half-float rounding. Each later
  pass gets the same check against its Android twin.
  **Depth Anything V2 Small on Core ML** (`scripts/convert_depth.py`, the same
  weights at Android's 770 x 1036, Float16, 51 MB, kept on Mike 1, not in the repo)
  matches the phone's ONNX depth (`--es depthtest`, `scripts/compare_depth.py`):
  correlation 0.998, mean difference 0.0095 on the 0-1 scale. On the Mac: 1.9 s
  for the first frame. The Neural Engine compiler refused this input size, so it
  ran on the GPU. To measure on the A15; a 518 px model is the fallback for a
  live depth finder.
  **Metric3D on Core ML and the two-anchor scale** match the phone (2026-11-20,
  `scripts/android_check.sh` + `compare_depth_all.py`): near 0.78 / 0.78 m, far 5.78 / 5.73 m.
  The lesson: the networks are sensitive to how the photo is shrunk for them. Android's
  `createScaledBitmap` is a plain bilinear at pixel centres with no pre-blur. Core Image's
  area-averaging moved Metric3D by 2.4% and the scale by 8%, more than Float16 did (Float32
  changed nothing). `Picture8.scaled` does Android's resize; Depth Anything then matches to
  a mean 0.0014. The full-resolution depth (jbu + refine) adds nothing on top.
  **The lens engine** (linearize, coc, mips, tiles + dilate, the three-layer gather, smooth;
  `Lens.metal`, `LensEngine.swift`, `Developer.swift` mirroring Android's develop) matches
  the phone's on R001_F01 through the Ohi Kor 35mm f/1.4 at the test roll's crop
  (`scripts/compare_lens.py`): PSNR 51.4 dB at 2304 x 3456, blur per 64 px tile correlation
  1.0000, size ratio 1.009. 0.65 s for the whole engine on the Mac (gather, 256 samples: 175 ms).
  **Flare, filters, film** (milestone 4, 2026-11-20): `Flare.metal` / `Flare.swift` port
  lights.comp, flare.comp and Flare.kt (clipped-light energy x400 small to x40 large,
  `flareProne`, dust, bubbles, fungus, the whacked lenses' leak); `Film.metal` ports filter,
  linear and develop (VC's film_look) with VC's own stocks and filters. The lights found over
  the RAW's whole frame match the phone's (same 8, within a pixel or two, energy +1-3% from the
  exposure match). Ghost positions come from a sin-based hash, which an Adreno and an Apple
  GPU may compute differently: identical code, possibly different ghosts. **Print against print**
  (2026-11-21, Portrait 400, the phone's JPEG vs the iOS print): mean colour within 0.001,
  PSNR 38.8 dB (41.5 dB over 8 x 8 blocks, grain averaged out); the remaining differences are
  round flare ghosts placed a little differently, as expected from the sin hash. iPhone-only work (dual depth,
  Bayer RAW capture, ARKit, physical camera choice) waits for the phone, behind
  `#if targetEnvironment(macCatalyst)` stubs. The iOS Simulator (~8 GB on the
  internal disk) stays optional.
- Deployment target **iOS 17** (Observation, `captureHighResolutionFrame`,
  deferred photo processing, the newer `AVCapturePhotoOutput` APIs). It covers
  iPhone XS / XR and later.
- **No paid developer account (Tim, 2026-11-20): the app lives on GitHub only.**
  No App Store, TestFlight or ad hoc builds. Tim runs it from Xcode with his
  free Apple ID ("Personal Team"): the install lasts 7 days, so rebuild to
  renew. Releases are unsigned `.ipa`s that users sideload (AltStore /
  SideStore / Sideloadly re-sign them with their own Apple ID).
  Consequences: use no entitlements a free team can't sign (App Groups,
  iCloud, push, extended memory limit), so camera, Photos, ARKit, Core ML
  and Metal only. Memory stays inside the normal app limit, so a 48 MP
  frame is processed in tiles if needed. Bundle the depth model or download it
  on first use, as on Android. If `app.vintagesnap` is taken for a Personal
  Team, Tim's builds use a personal suffix.
- Until Xcode is in, `scripts/typecheck_vc.sh` checks the shared, platform-neutral
  code with the Command Line Tools.

## Depth without LiDAR (Tim, 2026-11-20)

None of Tim's test phones has LiDAR, so nothing depends on it. In order of preference:

1. **Depth Anything V2 Small** draws the shape and the edges on every phone.
   Core ML first (Neural Engine). ONNX Runtime (as on Android) is the fallback
   if the Core ML build differs from the Android outputs.
2. **Metric scale** comes from the dual-camera disparity (`AVDepthData` from
   `builtInDualWideCamera`, or portrait depth in an imported photo) when the
   phone has two back cameras. Otherwise it comes from Metric3D plus the focus
   anchor (sweep calibration), as on Android's single-shot mode. Phones with
   one back camera (SE, XR) get the network path alone.
3. **Parallax**: ARKit world tracking (motion-based, no `sceneDepth`) gives the
   poses of the guided side frames, and our own plane-sweep stereo
   (`stereo.comp` → Metal) fused with the network does the rest, as Android's
   `ArDepth.kt` / `StereoDepth.kt` do. ARKit's sparse feature points stand in
   for ARCore Raw Depth as a check.

LiDAR (`sceneDepth`, Pro models) can become an optional extra anchor later,
behind a capability check. It is never required. Tim has a beta tester with a
LiDAR iPhone who can test it once it's added. Test builds go to the GitHub
repo's releases as an `.ipa`. iPhones don't install downloaded apps the way
Android installs an APK, so the tester sideloads it with AltStore / SideStore or
Sideloadly, which re-sign it with their own free Apple ID (7-day expiry,
re-sign to renew). It slots in after
milestone 6: LiDAR `sceneDepth` as a third scale anchor and a parallax check,
compared against the dual-camera + network depth on the same shots.

## What ports from where

| Part | Source | How |
|---|---|---|
| Lenses, collections | VC `Lens.swift` | vendored unmodified (`VintageSnap/VC`, `scripts/sync_vc.sh`) |
| Film stocks | VC `FilmStock.swift` | vendored |
| Filters | VC `Filters.swift` | vendored |
| Camera bodies, exposure maths | VC `CameraBody.swift` | vendored |
| EXIF, DNG helpers | VC `Exif.swift`, `DNG.swift` | vendored |
| Per-lens 3:2 framing, camera choice | Android `Rig.kt framingFor` | ported (`Optics/Framing.swift`, done) |
| Flare rows, clipped-light energy (400x small to 40x large, `flareProne`) | Android `Flare.kt` (VC `Flare.swift` is tied to the game's lamps) | port Kotlin → Swift |
| Lens engine: coc, tiles, dilate, downsample, gather (near / own / behind), smooth | Android `shaders/*.comp` | GLSL compute → Metal kernels (mechanical) |
| Edges: jbu, refine | Android shaders | → Metal |
| Lights, flare, light leak | Android `lights.comp`, `flare.comp` (from VC `lens_flare` / `light_leak`) | → Metal |
| Film print: develop, filter, linear | Android shaders (from VC `film_look`) | → Metal; check each against VC `Shaders.swift` |
| Finder: eyepiece pincushion, bloom over the body, fixed-cell 7-segment LEDs, meter, dial frame counter, wireframes | VC `Shaders.swift` (viewfinder, meter, wire_*), `ViewfinderHUD.swift`, Android `Finder.kt` / `Body.kt` | MSL copies straight across; the AppKit HUD drawing → SwiftUI Canvas / Core Graphics |
| Sounds | VC recordings (Android `assets/sounds`, copied) | AVAudioEngine; VC `Sounds.swift` mostly ports |
| Haptics | VC `Haptics.swift` (Core Haptics), Android `Haptics.kt` | Core Haptics: detents, shutter |
| Rings, bag, roll, light table, loupe, sharing, parallax switch | Android `ui/*.kt` (Compose) | rewrite in SwiftUI, same design |
| Depth sweep / rangefinder, two-anchor scale | Android `Sweep.kt`, `MetricDepth.kt`, `Depth.kt` | port the logic; the anchors change (below) |
| Parallax guide, stereo fusion, background plate | Android `ParallaxCapture.kt`, `ArDepth.kt`, `StereoDepth.kt`, `stereo.comp`, `Wires.kt` | ARCore → ARKit; stereo.comp → Metal |
| Linear DNG of the relensed picture | Android `DngWriter.kt` | port (TIFF/DNG writer, LinearRaw, highlights at 1/4 scale, BaselineExposure +2) |
| Icon, Jost font | VC `AppIcon-1024.png`, Android `jost.ttf` (OFL) | copied |

VC's own depth of field is made by the splat renderer, not a shader, so the
lens engine comes from the Android app. Kotlin and GLSL both port almost line for line.

## Shape of the app

```
AVCaptureSession (physical camera for the lens; or ARKit while parallax is on)
   │
   ├─ capture: Bayer RAW DNG + HEIC, AVDepthData from the dual-wide camera
   │
   ├─ develop: CIRAWFilter → scene-linear RGBA16F MTLTexture (+ the Android clipped-highlight pass)
   │
   ├─ depth: Depth Anything V2 Small (Core ML, Neural Engine)
   │     scaled to metres by the dual-camera depth + the focus anchor (two-anchor scale)
   │     → jbu + refine to full resolution
   │
   ├─ lens engine (Metal compute): coc, tiles, reach, mips, gather in 3 layers, smooth
   ├─ lights → flare, ghosts, glare, leaks
   ├─ film: filter, develop / film_look, halation, grain
   │
   └─ finder preview (MTKView, screen size), light table, export (full res: HEIC/JPEG + linear DNG)
```

## Where iOS does better (and where it doesn't)

- **Depth, without LiDAR.** `builtInDualWideCamera` delivers `AVDepthData`
  (disparity, about 640 x 480 or 768 x 576) with every photo. It measures
  depth from the two cameras' parallax, so it can replace Metric3D as the
  network's scale anchor. Metric3D stays as the fallback when the dual depth is
  missing or flagged `.relative` (imported photos, a covered lens, close macro).
  Portrait-style depth from AVFoundation is too smooth at hair to use by
  itself, so Depth Anything still draws the edges.
- **Depth Anything V2 Small on Core ML.** Apple publishes a Core ML build
  (`apple/coreml-depth-anything-v2-small`, Apache-2.0, ~50 MB at F16). It runs
  on the Neural Engine in tens of milliseconds, against about 1 s on Android's
  CPU. That makes **live depth in the finder** possible (a depth-of-field
  preview while the ring turns), which Android couldn't do. Measure it first.
  Bundle it in the app (no download step), and download Metric3D on first use
  (BSD-2) as on Android. Base and Large stay out (CC-BY-NC).
- **Focus distance.** iOS gives `lensPosition` (0 to 1, not calibrated), not
  Android's dioptres. The dual depth at the focus point gives the second
  anchor instead. Android's rangefinder sweep ports as the fallback, and as a
  per-phone `lensPosition` → distance calibration (the "focus calibration
  progress" on the parallax switch).
- **RAW: Bayer, not ProRAW** (ProRAW is Pro-only). `AVCapturePhotoOutput`
  writes a real sensor DNG (`fileDataRepresentation`), so the camera-DNG half
  of `DngWriter` isn't needed. **CIRAWFilter** demosaics it to scene-linear
  float (lens shading, colour matrix, white balance done), which replaces most
  of `rawdev.comp`. The clipped-highlight handling from Android stays as a Metal pass.
  To measure in M1: whether RAW and depth delivery work in one request (they
  may not), and whether the ultra-wide gives Bayer RAW on this model. If not,
  the fallbacks are RAW from the wide plus depth from a second processed frame,
  or HEIC with an inverse tone curve as on Android.
- **Physical cameras by focal length** (Android `framingFor`): the ultra-wide
  (~13 mm, so 16-24 mm lenses) and the wide (~26 mm, so 26 mm and up). On a 48 MP
  main sensor, the full-resolution sensor crop (the 2x "telephoto") keeps long
  lenses above 1 MP. Without a telephoto camera the 85-135 mm lenses crop
  hard, so check the bag's megapixel limit on the real phone.
- **Parallax on ARKit.** ARKit world tracking gives metric poses on any phone
  (`sceneDepth` needs LiDAR, so that is out). `captureHighResolutionFrame`
  (iOS 16+) takes full-resolution stills inside the AR session, with their
  pose, so the guided hero + left + right frames need no camera switch.
  The trade-off is that they are processed images, not RAW. Proposal: in
  parallax mode, take the hero as RAW with AVFoundation, then switch to ARKit
  for the two side frames (about 1 s). Measure that.
  Android's ARCore Raw Depth check maps to the dual depth. `stereo.comp`
  (plane sweep) ports to Metal unchanged.
- **GPU.** Metal compute on unified memory: no strips needed at 12 MP, and
  probably not at 48 MP (to measure). Shaders compile at build time with
  Xcode's `metal` (VC compiles strings at launch only because it has no Xcode).
  MPS covers mips and Gaussians where they match the Android maths.

## Design (unchanged from Android, Tim's decisions)

The camera body is the UI: rings with click stops and haptic detents, the lens
bag with VC's shelves, film loaded as a roll with a frame counter, development
with push/pull, the VC-style finder, the light table with the zoom-in loupe.
Fictional maker names only (VC's `inspiredBy` text is never shown). Jost stands in for Futura.

## Milestones

0. **Skeleton** (this session): repo, Xcode project (SwiftUI, synchronised
   folders), VC sources vendored and type-checked, lens framing ported, a
   placeholder body with a live preview from the right physical camera.
   It builds once Xcode is installed. Then on the phone: back cameras found, 35 mm
   focal lengths, a megapixel table per lens (like Android's `BENCH.md`).
1. **Capture**: per-lens physical camera and 3:2 crop in a Metal finder,
   Bayer RAW DNG + HEIC, dual depth with the photo, tap to focus, exposure
   from the body's meter, saved to the app's roll. Spikes: RAW + depth in one
   request, the ultra-wide's RAW, the 48 MP crop, Core ML depth timing.
2. **Develop + depth**: CIRAWFilter to linear, highlight pass, Depth Anything
   V2 Small on Core ML, two-anchor scale (dual depth + focus), jbu + refine,
   Metric3D fallback, import from Photos (with its depth when present).
3. **Lens engine**: the Android gather (near / own / behind layers), the
   whole catalogue's optics (cat's eye, swirl, mirror ring, tilt/shift, pinhole,
   whacked lenses), vignette, colour fringing; live preview while a ring turns.
4. **Lights, flare, film**: lights.comp + `Flare.kt` (energy restore,
   `flareProne`), lens flare and leaks, filters, all 17 stocks + push/pull,
   halation, grain.
5. **Body UI and the light table**: rings, bag, roll, frame counter,
   development step, haptics and sounds, the VC finder graphics (pincushion,
   bloom, LEDs, meter, dial counter), light table + loupe, sharing, save to
   Photos, the linear DNG export. A thin shell of this lands from M1 on, so
   each feature gets a ring, not a slider.
6. **Parallax**: ARKit guide (ghosted world-locked frame, auto-fire), side
   frames, stereo + network fusion, the background plate for disocclusion,
   focus calibration.
7. **Release**: performance on the oldest supported phone, a privacy manifest,
   an alpha-free icon, an unsigned `.ipa` built by a script (later GitHub
   Actions on a macOS runner) with sideloading instructions in the README, GitHub
   (an `ios/` folder in `vintage-snap`).

## Progress (2026-11-21)

Milestones 2-4 are done on the Mac and checked against the phone stage by stage (RAW develop,
depth, scale, edges, lens engine, lights, the print). Milestone 5, the body: top plate, the
Metal finder through VC's eyepiece (pincushion, bloom over the body), meter card with the print
exposed by meter and shutter, seven-segment LEDs, frame counter dial, focus ring with its DoF
scale, aperture ring, shutter dial, deck, bag, film loading, VC's sounds; the light table with
strips, rebate printing, glass dust, keepers, the loupe from 2x, BEFORE/AFTER and Share; tilt and
shift lenses (live in the finder, steered by hand, wireframe guides); the DNG switch with the
linear DNG (Android's DngWriter: 16-bit LinearRaw, +2 EV headroom). Milestone 5 is done on the
Mac. Next, the iPhone-only work (capture, dual depth, parallax with ARKit) with the iPhone 13.

**On the iPhone 13 (2026-11-21, a family member's phone, a free Personal Team):** the app
installs and runs; the live finder works through the Metal eyepiece; both cameras found
(ultra-wide 13.3 mm, wide 26.0 mm on the 36 mm side); the shutter takes a Bayer RAW + photo and a
burst of 3 more, merged (4 frames, 0.36-0.42 s); a print in 5.7 s from launch. Found and fixed on
the phone: the 14-bit Bayer buffer holds 4x the DNG's 12-bit levels (black 528 / white 4095 in
the DNG: scaled to the buffer, else a washed-out lavender print); Apple's DNG has no forward
matrices (derived from the colour matrices: on the Nothing's negative within ~0.03 of its own);
the processed photo's orientation is written by the app, from how the phone is held; the depth
models run on the CPU (2.0 s + 1.3 s with the load; the Neural Engine took 100 s + 63 s every
launch). Still to check: lens shading (Apple's opcode gain map), the RAW develop against
CIRAWFilter, the ultra-wide's RAW, a print side by side with the phone's own photo.

**Written without the phone (2026-11-21), the parts above now run on it:** `Camera/PhoneRig.swift`: every
physical back camera, the lens's camera chosen by `framingFor`, live frames as Metal textures
into the eyepiece finder (lens crop, mips for the bloom and tilt preview), tap to focus and
meter, the camera's auto-exposure as the meter's EV, and the shutter taking a Bayer RAW plus the
processed photo, saved as the Android negative (`.raw16` + `.rawmeta.json` from the RAW's own DNG
tags, `.jpg`, `.dng`) in Documents/Negatives, then developed by the same pipeline. To check
first on the iPhone 13: RAW on both cameras; the DNG tags' black/white levels, matrices and
neutral; whether Apple's RAW carries lens shading (an opcode gain map, not read yet); the
portrait orientation (90 assumed); depth delivery with RAW. `scripts/build_ipa.sh` makes the
unsigned `.ipa` (192 MB with the models compiled in by `scripts/bundle_models.sh`).
On the Mac, Metric3D runs on the CPU (0.33 s): on the GPU, MPSGraph sometimes failed an internal
assertion mid-prediction.


## Release gate (Tim, 2026-11-22)

Out of beta (Tim, 2026-11-29): only then does `README.md` get screenshots and a full feature list
to match the Android README (2c826a4); until then it stays a build-and-install guide.

No iOS release until the interface matches Android's. Gaps found against Android 0.1.14:
1. ~~Parallax (ParallaxSwitch, ParallaxFinder; ARKit side frames).~~ (done; the capture to check on the phone)
2. ~~The rangefinder sweep after each shot (focus at a few textured points: scale samples).~~ (done; calibrated cameras)
3. ~~Long-press the distance LED to start the focus calibration.~~ (done)
4. ~~The 0.1.15 chassis (steel deck, GPU rings, finder bloom) and the launcher icon.~~ (done)
5. ~~The print view's share sheet (share, open in another app, DNG).~~ (done)
6. ~~The ultra-wide's light map after each shot~~ (done; to check on the phone) (Rig.grabLightMap + LightMap: the lights beyond
   the picture, for its flare), taken in the same hold as the sweep.
(Android's model download banner doesn't apply: iOS bundles its models.)

## Tracking Android

**Android 10e95c9 (ported 2026-11-29):** the shot record (Camera/ShotRecord.swift, built in
BodyModel.shotRecord at the shutter): ordered JSON with roll/frame/stock/push/bw/label at the top,
then app, taken, lens, aperture, shutter, film, focus (rangefinderPoints added when the sweep's
samples arrive), filter, tilt/shift, exposure, capture, rollEnd, and developed.focusM at
development; non-ASCII \u-escaped. The print's EXIF mirrors VC's PhotoMetadata (Make/Model
"Vintage Snap", Software with version and film, the dates, ImageDescription, lens tags, aperture,
focal, exposure time, ISO as rated, the fixed program/metering/flash/file-source/rendered values,
bias, subject distance, Orientation 1, the record in UserComment). The DNG gains ImageDescription
and an EXIF IFD with the same tags as exact fractions; UniqueCameraModel is just "Vintage Snap".
DevelopJob is unchanged (iOS writes EXIF in BodyModel, so the record carries the shutter time and
shot time). Checked on the Mac with exiftool: every tag as specified; the DNG validates.
Android 2f1022e: the body is the Ohi Kor S3 (1977, serial 7704318), `CameraModel.ohiKorS3` beside
VC's S2 (an extension; VC's files stay as vendored): Make "Ohi Kor", Model "S3", BodySerialNumber
in the print; the DNG's Make/Model, UniqueCameraModel "Ohi Kor S3", CameraSerialNumber (50735) and
BodySerialNumber (42033) in its EXIF IFD; a "camera" entry in the record, before "developed".

**Android a6200cb (ported 2026-11-29):** light table thumbnails in Caches/thumbs (Camera/Thumbs.swift):
small/medium/large (384/1024/2048 px) JPEGs per print, keyed by Photos asset (or the print's file
and its date on the Mac), made on two background workers, newest request first, dropped if not
asked for again within 4 s; byte-capped LRUs in memory (RAM/40 small, RAM/28 medium+large, in
place of Android's maxMemory/10 and /7); a missing level shrinks a bigger cached one, else Photos
resizes the asset. PrintEntry no longer carries a picture: `own` (the medium thumbnail of a print
developed this session) or `thumb(level)`. The album is indexed in Application Support/lighttable.json
(asset id -> note, taken, Photos' modification date, or skip), so a launch reads only the album's
list; a new or changed asset is read once and its thumbnails seeded then. Prints gone from the album
leave the index and their thumbnails are pruned (only when the album was read). A
PHPhotoLibraryChangeObserver (GalleryWatch) reloads 0.8 s after a change, held off while a frame
develops. The table lays days left to right, each its own masonry block of up to four columns, with
hand-laid jitter and a 1.6 deg tilt; off-screen strips aren't drawn or asked for; frames ask for the
level their on-screen pixel height wants, and draw #1A1714 until it comes. The print view shows the
medium thumbnail while the print loads at 2400 px. DNG: 16-bit unsigned LinearRaw with 2 stops of
headroom (BaselineExposure +2), camera layout (IFD0 256 px RGB thumbnail, SubIFDs raw + full-size
JPEG preview of the print after the roll end). Checked on the Mac: the new DNG renders as bright
as the old float one did (same frame), exiftool validates it. One fix on top of Android:
PreviewColorSpace is a LONG and sRGB is 2 (Android writes SHORT 1, gray gamma 2.2).

**Android 0.1.25 / 0.1.26 (ported 2026-11-29):** a long lens (crop >= 1.4) shoots a 6-frame RAW burst
(several brackets if the camera allows fewer), merged in the background while the shot finishes
(the developer waits: `RawMerge.background/wait`); its frames and sub-photosite shifts are kept
(`<name>.f<k>.raw16`, `.burst.json`) for `RawSuperRes` (Lucas-Kanade affine fit, `rawsr` gather at
the print's size + 4% margin). Capture sharpening (`Sharpen.metal`, 0.7 plain / 0.9 SR / 0.25 after
ML). ML upres OFF/2x/4x on the Focus shelf: Real-ESRGAN x4v3 in Core ML (scripts/convert_upres.py,
one 216 px tile, bundled by bundle_models.sh); print long side to 6144 px (4608 on phones under
6 GB). The darkroom timer learns per kind (`devS_{plain|sr}_{0|2|4}`). Labels show "MP SR".
Checked on the Mac: a synthetic 6-frame burst (shifts found within ~0.2 px, blue error 0.040 -> 0.016)
and an ML 2x develop of a test-roll frame; not yet on the iPhone.

**Android 0.1.9 (2026-11-21), to match:** (1) the DNG is the print in HDR: the linear pass applies
the film after the lens (vignette, lateral CA, halation, IR swap, crosstalk x balance, B&W mix,
saturation, contrast as a line in stops with toe/shoulder slopes, fog, grain in stops), unclipped,
written as 16-bit half floats (SampleFormat 3, WhiteLevel 1, BaselineExposure 0, DNG 1.4, as VC's
DNG.swift); (2) optional RAW switch publishes the camera's DNG as `<print>_RAW.dng`; (3) the app
keeps nothing once a print is in the gallery (deletes its copies and the negative; keeps them if the
save fails); (4) the light table reads the gallery (iOS: a PhotoKit album), roll/frame/stock/label
as JSON in EXIF UserComment, strips grouped by day then roll, legacy prints get pseudo-rolls;
(5) before/after removed; loupe = 16 jittered disc+spectrum samples, rim bloom over a widening arc
from 2 depths, softer edge smoothstep(0.95,1.07), glint 0.025; dust = 16 procedural irregular sprites.

- 0.1.6 (2026-11-21): hot photosites removed before the demosaic (`hotpix`), flare lights judged
  against the scene's key (two ghost chains at most, axis fade), the light table opens on the
  newest frame. Checked against the phone on R001_F01: RAW develop, no pixel off by > 0.01;
  print 41.0 dB (45.9 dB over 8 x 8 blocks).
- 0.1.5: Film in the camera bag (shelf tabs, shared FilmShelf). 0.1.4: push / pull / reciprocity
  in the film look, louder sounds, shutter by speed, counter with the advance. 0.1.3: three-line
  bag rows.

## Tracking Android (v0.1.2, 2026-11-20)

Ported: `framingFor`'s 1.35x rule (a lens a little wider than the widest camera is framed on
it at crop 1, "at the ultra-wide's N mm view"), cameras named by reach (`cameraRole`).
To port with the matching milestones: camera discovery of every physical lens (AVCaptureDevice
DiscoverySession over all back types; a camera that never opens is set aside and the lens
re-framed), the light map from the widest camera clearly wider than the shot's, the
`lensreport` listing; parallax on by default with a one-time card and FOCUS n/3 / ✓ / ?
calibration progress (autofocus parallax shots only); the tilt band and shift grid drawn in
the parallax wireframe style (circle to rotate, pinch to widen); a phone-proportioned body on
wide screens; the light table's dust, hairs, scratches and glow in table space, full view with
BEFORE/AFTER, long-press to share the print JPEG or DNG. Already in the plan: the background
plate, 50-70 mm crops developed up to 2x (`PRINT_LONG_MIN = 3456`), flare energy restore,
`flareProne`, held-white highlights (ported), the linear DNG.

## Decisions (Tim, 2026-11-20)

1. **Public home: the existing `vintage-snap` repo** (github.com/timfennell/vintage-snap),
   as an `ios/` folder beside the Android app, one GPL-3.0 project. Until Tim asks,
   it stays here as a separate local repo. When it moves, its history comes along
   (`git subtree add --prefix=ios`), and the shared docs (lens and film tables,
   test hooks) can point at each other.
2. **Parallax capture: option A.** The hero is a full Bayer RAW from
   AVFoundation. The app then switches to ARKit (about 1 s) for the guided left and right
   frames, taken with `captureHighResolutionFrame` and their poses. The pause is
   covered by the finder's ghost frame appearing, as on Android.
