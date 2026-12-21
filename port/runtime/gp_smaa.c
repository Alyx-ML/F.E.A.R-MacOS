/* The area textures of SMAA, calculated with the method of Scripts/AreaTex.py of the reference implementation
   (github.com/iryoku/smaa, MIT licence: third_party/licenses/SMAA-LICENSE.txt). From the author's port of Prototype. */
#include "gp_smaa.h"
#include <math.h>
#include <stddef.h>

/* The subsample offsets of the area textures (SUBSAMPLE_OFFSETS_ORTHO and
   SUBSAMPLE_OFFSETS_DIAG of AreaTex.py): set 0 for SMAA 1x, sets 1 and 2
   for the two frames of SMAA T2x. */
static const double ortho_offsets[GP_SMAA_SETS] = { 0.0, -0.25, 0.25 };
static const double diag_offsets[GP_SMAA_SETS][2] = { { 0.0, 0.0 }, { 0.25, -0.25 }, { -0.25, 0.25 } };

/* The orthogonal SMAA area texture: a port of areaortho, area and
   smootharea of AreaTex.py. Texel (33 * pattern + left, 33 * set + right)
   has the two areas (r, g) of the pattern for the distances left and right
   (0 to 32, not compressed) and the subsample set, as 8-bit values (the
   script truncates 255 * area). */
#define ORTHO_SMOOTH 32.0

/* The area under the line p1 -> p2 for the pixel x .. x + 1 (area of
   areaortho). */
static void ortho_area1(double p1x, double p1y, double p2x, double p2y, double x, double r[2])
{
    double dx = p2x - p1x, dy = p2y - p1y, x1 = x, x2 = x + 1.0;
    double y1 = p1y + dy * (x1 - p1x) / dx, y2 = p1y + dy * (x2 - p1x) / dx, a;
    r[0] = r[1] = 0.0;
    if (!((x1 >= p1x && x1 < p2x) || (x2 > p1x && x2 <= p2x))) return;
    if (copysign(1.0, y1) == copysign(1.0, y2) || fabs(y1) < 1e-4 || fabs(y2) < 1e-4)
    {
        a = (y1 + y2) / 2.0;
        if (a < 0.0)
            r[0] = fabs(a);
        else
            r[1] = fabs(a);
    }
    else
    {
        double xc = -p1y * dx / dy + p1x, ip, fr = modf(xc, &ip);
        double a1 = xc > p1x ? y1 * fr / 2.0 : 0.0, a2 = xc < p2x ? y2 * (1.0 - fr) / 2.0 : 0.0;
        a = fabs(a1) > fabs(a2) ? a1 : -a2;
        r[0] = a < 0.0 ? fabs(a1) : fabs(a2);
        r[1] = a < 0.0 ? fabs(a2) : fabs(a1);
    }
}

/* The sum of the two halves of a U pattern after smootharea. */
static void ortho_smooth(double d, const double a1[2], const double a2[2], double r[2])
{
    double p = fmin(fmax(d / ORTHO_SMOOTH, 0.0), 1.0);
    int k;
    for (k = 0; k < 2; k++)
    {
        double b1 = sqrt(a1[k] * 2.0) * 0.5, b2 = sqrt(a2[k] * 2.0) * 0.5;
        r[k] = b1 + (a1[k] - b1) * p + b2 + (a2[k] - b2) * p;
    }
}

/* The mean of the full Z line and the two L halves (Z patterns 6 and 9 with
   an offset). */
static void ortho_z(double d, double ya, double yb, int left, double r[2])
{
    double a1[2], a2[2], a3[2];
    ortho_area1(0.0, ya, d, yb, left, a1);
    ortho_area1(0.0, ya, d / 2.0, 0.0, left, a2);
    ortho_area1(d / 2.0, 0.0, d, yb, left, a3);
    r[0] = (a1[0] + a2[0] + a3[0]) / 2.0;
    r[1] = (a1[1] + a2[1] + a3[1]) / 2.0;
}

static void ortho_area(int pattern, int left, int right, double offset, double r[2])
{
    double d = (double)(left + right + 1), o1 = 0.5 + offset, o2 = 0.5 + offset - 1.0, a1[2], a2[2];
    r[0] = r[1] = 0.0;
    switch (pattern)
    {
    case 1:
        if (left <= right) ortho_area1(0.0, o2, d / 2.0, 0.0, left, r);
        break;
    case 2:
        if (left >= right) ortho_area1(d / 2.0, 0.0, d, o2, left, r);
        break;
    case 3:
        ortho_area1(0.0, o2, d / 2.0, 0.0, left, a1);
        ortho_area1(d / 2.0, 0.0, d, o2, left, a2);
        ortho_smooth(d, a1, a2, r);
        break;
    case 4:
        if (left <= right) ortho_area1(0.0, o1, d / 2.0, 0.0, left, r);
        break;
    case 6:
        if (fabs(offset) > 0.0)
            ortho_z(d, o1, o2, left, r);
        else
            ortho_area1(0.0, o1, d, o2, left, r);
        break;
    case 7:
    case 14:
        ortho_area1(0.0, o1, d, o2, left, r);
        break;
    case 8:
        if (left >= right) ortho_area1(d / 2.0, 0.0, d, o1, left, r);
        break;
    case 9:
        if (fabs(offset) > 0.0)
            ortho_z(d, o2, o1, left, r);
        else
            ortho_area1(0.0, o2, d, o1, left, r);
        break;
    case 11:
    case 13:
        ortho_area1(0.0, o2, d, o1, left, r);
        break;
    case 12:
        ortho_area1(0.0, o1, d / 2.0, 0.0, left, a1);
        ortho_area1(d / 2.0, 0.0, d, o1, left, a2);
        ortho_smooth(d, a1, a2, r);
        break;
    default: /* 0, 5, 10, 15: no area */
        break;
    }
}

void gp_smaa_ortho(uint8_t *out)
{
    enum { W = 16 * GP_SMAA_ORTHO };
    for (int set = 0; set < GP_SMAA_SETS; set++)
        for (int pat = 0; pat < 16; pat++)
            for (int left = 0; left < GP_SMAA_ORTHO; left++)
                for (int right = 0; right < GP_SMAA_ORTHO; right++) {
                    double r[2];
                    size_t i = ((size_t)(set * GP_SMAA_ORTHO + right) * W + (size_t)(pat * GP_SMAA_ORTHO + left)) * 2u;
                    ortho_area(pat, left, right, ortho_offsets[set], r);
                    out[i] = (uint8_t)(255.0 * fmin(r[0], 1.0));
                    out[i + 1] = (uint8_t)(255.0 * fmin(r[1], 1.0));
                }
}

/* The diagonal SMAA area texture: a port of areadiag, area, area1, tex2ddiag
   and tex4ddiag of AreaTex.py, for the three subsample sets stacked
   vertically (80 rows each). Texel (20 * ex + left, 80 * set + 20 * ey +
   right) has the two areas of the diagonal pattern with the crossing edge
   case (ex, ey) and the distances left and right, as 8-bit values (the
   script truncates 255 * area). The offset of the set moves each end of
   the line that has a crossing edge. The areas come from 30 x 30 samples of
   each pixel (the same sampling as the script). */
#define DIAG_SAMPLES 30

/* The part of the samples of the pixel at (px, py) on the positive side of
   the line p1 -> p2 (all samples when p1 = p2). */
static double diag_area1(const double p1[2], const double p2[2], double px, double py)
{
    double xm, ym, a, b, n = 0.0;
    int x, y;
    if (p1[0] == p2[0] && p1[1] == p2[1]) return 1.0;
    xm = (p1[0] + p2[0]) / 2.0;
    ym = (p1[1] + p2[1]) / 2.0;
    a = p2[1] - p1[1];
    b = p1[0] - p2[0];
    for (x = 0; x < DIAG_SAMPLES; x++)
        for (y = 0; y < DIAG_SAMPLES; y++)
        {
            double sx = px + (double)x / (double)(DIAG_SAMPLES - 1), sy = py + (double)y / (double)(DIAG_SAMPLES - 1);
            if (a * (sx - xm) + b * (sy - ym) > 0.0) n += 1.0;
        }
    return n / (double)(DIAG_SAMPLES * DIAG_SAMPLES);
}

void gp_smaa_diag(uint8_t *out)
{
    /* The crossing edge case (ex, ey) of each pattern (edgesdiag). */
    static const uint8_t edges[16][2] = { { 0, 0 }, { 1, 0 }, { 0, 2 }, { 1, 2 }, { 2, 0 }, { 3, 0 }, { 2, 2 }, { 3, 2 },
                                          { 0, 1 }, { 1, 1 }, { 0, 3 }, { 1, 3 }, { 2, 1 }, { 3, 1 }, { 2, 3 }, { 3, 3 } };
    /* Each pattern is the mean of two lines: start p1, and end p2 + (d, d).
       A pattern with one line has it twice. */
    static const uint8_t lines[16][2][4] = {
        { { 1, 1, 1, 1 }, { 1, 0, 1, 0 } }, { { 1, 0, 0, 0 }, { 1, 0, 1, 0 } }, { { 0, 0, 1, 0 }, { 1, 0, 1, 0 } },
        { { 1, 0, 1, 0 }, { 1, 0, 1, 0 } }, { { 1, 1, 0, 0 }, { 1, 1, 1, 0 } }, { { 1, 1, 0, 0 }, { 1, 0, 1, 0 } },
        { { 1, 1, 1, 0 }, { 1, 1, 1, 0 } }, { { 1, 1, 1, 0 }, { 1, 0, 1, 0 } }, { { 0, 0, 1, 1 }, { 1, 0, 1, 1 } },
        { { 1, 0, 1, 1 }, { 1, 0, 1, 1 } }, { { 0, 0, 1, 1 }, { 1, 0, 1, 0 } }, { { 1, 0, 1, 1 }, { 1, 0, 1, 0 } },
        { { 1, 1, 1, 1 }, { 1, 1, 1, 1 } }, { { 1, 1, 1, 1 }, { 1, 0, 1, 1 } }, { { 1, 1, 1, 1 }, { 1, 1, 1, 0 } },
        { { 1, 1, 1, 1 }, { 1, 0, 1, 0 } } };
    int set, pat, left, right, k;
    for (set = 0; set < GP_SMAA_SETS; set++)
        for (pat = 0; pat < 16; pat++)
            for (left = 0; left < GP_SMAA_DIAG; left++)
                for (right = 0; right < GP_SMAA_DIAG; right++)
                {
                    double dd = (double)(left + right + 1), r[2] = { 0.0, 0.0 };
                    const double *off = diag_offsets[set];
                    size_t i = ((size_t)(4 * GP_SMAA_DIAG * set + GP_SMAA_DIAG * edges[pat][1] + right) * (4u * GP_SMAA_DIAG) +
                                (size_t)(GP_SMAA_DIAG * edges[pat][0] + left)) * 2u;
                    for (k = 0; k < 2; k++)
                    {
                        const uint8_t *l = lines[pat][k];
                        double p1[2] = { l[0], l[1] }, p2[2] = { l[2] + dd, l[3] + dd };
                        if (edges[pat][0] > 0)
                        {
                            p1[0] += off[0];
                            p1[1] += off[1];
                        }
                        if (edges[pat][1] > 0)
                        {
                            p2[0] += off[0];
                            p2[1] += off[1];
                        }
                        r[0] += 1.0 - diag_area1(p1, p2, 1.0 + left, 0.0 + left);
                        r[1] += diag_area1(p1, p2, 1.0 + left, 1.0 + left);
                    }
                    out[i] = (uint8_t)(255.0 * (r[0] / 2.0));
                    out[i + 1] = (uint8_t)(255.0 * (r[1] / 2.0));
                }
}
