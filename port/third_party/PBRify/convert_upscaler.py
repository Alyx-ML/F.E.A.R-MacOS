#!/usr/bin/env python3
"""Makes upscaler.mlpackage from 4x-PBRify_RPLKSRd_V3.pth (https://github.com/Kim2091/Kim2091-Models/releases/tag/4x-PBRify_RPLKSRd_V3,
CC0): convert_upscaler.py <model.pth> <upscaler.mlpackage>

The network is RealPLKSR (Lee et al. 2024) with 28 blocks of 64 channels and a DySample layer (Liu et al. 2023) at the end. The
package holds all of it but the lookups of DySample, which gp_upscale.m does:
  x   1, 3, 160, 160    colors, 0 to 1
  y   1, 12, 160, 160   four groups of red, green, blue; a pixel of the result is the sum of one lookup in each group
  at  1, 128, 160, 160  where to look, in pixels away from the pixel: horizontal, then vertical; each four groups of 4x4 new pixels
Three things are written differently for the 16-bit arithmetic of the Neural Engine, with the same result: the activation function,
the large convolution, and the group normalization, whose sums are scaled so that they fit. Needs torch and coremltools."""
import sys
import coremltools as ct
import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

TILE = 160


def conv(d, name, x, groups=1):
    w = d[name + '.weight']
    return F.conv2d(x, w, d.get(name + '.bias'), padding=int(w.shape[-1]) // 2, groups=groups)


def large_conv(d, name, x):
    """17x17 in four parts of at most 9x9, the largest that stay on the Neural Engine"""
    w, y = d[name + '.weight'], 0
    for i, (top, rows) in enumerate(((slice(0, 9), x), (slice(9, 17), x[:, :, 1:]))):
        for j, (left, part) in enumerate(((slice(0, 9), rows), (slice(9, 17), rows[:, :, :, 1:]))):
            y = y + F.conv2d(F.pad(part, (0 if j else 8, 8 if j else 0, 0 if i else 8, 8 if i else 0)), w[:, :, top, left])
    return y + d[name + '.bias'].view(1, -1, 1, 1)


def mish(x):
    e = torch.exp(torch.clamp(x, max=5.0))
    k = e * (e + 2)
    return x * (k / (k + 2))


class Network(nn.Module):
    def __init__(self, d):
        super().__init__()
        self.d, self.scale, self.spread = d, [1.0] * 28, []
        end = d['to_img.end_conv.weight']                       # 3, 48: moved in front of the lookups, group by group
        self.d['end.weight'] = torch.cat([end[:, 12 * g:12 * g + 12] for g in range(4)])
        self.d['end.bias'] = d['to_img.end_conv.bias'].repeat(4) / 4

    def norm(self, i, x):
        s, parts = self.scale[i], []
        for p in x.chunk(4, 1):
            p = (p - p.mean((2, 3), keepdim=True).mean(1, keepdim=True)) * s
            v = (p * p).mean((2, 3), keepdim=True).mean(1, keepdim=True)
            if not torch.jit.is_tracing(): self.spread.append(float(v))
            parts.append(p / torch.sqrt(v + 1e-5 * s * s))
        n = 'feats.%d.norm.' % (i + 1)
        return torch.cat(parts, 1) * self.d[n + 'weight'].view(1, -1, 1, 1) + self.d[n + 'bias'].view(1, -1, 1, 1)

    def forward(self, x):
        d, y = self.d, conv(self.d, 'feats.0', x)
        for i in range(28):
            n = 'feats.%d.' % (i + 1)
            z = conv(d, n + 'channel_mixer.2', mish(conv(d, n + 'channel_mixer.0', y)))
            z = torch.cat([large_conv(d, n + 'lk.conv', z[:, :16]), z[:, 16:]], 1)
            z = z * torch.sigmoid(conv(d, n + 'attn.f.0', z))
            y = y + self.norm(i, conv(d, n + 'refine', z))
        y = conv(d, 'feats.30', y) + torch.cat([x[:, k:k + 1] for k in range(3) for _ in range(16)], 1)
        at = conv(d, 'to_img.offset', y) * torch.sigmoid(conv(d, 'to_img.scope', y)) * 0.5 + d['to_img.init_pos']
        return conv(d, 'end', y, groups=4), at


if __name__ == '__main__':
    net = Network(dict(torch.load(sys.argv[1], map_location='cpu', weights_only=True))).eval()
    torch.manual_seed(0)
    x = F.interpolate(torch.rand(1, 3, 20, 20), size=(TILE, TILE), mode='bicubic').clamp(0, 1)
    with torch.no_grad():
        net(x)
        v = np.array(net.spread).reshape(28, 4)
        net.scale = [float(2.0 ** np.round(-0.25 * np.log2(u.min() * u.max()))) for u in v]
        traced = torch.jit.trace(net, x)
    passes = ct.PassPipeline.DEFAULT
    passes.remove_passes({'common::fuse_layernorm_or_instancenorm'})
    m = ct.convert(traced, inputs=[ct.TensorType('x', shape=x.shape, dtype=np.float16)],
                   outputs=[ct.TensorType('y', dtype=np.float16), ct.TensorType('at', dtype=np.float16)],
                   minimum_deployment_target=ct.target.macOS15, compute_precision=ct.precision.FLOAT16, pass_pipeline=passes,
                   compute_units=ct.ComputeUnit.CPU_AND_NE, skip_model_load=True)
    m.short_description = 'PBRify upscaler (4x-PBRify_RPLKSRd_V3) by Kim2091, CC0'
    m.save(sys.argv[2])
