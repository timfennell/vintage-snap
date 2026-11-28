"""Compare the relensed picture right after the gather: the Android app's
(--es redevelop <neg> ... --ez dumpgather true) with the iOS port's (VS_DUMP).
    python3 scripts/compare_lens.py <compare dir> <negative>"""
import json, sys
import numpy as np
d, neg = sys.argv[1], sys.argv[2]
ja = json.load(open(f"{d}/android_lens_{neg}.f16.json")); ji = json.load(open(f"{d}/ios_lens_{neg}.f16.json"))
w, h = ja["width"], ja["height"]
a = np.fromfile(f"{d}/android_lens_{neg}.f16", '<f2').astype(np.float32).reshape(h, w, 4)[..., :3]
i = np.fromfile(f"{d}/ios_lens_{neg}.f16", '<f2').astype(np.float32).reshape(h, w, 4)[..., :3]
print("android exposure %.3f dispA %.4f dispB %.4f | ios exposure %.3f dispA %.4f dispB %.4f" %
      (ja["exposure"], ja["dispA"], ja["dispB"], ji["exposure"], ji["dispA"], ji["dispB"]))
print("mean rgb android", a.mean((0, 1)), "ios", i.mean((0, 1)))
mse = ((np.clip(a, 0, 1) - np.clip(i, 0, 1)) ** 2).mean()
print(f"PSNR (display range) {10 * np.log10(1 / mse):.1f} dB, mean abs {np.abs(a - i).mean():.5f}")
# Where the blur is: compare local sharpness (gradient energy) in a grid, to see if the blur sizes agree.
def sharp(x):
    g = x.mean(2); gy, gx = np.gradient(g); e = gx ** 2 + gy ** 2
    t = 64; hh, ww = (h // t) * t, (w // t) * t
    return e[:hh, :ww].reshape(hh // t, t, ww // t, t).mean((1, 3))
sa, si = sharp(a), sharp(i)
print(f"tile sharpness: corr {np.corrcoef(np.log(sa.ravel() + 1e-9), np.log(si.ravel() + 1e-9))[0, 1]:.4f}, "
      f"median ratio ios/android {np.median(si / np.maximum(sa, 1e-12)):.3f}")
