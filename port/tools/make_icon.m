/* Draws the app icon (our own drawing: a dark visor with a red target line) into an .iconset folder.
   build: clang -fobjc-arc -framework AppKit make_icon.m -o make_icon;  use: make_icon <out.iconset> */
#import <AppKit/AppKit.h>

static void draw(CGContextRef c, CGFloat s)
{
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGRect box = CGRectMake(s * 0.098, s * 0.098, s * 0.804, s * 0.804);           /* macOS icon grid */
    CGPathRef shape = CGPathCreateWithRoundedRect(box, s * 0.18, s * 0.18, NULL);
    CGContextSaveGState(c);
    CGContextSetShadowWithColor(c, CGSizeMake(0, -s * 0.01), s * 0.02, [NSColor colorWithWhite:0 alpha:0.5].CGColor);
    CGContextAddPath(c, shape);
    CGContextSetRGBFillColor(c, 0.02, 0.05, 0.05, 1);
    CGContextFillPath(c);
    CGContextRestoreGState(c);
    CGContextAddPath(c, shape);
    CGContextClip(c);
    CGPoint mid = CGPointMake(s * 0.5, s * 0.53);
    CGFloat glow[] = { 0.24,0.62,0.58,1,  0.06,0.24,0.24,1,  0.01,0.04,0.045,1 }, stops[] = { 0, 0.5, 1 };
    CGGradientRef g = CGGradientCreateWithColorComponents(cs, glow, stops, 3);
    CGContextDrawRadialGradient(c, g, mid, 0, mid, s * 0.5, kCGGradientDrawsAfterEndLocation);
    for (int i = 0; i < 3; i++) {
        CGContextSetRGBStrokeColor(c, 0.65, 0.95, 0.9, i ? 0.25 : 0.55);
        CGContextSetLineWidth(c, s * (i ? 0.006 : 0.012));
        CGContextAddArc(c, mid.x, mid.y, s * (0.33 - 0.075 * i), 0, 6.2832, 0);
        CGContextStrokePath(c);
    }
    /* a soldier's helmet with two lit eyes */
    CGContextSetRGBFillColor(c, 0.01, 0.025, 0.03, 1);
    CGMutablePathRef p = CGPathCreateMutable();
    #define P(x, y) s * (x), s * (y)
    CGPathMoveToPoint(p, NULL, P(0.16, 0.0));
    CGPathAddCurveToPoint(p, NULL, P(0.18, 0.20), P(0.28, 0.24), P(0.38, 0.27));
    CGPathAddLineToPoint(p, NULL, P(0.37, 0.36));
    CGPathAddCurveToPoint(p, NULL, P(0.31, 0.42), P(0.31, 0.50), P(0.32, 0.55));
    CGPathAddCurveToPoint(p, NULL, P(0.33, 0.78), P(0.67, 0.78), P(0.68, 0.55));
    CGPathAddCurveToPoint(p, NULL, P(0.69, 0.50), P(0.69, 0.42), P(0.63, 0.36));
    CGPathAddLineToPoint(p, NULL, P(0.62, 0.27));
    CGPathAddCurveToPoint(p, NULL, P(0.72, 0.24), P(0.82, 0.20), P(0.84, 0.0));
    CGPathCloseSubpath(p);
    CGContextAddPath(c, p);
    CGContextFillPath(c);
    CGPathRelease(p);
    for (int k = -1; k <= 1; k += 2) {
        CGContextSaveGState(c);
        CGContextSetShadowWithColor(c, CGSizeZero, s * 0.05, [NSColor colorWithSRGBRed:1 green:0.15 blue:0.1 alpha:1].CGColor);
        CGContextSetRGBFillColor(c, 0.95, 0.16, 0.12, 1);
        CGContextTranslateCTM(c, s * (0.5 + k * 0.078), s * 0.505);
        CGContextRotateCTM(c, k * 0.16);
        CGContextFillEllipseInRect(c, CGRectMake(-s * 0.048, -s * 0.024, s * 0.096, s * 0.048));
        CGContextRestoreGState(c);
    }
    CGContextSetRGBFillColor(c, 0, 0, 0, 0.14);
    for (CGFloat y = 0; y < s && s >= 128; y += s / 64) CGContextFillRect(c, CGRectMake(0, y, s, s / 160));
    CGGradientRelease(g);
    CGPathRelease(shape);
    CGColorSpaceRelease(cs);
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc != 2) { fprintf(stderr, "usage: make_icon <out.iconset>\n"); return 2; }
        NSString *dir = @(argv[1]);
        if (![NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]) return 1;
        for (int pt = 16; pt <= 512; pt *= 2)
            for (int k = 1; k <= 2; k++) {
                if (pt == 64) continue;
                int px = pt * k;
                NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:px pixelsHigh:px bitsPerSample:8
                    samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
                draw([NSGraphicsContext graphicsContextWithBitmapImageRep:rep].CGContext, px);
                NSString *name = [NSString stringWithFormat:@"icon_%dx%d%@.png", pt, pt, k == 2 ? @"@2x" : @""];
                if (![[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[dir stringByAppendingPathComponent:name] atomically:YES]) return 1;
            }
    }
    return 0;
}
