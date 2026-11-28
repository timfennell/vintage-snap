"""Metric3D v2 ViT-Small (BSD-2) -> Core ML, from the Android app's ONNX export
(onnx-community/metric3d-vit-small) through onnx2torch, so it is the same model.

Input: an RGB image 0...255 (the model normalises inside), upright as on Android,
in two fixed-size models: _portrait (518 x 392, H x W) and _landscape (392 x 518).
Output: depth in metres for a 1000 px focal length (scale by focal px / 1000).

    /Volumes/XcodeDisk/venvs/coreml/bin/python scripts/convert_metric3d.py [out.mlpackage]
"""
import os, sys
import numpy as np
import onnx
import onnxruntime as ort
import torch
import coremltools as ct
from onnx2torch import convert

# Core ML has no bicubic resize. Here it only resizes the backbone's position embeddings
# (a constant once the input size is fixed), so compute it at conversion time.
from coremltools.converters.mil.frontend.torch.torch_op_registry import register_torch_op
from coremltools.converters.mil.frontend.torch.ops import _get_inputs
from coremltools.converters.mil import Builder as mb

@register_torch_op(override=True)
def upsample_bicubic2d(context, node):
    inputs = _get_inputs(context, node)
    x = inputs[0]
    if x.val is None:
        raise NotImplementedError("bicubic resize of a non-constant tensor")
    size = inputs[1].val if len(inputs) > 1 and inputs[1] is not None and inputs[1].val is not None else None
    align = bool(inputs[2].val) if len(inputs) > 2 and inputs[2] is not None and inputs[2].val is not None else False
    scales = None
    if size is None:
        scales = tuple(float(v) for v in inputs[3].val)
    y = torch.nn.functional.interpolate(torch.from_numpy(np.asarray(x.val, dtype=np.float32)),
                                        size=None if size is None else tuple(int(v) for v in size),
                                        scale_factor=scales, mode="bicubic", align_corners=align)
    context.add(mb.const(val=y.numpy(), name=node.name))

SRC = "/Volumes/Mike 1/relens_models/metric3d_vits.onnx"
OUT_DIR = sys.argv[1] if len(sys.argv) > 1 else "/Volumes/Mike 1/relens_models/coreml"

def patch_convex_upsample(model, H, W):
    """Metric3D's RAFT-style convex upsampling reshapes through rank 6 and 7, past Core ML's
    limit of 5. With batch 1 the same maths fits in rank 5: softmax over the 9 neighbours,
    times the 3 x 3 shifted coarse output, summed, interleaved into a 4x grid.
    H, W: the coarse grid (floor(3.5 * floor(side / 14)))."""
    from onnx import helper, numpy_helper
    g = model.graph
    P = "/depth_model/decoder/"
    old = {P + n for n in ("Reshape_3", "Transpose_2", "Softmax_1", "Transpose_3", "Gather_15", "Transpose_4",
                           "Reshape_4", "Mul_2", "ReduceSum_1", "Transpose_5", "Reshape_6")}
    keep = [n for n in g.node if n.name not in old]
    assert len(g.node) - len(keep) == len(old), "graph isn't the expected Metric3D export"
    mask_in, flow_in, idx_w, out = P + "update_block_11/Mul_output_0", P + "Gather_14_output_0", P + "Add_14_output_0", P + "Reshape_6_output_0"
    def const(name, vals):
        g.initializer.append(numpy_helper.from_array(np.array(vals, dtype=np.int64), name))
        return name
    q = "cu_"
    new = [
        helper.make_node("Reshape", [mask_in, const(q + "s0", [9, 16, H, W])], [q + "m0"]),
        helper.make_node("Transpose", [q + "m0"], [q + "m1"], perm=[1, 2, 3, 0]),
        helper.make_node("Softmax", [q + "m1"], [q + "m2"], axis=3),          # over the 9 (last axis: safe in opset 11)
        helper.make_node("Transpose", [q + "m2"], [q + "m3"], perm=[3, 0, 1, 2]),
        helper.make_node("Reshape", [q + "m3", const(q + "s1", [9, 1, 16, H, W])], [q + "mask"]),
        helper.make_node("Reshape", [flow_in, const(q + "s2", [6, 3, H, W + 2])], [q + "f0"]),
        helper.make_node("Gather", [q + "f0", idx_w], [q + "f1"], axis=3),     # (6, 3r, H, 3c, W)
        helper.make_node("Transpose", [q + "f1"], [q + "f2"], perm=[1, 3, 0, 2, 4]),   # (3r, 3c, 6, H, W)
        helper.make_node("Reshape", [q + "f2", const(q + "s3", [9, 6, 1, H, W])], [q + "flow"]),
        helper.make_node("Mul", [q + "mask", q + "flow"], [q + "p"]),        # (9, 6, 16, H, W)
        helper.make_node("ReduceSum", [q + "p"], [q + "r"], axes=[0], keepdims=0),
        helper.make_node("Reshape", [q + "r", const(q + "s4", [6, 4, 4, H, W])], [q + "r1"]),
        helper.make_node("Transpose", [q + "r1"], [q + "r2"], perm=[0, 3, 1, 4, 2]),   # (6, H, 4, W, 4)
        helper.make_node("Reshape", [q + "r2", const(q + "s5", [1, 6, 4 * H, 4 * W])], [out]),
    ]
    for i, n in enumerate(new):
        n.name = f"{q}{i}"
    # Put the new nodes where the old block ended: all their inputs are made before that
    # point and their output is used after it (the graph stays topologically sorted).
    last = max(i for i, n in enumerate(g.node) if n.name in old)
    before = [n for n in g.node[:last] if n.name not in old]
    after = [n for n in g.node[last:] if n.name not in old]
    del g.node[:]
    g.node.extend(before + new + after)
    return model

def coarse(side):
    return int(np.floor(3.5 * np.floor(side / 14)))

class DepthOnly(torch.nn.Module):
    def __init__(self, m):
        super().__init__()
        self.m = m
    def forward(self, x):
        out = self.m(x)
        return out[0] if isinstance(out, (tuple, list)) else out

for (h, wd, name) in ((518, 392, "portrait"), (392, 518, "landscape")):
    ex = torch.floor(torch.rand(1, 3, h, wd) * 255)
    patched = patch_convex_upsample(onnx.load(SRC), coarse(h), coarse(wd))
    ref = ort.InferenceSession(SRC).run(["predicted_depth"], {"pixel_values": ex.numpy()})[0]
    got = ort.InferenceSession(patched.SerializeToString()).run(["predicted_depth"], {"pixel_values": ex.numpy()})[0]
    print(f"{name}: rewritten upsampling vs original (ONNX Runtime) max diff {np.abs(got - ref).max():.6f}")
    w = DepthOnly(convert(patched)).eval()
    with torch.no_grad():
        traced = torch.jit.trace(w, ex, check_trace=False)
    ml = ct.convert(
        traced,
        inputs=[ct.ImageType(name="image", shape=(1, 3, h, wd), scale=1.0, color_layout=ct.colorlayout.RGB)],
        outputs=[ct.TensorType(name="depth")],
        compute_precision=ct.precision.FLOAT32 if os.environ.get("PRECISION") == "32" else ct.precision.FLOAT16,
        minimum_deployment_target=ct.target.iOS17,
        convert_to="mlprogram",
    )
    ml.short_description = f"Metric3D v2 ViT-Small (BSD-2), {name} {wd}x{h}: metres at a 1000 px focal length"
    ml.license = "BSD-2-Clause (Metric3D)"
    out = f"{OUT_DIR}/Metric3Dv2Small_{name}.mlpackage"
    ml.save(out)
    pred = ml.predict({"image": __import__("PIL.Image", fromlist=["Image"]).fromarray(
        ex[0].permute(1, 2, 0).numpy().astype(np.uint8))})["depth"]
    print(f"saved {out}: Core ML vs ONNX median rel diff {np.median(np.abs(pred - ref) / np.maximum(ref, 1e-3)):.4f}")
