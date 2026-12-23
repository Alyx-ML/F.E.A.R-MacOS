"""Blender helpers: the game's meshes as objects, joints as vertex groups. Game space (left-handed, y up) becomes (x, z, y)."""
import os, sys, math
import bpy, numpy as np
from mathutils import Vector
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import model00p


def empty():
    bpy.ops.wm.read_factory_settings(use_empty=True)
    return bpy.context.scene


def add_mesh(model, i, name):
    v, t = model.mesh(i)
    m = bpy.data.meshes.new(name)
    m.from_pydata(v['pos'][:, [0, 2, 1]].tolist(), [], t[:, ::-1].tolist())
    uv = m.uv_layers.new(name='UV')
    loops = np.empty(len(m.loops), 'i4'); m.loops.foreach_get('vertex_index', loops)
    c = v['uv'][loops].copy(); c[:, 1] = 1 - c[:, 1]
    uv.data.foreach_set('uv', c.ravel())
    o = bpy.data.objects.new(name, m)
    bpy.context.scene.collection.objects.link(o)
    names = [model.joints[j].name for j in model.meshes[i].joints]
    for n in names:
        o.vertex_groups.new(name=n)
    w = weights(v)
    for k in range(4):
        for a in np.flatnonzero(w[1][:, k] > 0):
            o.vertex_groups[names[w[0][a, k]]].add([int(a)], float(w[1][a, k]), 'ADD')
    m.normals_split_custom_set_from_vertices(v['normal'][:, [0, 2, 1]].tolist())
    return o


def weights(v):
    """joint numbers and weights; the first joint is the first byte, its weight the third"""
    order = [2, 1, 0, 3]
    return v['joints'], v['weights'][:, order] / 255.0


def look(o, target, eye, size, res, path, lens=None):
    s = bpy.context.scene
    cam = bpy.data.cameras.new('c'); c = bpy.data.objects.new('c', cam); s.collection.objects.link(c)
    c.location = eye
    c.rotation_euler = (Vector(target) - Vector(eye)).to_track_quat('-Z', 'Y').to_euler()
    if lens: cam.lens = lens
    else: cam.type = 'ORTHO'; cam.ortho_scale = size
    cam.clip_end = 5000
    s.camera = c; s.render.resolution_x, s.render.resolution_y = res; s.render.filepath = path
    bpy.ops.render.render(write_still=True)
    bpy.data.objects.remove(c)


def add_fine(z, name, sharp=None):
    m = bpy.data.meshes.new(name)
    m.from_pydata(z['pos'][:, [0, 2, 1]].tolist(), [], z['tri'][:, ::-1].tolist())
    uv = m.uv_layers.new(name='UV'); loops = z['tri'][:, ::-1].ravel()
    c = z['uv'][loops].astype('f4').copy(); c[:, 1] = 1 - c[:, 1]
    uv.data.foreach_set('uv', c.ravel())
    # smooth over the places where only the texture is cut
    p, t = z['pos'], z['wid'][z['tri']]; fn = np.cross(p[z['tri'][:, 1]] - p[z['tri'][:, 0]], p[z['tri'][:, 2]] - p[z['tri'][:, 0]])
    n = np.zeros((t.max() + 1, 3))
    for k in range(3): np.add.at(n, t[:, k], fn)
    n /= np.maximum(np.linalg.norm(n, axis=1, keepdims=True), 1e-12)
    m.polygons.foreach_set('use_smooth', np.ones(len(m.polygons), bool))
    if sharp is None: m.normals_split_custom_set_from_vertices(n[z['wid']][:, [0, 2, 1]].tolist())
    else:
        import bmesh; b = bmesh.new(); b.from_mesh(m); bmesh.ops.remove_doubles(b, verts=b.verts, dist=1e-4); b.to_mesh(m); b.free(); m.set_sharp_from_angle(angle=math.radians(sharp))
    o = bpy.data.objects.new(name, m); bpy.context.scene.collection.objects.link(o)
    return o
