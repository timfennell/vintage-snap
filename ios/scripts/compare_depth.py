"""Compare the Android app's depth (--es depthtest <neg>) with the iOS port's (VS_DUMP):
normalised disparity, float32, 770 x 1036 portrait.
    python3 scripts/compare_depth.py android_depth_<neg>.f32 ios_depth_<neg>.f32"""
import sys, numpy as np
a = np.fromfile(sys.argv[1], '<f4').reshape(1036, 770)
i = np.fromfile(sys.argv[2], '<f4').reshape(1036, 770)
for name, b in (("as is", i), ("flipped v", i[::-1]), ("flipped h", i[:, ::-1]), ("turned 180", i[::-1, ::-1])):
    d = np.abs(a - b)
    print(f"{name:10s} mean abs {d.mean():.4f}  p95 {np.percentile(d, 95):.4f}  max {d.max():.3f}  corr {np.corrcoef(a.ravel(), b.ravel())[0, 1]:.4f}")
d = np.abs(a - i)
# Where they differ most: edges (the input's resampling) or regions?
gy, gx = np.gradient(a); edge = np.hypot(gx, gy) > 0.01
print(f"mean abs at edges {d[edge].mean():.4f} ({edge.mean() * 100:.1f}% of pixels), elsewhere {d[~edge].mean():.4f}")
