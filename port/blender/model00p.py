"""Reads F.E.A.R.'s jointed models (.model00p, version 33) and writes them back with other meshes.

The file: a header of 23 words, the names, the joints, animations and physics, then the meshes. Only the names, the joints and the
meshes are understood here; everything else is kept as it is. The meshes: {number of layouts?, meshes, 1, bytes of vertices, bytes of
indices}, vertices, 16 bit indices, one vertex layout, then a table with one entry for each mesh."""
import struct
import numpy as np

VERTEX = np.dtype([('pos', '<f4', 3), ('normal', '<f4', 3), ('uv', '<f4', 2), ('tangent', '<f4', 3), ('binormal', '<f4', 3),
                   ('weights', 'u1', 4), ('joints', 'u1', 4)])          # the bytes of the colors as they lie in the file: blue first
LAYOUT = bytes.fromhex('0000000002000000' '00000c0002000300' '0000180001000500' '0000200002000600' '00002c0002000700'
                       '0000380004000100' '00003c0004000200' 'ff00000011000000')


class Joint:
    pass


class Mesh:
    pass


class Model:
    def __init__(self, data):
        self.data = data
        h = struct.unpack_from('<4s22I', data)
        if h[0] != b'MODL' or h[1] != 33:
            raise ValueError('not a model of version 33')
        self.header = h
        self.names = data[92:92 + h[11]]
        self.end_of_joints = at = 92 + h[11]
        self.joints = []
        for i in range(h[4]):
            j = Joint()
            name, j.index, j.flags = struct.unpack_from('<IHB', data, at)
            j.pos = np.array(struct.unpack_from('<3f', data, at + 7)); j.quat = np.array(struct.unpack_from('<4f', data, at + 19))
            j.children = struct.unpack_from('<I', data, at + 35)[0]
            j.name = self.name(name)
            self.joints.append(j); at += 39
        self.end_of_joints = at
        it = iter(self.joints)

        def link(parent):
            j = next(it); j.parent = parent
            for _ in range(j.children):
                link(j)
        link(None)
        end = data.index(LAYOUT)
        for at in range(end - 40, 0, -1):                       # the sizes that lead exactly to the layout
            vb, ib = struct.unpack_from('<2I', data, at)
            if at + 8 + vb + ib + 8 == end and vb % 64 == 0:
                break
        else:
            raise ValueError('the meshes were not found')
        self.meshes_at = at
        self.vertices = np.frombuffer(data, VERTEX, vb // 64, at + 8).copy()
        self.indices = np.frombuffer(data, '<u2', ib // 2, at + 8 + vb).astype(np.int64)
        self.before_layout = data[end - 8:end]
        at = end + len(LAYOUT)
        n = struct.unpack_from('<I', data, at)[0]; at += 4
        self.meshes = []
        for _ in range(n):
            m = Mesh()
            m.first, m.count, m.stride, m.index, m.a, m.triangles, m.material, k, m.b = struct.unpack_from('<9I', data, at); at += 36
            m.joints = list(data[at:at + k]); at += k
            self.meshes.append(m)
        self.meshes_end = at

    def name(self, at):
        return self.names[at:self.names.index(b'\0', at)].decode('latin1')

    def mesh(self, i):
        """vertices, triangles (indices from the mesh's first vertex)"""
        m = self.meshes[i]
        t = self.indices[m.index:m.index + 3 * m.triangles].reshape(-1, 3)
        return self.vertices[m.first:m.first + m.count], t - m.first

    def with_meshes(self, new):
        """the file with other meshes in place of some; new: {number: (vertices, triangles)}"""
        vs, ts, table, nv, ni = [], [], b'', 0, 0
        for i, m in enumerate(self.meshes):
            v, t = new.get(i) or self.mesh(i)
            if nv + len(v) > 65535:                              # the indices count from the first vertex of the whole file
                raise ValueError('too many vertices for 16 bit indices')
            vs.append(v); ts.append((np.asarray(t, int) + nv).astype('<u2').ravel())
            table += struct.pack('<9I', nv, len(v), m.stride, ni, m.a, len(t), m.material, len(m.joints), m.b) + bytes(m.joints)
            nv += len(v); ni += 3 * len(t)
        vb = np.concatenate(vs).tobytes(); ib = np.concatenate(ts).tobytes()
        return (self.data[:self.meshes_at] + struct.pack('<2I', len(vb), len(ib)) + vb + ib + self.before_layout + LAYOUT
                + struct.pack('<I', len(self.meshes)) + table + self.data[self.meshes_end:])
