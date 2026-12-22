/* Pictures of the launcher. The game's menu background and logo are textures in its LTAR archives (.Arch00). They are read
   from the player's copy each time the launcher opens and never stored. tools/ltar.py describes the archive format. */
#import "gp_launcher.h"
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>

#define ART_SIDE_MAX 4096

static bool read_at(int fd, void *dst, size_t n, uint64_t off)
{
    for (size_t done = 0; done < n; ) {
        ssize_t r = pread(fd, (char *)dst + done, n - done, (off_t)(off + done));
        if (r <= 0) return false;
        done += (size_t)r;
    }
    return true;
}

/* an uncompressed file of an archive, found by the end of its path; nil when the archive does not have it */
static NSData *archive_file(NSString *archive, const char *dir_end, const char *file)
{
    struct { char magic[4]; uint32_t version, names, dirs, files; } h;
    #pragma pack(push, 1)
    typedef struct { uint32_t name; uint64_t offset, packed, size; uint32_t compression; } entry;
    typedef struct { uint32_t name, child, next, files; } folder;
    #pragma pack(pop)
    int fd = open(archive.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) return nil;
    NSMutableData *out = nil;
    char *names = NULL; entry *files = NULL; folder *dirs = NULL;
    if (!read_at(fd, &h, sizeof h, 0) || memcmp(h.magic, "LTAR", 4) || h.version != 3 ||
        !h.names || h.names > (64u << 20) || h.files > (1u << 20) || h.dirs > (1u << 20)) goto done;
    names = calloc(1, (size_t)h.names + 1);
    files = calloc(h.files + 1, sizeof *files);
    dirs = calloc(h.dirs + 1, sizeof *dirs);
    if (!names || !files || !dirs) goto done;
    uint64_t at = 0x30;
    if (!read_at(fd, names, h.names, at)) goto done;
    at += h.names;
    if (!read_at(fd, files, h.files * sizeof *files, at)) goto done;
    at += h.files * sizeof *files;
    if (!read_at(fd, dirs, h.dirs * sizeof *dirs, at)) goto done;
    size_t i = 0;                                                    /* the files are stored in folder order */
    for (uint32_t d = 0; d < h.dirs && !out; d++) {
        if (dirs[d].name >= h.names || dirs[d].files > h.files - i) goto done;
        const char *dn = names + dirs[d].name;
        size_t dl = strlen(dn), el = strlen(dir_end);
        bool here = dl >= el && !strcasecmp(dn + dl - el, dir_end);
        for (uint32_t k = 0; k < dirs[d].files; k++, i++) {
            const entry *e = &files[i];
            if (!here || e->name >= h.names || strcasecmp(names + e->name, file)) continue;
            if (e->compression || e->packed != e->size || e->size < 128 || e->size > (64u << 20)) goto done;
            NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)e->size];
            if (data && read_at(fd, data.mutableBytes, data.length, e->offset)) out = data;
            break;
        }
    }
done:
    free(names); free(files); free(dirs);
    close(fd);
    return out;
}

/* the size of an uncompressed 32-bit BGRA .dds; false for every other format */
static bool dds_bgra(NSData *dds, size_t *w, size_t *h)
{
    uint32_t v[32];
    if (dds.length < sizeof v) return false;
    memcpy(v, dds.bytes, sizeof v);
    *h = v[3]; *w = v[4];
    return !memcmp(dds.bytes, "DDS ", 4) && v[22] == 32 && v[23] == 0xff0000 && v[25] == 0xff &&
           *w && *h && *w <= ART_SIDE_MAX && *h <= ART_SIDE_MAX && dds.length >= 128 + *w * *h * 4;
}

static CGImageRef image_from(NSData *pixels, size_t w, size_t h, CGBitmapInfo info) CF_RETURNS_RETAINED
{
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGDataProviderRef p = CGDataProviderCreateWithCFData((__bridge CFDataRef)pixels);
    CGImageRef img = CGImageCreate(w, h, 8, 32, w * 4, cs, info, p, NULL, true, kCGRenderingIntentDefault);
    CGDataProviderRelease(p);
    CGColorSpaceRelease(cs);
    return img;
}

CGImageRef gp_art_game_background(NSString *game)
{
    NSData *dds = archive_file([game stringByAppendingPathComponent:@"FEAR.Arch00"], "menu\\art", "screenback.dds");
    size_t w, h;
    if (!dds || !dds_bgra(dds, &w, &h)) return NULL;
    return image_from([dds subdataWithRange:NSMakeRange(128, w * h * 4)], w, h,
                      (CGBitmapInfo)kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
}

/* The splash screen is the logo on black above the legal text. The part above the text is cut out, and the brightness
   becomes the alpha, so the logo and its glow can lie on the background picture. */
CGImageRef gp_art_game_logo(NSString *game)
{
    NSData *dds = archive_file([game stringByAppendingPathComponent:@"FEARL.Arch00"], "localization", "splash.dds");
    size_t w, h;
    if (!dds || !dds_bgra(dds, &w, &h)) return NULL;
    const uint8_t *px = (const uint8_t *)dds.bytes + 128;
    #define LUM(x, y) MAX(px[((y) * w + (x)) * 4], MAX(px[((y) * w + (x)) * 4 + 1], px[((y) * w + (x)) * 4 + 2]))
    size_t top = h, bottom = 0, left = w, right = 0, limit = h * 33 / 100;
    for (size_t y = 0; y < limit; y++) {
        size_t lit = 0;
        for (size_t x = 0; x < w; x++) if (LUM(x, y) > 24) lit++;
        if (lit) { if (top == h) top = y; bottom = y + 1; }
        else if (top != h && y - bottom > h / 64 && bottom - top > h / 8) break;      /* the gap above the legal text */
    }
    if (bottom <= top) return NULL;
    for (size_t y = top; y < bottom; y++)
        for (size_t x = 0; x < w; x++) if (LUM(x, y) > 8) { left = MIN(left, x); right = MAX(right, x + 1); }
    size_t cw = right - left, ch = bottom - top;
    NSMutableData *out = [NSMutableData dataWithLength:cw * ch * 4];
    uint8_t *o = out.mutableBytes;
    for (size_t y = 0; y < ch; y++)
        for (size_t x = 0; x < cw; x++, o += 4) {
            const uint8_t *p = px + ((top + y) * w + left + x) * 4;
            double fade = MIN(1.0, MIN(x, cw - 1 - x) / (cw * 0.07));      /* the glow ends abruptly at the sides */
            for (int k = 0; k < 3; k++) o[k] = (uint8_t)(p[k] * fade);      /* already multiplied by the alpha */
            o[3] = (uint8_t)(LUM(left + x, top + y) * fade);
        }
    #undef LUM
    return image_from(out, cw, ch, (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
}

NSImage *gp_art_game_icon(NSString *game)
{
    return [[NSImage alloc] initWithContentsOfFile:[game stringByAppendingPathComponent:@"goggame-1423058413.ico"]];
}

/* a dark teal room with target rings and scan lines, in the colors of the game's menus */
CGImageRef gp_art_drawn_background(size_t w, size_t h)
{
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, w, h, 8, 0, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    if (!c) { CGColorSpaceRelease(cs); return NULL; }
    CGFloat fw = (CGFloat)w, fh = (CGFloat)h, r = fh * 0.46;
    CGPoint mid = CGPointMake(fw * 0.66, fh * 0.52);
    CGFloat glow[] = { 0.12,0.36,0.34,1,  0.04,0.14,0.14,1,  0.01,0.03,0.035,1 }, stops[] = { 0, 0.45, 1 };
    CGGradientRef g = CGGradientCreateWithColorComponents(cs, glow, stops, 3);
    CGContextDrawRadialGradient(c, g, mid, 0, mid, fw * 0.62, kCGGradientDrawsAfterEndLocation);
    CGGradientRelease(g);
    for (int i = 0; i < 5; i++) {
        CGFloat q = r * (1 - i * 0.19);
        CGContextSetRGBStrokeColor(c, 0.45, 0.78, 0.72, i % 2 ? 0.10 : 0.22);
        CGContextSetLineWidth(c, i == 0 ? 3 : 1.5);
        CGContextAddArc(c, mid.x, mid.y, q, 0.35 * i, 0.35 * i + (i % 2 ? 4.4 : 6.2832), 0);
        CGContextStrokePath(c);
    }
    for (int i = 0; i < 72; i++) {
        CGFloat a = i * (CGFloat)M_PI / 36, q = i % 6 ? r * 1.025 : r * 1.06;
        CGContextSetRGBStrokeColor(c, 0.45, 0.78, 0.72, 0.25);
        CGContextMoveToPoint(c, mid.x + cos(a) * r, mid.y + sin(a) * r);
        CGContextAddLineToPoint(c, mid.x + cos(a) * q, mid.y + sin(a) * q);
        CGContextStrokePath(c);
    }
    CGContextSetRGBFillColor(c, 0, 0, 0, 0.16);
    for (size_t y = 0; y < h; y += 4) CGContextFillRect(c, CGRectMake(0, (CGFloat)y, fw, 1.5));
    CGImageRef img = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    CGColorSpaceRelease(cs);
    return img;
}
