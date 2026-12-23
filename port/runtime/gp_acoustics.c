/* see gp_acoustics.h. The game's axes are x right, y up, z ahead, in centimeters; Steam Audio's are x right, y up, z back, in meters. That
   also turns the clockwise front faces of Direct3D into its counterclockwise ones. */
#include "gp_acoustics.h"
#include "gp.h"
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <math.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <stdio.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include "../third_party/SteamAudio/include/phonon.h"

enum { RATE = 48000, FRAMES = GP_AC_FRAMES, VOICES = 96, RAYS = 1024, ORDER = 1, CHANNELS = (ORDER + 1) * (ORDER + 1) };
static const float LONGEST = 2.0f;                            /* seconds of echo */

#define FUNCTIONS(F) F(ContextCreate) F(HRTFCreate) F(BinauralEffectCreate) F(BinauralEffectReset) F(BinauralEffectApply) F(BinauralEffectGetTail) \
    F(DirectEffectCreate) F(DirectEffectReset) F(DirectEffectApply) F(AirAbsorptionCalculate) F(ReflectionEffectCreate) F(ReflectionEffectApply) \
    F(AmbisonicsDecodeEffectCreate) F(AmbisonicsDecodeEffectApply) F(SceneCreate) F(SceneRelease) F(SceneCommit) F(StaticMeshCreate) F(StaticMeshAdd) \
    F(StaticMeshRelease) F(SimulatorCreate) F(SimulatorSetScene) F(SimulatorCommit) F(SimulatorSetSharedInputs) F(SimulatorRunReflections) \
    F(SourceCreate) F(SourceAdd) F(SourceSetInputs) F(SourceGetOutputs)
#define DECLARE(n) __typeof__(&ipl##n) n;
static struct { FUNCTIONS(DECLARE) } ipl;
static IPLContext context;
static IPLHRTF hrtf;
static IPLReflectionEffect echo_effect;
static IPLAmbisonicsDecodeEffect decode;
static IPLSimulator simulator;
static IPLSource listener_source;                             /* the echo is that of a sound at the player's own place */
static atomic_bool ready, headphones;

typedef struct { int slot; uint32_t serial; bool used, fresh, fed; IPLBinauralEffect ears; IPLDirectEffect direct; } voice;
static voice voices[VOICES];

/* ---------------------------------------------------------------- the level, from the renderer to the tracing thread */
typedef struct part { struct part *next; uint64_t level; uint32_t nv, nt; IPLVector3 *v; IPLTriangle *t; } part;
static pthread_mutex_t level_lock = PTHREAD_MUTEX_INITIALIZER;
static part *waiting;
static double camera[3];
static bool camera_known;

void gp_ac_camera(const double p[3])
{
    if (!gp_ac_ready()) return;
    pthread_mutex_lock(&level_lock);
    memcpy(camera, p, sizeof camera); camera_known = true;
    pthread_mutex_unlock(&level_lock);
}
void gp_ac_level(uint64_t level, const void *vertices, uint32_t stride, uint32_t nvertices, const uint16_t *indices, uint32_t count, int32_t base)
{
    enum { SEEN = 1 << 16 };
    static uint64_t *seen, now;
    static uint32_t n;
    if (!gp_ac_ready() || count < 3) return;
    if (!seen) seen = calloc(SEEN, sizeof *seen);
    if (level != now || n > SEEN / 2) { memset(seen, 0, SEEN * sizeof *seen); n = 0; now = level; }
    const uint64_t key = (((uint64_t)(uintptr_t)indices * 0x9E3779B97F4A7C15ull) ^ (((uint64_t)count << 32 | (uint32_t)base) * 0xC2B2AE3D27D4EB4Full)) | 1;
    uint32_t at = (uint32_t)(key >> 40) % SEEN;
    while (seen[at]) { if (seen[at] == key) return; at = (at + 1) % SEEN; }
    seen[at] = key; n++;

    uint32_t low = UINT32_MAX, high = 0;
    for (uint32_t i = 0; i < count; i++) { if (indices[i] < low) low = indices[i]; if (indices[i] > high) high = indices[i]; }
    if (base + (int64_t)low < 0 || base + (int64_t)high >= nvertices) return;
    part *p = calloc(1, sizeof *p);
    p->level = level; p->nv = high - low + 1; p->nt = count / 3;
    p->v = malloc(p->nv * sizeof *p->v); p->t = malloc(p->nt * sizeof *p->t);
    for (uint32_t i = 0; i < p->nv; i++) {
        float f[3];
        memcpy(f, (const uint8_t *)vertices + (size_t)(base + (int64_t)low + i) * stride, 12);
        p->v[i] = (IPLVector3){ f[0] * 0.01f, f[1] * 0.01f, f[2] * -0.01f };
    }
    for (uint32_t i = 0; i < p->nt; i++) for (int j = 0; j < 3; j++) p->t[i].indices[j] = (IPLint32)(indices[3 * i + (uint32_t)j] - low);
    pthread_mutex_lock(&level_lock);
    p->next = waiting; waiting = p;
    pthread_mutex_unlock(&level_lock);
}

/* ---------------------------------------------------------------- tracing */
static pthread_mutex_t echo_lock = PTHREAD_MUTEX_INITIALIZER;
static IPLReflectionEffectParams echo_params;                 /* of the last trace */
static bool echo_known;

static void trace(void)
{
    static IPLScene scene;
    static uint64_t level;
    static double from[3];
    static bool traced;
    static uint32_t triangles, traced_with;
    pthread_mutex_lock(&level_lock);
    part *p = waiting; waiting = NULL;
    double at[3]; memcpy(at, camera, sizeof at);
    const bool known = camera_known;
    pthread_mutex_unlock(&level_lock);
    const bool more = p != NULL;
    uint64_t newest = level;
    if (p) newest = p->level;                                 /* the list has the last one first */
    if (more && (newest != level || !scene)) {
        if (scene) ipl.SceneRelease(&scene);
        IPLSceneSettings s = { .type = IPL_SCENETYPE_DEFAULT };
        if (ipl.SceneCreate(context, &s, &scene) != IPL_STATUS_SUCCESS) gp_fatal("Steam Audio: no scene");
        ipl.SimulatorSetScene(simulator, scene);
        level = newest; traced = false; triangles = traced_with = 0;
        pthread_mutex_lock(&echo_lock); echo_known = false; pthread_mutex_unlock(&echo_lock);
    }
    while (p) {
        part *next = p->next;
        if (p->level == level) {
            /* plaster, concrete, wood and some furniture: the game does not say what a wall is made of */
            static IPLMaterial m = { { 0.10f, 0.13f, 0.20f }, 0.3f, { 0.05f, 0.02f, 0.01f } };
            IPLint32 *which = calloc(p->nt, sizeof *which);
            IPLStaticMeshSettings s = { (IPLint32)p->nv, (IPLint32)p->nt, 1, p->v, p->t, which, &m };
            IPLStaticMesh mesh = NULL;
            if (ipl.StaticMeshCreate(scene, &s, &mesh) == IPL_STATUS_SUCCESS) { ipl.StaticMeshAdd(mesh, scene); ipl.StaticMeshRelease(&mesh); triangles += p->nt; }
            free(which);
        }
        free(p->v); free(p->t); free(p); p = next;
    }
    if (more) { ipl.SceneCommit(scene); ipl.SimulatorCommit(simulator); }
    const double d[3] = { at[0] - from[0], at[1] - from[1], at[2] - from[2] };
    /* Each trace throws other rays, and its echo sounds a little different. One for every step is heard as a warble, and keeps the processor
       busy: a new one comes after a meter and a half, or when much more of the level is known. */
    if (!scene || !known || (traced && triangles < traced_with + traced_with / 20 + 500 && d[0] * d[0] + d[1] * d[1] + d[2] * d[2] < 150 * 150)) return;
    memcpy(from, at, sizeof from); traced = true; traced_with = triangles;
    const IPLCoordinateSpace3 here = { { 1, 0, 0 }, { 0, 1, 0 }, { 0, 0, -1 }, { (float)at[0] * 0.01f, (float)at[1] * 0.01f, (float)at[2] * -0.01f } };
    IPLSimulationInputs in = { .flags = IPL_SIMULATIONFLAGS_REFLECTIONS, .source = here, .reverbScale = { 1, 1, 1 } };
    ipl.SourceSetInputs(listener_source, IPL_SIMULATIONFLAGS_REFLECTIONS, &in);
    IPLSimulationSharedInputs shared = { .listener = here, .numRays = RAYS, .numBounces = 32, .duration = LONGEST, .order = ORDER, .irradianceMinDistance = 1 };
    ipl.SimulatorSetSharedInputs(simulator, IPL_SIMULATIONFLAGS_REFLECTIONS, &shared);
    const uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    ipl.SimulatorRunReflections(simulator);
    const double ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) * 1e-6;
    IPLSimulationOutputs out = { 0 };
    ipl.SourceGetOutputs(listener_source, IPL_SIMULATIONFLAGS_REFLECTIONS, &out);
    pthread_mutex_lock(&echo_lock);
    echo_params = out.reflections; echo_known = true;
    pthread_mutex_unlock(&echo_lock);
    static uint64_t last;
    if (t0 - last > 10000000000ull) {
        last = t0;
        gp_log("sound: echo traced in %.0f ms against %u triangles of the level", ms, triangles);
    }
}

/* ---------------------------------------------------------------- start */
static bool load(void)
{
    char path[2][1200] = { "", "" }, exe[1024];
    uint32_t n = sizeof exe;
    if (getenv("GP_PHONON")) snprintf(path[0], sizeof path[0], "%s", getenv("GP_PHONON"));
    if (!_NSGetExecutablePath(exe, &n) && strrchr(exe, '/')) { *strrchr(exe, '/') = 0; snprintf(path[1], sizeof path[1], "%s/../Frameworks/libphonon.dylib", exe); }
    void *lib = NULL;
    for (int i = 0; i < 2 && !lib; i++) if (path[i][0]) lib = dlopen(path[i], RTLD_NOW | RTLD_LOCAL);
    if (!lib) { gp_log("sound: Steam Audio is not there (%s)", dlerror()); return false; }
#define LOAD(f) if (!(ipl.f = (__typeof__(ipl.f))dlsym(lib, "ipl" #f))) { gp_log("sound: Steam Audio has no ipl" #f); return false; }
    FUNCTIONS(LOAD)
    return true;
}
static void IPLCALL say(IPLLogLevel level, const char *text) { if (level != IPL_LOGLEVEL_DEBUG) gp_log("Steam Audio: %.300s", text); }
static bool make(void)
{
    IPLContextSettings c = { .version = STEAMAUDIO_VERSION, .logCallback = say, .simdLevel = IPL_SIMDLEVEL_NEON };
    IPLAudioSettings a = { RATE, FRAMES };
    IPLHRTFSettings h = { .type = IPL_HRTFTYPE_DEFAULT, .volume = 1, .normType = IPL_HRTFNORMTYPE_RMS };
    if (ipl.ContextCreate(&c, &context) || ipl.HRTFCreate(context, &a, &h, &hrtf)) return false;
    IPLBinauralEffectSettings b = { hrtf };
    IPLDirectEffectSettings d = { 1 };
    for (int i = 0; i < VOICES; i++) if (ipl.BinauralEffectCreate(context, &a, &b, &voices[i].ears) || ipl.DirectEffectCreate(context, &a, &d, &voices[i].direct)) return false;
    IPLReflectionEffectSettings r = { IPL_REFLECTIONEFFECTTYPE_CONVOLUTION, (IPLint32)(LONGEST * RATE), CHANNELS };
    IPLAmbisonicsDecodeEffectSettings e = { { IPL_SPEAKERLAYOUTTYPE_STEREO, 0, NULL }, hrtf, ORDER };
    IPLSimulationSettings s = { .flags = IPL_SIMULATIONFLAGS_REFLECTIONS, .sceneType = IPL_SCENETYPE_DEFAULT, .reflectionType = IPL_REFLECTIONEFFECTTYPE_CONVOLUTION,
                                .maxNumRays = RAYS, .numDiffuseSamples = 32, .maxDuration = LONGEST, .maxOrder = ORDER, .maxNumSources = 1, .numThreads = 1, .samplingRate = RATE, .frameSize = FRAMES };
    IPLSourceSettings o = { IPL_SIMULATIONFLAGS_REFLECTIONS };
    if (ipl.ReflectionEffectCreate(context, &a, &r, &echo_effect) || ipl.AmbisonicsDecodeEffectCreate(context, &a, &e, &decode)
        || ipl.SimulatorCreate(context, &s, &simulator) || ipl.SourceCreate(simulator, &o, &listener_source)) return false;
    ipl.SourceAdd(listener_source, simulator);
    ipl.SimulatorCommit(simulator);
    return true;
}
static void *run(void *none)
{
    (void)none;
    pthread_setname_np("sound: echo");
    if (!load()) return NULL;
    if (!make()) { gp_log("sound: Steam Audio did not start"); return NULL; }
    gp_log("sound: Steam Audio %d.%d.%d", STEAMAUDIO_VERSION_MAJOR, STEAMAUDIO_VERSION_MINOR, STEAMAUDIO_VERSION_PATCH);
    atomic_store(&ready, true);
    for (;;) { usleep(200000); trace(); }
}
void gp_ac_start(void)
{
    static bool started;
    if (started) return;
    started = true;
    pthread_attr_t a;
    pthread_attr_init(&a);
    pthread_attr_set_qos_class_np(&a, QOS_CLASS_UTILITY, 0);
    pthread_attr_setstacksize(&a, 4 << 20);
    pthread_t t;
    if (pthread_create(&t, &a, run, NULL)) gp_log("sound: no thread for Steam Audio");
    else pthread_detach(t);
}
bool gp_ac_ready(void) { return atomic_load(&ready); }
void gp_ac_headphones(bool on) { atomic_store(&headphones, on); }

/* ---------------------------------------------------------------- the sound thread */
static float left[FRAMES], right[FRAMES], to_room[FRAMES];
static void add(float *to, const float *from, float gain) { for (int i = 0; i < FRAMES; i++) to[i] += from[i] * gain; }

bool gp_ac_voice(int slot, uint32_t serial, const float mono[FRAMES], const float direction[3], float meters, float blend, const float band[3], float echo)
{
    voice *v = NULL;
    for (int i = 0; i < VOICES && !v; i++) if (voices[i].used && voices[i].slot == slot && voices[i].serial == serial) v = &voices[i];
    for (int i = 0; i < VOICES && !v; i++) if (!voices[i].used) {
        v = &voices[i];
        v->slot = slot; v->serial = serial; v->used = true;
        ipl.BinauralEffectReset(v->ears); ipl.DirectEffectReset(v->direct);
    }
    if (!v) return false;
    v->fed = true;
    static float dry[FRAMES], ears[2][FRAMES];
    float *in[1] = { (float *)(uintptr_t)mono }, *mid[1] = { dry }, *out[2] = { ears[0], ears[1] };
    IPLAudioBuffer bi = { 1, FRAMES, in }, bm = { 1, FRAMES, mid }, bo = { 2, FRAMES, out };
    /* what is between the sound and the head: the game's own rays found it, with the material */
    IPLDirectEffectParams p = { .flags = (IPLDirectEffectFlags)(IPL_DIRECTEFFECTFLAGS_APPLYAIRABSORPTION | IPL_DIRECTEFFECTFLAGS_APPLYOCCLUSION | IPL_DIRECTEFFECTFLAGS_APPLYTRANSMISSION),
                                .transmissionType = IPL_TRANSMISSIONTYPE_FREQDEPENDENT, .occlusion = 0, .transmission = { band[0], band[1], band[2] } };
    IPLAirAbsorptionModel air = { .type = IPL_AIRABSORPTIONTYPE_DEFAULT };
    ipl.AirAbsorptionCalculate(context, (IPLVector3){ 0, 0, -meters }, (IPLVector3){ 0, 0, 0 }, &air, p.airAbsorption);
    ipl.DirectEffectApply(v->direct, &p, &bi, &bm);
    const float l = sqrtf(direction[0] * direction[0] + direction[1] * direction[1] + direction[2] * direction[2]);
    const float near = blend * fminf(fmaxf((meters - 0.1f) / 0.6f, 0), 1);          /* the player's own weapon and steps are not beside the head */
    if (atomic_load(&headphones)) {
        IPLBinauralEffectParams b = { .direction = l > 1e-6f ? (IPLVector3){ direction[0] / l, direction[1] / l, -direction[2] / l } : (IPLVector3){ 0, 0, -1 },
                                      .interpolation = IPL_HRTFINTERPOLATION_BILINEAR, .spatialBlend = near, .hrtf = hrtf };
        ipl.BinauralEffectApply(v->ears, &b, &bm, &bo);
        add(left, ears[0], 0.7071f); add(right, ears[1], 0.7071f);
    } else {
        const float flat = sqrtf(direction[0] * direction[0] + direction[2] * direction[2]), pan = flat > 1e-6f ? near * direction[0] / fmaxf(flat, 0.25f * l) : 0;
        add(left, dry, sqrtf((1 - pan) * 0.5f)); add(right, dry, sqrtf((1 + pan) * 0.5f));
    }
    add(to_room, mono, echo);
    return true;
}
void gp_ac_finish(float *stereo, const float front[3], const float top[3], float room)
{
    static float ears[2][FRAMES], field[CHANNELS][FRAMES];
    float *out[2] = { ears[0], ears[1] }, *fp[CHANNELS], *in[1] = { to_room };
    IPLAudioBuffer bo = { 2, FRAMES, out }, bf = { CHANNELS, FRAMES, fp }, bi = { 1, FRAMES, in };
    for (int i = 0; i < CHANNELS; i++) fp[i] = field[i];
    for (int i = 0; i < VOICES; i++) {
        voice *v = &voices[i];
        if (!v->used) continue;
        if (!v->fed) {                                       /* it is over: what still rings in the ears */
            if (atomic_load(&headphones)) { ipl.BinauralEffectGetTail(v->ears, &bo); add(left, ears[0], 0.7071f); add(right, ears[1], 0.7071f); }
            v->used = false;
        }
        v->fed = false;
    }
    static IPLReflectionEffectParams p;
    static bool known;
    if (!pthread_mutex_trylock(&echo_lock)) { p = echo_params; known = echo_known; pthread_mutex_unlock(&echo_lock); }
    if (known) {
        p.type = IPL_REFLECTIONEFFECTTYPE_CONVOLUTION; p.numChannels = CHANNELS; p.irSize = (IPLint32)(LONGEST * RATE);
        ipl.ReflectionEffectApply(echo_effect, &p, &bi, &bf, NULL);
        const IPLVector3 f = { front[0], front[1], -front[2] }, u = { top[0], top[1], -top[2] };
        const IPLCoordinateSpace3 head = { { f.y * u.z - f.z * u.y, f.z * u.x - f.x * u.z, f.x * u.y - f.y * u.x }, u, f, { 0, 0, 0 } };
        IPLAmbisonicsDecodeEffectParams d = { ORDER, hrtf, head, atomic_load(&headphones) ? IPL_TRUE : IPL_FALSE };
        ipl.AmbisonicsDecodeEffectApply(decode, &d, &bf, &bo);
        /* the library's echo of a sound in one's own place is louder than the sound, the more so on loudspeakers */
        const float level = room * (atomic_load(&headphones) ? 0.09f : 0.06f);
        add(left, ears[0], level); add(right, ears[1], level);
    }
    for (int i = 0; i < FRAMES; i++) { stereo[2 * i] += left[i]; stereo[2 * i + 1] += right[i]; }
    memset(left, 0, sizeof left); memset(right, 0, sizeof right); memset(to_room, 0, sizeof to_room);
}
