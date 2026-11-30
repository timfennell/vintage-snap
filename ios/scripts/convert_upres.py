# Real-ESRGAN's compact general model (realesr-general-x4v3, BSD-3-Clause) to Core ML, for ML upres
# (Android 0.1.26 UpresML). One fixed tile: 216 x 216 in (192 kept + 12 px margin each side), 864 x 864 out.
#   /Volumes/XcodeDisk/venvs/coreml/bin/python scripts/convert_upres.py <dir with the .pth> [out.mlpackage]
import sys
import torch, torch.nn as nn, torch.nn.functional as F
import coremltools as ct

class SRVGGNetCompact(nn.Module):
    def __init__(self, num_in_ch=3, num_out_ch=3, num_feat=64, num_conv=32, upscale=4):
        super().__init__()
        self.upscale = upscale
        self.body = nn.ModuleList()
        self.body.append(nn.Conv2d(num_in_ch, num_feat, 3, 1, 1)); self.body.append(nn.PReLU(num_parameters=num_feat))
        for _ in range(num_conv):
            self.body.append(nn.Conv2d(num_feat, num_feat, 3, 1, 1)); self.body.append(nn.PReLU(num_parameters=num_feat))
        self.body.append(nn.Conv2d(num_feat, num_out_ch * upscale * upscale, 3, 1, 1))
        self.upsampler = nn.PixelShuffle(upscale)
    def forward(self, x):
        out = x
        for m in self.body: out = m(out)
        out = self.upsampler(out)
        return (out + F.interpolate(x, scale_factor=self.upscale, mode='nearest')).clamp(0, 1)

d = sys.argv[1]
out = sys.argv[2] if len(sys.argv) > 2 else '/Volumes/Mike 1/relens_models/coreml/RealESRGANGeneralX4v3_216.mlpackage'
net = SRVGGNetCompact()
sd = torch.load(f'{d}/realesr-general-x4v3.pth', map_location='cpu', weights_only=True)
sd = sd.get('params', sd.get('params_ema', sd))
net.load_state_dict(sd); net.eval()
T = 216
ex = torch.rand(1, 3, T, T)
traced = torch.jit.trace(net, ex)
m = ct.convert(traced, inputs=[ct.TensorType(name='input', shape=(1, 3, T, T))], outputs=[ct.TensorType(name='output')],
               minimum_deployment_target=ct.target.iOS17, compute_precision=ct.precision.FLOAT16)
m.short_description = 'Real-ESRGAN realesr-general-x4v3 (BSD-3-Clause), 4x, one 216 px tile'
m.save(out)
# check against PyTorch
import numpy as np
x = torch.rand(1, 3, T, T)
ref = net(x).detach().numpy()
got = m.predict({'input': x.numpy()})['output']
print('saved', out, 'max abs diff vs torch', float(np.abs(ref - got).max()), 'mean', float(np.abs(ref - got).mean()))
