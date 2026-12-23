// SMAA (gp_enhance.m, smaa()): J. Jimenez, J. I. Echevarria, T. Sousa, D. Gutierrez, "SMAA: Enhanced Subpixel Morphological
// Antialiasing" (2012). Compiled together with enhance.metal.
//   smaa_edges    color edges with local contrast adaptation; the depth lowers the threshold where it has an edge too
//   smaa_weights  finds the shape of each edge and the part of the pixel that lies beyond it (area textures: gp_smaa.c)
//   smaa_blend    mixes the pixel with its neighbors by these parts
//   smaa_resolve  SMAA T2x: the mean with the last frame, which was drawn half a pixel away, at the place the surface had then
//   motion_fs     that place, from the depth and the cameras of both frames
// Search, diagonals and corners follow the author's port of Prototype (rt_d3d9_post.m), which ports SMAA.hlsl of the reference
// implementation, https://github.com/iryoku/smaa, MIT License, Copyright (C) 2013 Jorge Jimenez, Jose I. Echevarria,
// Belen Masia, Fernando Navarro, Diego Gutierrez. The complete notice is in port/third_party/licenses.

// xy: screen motion since the last frame (0..1); z: view depth; w: the view depth the surface had in the last frame, 0: unknown
struct MO { float4 proj; float4 prev[4]; uint2 size; uint overlay, pad; };
fragment float4 motion_fs(FV in [[stage_in]], depth2d<float, access::read> zt [[texture(0)]], constant MO &k [[buffer(0)]])
{
    int2 p = int2(in.pos.xy);
    float z = zt.read(uint2(p));
    float3 v = geo_pos(float2(p), view_z(z, k), k);
    if (k.overlay != 0u) {                                               // the weapon in the player's hands moves with the camera
        if (z >= 1.0f) discard_fragment();
        return float4(0.0f, 0.0f, v.z, v.z);
    }
    if (z < 0.5f) {                                                      // here too, drawn in front of the walls (geo_held): it stays where it is, unless draw_movers knows better
        const float near = view_z(unbiased(z), k);
        return float4(0.0f, 0.0f, near, near);
    }
    float4 h = float4(v, 1.0f);
    float3 q = float3(dot(k.prev[0], h), dot(k.prev[1], h), dot(k.prev[3], h));
    if (!(q.z > 1e-6f)) return float4(2.0f, 2.0f, v.z, 0.0f);
    float2 now = float2(p) / float2(k.size), then = float2(q.x / q.z * 0.5f + 0.5f, 0.5f - q.y / q.z * 0.5f);
    return float4(now - then, min(v.z, 6.0e4f), min(q.z, 6.0e4f));
}

static int2 clampc(int2 p, int2 sz) { return clamp(p, int2(0), sz - 1); }
static float3 smaa_color(texture2d<float> t, int2 p, int2 sz) { return t.read(uint2(clampc(p, sz))).rgb; }
static float color_step(float3 a, float3 b) { float3 d = abs(a - b); return max3(d.r, d.g, d.b); }
fragment float4 smaa_edges(FV in [[stage_in]], texture2d<float> src [[texture(0)]], texture2d<float> motion [[texture(1)]], constant uint &has_depth [[buffer(0)]])
{
    int2 sz = int2(src.get_width(), src.get_height()), p = int2(in.pos.xy);
    float3 c = smaa_color(src, p, sz), l = smaa_color(src, p + int2(-1, 0), sz), t = smaa_color(src, p + int2(0, -1), sz);
    float2 thr = 0.1f;
    if (has_depth != 0u) {
        float z = motion.read(uint2(p)).z;
        float2 n = float2(motion.read(uint2(clampc(p + int2(-1, 0), sz))).z, motion.read(uint2(clampc(p + int2(0, -1), sz))).z);
        thr *= 1.0f - 0.4f * step(0.01f, abs(z - n) / max(z, 1e-6f));
    }
    // most of the game is dark: there a smaller step is as visible
    float3 bl = max(c, l), bt = max(c, t);
    thr *= mix(0.3f, 1.0f, saturate(float2(max3(bl.r, bl.g, bl.b), max3(bt.r, bt.g, bt.b)) * 3.0f));
    float2 d = float2(color_step(c, l), color_step(c, t)), e = step(thr, d);
    if (e.x + e.y == 0.0f) return 0.0f;
    float2 m = max(d, float2(color_step(c, smaa_color(src, p + int2(1, 0), sz)), color_step(c, smaa_color(src, p + int2(0, 1), sz))));
    m = max(m, float2(color_step(l, smaa_color(src, p + int2(-2, 0), sz)), color_step(t, smaa_color(src, p + int2(0, -2), sz))));
    e *= step(max(m.x, m.y), 2.0f * d);
    return float4(e, 0.0f, 0.0f);
}

static float E(texture2d<float> t, int2 p, int2 sz, int ch)
{
    if (p.x < 0 || p.y < 0 || p.x >= sz.x || p.y >= sz.y) return 0.0;
    float4 v = t.read(uint2(p));
    return ch == 0 ? v.r : v.g;
}
// The orthogonal area texture (ortho_texture): for edge pattern n
// (crossing edges at the first end on the side of this pixel = 1, on the
// other side = 4; at the last end 2 and 8), the distances left and right
// to the two ends and the subsample set, the two areas (r: below the
// edge, g: above it).
#define ORTHO_SIZE 33
static float2 area_ortho(texture2d<float> area, int n, int left, int right, int set)
{
    return area.read(uint2(n * ORTHO_SIZE + left, set * ORTHO_SIZE + right)).rg;
}
#define MAX_SEARCH 32
// The 2 x 2 edge values of columns c.x - 1 and c.x, rows c.y - 1 and
// c.y, of one channel (ch 0: r, 1: g) in one read (gather), as E gives
// them (0 outside the texture). The order is the order of gather:
// x (c.x - 1, c.y), y (c.x, c.y), z (c.x, c.y - 1), w (c.x - 1, c.y - 1).
// The coordinate is the corner between the four texels, half a texel
// from each center, so rounding cannot move the footprint. The run
// searches below read the edges of two pixels in each step with two
// gathers, in place of six single reads, and stop at the same pixel.
static float4 E4(texture2d<float> t, int2 c, int2 sz, int ch)
{
    constexpr sampler gs(filter::linear, address::clamp_to_edge);
    float2 uv = float2(c) / float2(sz);
    float4 v = ch == 0 ? t.gather(gs, uv, int2(0), component::x) : t.gather(gs, uv, int2(0), component::y);
    bool x0 = c.x - 1 >= 0 && c.x - 1 < sz.x, x1 = c.x >= 0 && c.x < sz.x;
    bool y0 = c.y - 1 >= 0 && c.y - 1 < sz.y, y1 = c.y >= 0 && c.y < sz.y;
    return v * float4(x0 && y1, x1 && y1, x1 && y0, x0 && y0);
}
// The corner factors of the two weights of a run (see the corner
// detection below). dd: distance to the first and the last pixel of the
// run. ce: the continued crossing edges at the first and the last end on
// the side of this pixel (xy, for the first weight) and of the other
// pixel (zw, for the second weight).
static float2 corner(float2 dd, float4 ce)
{
    float2 lr = step(dd.xy, dd.yx);
    float2 r = 0.75 * lr / (lr.x + lr.y);
    return saturate(float2(1.0 - r.x * ce.x - r.y * ce.y, 1.0 - r.x * ce.z - r.y * ce.w));
}
// Diagonal detection (SMAASearchDiag1, SMAASearchDiag2, SMAAAreaDiag
// and SMAACalculateDiagWeights of the SMAA reference, with point reads
// in place of the bilinear reads; MAX_SEARCH_DIAG is the "ultra"
// value). search_diag goes along a diagonal while each pixel has both
// edges of a diagonal step (two: the left edge of the next pixel and
// the top edge). It returns the steps and 1 when it found no end. The
// area texture is the diagonal part of the SMAA area texture
// (diag_area_texture), 20 x 20 distances for each of the 4 x 4
// crossing edge cases.
#define MAX_SEARCH_DIAG 16
static float2 search_diag(texture2d<float> edges, int2 p, int2 dir, int2 sz, bool two, thread float2 &end)
{
    float z = -1.0, w = 1.0;
    int2 q = p;
    end = float2(0.0);
    while (z < float(MAX_SEARCH_DIAG - 1) && w > 0.9) {
        q += dir;
        z += 1.0;
        end = float2(E(edges, two ? q + int2(1, 0) : q, sz, 0), E(edges, q, sz, 1));
        w = dot(end, float2(0.5));
    }
    return float2(z, w);
}
static float2 area_diag(texture2d<float> area, float2 dist, float2 cc, int set)
{
    return area.read(uint2(20.0 * cc + dist) + uint2(0, 80 * set)).rg;
}
static float2 diag_weights(texture2d<float> edges, texture2d<float> area, int2 p, int2 sz, float2 e, int2 set)
{
    float2 w = float2(0.0), end;
    float4 d;
    if (e.x > 0.5) {
        d.xz = search_diag(edges, p, int2(-1, 1), sz, false, end);
        d.x += float(end.y > 0.9);
    } else
        d.xz = float2(0.0);
    d.yw = search_diag(edges, p, int2(1, -1), sz, false, end);
    if (d.x + d.y > 2.0) {
        int2 a = p + int2(-int(d.x), int(d.x)), b = p + int2(int(d.y), -int(d.y));
        float4 c = float4(E(edges, a + int2(-1, 0), sz, 1), E(edges, a, sz, 0), E(edges, b + int2(1, 0), sz, 1),
                          E(edges, b + int2(1, -1), sz, 0));
        float2 cc = select(2.0 * c.xz + c.yw, float2(0.0), d.zw >= 0.9);
        w += area_diag(area, d.xy, cc, set.x);
    }
    d.xz = search_diag(edges, p, int2(-1, -1), sz, true, end);
    if (E(edges, p + int2(1, 0), sz, 0) > 0.5) {
        d.yw = search_diag(edges, p, int2(1, 1), sz, true, end);
        d.y += float(end.y > 0.9);
    } else
        d.yw = float2(0.0);
    if (d.x + d.y > 2.0) {
        int2 a = p - int2(int(d.x)), b = p + int2(int(d.y));
        float4 c = float4(E(edges, a + int2(-1, 0), sz, 1), E(edges, a + int2(0, -1), sz, 0),
                          E(edges, b + int2(1, 0), sz, 1), E(edges, b + int2(1, 0), sz, 0));
        float2 cc = select(2.0 * c.xz + c.yw, float2(0.0), d.zw >= 0.9);
        w += area_diag(area, d.xy, cc, set.y).yx;
    }
    return w;
}
// Pass 2: blend weights.
// Edge on the top side (horizontal run along x, crossing edges are left
// edges): r = part of the pixel above that this pixel takes, g = part of
// this pixel that the pixel above takes.
// Edge on the left side (vertical run along y, crossing edges are top
// edges): b = part of the left pixel that this pixel takes, a = part of
// this pixel that the left pixel takes.
// The areas come from the orthogonal area texture (SMAAArea), with the
// exact distances (the reference stores the square roots of 16
// distances and filters between them).
// si: the subsample sets of SMAA T2x (@SUBSAMPLE_INDICES of the
// reference): x vertical, y horizontal, z and w the two diagonal
// directions; all 0 for SMAA 1x.
// Corner detection (SMAA corner rounding 25): when the crossing edge at
// an end continues for one more pixel away from the run, the end is a
// corner of a shape and not a step of a line. The weight of that side
// then decreases by 0.75 of the weight at the nearer end (0.375 at each
// end for a pixel at the middle of the run), so corners stay sharp.
fragment float4 smaa_weights(FV in [[stage_in]], texture2d<float> edges [[texture(0)]],
    texture2d<float> area [[texture(1)]], texture2d<float> ortho [[texture(2)]], constant int4 &si [[buffer(0)]])
{
    int2 sz = int2(edges.get_width(), edges.get_height());
    int2 p = int2(in.pos.xy);
    float2 e = edges.read(uint2(p)).rg;
    float4 w = float4(0.0);
// A diagonal has priority: it skips the horizontal and the vertical
// runs of the pixel.
    if (e.y > 0.5) {
        float2 dw = diag_weights(edges, area, p, sz, e, si.zw);
        if (dw.x + dw.y > 0.0) return float4(dw, 0.0, 0.0);
    }
    if (e.y > 0.5) {
        int xl = p.x, xr = p.x, i;
        bool okl = true, okr = true;
// Step at x: stop at a crossing edge (r of x in rows y and y - 1) or
// at the end of the run (g of x - 1); two steps (x = xl, xl - 1) for
// each pair of gathers.
        for (i = 0; i < MAX_SEARCH; i += 2) {
            float4 r = E4(edges, int2(xl, p.y), sz, 0), g = E4(edges, int2(xl - 1, p.y), sz, 1);
            if (r.y > 0.5 || r.z > 0.5 || g.y < 0.5) break;
            xl--;
            if (r.x > 0.5 || r.w > 0.5 || g.x < 0.5) { i++; break; }
            xl--;
        }
        if (i == MAX_SEARCH) okl = false;
// Step at x = xr + 1: r of x in rows y and y - 1, g of x.
        for (i = 0; i < MAX_SEARCH; i += 2) {
            float4 r = E4(edges, int2(xr + 2, p.y), sz, 0), g = E4(edges, int2(xr + 2, p.y), sz, 1);
            if (r.x > 0.5 || r.w > 0.5 || g.x < 0.5) break;
            xr++;
            if (r.y > 0.5 || r.z > 0.5 || g.y < 0.5) { i++; break; }
            xr++;
        }
        if (i == MAX_SEARCH) okr = false;
        float up1 = E(edges, int2(xl, p.y - 1), sz, 0), lo1 = E(edges, int2(xl, p.y), sz, 0);
        float up2 = E(edges, int2(xr + 1, p.y - 1), sz, 0), lo2 = E(edges, int2(xr + 1, p.y), sz, 0);
        int n = (okl ? int(lo1 > 0.5) | int(up1 > 0.5) << 2 : 0) | (okr ? int(lo2 > 0.5) << 1 | int(up2 > 0.5) << 3 : 0);
        float2 ar = area_ortho(ortho, n, p.x - xl, xr - p.x, si.y);
        float2 cf = corner(float2(float(p.x - xl), float(xr - p.x)),
            float4(E(edges, int2(xl, p.y + 1), sz, 0), E(edges, int2(xr + 1, p.y + 1), sz, 0),
                   E(edges, int2(xl, p.y - 2), sz, 0), E(edges, int2(xr + 1, p.y - 2), sz, 0)));
        w.r = ar.x * cf.x; w.g = ar.y * cf.y;
    }
    if (e.x > 0.5) {
        int yt = p.y, yb = p.y, i;
        bool okt = true, okb = true;
// Step at y: g of y in columns x and x - 1, r of y - 1 in column x;
// two steps (y = yt, yt - 1).
        for (i = 0; i < MAX_SEARCH; i += 2) {
            float4 g = E4(edges, int2(p.x, yt), sz, 1), r = E4(edges, int2(p.x, yt - 1), sz, 0);
            if (g.y > 0.5 || g.x > 0.5 || r.y < 0.5) break;
            yt--;
            if (g.z > 0.5 || g.w > 0.5 || r.z < 0.5) { i++; break; }
            yt--;
        }
        if (i == MAX_SEARCH) okt = false;
// Step at y = yb + 1: g of y in columns x and x - 1, r of y in column
// x.
        for (i = 0; i < MAX_SEARCH; i += 2) {
            float4 g = E4(edges, int2(p.x, yb + 2), sz, 1), r = E4(edges, int2(p.x, yb + 2), sz, 0);
            if (g.z > 0.5 || g.w > 0.5 || r.z < 0.5) break;
            yb++;
            if (g.y > 0.5 || g.x > 0.5 || r.y < 0.5) { i++; break; }
            yb++;
        }
        if (i == MAX_SEARCH) okb = false;
        float le1 = E(edges, int2(p.x - 1, yt), sz, 1), cu1 = E(edges, int2(p.x, yt), sz, 1);
        float le2 = E(edges, int2(p.x - 1, yb + 1), sz, 1), cu2 = E(edges, int2(p.x, yb + 1), sz, 1);
        int n = (okt ? int(cu1 > 0.5) | int(le1 > 0.5) << 2 : 0) | (okb ? int(cu2 > 0.5) << 1 | int(le2 > 0.5) << 3 : 0);
        float2 ar = area_ortho(ortho, n, p.y - yt, yb - p.y, si.x);
        float2 cf = corner(float2(float(p.y - yt), float(yb - p.y)),
            float4(E(edges, int2(p.x + 1, yt), sz, 1), E(edges, int2(p.x + 1, yb + 1), sz, 1),
                   E(edges, int2(p.x - 2, yt), sz, 1), E(edges, int2(p.x - 2, yb + 1), sz, 1)));
        w.b = ar.x * cf.x; w.a = ar.y * cf.y;
    }
    return w;
}
// Pass 3: blend (SMAANeighborhoodBlendingPS). The pixel blends along one
// axis only: horizontal when the largest left or right weight is larger
// than the largest top or bottom weight, else vertical. The two weights
// of that axis are normalized; each one mixes the pixel with the
// neighbor on its side by that weight (the reference does this with a
// bilinear read at the weight offset, which gives the same mix).
struct BW { bool any; int2 d; float2 o, w; };
static BW blend_weights(texture2d<float> wt, int2 p, int2 sz)
{
    BW r;
    float4 w = wt.read(uint2(p));
    float4 a = float4(p.x + 1 < sz.x ? wt.read(uint2(p + int2(1, 0))).a : 0.0,
                      p.y + 1 < sz.y ? wt.read(uint2(p + int2(0, 1))).g : 0.0, w.b, w.r);
    bool h = max(a.x, a.z) > max(a.y, a.w);
    r.any = dot(a, float4(1.0)) >= 1e-5;
    r.o = h ? a.xz : a.yw;
    r.w = r.any ? r.o / (r.o.x + r.o.y) : float2(0.0);
    r.d = h ? int2(1, 0) : int2(0, 1);
    return r;
}

// the mix is done in linear light; alpha: the speed of the pixel, by which smaa_resolve finds pixels that do not match
fragment float4 smaa_blend(FV in [[stage_in]], texture2d<float> src [[texture(0)]], texture2d<float> wt [[texture(1)]],
                           texture2d<float> motion [[texture(2)]], constant uint &temporal [[buffer(0)]])
{
    int2 sz = int2(src.get_width(), src.get_height()), p = int2(in.pos.xy);
    float3 c = src.read(uint2(p)).rgb;
    float2 v = temporal != 0u ? motion.read(uint2(p)).xy : 0.0f;
    BW b = blend_weights(wt, p, sz);
    if (b.any) {
        int2 p1 = clampc(p + b.d, sz), p2 = clampc(p - b.d, sz);
        float3 l = decode(c), n1 = decode(src.read(uint2(p1)).rgb), n2 = decode(src.read(uint2(p2)).rgb);
        c = encode(b.w.x * mix(l, n1, b.o.x) + b.w.y * mix(l, n2, b.o.y));
        if (temporal != 0u) v = b.w.x * mix(v, motion.read(uint2(p1)).xy, b.o.x) + b.w.y * mix(v, motion.read(uint2(p2)).xy, b.o.y);
    }
    return float4(c, sqrt(5.0f * length(v)));
}
// Not in the reference: the last frame counts only where it saw a surface at the expected depth, and it is limited to the colors
// around the pixel while the camera moves. The game tells no motion of its characters, and this keeps them from leaving a trail.
fragment float4 smaa_resolve(FV in [[stage_in]], texture2d<float> now [[texture(0)]], texture2d<float> last [[texture(1)]],
                             texture2d<float> motion [[texture(2)]], texture2d<float> last_motion [[texture(3)]], constant uint &history [[buffer(0)]])
{
    constexpr sampler lin(filter::linear, address::clamp_to_edge);
    int2 sz = int2(now.get_width(), now.get_height()), p = int2(in.pos.xy);
    float4 c = now.read(uint2(p));
    if (history == 0u) return float4(c.rgb, 1.0f);
    float4 m = motion.read(uint2(p));
    float2 uv = (float2(p) + 0.5f) / float2(sz) - m.xy;
    if (any(uv < 0.0f) || any(uv > 1.0f)) return float4(c.rgb, 1.0f);
    int2 q = int2(uv * float2(sz));
    // A still picture: lines thinner than a pixel show in one of the two frames only, limiting them would make them flicker.
    // What the last frame saw here must still be near, else something moved away.
    // Did the last frame see this surface: mostly the pixel itself tells, else one of those around it.
    float was = last_motion.read(uint2(clampc(q, sz))).z;
    bool seen = abs(was - m.w) < 1.0f + 0.03f * m.w, still = length(m.xy * float2(sz)) < 0.05f, here = !still || abs(m.w - was) < 1.0f + 0.03f * was;
    for (int i = 0; i < 9 && !(seen && here); i++) {
        int2 o = int2(i % 3, i / 3) - 1;
        seen = seen || abs(last_motion.read(uint2(clampc(q + o, sz))).z - m.w) < 1.0f + 0.03f * m.w;
        here = here || abs(motion.read(uint2(clampc(p + o, sz))).w - was) < 1.0f + 0.03f * was;
    }
    if (!seen) return float4(c.rgb, 1.0f);
    float3 lo = 0.0f, hi = 1.0e4f;
    if (!still || !here) {
        lo = hi = c.rgb;
        for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) { float3 n = now.read(uint2(clampc(p + int2(x, y), sz))).rgb; lo = min(lo, n); hi = max(hi, n); }
    }
    float4 h = last.sample(lin, uv);
    float k = 0.5f * saturate(1.0f - sqrt(abs(c.a * c.a - h.a * h.a) / 5.0f) * 30.0f);
    float3 r = encode(mix(decode(c.rgb), decode(clamp(h.rgb, lo, hi)), k));
    // The mean of two frames half a pixel apart softens textures: a little of the detail comes back. It is taken from both
    // frames alike, so that a still picture does not alternate.
    float3 around = 0.0f;
    const int2 side[4] = { int2(-1, 0), int2(1, 0), int2(0, -1), int2(0, 1) };
    for (int i = 0; i < 4; i++) around += now.read(uint2(clampc(p + side[i], sz))).rgb + last.sample(lin, uv + float2(side[i]) / float2(sz)).rgb;
    float3 detail = 0.5f * (c.rgb + h.rgb) - around / 8.0f;
    r += clamp(0.5f * detail, -0.12f * r, 0.12f * r) * (2.0f * k);
    return float4(r, 1.0f);
}
