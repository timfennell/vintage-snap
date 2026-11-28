"""Depth Anything V2 Small (Apache-2.0) -> Core ML, at the Android app's input size.

The same weights as the Android app's ONNX export (da2s_fp32_770x1036.onnx), traced
at 770 x 1036 (landscape; portrait frames are turned for it, as on Android). The
input is an RGB image; the ImageNet normalisation is inside the model. The output
is the network's raw relative disparity (the app normalises it, 1st-99th percentile).

    /Volumes/XcodeDisk/venvs/coreml/bin/python scripts/convert_depth.py [out.mlpackage]

The model is not in the repo (50 MB): it goes to /Volumes/Mike 1/relens_models/coreml.
Base and Large are CC-BY-NC: never convert or ship those.
"""
import sys
import numpy as np
import torch
import coremltools as ct
from transformers import AutoModelForDepthEstimation

# coremltools 9 casts a traced one-element array with int(array), which numpy 2 refuses
# (the model's resize sizes): take the element first.
from coremltools.converters.mil.frontend.torch import ops as _tops
from coremltools.converters.mil import Builder as _mb

def _cast(context, node, dtype, dtype_name):
    x = _tops._get_inputs(context, node, expected=1)[0]
    if not (len(x.shape) == 0 or np.all([d == 1 for d in x.shape])):
        raise ValueError("input to cast must be either a scalar or a length 1 tensor")
    if x.can_be_folded_to_const():
        res = x if isinstance(x.val, dtype) else _mb.const(val=dtype(np.asarray(x.val).item()), name=node.name)
    elif len(x.shape) > 0:
        res = _mb.cast(x=_mb.squeeze(x=x, name=node.name + "_item"), dtype=dtype_name, name=node.name)
    else:
        res = _mb.cast(x=x, dtype=dtype_name, name=node.name)
    context.add(res, node.name)

_tops._cast = _cast

# The print's model is 770 x 1036 (Android's export); the finder's live depth runs at 168 x 224
# (Android 0.1.8): scripts/convert_depth.py [out] [H W]
H, W = (int(sys.argv[2]), int(sys.argv[3])) if len(sys.argv) > 3 else (770, 1036)
OUT = sys.argv[1] if len(sys.argv) > 1 else f"/Volumes/Mike 1/relens_models/coreml/DepthAnythingV2Small_{H}x{W}.mlpackage"

class Wrapped(torch.nn.Module):
    def __init__(self, m):
        super().__init__()
        self.m = m
        self.register_buffer("mean", torch.tensor([0.485, 0.456, 0.406]).view(1, 3, 1, 1))
        self.register_buffer("std", torch.tensor([0.229, 0.224, 0.225]).view(1, 3, 1, 1))

    def forward(self, x):                      # x: 0...1 RGB
        return self.m(pixel_values=(x - self.mean) / self.std).predicted_depth

model = AutoModelForDepthEstimation.from_pretrained("depth-anything/Depth-Anything-V2-Small-hf").eval()
# The backbone resizes its position embeddings to the input's patch grid with a bicubic
# interpolation Core ML can't convert. The input size is fixed, so compute it once and
# bake the result in as a constant.
emb = model.backbone.embeddings
with torch.no_grad():
    _probe = torch.zeros(1, 1 + (H // 14) * (W // 14), emb.position_embeddings.shape[-1])
    _fixed = emb.interpolate_pos_encoding(_probe, H, W).detach().clone()
emb.interpolate_pos_encoding = lambda embeddings, height, width: _fixed.to(embeddings.dtype)

w = Wrapped(model).eval()
example = torch.rand(1, 3, H, W)
with torch.no_grad():
    traced = torch.jit.trace(w, example)
    ref = w(example).numpy()

ml = ct.convert(
    traced,
    inputs=[ct.ImageType(name="image", shape=(1, 3, H, W), scale=1 / 255.0, color_layout=ct.colorlayout.RGB)],
    outputs=[ct.TensorType(name="disparity")],
    compute_precision=ct.precision.FLOAT16,
    minimum_deployment_target=ct.target.iOS17,
    convert_to="mlprogram",
)
ml.short_description = f"Depth Anything V2 Small (Apache-2.0), relative disparity, {H}x{W} landscape input"
ml.license = "Apache-2.0 (Depth Anything V2 Small)"
ml.save(OUT)
print("saved", OUT, "torch output", ref.shape)
