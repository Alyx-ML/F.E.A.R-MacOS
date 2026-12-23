#!/usr/bin/env python3
"""Makes upscaler_v4.mlpackage from 4x-PBRify_UpscalerV4.safetensors by Kim2091 (https://github.com/Kim2091/Kim2091-Models, CC0):
convert_upscaler_v4.py <model.safetensors> <upscaler_v4.mlpackage>

The network is DAT-2 (Chen et al. 2023, "Dual Aggregation Transformer for Image Super-Resolution"): 6 groups of 6 blocks with 180 channels.
  x   1, 3, 160, 160    colors, 0 to 1
  y   1, 3, 320, 320    the result of four times the size, averaged to twice the size
It is written for the Neural Engine, with the same result: channels first, a fixed size, linear layers as convolutions, positions and
masks worked out beforehand. The sums between the groups reach tens of millions, too much for 16 bits; as every block normalizes them
first, they are kept smaller by a factor for each group. Needs torch, coremltools and safetensors."""
import math
import sys
import coremltools as ct
import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F
from safetensors.torch import load_file

TILE, C, HEADS = 160, 180, 6
MEAN = torch.tensor([.4488, .4371, .4040]).view(1, 3, 1, 1)


class Conv(nn.Module):
    """a convolution, or a linear layer as one; with a batch normalization worked in"""
    def __init__(self, d, name, groups=1, norm=None):
        super().__init__()
        w, b = d[name + '.weight'], d.get(name + '.bias')
        w = w[:, :, None, None].clone() if w.dim() == 2 else w.clone()
        b = torch.zeros(len(w)) if b is None else b.clone()
        if norm:
            s = d[norm + '.weight'] / torch.sqrt(d[norm + '.running_var'] + 1e-5)
            w, b = w * s.view(-1, 1, 1, 1), (b - d[norm + '.running_mean']) * s + d[norm + '.bias']
        self.weight, self.bias, self.groups = nn.Parameter(w), nn.Parameter(b), groups

    def scale(self, w, b):
        self.weight.data *= w
        self.bias.data *= b

    def forward(self, x):
        return F.conv2d(x, self.weight, self.bias, padding=int(self.weight.shape[-1]) // 2, groups=self.groups)


class Norm(nn.Module):
    """layer normalization over the channels; k keeps the squares within 16 bits"""
    def __init__(self, d, name):
        super().__init__()
        self.weight, self.bias = nn.Parameter(d[name + '.weight'].view(1, -1, 1, 1)), nn.Parameter(d[name + '.bias'].view(1, -1, 1, 1))
        self.k, self.eps, self.seen, self.top = 1.0, 1e-5, [], 0.0

    def forward(self, x):
        z = (x - x.mean(1, keepdim=True)) * self.k
        v = (z * z).mean(1, keepdim=True)
        if not torch.jit.is_tracing():
            self.top = max(self.top, float(x.abs().max()))
            self.seen += [float(v.min()), float(v.max())]
        return z * torch.rsqrt(v + self.eps * self.k * self.k) * self.weight + self.bias


def windows(x, h, w):
    n = x.shape[1]
    x = x.reshape(n, TILE // h, h, TILE // w, w).permute(1, 3, 0, 2, 4)
    return x.reshape((TILE // h) * (TILE // w), HEADS // 2, n // (HEADS // 2), h * w)


def labels(h, w):
    """which pixels of a window belong together once the picture is shifted by half a window"""
    m, c = torch.zeros(TILE, TILE), 0
    for a in (slice(0, -h), slice(-h, -(h // 2)), slice(-(h // 2), None)):
        for b in (slice(0, -w), slice(-w, -(w // 2)), slice(-(w // 2), None)):
            m[a, b], c = c, c + 1
    return m.view(TILE // h, h, TILE // w, w).permute(0, 2, 1, 3).reshape(-1, 1, 1, h * w).clone()


def roll(x, a, b):
    x = torch.cat([x[:, :, -a:], x[:, :, :-a]], 2)
    return torch.cat([x[:, :, :, -b:], x[:, :, :, :-b]], 3)


class WindowAttention(nn.Module):
    def __init__(self, d, name, which, shifted):
        super().__init__()
        self.h, self.w = ((8, 32), (32, 8))[which]
        self.which, self.shift = which, (self.h // 2, self.w // 2) if shifted else None
        x = F.linear(d[name + 'rpe_biases'], d[name + 'pos.pos_proj.weight'], d[name + 'pos.pos_proj.bias'])
        for p in ('pos.pos1.', 'pos.pos2.', 'pos.pos3.'):
            n = name + p
            x = F.layer_norm(x, x.shape[-1:], d[n + '0.weight'], d[n + '0.bias'])
            x = F.linear(F.relu(x), d[n + '2.weight'], d[n + '2.bias'])
        n = self.h * self.w
        self.register_buffer('position', x[d[name + 'relative_position_index'].view(-1)].view(n, n, -1).permute(2, 0, 1)[None].clone())

    def forward(self, q, k, v, masks):
        h, w = self.h, self.w
        if self.shift: q, k, v = [roll(t, -self.shift[0], -self.shift[1]) for t in (q, k, v)]
        q, k, v = [windows(t, h, w) for t in (q, k, v)]
        a = q.transpose(2, 3) @ k + self.position
        if self.shift: a = a + masks[self.which]
        x = v @ a.softmax(-1).transpose(2, 3)
        x = x.reshape(TILE // h, TILE // w, C // 2, h, w).permute(2, 0, 3, 1, 4).reshape(1, C // 2, TILE, TILE)
        return roll(x, *self.shift) if self.shift else x


class Attention(nn.Module):
    """within windows (even blocks) or between channels (odd blocks), each with a convolution beside it"""
    def __init__(self, d, name, group, block):
        super().__init__()
        self.qkv, self.proj, self.spatial = Conv(d, name + 'qkv'), Conv(d, name + 'proj'), block % 2 == 0
        self.near = Conv(d, name + 'dwconv.0', C, name + 'dwconv.1')
        self.c1, self.c2 = Conv(d, name + 'channel_interaction.1', 1, name + 'channel_interaction.2'), Conv(d, name + 'channel_interaction.4')
        self.s1, self.s2 = Conv(d, name + 'spatial_interaction.0', 1, name + 'spatial_interaction.1'), Conv(d, name + 'spatial_interaction.3')
        if self.spatial:
            shifted = block > 0 and (block - 2) % 4 == 0 if group % 2 == 0 else block % 4 == 0
            self.parts = nn.ModuleList([WindowAttention(d, name + 'attns.%d.' % i, i, shifted) for i in (0, 1)])
            for t in (self.qkv.weight, self.qkv.bias): t.data[:C] *= (C // HEADS) ** -0.5
        else:
            self.temperature = nn.Parameter(d[name + 'temperature'].view(1, -1, 1, 1))

    def by_channel(self, x): return torch.sigmoid(self.c2(F.gelu(self.c1(x.mean((2, 3), keepdim=True)))))
    def by_place(self, x): return torch.sigmoid(self.s2(F.gelu(self.s1(x))))

    def forward(self, x, masks):
        q, k, v = self.qkv(x).chunk(3, 1)
        near = F.gelu(self.near(v))
        if self.spatial:
            a, b = zip(*[t.chunk(2, 1) for t in (q, k, v)])
            far = torch.cat([self.parts[0](*a, masks), self.parts[1](*b, masks)], 1)
            return self.proj(far * self.by_channel(near) + near * self.by_place(far))
        q, k = [t.reshape(1, HEADS, -1, TILE * TILE) for t in (q, k)]
        q, k = [t * torch.rsqrt((t * t).mean(-1, keepdim=True) + 1e-7) for t in (q, k)]
        a = (q @ (k / TILE / TILE * 16).transpose(2, 3) / 16 * self.temperature).softmax(-1)
        far = (a @ v.reshape(1, HEADS, -1, TILE * TILE)).reshape(v.shape)
        return self.proj(far * self.by_place(near) + near * self.by_channel(far))


class Block(nn.Module):
    def __init__(self, d, name, group, block):
        super().__init__()
        self.norm1, self.norm2, self.norm3 = Norm(d, name + 'norm1'), Norm(d, name + 'norm2'), Norm(d, name + 'ffn.sg.norm')
        self.attention = Attention(d, name + 'attn.', group, block)
        self.a, self.b, self.near = Conv(d, name + 'ffn.fc1'), Conv(d, name + 'ffn.fc2'), Conv(d, name + 'ffn.sg.conv', C)

    def forward(self, x, masks):
        x = x + self.attention(self.norm1(x), masks)
        a, b = F.gelu(self.a(self.norm2(x))).chunk(2, 1)
        return x + self.b(a * self.near(self.norm3(b)))


class Network(nn.Module):
    def __init__(self, d):
        super().__init__()
        self.first, self.norm0, self.norm = Conv(d, 'conv_first'), Norm(d, 'before_RG.1'), Norm(d, 'norm')
        self.groups = nn.ModuleList([nn.ModuleList([Block(d, 'layers.%d.blocks.%d.' % (g, b), g, b) for b in range(6)]) for g in range(6)])
        self.ends, self.keep = nn.ModuleList([Conv(d, 'layers.%d.conv' % g) for g in range(6)]), [1.0] * 6
        self.after, self.before = Conv(d, 'conv_after_body'), Conv(d, 'conv_before_upsample.0')
        self.up1, self.up2, self.last = Conv(d, 'upsample.0'), Conv(d, 'upsample.2'), Conv(d, 'conv_last')
        self.register_buffer('mean', MEAN)
        self.register_buffer('labels0', labels(8, 32))
        self.register_buffer('labels1', labels(32, 8))

    def norms(self): return [m for m in self.modules() if isinstance(m, Norm)]

    def shrink(self):
        """after some pictures: the sums between the groups at most 64, and the squares in the middle of what 16 bits hold"""
        tops = [max(max(b.norm1.top, b.norm2.top) for b in g) for g in self.groups] + [self.norm.top]
        s = [1.0] + [2.0 ** -max(0, math.ceil(math.log2(t / 64))) for t in tops[1:]]
        for i, (g, end) in enumerate(zip(self.groups, self.ends)):
            for b in g:
                b.norm1.eps *= s[i] ** 2
                b.norm2.eps *= s[i] ** 2
                b.attention.proj.scale(s[i], s[i])
                b.b.scale(s[i], s[i])
            end.scale(s[i + 1] / s[i], s[i + 1])
            self.keep[i] = s[i + 1] / s[i]
        self.norm.eps *= s[6] ** 2
        for n in self.norms(): n.seen = []

    def fit(self):
        for n in self.norms():
            low, high = max(min(n.seen), 1e-9), max(n.seen)
            n.k = 2.0 ** min(round(-0.25 * math.log2(low * high)), round(-0.5 * math.log2(high / 4096)))

    def forward(self, x):
        masks = [torch.clamp((l.transpose(2, 3) - l) ** 2, max=1.0) * -100.0 for l in (self.labels0, self.labels1)]
        x = self.first(x - self.mean)
        y = self.norm0(x)
        for g, end, keep in zip(self.groups, self.ends, self.keep):
            z = y
            for b in g: z = b(z, masks)
            y = y * keep + end(z)
        y = F.leaky_relu(self.before(self.after(self.norm(y)) + x))
        y = F.pixel_shuffle(self.up2(F.pixel_shuffle(self.up1(y), 2)), 2)
        return F.avg_pool2d(self.last(y) + self.mean, 2)


if __name__ == '__main__':
    net = Network(load_file(sys.argv[1])).eval()
    torch.manual_seed(0)
    x = [F.interpolate(torch.rand(1, 3, n, n), size=(TILE, TILE), mode='bicubic').clamp(0, 1) * s for n, s in ((20, 1), (80, 1), (5, .3), (160, 1))]
    with torch.no_grad():
        before = [net(t) for t in x]
        net.shrink()
        print('largest difference by the smaller sums: %.2g' % max(float((net(t) - b).abs().max()) for t, b in zip(x, before)))
        net.fit()
        traced = torch.jit.trace(net, x[0])
    passes = ct.PassPipeline.DEFAULT
    passes.remove_passes({'common::fuse_layernorm_or_instancenorm'})
    m = ct.convert(traced, inputs=[ct.TensorType('x', shape=x[0].shape, dtype=np.float16)], outputs=[ct.TensorType('y', dtype=np.float16)],
                   minimum_deployment_target=ct.target.macOS15, compute_precision=ct.precision.FLOAT16, pass_pipeline=passes,
                   compute_units=ct.ComputeUnit.CPU_AND_NE, skip_model_load=True)
    m.short_description = 'PBRify upscaler V4 by Kim2091, CC0'
    m.save(sys.argv[2])
