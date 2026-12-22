/* The dispatch list of the contact shadows, derived from bend_sss_cpu.h of Bend Studio's screen-space shadows:

     Copyright 2023 Sony Interactive Entertainment.

     Licensed under the Apache License, Version 2.0 (the "License"); you may not use this file except in compliance with the
     License. You may obtain a copy of the License at

         http://www.apache.org/licenses/LICENSE-2.0

     Unless required by applicable law or agreed to in writing, software distributed under the License is distributed on an
     "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the License for the specific
     language governing permissions and limitations under the License.

   Changes: written in C; positions follow Direct3D 9 (pixel centres at whole numbers). */
#include "gp_contact.h"
#include <math.h>

static int least(int a, int b) { return a < b ? a : b; }
static int most(int a, int b) { return a > b ? a : b; }

/* the screen in four quadrants around the light, each split in two on its long axis */
int gp_contact_dispatches(const float clip[4], int width, int height, const int32_t rect[4], float light[4], gp_contact_dispatch *list)
{
    const int wave = GP_CONTACT_WAVE;
    /* a light beside the camera would be infinitely far outside the screen */
    const float small = fmaxf(0.000002f * (float)wave, 0.001f * fmaxf(fabsf(clip[0]), fabsf(clip[1])));
    float w = clip[3];
    if (w >= 0 && w < small) w = small; else if (w < 0 && w > -small) w = -small;
    light[0] = (clip[0] / w * 0.5f + 0.5f) * (float)width + 0.5f;
    light[1] = (clip[1] / w * -0.5f + 0.5f) * (float)height + 0.5f;
    light[2] = clip[3] == 0 ? 0 : clip[2] / clip[3];
    light[3] = clip[3] > 0 ? 1.0f : -1.0f;
    const int x = (int)(light[0] + 0.5f), y = (int)(light[1] + 0.5f);
    const int box[4] = { rect[0] - x, -(rect[3] - y), rect[2] - x, -(rect[1] - y) };       /* around the light, y up */
    int n = 0;
    for (int q = 0; q < 4; q++) {
        const int vertical = q == 0 || q == 3;
        const int x0 = most(0, (q & 1) ? box[0] : -box[2]) / wave, y0 = most(0, (q & 2) ? box[1] : -box[3]) / wave;
        const int x1 = most(0, ((q & 1) ? box[2] : -box[0]) + wave * (vertical ? 1 : 2) - 1) / wave;
        const int y1 = most(0, ((q & 2) ? box[3] : -box[1]) + wave * (vertical ? 2 : 1) - 1) / wave;
        if (x1 - x0 <= 0 || y1 - y0 <= 0) continue;
        gp_contact_dispatch *a = &list[n++];
        a->groups[0] = wave; a->groups[1] = x1 - x0; a->groups[2] = y1 - y0;
        a->offset[0] = ((q & 1) ? x0 : -x1) + (q >= 2);
        a->offset[1] = ((q & 2) ? -y1 : y0) + (q & 1);
        int diagonal = q == 0 ? box[0] - box[1] : q == 1 ? box[2] + box[1] : q == 2 ? -box[0] - box[3] : -box[2] + box[3];
        diagonal = (diagonal + wave - 1) / wave;
        if (diagonal <= 0) continue;
        gp_contact_dispatch *b = &list[n++];
        *b = *a;
        if (q == 0) { b->groups[2] = least(a->groups[2], diagonal); a->groups[2] -= b->groups[2]; b->offset[1] = a->offset[1] + a->groups[2]; b->offset[0]--; b->groups[1]++; }
        else if (q == 1) { b->groups[1] = least(a->groups[1], diagonal); a->groups[1] -= b->groups[1]; b->offset[0] = a->offset[0] + a->groups[1]; b->groups[2]++; }
        else if (q == 2) { b->groups[1] = least(a->groups[1], diagonal); a->groups[1] -= b->groups[1]; a->offset[0] += b->groups[1]; b->groups[2]++; b->offset[1]--; }
        else { b->groups[2] = least(a->groups[2], diagonal); a->groups[2] -= b->groups[2]; a->offset[1] += b->groups[2]; b->groups[1]++; }
        if (b->groups[1] <= 0 || b->groups[2] <= 0) *b = list[--n];
        if (a->groups[1] <= 0 || a->groups[2] <= 0) *a = list[--n];
    }
    for (int i = 0; i < n; i++) { list[i].offset[0] *= wave; list[i].offset[1] *= wave; }
    return n;
}
