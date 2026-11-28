# Testing LiDAR (Vintage Snap 0.2.1 beta, iPhone Pro)

Thank you for testing! On an iPhone with LiDAR (the Pro models), Vintage Snap measures the
scene with the LiDAR scanner and uses those real distances to place the out-of-focus blur.
Without it the app has to guess distances from the picture, which goes wrong on close-ups.

## Install

The app isn't on the App Store. Install `VintageSnap-0.2.1.ipa` with **Sideloadly** or
**AltStore** (both free), signed with your own Apple ID. Then on the phone: Settings › General ›
VPN & Device Management › trust your Apple ID. Allow the camera, and Photos when asked.

## What to shoot

1. Set the deck's depth slide (left of the viewer) to the middle stop, **LIDR** (its light glows
   amber; it starts there on a Pro iPhone). Right is **PRLX**, the guided glide, which uses the
   LiDAR too; left is **OFF**. Pick a lens that uses the **main (1x) camera**: most 28-50 mm
   lenses in the camera bag. When LiDAR is live, a green **LiDAR** light shows under the finder.
2. Take about 10 frames at different distances: something close (30-60 cm), a person or object
   at 1-3 m, a room, and something outdoors.
3. One or two with a **measured** distance help most: put an object at a distance you measured
   with a tape (say 1.5 m), tap it in the finder to focus, and take the frame. Note the distance.
4. If the LiDAR light never shows, try a different lens, and note which lenses you tried.

## Send back

Open the **Files** app › On My iPhone › **Vintage Snap** › **Diagnostics**. Share the whole
folder (or zip it: long-press › Compress). It holds `log.txt` (the phone model, how each frame
was taken and how far things measured) and each frame's small LiDAR depth file. Add the
distances you measured, and a few of the prints from the Vintage Snap album in Photos.

The prints themselves stay on your phone; nothing is sent anywhere by the app.
