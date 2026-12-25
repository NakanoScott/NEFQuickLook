/*
 * Generates a minimalist, Apple-industrial macOS AppIcon.icns for NEFQuickLook.
 * Visual language: anodized obsidian squircle, precision top-lit chamfer rim,
 * subtle optical viewfinder corner reticles, machined Nikkor Z-mount metallic
 * lens ring with deep multi-coated glass sheen, and a single gold mount index dot.
 * Uses native CoreGraphics + ImageIO with zero external dependencies.
 */
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <math.h>
#import <stdint.h>

static void addSquirclePath(CGContextRef ctx, CGRect r, CGFloat radius) {
    /* Smooth continuous-feel macOS rounded rect approximation */
    CGPathRef p = CGPathCreateWithRoundedRect(r, radius, radius, NULL);
    CGContextAddPath(ctx, p);
    CGPathRelease(p);
}

static NSData *renderIconPNGData(int px) {
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)px, (size_t)px, 8, (size_t)px * 4,
                                             cs, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    if (!ctx) {
        CGColorSpaceRelease(cs);
        return nil;
    }

    CGContextSetAllowsAntialiasing(ctx, true);
    CGContextSetShouldAntialias(ctx, true);

    CGFloat s = (CGFloat)px;
    CGFloat pad = s * 0.092;
    CGRect body = CGRectInset(CGRectMake(0, 0, s, s), pad, pad);
    CGFloat bw = body.size.width;
    CGFloat radius = bw * 0.228;
    CGFloat cx = CGRectGetMidX(body);
    CGFloat cy = CGRectGetMidY(body);
    CGGradientDrawingOptions drawBoth = kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation;

    /* 1. Subtle ground contact shadow matching macOS icon template */
    CGContextSaveGState(ctx);
    CGColorRef shadowColor = CGColorCreateGenericRGB(0.02, 0.03, 0.06, 0.34);
    CGContextSetShadowWithColor(ctx, CGSizeMake(0, -s * 0.018), s * 0.030, shadowColor);
    CGColorRelease(shadowColor);
    addSquirclePath(ctx, body, radius);
    CGContextSetRGBFillColor(ctx, 0.06, 0.075, 0.105, 1.0);
    CGContextFillPath(ctx);
    CGContextRestoreGState(ctx);

    /* 2. Clipped Anodized Obsidian Canvas (#171D28 -> #090C12) */
    CGContextSaveGState(ctx);
    addSquirclePath(ctx, body, radius);
    CGContextClip(ctx);

    CGFloat bgLocs[3] = { 0.0, 0.48, 1.0 };
    CGFloat bgComps[12] = {
        0.105, 0.132, 0.180, 1.0,  /* Top cool machined graphite (#1B222E) */
        0.058, 0.076, 0.110, 1.0,  /* Mid obsidian slate (#0F131C) */
        0.035, 0.047, 0.070, 1.0   /* Bottom deep darkroom (#090C12) */
    };
    CGGradientRef bgGrad = CGGradientCreateWithColorComponents(cs, bgComps, bgLocs, 3);
    CGContextDrawLinearGradient(ctx, bgGrad,
                                CGPointMake(cx, CGRectGetMaxY(body)),
                                CGPointMake(cx, CGRectGetMinY(body)), drawBoth);
    CGGradientRelease(bgGrad);

    /* Subtle top-center ambient specular sheen (anodized aluminum feel) */
    CGFloat ambLocs[2] = { 0.0, 1.0 };
    CGFloat ambComps[8] = {
        0.40, 0.56, 0.85, 0.08,
        0.40, 0.56, 0.85, 0.00
    };
    CGGradientRef ambGrad = CGGradientCreateWithColorComponents(cs, ambComps, ambLocs, 2);
    CGContextDrawRadialGradient(ctx, ambGrad,
                                CGPointMake(cx, CGRectGetMaxY(body) - bw * 0.12), 0.0,
                                CGPointMake(cx, CGRectGetMaxY(body) - bw * 0.12), bw * 0.65, drawBoth);
    CGGradientRelease(ambGrad);

    /* 3. Subtle Optical Viewfinder Corner Reticles (4 crisp L-brackets) */
    CGFloat inset = bw * 0.140;
    CGFloat arm = bw * 0.092;
    CGFloat retW = MAX(1.0, bw * 0.011);
    CGRect vf = CGRectInset(body, inset, inset);
    CGContextSaveGState(ctx);
    CGContextSetLineWidth(ctx, retW);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);
    CGContextSetRGBStrokeColor(ctx, 0.80, 0.86, 0.96, 0.24);

    /* Top-left */
    CGContextBeginPath(ctx);
    CGContextMoveToPoint(ctx, CGRectGetMinX(vf), CGRectGetMaxY(vf) - arm);
    CGContextAddLineToPoint(ctx, CGRectGetMinX(vf), CGRectGetMaxY(vf));
    CGContextAddLineToPoint(ctx, CGRectGetMinX(vf) + arm, CGRectGetMaxY(vf));
    /* Top-right */
    CGContextMoveToPoint(ctx, CGRectGetMaxX(vf) - arm, CGRectGetMaxY(vf));
    CGContextAddLineToPoint(ctx, CGRectGetMaxX(vf), CGRectGetMaxY(vf));
    CGContextAddLineToPoint(ctx, CGRectGetMaxX(vf), CGRectGetMaxY(vf) - arm);
    /* Bottom-left */
    CGContextMoveToPoint(ctx, CGRectGetMinX(vf), CGRectGetMinY(vf) + arm);
    CGContextAddLineToPoint(ctx, CGRectGetMinX(vf), CGRectGetMinY(vf));
    CGContextAddLineToPoint(ctx, CGRectGetMinX(vf) + arm, CGRectGetMinY(vf));
    /* Bottom-right */
    CGContextMoveToPoint(ctx, CGRectGetMaxX(vf) - arm, CGRectGetMinY(vf));
    CGContextAddLineToPoint(ctx, CGRectGetMaxX(vf), CGRectGetMinY(vf));
    CGContextAddLineToPoint(ctx, CGRectGetMaxX(vf), CGRectGetMinY(vf) + arm);
    CGContextStrokePath(ctx);
    CGContextRestoreGState(ctx);

    /* 4. Sculptural Machined Z-Mount Optical Lens Assembly */
    CGFloat outerR = bw * 0.305;
    CGFloat bezelW = bw * 0.056;
    CGFloat innerGlassR = outerR - bezelW;

    /* 4a. Subtle recessed dark housing behind the lens mount */
    CGContextSaveGState(ctx);
    CGContextAddArc(ctx, cx, cy, outerR + bw * 0.022, 0, M_PI * 2.0, 0);
    CGContextSetRGBFillColor(ctx, 0.02, 0.03, 0.05, 0.85);
    CGContextFillPath(ctx);
    CGContextRestoreGState(ctx);

    /* 4b. Precision machined metallic mount ring (vertical brushed titanium gradient) */
    CGContextSaveGState(ctx);
    CGContextAddArc(ctx, cx, cy, outerR, 0, M_PI * 2.0, 0);
    CGContextAddArc(ctx, cx, cy, innerGlassR, 0, M_PI * 2.0, 1);
    CGContextEOClip(ctx);

    CGFloat ringLocs[4] = { 0.0, 0.35, 0.70, 1.0 };
    CGFloat ringComps[16] = {
        0.95, 0.97, 1.00, 0.98,  /* Top specular titanium edge */
        0.74, 0.79, 0.87, 0.96,  /* Upper brushed silver-slate */
        0.42, 0.48, 0.58, 0.96,  /* Lower shadowed titanium */
        0.58, 0.64, 0.74, 0.96   /* Bottom subtle bounce light */
    };
    CGGradientRef ringGrad = CGGradientCreateWithColorComponents(cs, ringComps, ringLocs, 4);
    CGContextDrawLinearGradient(ctx, ringGrad,
                                CGPointMake(cx, cy + outerR),
                                CGPointMake(cx, cy - outerR), drawBoth);
    CGGradientRelease(ringGrad);
    CGContextRestoreGState(ctx);

    /* Hairline groove dividing outer metallic mount & inner barrel */
    CGContextSaveGState(ctx);
    CGContextSetLineWidth(ctx, MAX(0.8, bw * 0.008));
    CGContextSetRGBStrokeColor(ctx, 0.05, 0.07, 0.11, 0.70);
    CGContextAddArc(ctx, cx, cy, innerGlassR + bezelW * 0.18, 0, M_PI * 2.0, 0);
    CGContextStrokePath(ctx);
    CGContextRestoreGState(ctx);

    /* 4c. Deep Multi-Coated Optical Glass Interior */
    CGContextSaveGState(ctx);
    CGContextAddArc(ctx, cx, cy, innerGlassR, 0, M_PI * 2.0, 0);
    CGContextClip(ctx);

    /* Base dark optical glass */
    CGFloat glassLocs[3] = { 0.0, 0.62, 1.0 };
    CGFloat glassComps[12] = {
        0.045, 0.070, 0.118, 1.0,
        0.025, 0.038, 0.068, 1.0,
        0.012, 0.018, 0.032, 1.0
    };
    CGGradientRef glassGrad = CGGradientCreateWithColorComponents(cs, glassComps, glassLocs, 3);
    CGContextDrawRadialGradient(ctx, glassGrad,
                                CGPointMake(cx - innerGlassR * 0.18, cy + innerGlassR * 0.18), 0.0,
                                CGPointMake(cx, cy), innerGlassR * 1.15, drawBoth);
    CGGradientRelease(glassGrad);

    /* Subtle Nikkor / Zeiss multi-coat electric-blue optical flare (top-left) */
    CGFloat coat1Locs[2] = { 0.0, 1.0 };
    CGFloat coat1Comps[8] = {
        0.30, 0.56, 1.00, 0.36,   /* #4D8EFF coating reflection */
        0.30, 0.56, 1.00, 0.00
    };
    CGGradientRef coat1 = CGGradientCreateWithColorComponents(cs, coat1Comps, coat1Locs, 2);
    CGContextDrawRadialGradient(ctx, coat1,
                                CGPointMake(cx - innerGlassR * 0.34, cy + innerGlassR * 0.36), 0.0,
                                CGPointMake(cx - innerGlassR * 0.34, cy + innerGlassR * 0.36), innerGlassR * 0.78, drawBoth);
    CGGradientRelease(coat1);

    /* Counter-balance subtle cyan-emerald deep glass reflection (bottom-right) */
    CGFloat coat2Comps[8] = {
        0.22, 0.78, 0.72, 0.16,
        0.22, 0.78, 0.72, 0.00
    };
    CGGradientRef coat2 = CGGradientCreateWithColorComponents(cs, coat2Comps, coat1Locs, 2);
    CGContextDrawRadialGradient(ctx, coat2,
                                CGPointMake(cx + innerGlassR * 0.36, cy - innerGlassR * 0.38), 0.0,
                                CGPointMake(cx + innerGlassR * 0.36, cy - innerGlassR * 0.38), innerGlassR * 0.64, drawBoth);
    CGGradientRelease(coat2);

    /* Inner concentric optical element rings */
    CGContextSetLineWidth(ctx, MAX(0.8, bw * 0.008));
    CGContextSetRGBStrokeColor(ctx, 0.62, 0.74, 0.94, 0.22);
    CGContextAddArc(ctx, cx, cy, innerGlassR * 0.72, 0, M_PI * 2.0, 0);
    CGContextStrokePath(ctx);

    /* Central deep pupil */
    CGFloat pupilR = innerGlassR * 0.42;
    CGContextAddArc(ctx, cx, cy, pupilR, 0, M_PI * 2.0, 0);
    CGContextSetRGBFillColor(ctx, 0.015, 0.022, 0.038, 0.92);
    CGContextFillPath(ctx);

    CGContextSetLineWidth(ctx, MAX(0.9, bw * 0.010));
    CGContextSetRGBStrokeColor(ctx, 0.30, 0.56, 1.00, 0.52);
    CGContextAddArc(ctx, cx, cy, pupilR, 0, M_PI * 2.0, 0);
    CGContextStrokePath(ctx);

    /* Crisp optical glass specular arc (top-left crescent highlight) */
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineWidth(ctx, MAX(1.0, bw * 0.012));
    CGContextSetRGBStrokeColor(ctx, 0.96, 0.98, 1.00, 0.56);
    CGContextAddArc(ctx, cx, cy, innerGlassR * 0.78, M_PI * 0.62, M_PI * 0.94, 0);
    CGContextStrokePath(ctx);

    /* Tiny pinpoint secondary reflection */
    CGFloat dotR = MAX(0.8, bw * 0.011);
    CGContextSetRGBFillColor(ctx, 0.92, 0.96, 1.00, 0.54);
    CGContextFillEllipseInRect(ctx, CGRectMake(cx - innerGlassR * 0.34 - dotR,
                                               cy + innerGlassR * 0.30 - dotR,
                                               dotR * 2.0, dotR * 2.0));
    CGContextRestoreGState(ctx);

    /* 5. Single Restrained Hardware Index Dot (12 o'clock, Nikon optical gold #E5A93C) */
    CGFloat idxR = MAX(1.1, bw * 0.017);
    CGFloat idxY = cy + outerR + bw * 0.064;
    CGContextSaveGState(ctx);
    CGContextSetRGBFillColor(ctx, 0.90, 0.66, 0.24, 0.96);
    CGContextFillEllipseInRect(ctx, CGRectMake(cx - idxR, idxY - idxR, idxR * 2.0, idxR * 2.0));
    CGContextRestoreGState(ctx);

    /* 6. Precision Chamfered Inner Rim (top-lit hairline border) */
    CGContextSaveGState(ctx);
    CGRect rimRect = CGRectInset(body, MAX(0.5, bw * 0.005), MAX(0.5, bw * 0.005));
    addSquirclePath(ctx, rimRect, radius - bw * 0.005);
    CGContextSetLineWidth(ctx, MAX(1.0, bw * 0.010));
    CGContextReplacePathWithStrokedPath(ctx);
    CGContextClip(ctx);

    CGFloat rimLocs[3] = { 0.0, 0.45, 1.0 };
    CGFloat rimComps[12] = {
        1.0, 1.0, 1.0, 0.22,
        1.0, 1.0, 1.0, 0.08,
        1.0, 1.0, 1.0, 0.04
    };
    CGGradientRef rimGrad = CGGradientCreateWithColorComponents(cs, rimComps, rimLocs, 3);
    CGContextDrawLinearGradient(ctx, rimGrad,
                                CGPointMake(cx, CGRectGetMaxY(body)),
                                CGPointMake(cx, CGRectGetMinY(body)), drawBoth);
    CGGradientRelease(rimGrad);
    CGContextRestoreGState(ctx);

    CGContextRestoreGState(ctx);

    CGImageRef img = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    if (!img) return nil;

    NSMutableData *png = [NSMutableData data];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)png,
                                                                  (__bridge CFStringRef)UTTypePNG.identifier,
                                                                  1, NULL);
    if (!dest) {
        CGImageRelease(img);
        return nil;
    }
    CGImageDestinationAddImage(dest, img, NULL);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CGImageRelease(img);
    return ok ? png : nil;
}

static void appendBE32(NSMutableData *d, uint32_t v) {
    uint8_t b[4] = { (uint8_t)(v >> 24), (uint8_t)(v >> 16), (uint8_t)(v >> 8), (uint8_t)v };
    [d appendBytes:b length:4];
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "Usage: gen_icon <output.icns> [preview512.png]\n");
            return 1;
        }
        NSString *outICNS = [NSString stringWithUTF8String:argv[1]];
        NSString *previewPNG = (argc >= 3) ? [NSString stringWithUTF8String:argv[2]] : nil;

        struct { const char type[4]; int px; } entries[] = {
            { "icp4",   16 },
            { "ic11",   32 },
            { "icp5",   32 },
            { "ic12",   64 },
            { "ic07",  128 },
            { "ic13",  256 },
            { "ic08",  256 },
            { "ic14",  512 },
            { "ic09",  512 },
            { "ic10", 1024 }
        };

        NSMutableData *body = [NSMutableData data];
        for (size_t i = 0; i < sizeof(entries) / sizeof(entries[0]); i++) {
            NSData *png = renderIconPNGData(entries[i].px);
            if (!png) {
                fprintf(stderr, "Failed to render %dpx icon\n", entries[i].px);
                return 1;
            }
            if (previewPNG && entries[i].px == 512) {
                [png writeToFile:previewPNG atomically:YES];
            }
            [body appendBytes:entries[i].type length:4];
            appendBE32(body, (uint32_t)(8 + png.length));
            [body appendData:png];
        }

        NSMutableData *icns = [NSMutableData dataWithCapacity:8 + body.length];
        [icns appendBytes:"icns" length:4];
        appendBE32(icns, (uint32_t)(8 + body.length));
        [icns appendData:body];

        if (![icns writeToFile:outICNS atomically:YES]) {
            fprintf(stderr, "Failed to write %s\n", outICNS.UTF8String);
            return 1;
        }
    }
    return 0;
}
