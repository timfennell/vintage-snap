"""Compare the Android app's depth outputs for one negative with the iOS port's:
the network map (depth_), Metric3D (metric_), the fit (json a, b) and the full-resolution
edge-snapped map (jbu_). Files from scripts/android_check.sh and VS_DUMP.
    python3 scripts/compare_depth_all.py <compare dir> <negative>"""
import json, os, sys
import numpy as np

d, neg = sys.argv[1], sys.argv[2]
def f32(name, shape):
    p = os.path.join(d, name)
    return np.fromfile(p, '<f4').reshape(shape) if os.path.exists(p) else None
def report(label, a, i):
    if a is None or i is None:
        print(f"{label}: missing ({'android' if a is None else 'ios'})"); return
    diff = np.abs(a - i)
    print(f"{label}: corr {np.corrcoef(a.ravel(), i.ravel())[0, 1]:.4f}  mean abs {diff.mean():.4f}  p95 {np.percentile(diff, 95):.4f}  "
          f"median rel {np.median(diff / np.maximum(np.abs(a), 1e-3)):.4f}")

aj = json.load(open(os.path.join(d, f"android_depth_{neg}.f32.json"))) if os.path.exists(os.path.join(d, f"android_depth_{neg}.f32.json")) else {}
ij = json.load(open(os.path.join(d, f"ios_metric_{neg}.f32.json"))) if os.path.exists(os.path.join(d, f"ios_metric_{neg}.f32.json")) else {}
report("network depth", f32(f"android_depth_{neg}.f32", (1036, 770)), f32(f"ios_depth_{neg}.f32", (1036, 770)))
mh, mw = ij.get("metricHeight", 516), ij.get("metricWidth", 392)
report("Metric3D (m)", f32(f"android_metric_{neg}.f32", (mh, mw)), f32(f"ios_metric_{neg}.f32", (mh, mw)))
if "a" in aj and "a" in ij:
    for k in ("a", "b"):
        print(f"fit {k}: android {aj[k]:.4f}  ios {ij[k]:.4f}")
    for name, js in (("android", aj), ("ios", ij)):
        print(f"  {name}: rel 1 at {1 / max(js['a'] + js['b'], 1e-3):.2f} m, rel 0 at {1 / max(js['b'], 1e-3):.2f} m")
report("full-res depth (jbu+refine)", f32(f"android_jbu_{neg}.f32", (4096, 3072)), f32(f"ios_jbu_{neg}.f32", (4096, 3072)))
