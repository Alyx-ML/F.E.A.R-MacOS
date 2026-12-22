#!/usr/bin/env python3
"""Makes normal.bin from 1x-PBRify_NormalV3.pth (https://github.com/Kim2091/PBRify_Remix, CC0): convert.py <model.pth> <normal.bin>

The network is SPAN (Wan et al. 2023) with 48 channels and no upscaling. Its 3x3 layers were trained as three convolutions and a
shortcut; here they are merged into one. normal.bin holds, for each layer in the order gp_surface.m reads them, the weights
(output, input, row, column) and the biases as 16-bit floats. Nothing in the .pth is executed. Needs numpy."""
import pickle, sys, zipfile
from collections import OrderedDict
import numpy as np

TYPES = {'FloatStorage': '<f4', 'HalfStorage': '<f2'}


def load(path):
    z = zipfile.ZipFile(path)
    index = [n for n in z.namelist() if n.endswith('data.pkl')][0]

    def rebuild(storage, offset, size, stride, *_):
        a = storage[offset:]
        return np.lib.stride_tricks.as_strided(a, size, [x * a.itemsize for x in stride]).astype('f8')

    class Reader(pickle.Unpickler):
        def find_class(self, module, name):
            if (module, name) == ('torch._utils', '_rebuild_tensor_v2'): return rebuild
            if (module, name) == ('collections', 'OrderedDict'): return OrderedDict
            if module == 'torch' and name in TYPES: return type(name, (), {})
            raise pickle.UnpicklingError('refused: %s.%s' % (module, name))

        def persistent_load(self, p):
            return np.frombuffer(z.read(index[:-8] + 'data/' + p[2]), TYPES[p[1].__name__])

    d = Reader(z.open(index)).load()
    return next(iter(d.values())) if len(d) == 1 else d


def merged(d, n):
    (w1, b1), (w2, b2), (w3, b3) = [(d['%s.conv.%d.weight' % (n, i)], d['%s.conv.%d.bias' % (n, i)]) for i in range(3)]
    w = np.einsum('ok,kmyx,mi->oiyx', w3[:, :, 0, 0], w2, w1[:, :, 0, 0])
    b = w3[:, :, 0, 0] @ (w2.sum((2, 3)) @ b1 + b2) + b3
    w[:, :, 1, 1] += d[n + '.sk.weight'][:, :, 0, 0]
    return w, b + d[n + '.sk.bias']


if __name__ == '__main__':
    d = load(sys.argv[1])
    layers = [merged(d, n) for n in ['conv_1'] + ['block_%d.c%d_r' % (b, c) for b in range(1, 7) for c in (1, 2, 3)] + ['conv_2']]
    layers += [(d[n + '.weight'], d[n + '.bias']) for n in ('conv_cat', 'upsampler.0')]
    with open(sys.argv[2], 'wb') as f:
        for w, b in layers: f.write(w.astype('<f2').tobytes() + b.astype('<f2').tobytes())
