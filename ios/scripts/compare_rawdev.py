"""Compare a frame developed by the Android app (adb shell am start ... --es rawdev <neg>)
with the iOS port's (VS_DUMP=<dir> VS_FRAME=<neg>): half-float RGBA, 3072 x 4096.
    python3 scripts/compare_rawdev.py android_<neg>.f16 ios_<neg>.f16
First result (R001_F01_154320, 2026-11-20): mean abs 0.00008, max 0.008, PSNR 69 dB."""
import sys, numpy as np
a = np.fromfile(sys.argv[1], '<f2').astype(np.float32).reshape(4096, 3072, 4)[..., :3]
i = np.fromfile(sys.argv[2], '<f2').astype(np.float32).reshape(4096, 3072, 4)[..., :3]
for name, x in (("android", a), ("ios", i)):
    print(f"{name:8s} mean rgb {x.mean((0,1))}  max {x.max():.3f}")
for flip in (False, True):
    b = i[::-1] if flip else i
    d = np.abs(a - b)
    rel = d / np.maximum(a, 1e-3)
    print(f"flip={flip}: mean abs {d.mean():.6f}  p99 {np.percentile(d, 99):.6f}  max {d.max():.4f}  "
          f"median rel {np.median(rel):.5f}")
# PSNR on display-ish values (exposure to mid grey, clip at 1)
g = 0.18 / np.exp(np.log(np.maximum(a.mean(2), 1e-5)).mean())
mse = ((np.clip(a * g, 0, 1) - np.clip(i * g, 0, 1)) ** 2).mean()
print(f"PSNR (exposed, clipped) {10 * np.log10(1 / max(mse, 1e-12)):.1f} dB")
big = np.abs(a - i).max(2) > 0.01
print("pixels differing by > 0.01:", int(big.sum()), "of", big.size)
if big.any():
    ys, xs = np.nonzero(big); print("e.g. at", ys[:5], xs[:5], a[ys[0], xs[0]], i[ys[0], xs[0]])
