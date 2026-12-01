# Vintage Snap

An Android camera that shoots real photos through the simulated lenses and
film stocks of [Vintage Click](https://github.com/timfennell/vintage-click).
You shoot with the phone; Vintage Snap measures the scene's depth and
re-renders the picture through a vintage lens: aperture-shaped bokeh, cat's
eyes, tilt and shift, flare and light leaks. It then develops it on a film
stock.

The camera body is the interface: focus, aperture and shutter rings, a light
meter with a swinging needle, a seven-segment readout, a frame counter, a camera
bag of lenses, filters and film, and a light table to look at your contact
strips through a loupe. Every frame comes from an **Ohi Kor S3** (1977), the
S2's successor in Vintage Click's line.

GPL-3.0, like Vintage Click.

<p align="center">
  <img src="docs/img/screens/camera.jpg" width="31%" alt="The camera: finder, readout, rings and the deck">
  <img src="docs/img/screens/lens-bag.jpg" width="31%" alt="The camera bag: lenses by collection">
  <img src="docs/img/screens/film.jpg" width="31%" alt="The film shelf: load a roll, rate it">
</p>
<p align="center">
  <img src="docs/img/screens/filters.jpg" width="31%" alt="The filter shelf">
  <img src="docs/img/screens/focus-upres.jpg" width="31%" alt="The focus shelf: ML upres and focus calibration">
  <img src="docs/img/screens/light-table.jpg" width="31%" alt="The light table: contact strips by day">
</p>
<p align="center">
  <img src="docs/img/screens/loupe.jpg" width="31%" alt="The light table through the loupe">
  <img src="docs/img/screens/print.jpg" width="31%" alt="A print held up from the light table">
  <img src="docs/img/screens/share.jpg" width="31%" alt="Hold a print to share it or its DNG">
</p>

## Features

### Shooting

- **A real camera body.** Focus, aperture and shutter rings with click stops,
  haptic ticks and mechanical sounds; a needle light meter; a seven-segment
  readout (aperture, shutter, distance, AF, frames left); a film advance
  lever, a rewind knob and a frame counter; a depth-of-field preview lever.
- **The finder**: a ground glass with a split-image spot and microprism
  collar that snap as you focus, the lens's depth of field live while the DOF
  lever is held, and a filter's colour and effects seen through the glass. The
  light from the finder glows out over the body around it.
- **Focus breathing**: focus closer and the view narrows by the lens's
  magnification (internal-focus lenses widen instead), as in Vintage Click.
- **Autofocus or manual**: tap the finder to focus there, or turn the ring.
  A rangefinder sweep measures a few points of the frame while you hold steady.
- **Focus calibration**: a one-time, three-step calibration per phone camera
  with a tape measure, so the distances the phone reports are real ones (see
  [Focus calibration](#focus-calibration)).
- **Rolls of film**: load a roll and it rewinds the last one; the frame
  counter runs down, and a roll sometimes gives a bonus frame or a half frame
  before the crank stops. Shoot while the film is still loading and the first
  frame comes out fogged, softly or with a torn edge.

### Lenses, filters and film

- **54 lenses in 7 collections** (Field Assignment, Screw-Mount Classics,
  Bokeh Monsters, Macro, Exotic, Toys & Mods, Rangefinder), each with its own
  bokeh shape, rendering, vignetting and flare. Every lens frames its true
  field of view on a 3:2 frame: the app picks the phone camera that suits it
  and crops to it, and the bag shows each lens's print size.
- **Tilt, shift and freelensing ("whacked") lenses**: rock the plane of focus
  live in the finder.
- **35 film stocks**, colour, black-and-white, slide, cine and infrared,
  rated at box speed or pushed and pulled, with their own grain, halation and
  reciprocity failure on long exposures.
- **26 filters**: colour, ND, black-and-white contrast, star, diffraction,
  soft and fog.

### Developing

- **RAW capture and development** on the GPU: Camera2 RAW to a linear
  picture, which is the hero image the lens and film work from.
- **Burst super-resolution** for long lenses: a burst of RAW frames, aligned
  by an affine fit and merged on the GPU onto a finer grid, so a cropped
  telephoto print holds more detail and far less noise than one frame.
- **ML upres** (optional, in the Focus shelf): a neural enlarger
  (Real-ESRGAN compact, downloaded the first time it's turned on) makes the
  print 2x or 4x the camera's crop, up to 6144 px, before the lens and film go
  on. Slower to develop.
- **Capture sharpening** before the lens and film: an edge-aware unsharp
  mask, gentle after ML upres.
- **Depth**: Depth Anything V2 Small for relative depth, scaled by Metric3D
  and the camera's own focus, with the rangefinder sweep's distances.
- **Parallax capture** (ARCore phones): after the shot, a ghost camera in the
  finder guides you a few centimetres left and right, and the frame fires by
  itself when you line up. ARCore's depth and a GPU stereo match make the
  depth measured rather than guessed. The side views also show what was
  behind blurred foreground edges.
- **Lens flare from real lights**: lights are found on the full sensor and on
  an ultra-wide frame taken just after the shot, so lights outside the
  picture still flare in.
- **The darkroom timer**: a glowing timer counts each development down, wound
  to how long developments of that kind (plain, super-resolution, ML 2x or
  4x) have been taking on your phone.

### Prints and files

- **A JPEG print** in `Pictures/Vintage Snap`, and a **DNG** beside it: the
  print in high dynamic range (the film's colour, contrast, grain and
  halation; 16-bit linear, with highlights kept two stops above white) for
  your own raw editor. It opens in Lightroom, Camera Raw, Snapseed and
  darktable. Optionally the camera's untouched RAW too.
- **Every frame records how it was shot.** Standard EXIF as a camera of the
  day would have written it (camera, date, shutter, aperture, ISO as rated,
  lens, focal length, focus distance, exposure compensation), and a full
  record of everything set on the camera as JSON in the EXIF user comment:
  lens, aperture, shutter dial, film and its rating, focus mode, ring and
  point, filter, tilt or shift, meter and reciprocity stops, the phone camera
  and crop, focus breathing, super-resolution, ML upres, parallax, end-of-roll
  effects. Only the app's own fictional names are written.
- **Nothing kept in the app**: once a print is in `Pictures/Vintage Snap`,
  the frame's negative and working files are deleted.

### The light table

- **Contact strips** of the `Pictures/Vintage Snap` folder, each day a block
  of strips laid side by side along the table, the strips set down a little
  unevenly, by hand.
- **Pinch in to look through a loupe**, tap a frame to hold the print up,
  hold to ring a keeper in red china marker, and share a print or its DNG to
  other apps.
- **Fast with hundreds of frames**: thumbnails are cached in the app at three
  levels of detail, only the frames on screen are loaded, and the table
  opens from an index without reading the prints again. Delete a print from
  the folder and it leaves the table, its thumbnails with it.

## Focus calibration

### Why it's needed

Vintage Snap re-renders every picture through a simulated lens, and that lens
needs to know how far away things really are. The phone's own focus distance
is one of the main clues. It does three jobs:

- it puts the **depth map in metres**: the depth model only knows what's
  nearer and farther, and the distance the lens focused at sets the scale, so
  the bokeh grows and falls off as it would on the real lens;
- it drives the **distance readout and the split prism** in the finder, which
  should agree with where the phone actually focused;
- it lets the **focus ring** focus where its scale says.

Android phones report that distance in dioptres (1 / metres), but most
cameras mark it as *uncalibrated*: a number that rises and falls with focus but
isn't in real units. Each camera module is off in its own way, by an offset
(where it reads at infinity) and a scale (how fast the reading changes). The
calibration finds both for each of the phone's cameras, so the reading becomes:

`reading = offset + scale × true dioptres`

A camera that the phone reports as calibrated already needs nothing; the
Focus shelf says so.

### How to do it

Open the camera bag, go to the **Focus** shelf, and press **CALIBRATE** next
to a camera. Each camera that can focus is listed and done once (a
fixed-focus ultra-wide needs nothing). You need a tape measure and two things with clear
edges to aim at. The app mounts a lens that shoots on that camera and takes
you through three steps under the finder:

1. **Infinity.** The app measures where the lens rests when focused at
   infinity, by itself. This becomes the offset.
2. **A near target**, about 1 m away for the main camera (1.5 m for the tele,
   15 cm for a macro camera). Measure the distance from the phone with the
   tape, tap the target in the finder so the lens focuses on it, type the
   distance in metres, and press **SET**.
3. **A far target**, about 3 m (5 m for the tele, 40 cm for macro), the same
   way. It has to be clearly farther than the first.

The app fits the scale through the infinity reading and the two targets, and
checks that they agree. If they don't (a tap that focused on the wrong thing,
say), it asks you to do the targets again. Press **DONE** and it goes back to
the lens you had on.

### It keeps learning

After that, every autofocus shot refines the calibration: the lens's reading
at the focus point is paired with the distance measured there, by ARCore on a
parallax shot (counted fully) or by Metric3D on any other (counted as a third,
since it's rougher). The last 24 pairs per camera are fitted again, newer ones
weighted more and stray ones left out, while your hand-measured targets always
count fully. Redo the calibration if the distance readout ever disagrees with
the tape.

## Install

Download `vintage-snap-<version>.apk` from the
[releases](https://github.com/timfennell/vintage-snap/releases) and install it.
You may need to allow installs from your browser or file manager.

- **Phones:** Android 10 or later, with a 64-bit ARM processor (arm64-v8a).
  Parallax capture needs Google Play Services for AR.
- **Depth models:** the app downloads them on first use, about 250 MB, once.
  Tap *Download* on the camera screen. They come from this repository's
  [models-v1 release](https://github.com/timfennell/vintage-snap/releases/tag/models-v1)
  and are checked against their SHA-256.
- **Developed on:** a Nothing Phone (3a) Pro. Camera behaviour varies a lot
  between phones, so reports from others are welcome.

## Build

macOS (Linux works the same):

- JDK 17: `brew install openjdk@17`, with
  `JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home`.
- The Android SDK command-line tools in `~/Library/Android/sdk` (platform 37.2,
  build-tools 36), and `adb` (`brew install --cask android-platform-tools`).

```bash
./gradlew assembleRelease            # app/build/outputs/apk/release/app-release.apk
scripts/install.sh                   # build, install on a USB-connected phone, push local models
```

Release builds are signed with a keystore kept outside the repository. Pass
`-PvsSigning=/path/to/keystore.properties`; it holds `storeFile`,
`storePassword`, `keyAlias` and `keyPassword`. Without one, release builds
use the debug key.

The code lives in the `app.relens` package (the project's working name). The
installed app id is `app.vintagesnap`.

`app/src/main/java/app/relens/spike/` is the original performance bench
(`scripts/run_bench.sh`), kept for timing depth models and the GPU lens on new
phones. `docs/PLAN.md` holds the design notes.

## Credits and licences

Relensed images are computational photographs and may be flagged by AI detectors.

- Lenses, film stocks, filters, sounds, the lens and film shaders and the
  icon come from [Vintage Click](https://github.com/timfennell/vintage-click)
  (GPL-3.0). Lens and film makers' names are fictional.
- [Depth Anything V2 Small](https://github.com/DepthAnything/Depth-Anything-V2)
  (Apache-2.0). The larger Depth Anything V2 models are CC-BY-NC and are not used.
- [Metric3D v2](https://github.com/YvanYin/Metric3D) ViT-S (BSD-2-Clause).
- [Real-ESRGAN](https://github.com/xinntao/Real-ESRGAN) compact general model, realesr-general-x4v3 (BSD-3-Clause), for ML upres.
- [ONNX Runtime](https://github.com/microsoft/onnxruntime) (MIT).
- [ARCore](https://developers.google.com/ar) (Google APIs Terms of Service).
- [Jost](https://github.com/indestructible-type/Jost) by indestructible type*
  (SIL Open Font License, `licenses/Jost-OFL.txt`), in place of Futura.

## iOS (beta)

The iPhone version lives in [`ios/`](ios/): the same camera, lenses, films and developer in
Swift, SwiftUI and Metal, with LiDAR depth on the Pro iPhones. Builds are unsigned `.ipa`
files on the releases page (tagged `ios-v…`), to sideload with AltStore, SideStore or
Sideloadly using your own Apple ID; see [`ios/README.md`](ios/README.md).
