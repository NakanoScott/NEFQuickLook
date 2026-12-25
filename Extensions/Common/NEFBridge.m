#import "NEFBridge.h"
#import "nef_jpeg_patch.h"

#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <fcntl.h>
#import <math.h>
#import <unistd.h>

#pragma mark - Scoped File Descriptor (Zero-Leak Single-Open RAII)

@interface NEFScopedFileDescriptor () {
    int _fd;
    NSURL *_url;
    BOOL _accessed;
    BOOL _isRemoteVolume;
}
@end

@implementation NEFScopedFileDescriptor

+ (nullable instancetype)openReadOnlyURL:(NSURL *)fileURL {
    if (!fileURL || !fileURL.isFileURL) return nil;
    BOOL accessed = [fileURL startAccessingSecurityScopedResource];
    int fd = open(fileURL.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) {
        if (accessed) [fileURL stopAccessingSecurityScopedResource];
        return nil;
    }
    NEFScopedFileDescriptor *obj = [[NEFScopedFileDescriptor alloc] init];
    obj->_fd = fd;
    obj->_url = fileURL;
    obj->_accessed = accessed;
    obj->_isRemoteVolume = nef_is_remote_volume_fd(fd) ? YES : NO;
    return obj;
}

- (int)fd {
    return _fd;
}

- (BOOL)isRemoteVolume {
    return _isRemoteVolume;
}

- (void)closeNow {
    if (_fd >= 0) {
        close(_fd);
        _fd = -1;
    }
    if (_accessed && _url) {
        [_url stopAccessingSecurityScopedResource];
        _accessed = NO;
    }
    _url = nil;
}

- (void)dealloc {
    [self closeNow];
}

@end

#pragma mark - System Adobe RGB ICC Cache

NSData * _Nullable NEFAdobeRGBICCData(void) {
    static NSData *sAdobeICC = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceAdobeRGB1998);
        if (cs) {
            CFDataRef icc = CGColorSpaceCopyICCData(cs);
            if (icc) {
                sAdobeICC = CFBridgingRelease(icc);
            }
            CGColorSpaceRelease(cs);
        }
    });
    return sAdobeICC;
}

#pragma mark - Restrained Apple Industrial Thumbnail Micro-Badge

NEFBadgeKind NEFBadgeKindForMetadata(const nef_metadata_t * _Nullable meta,
                                     BOOL isHEIF,
                                     NSURL * _Nullable fileURL) {
    NSString *ext = fileURL.pathExtension.lowercaseString;
    if ([ext isEqualToString:@"nefx"] || (meta && meta->is_pixel_shift)) {
        return NEFBadgeKindNEFX;
    }
    if ([ext isEqualToString:@"nrw"]) {
        return NEFBadgeKindNRW;
    }
    if (isHEIF) {
        return NEFBadgeKindHLG;
    }
    if (meta) {
        if (meta->nef_compression == 14) return NEFBadgeKindHEStar;
        if (meta->nef_compression == 13 || meta->nef_compression == 15) return NEFBadgeKindHE;
    }
    return NEFBadgeKindNEF;
}

static CTFontRef NEFCreateBadgeMonoFont(CGFloat size) {
    CTFontRef font = CTFontCreateWithName(CFSTR("SFMono-Semibold"), size, NULL);
    if (!font) {
        font = CTFontCreateWithName(CFSTR("Menlo-Bold"), size, NULL);
    }
    if (!font) {
        font = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, size, NULL);
    }
    return font;
}

static void NEFAddRoundedRectPath(CGContextRef ctx, CGRect r, CGFloat radius) {
    CGFloat rad = MIN(radius, MIN(r.size.width, r.size.height) * 0.5);
    CGFloat minX = CGRectGetMinX(r), midX = CGRectGetMidX(r), maxX = CGRectGetMaxX(r);
    CGFloat minY = CGRectGetMinY(r), midY = CGRectGetMidY(r), maxY = CGRectGetMaxY(r);
    CGContextBeginPath(ctx);
    CGContextMoveToPoint(ctx, minX, midY);
    CGContextAddArcToPoint(ctx, minX, maxY, midX, maxY, rad);
    CGContextAddArcToPoint(ctx, maxX, maxY, maxX, midY, rad);
    CGContextAddArcToPoint(ctx, maxX, minY, midX, minY, rad);
    CGContextAddArcToPoint(ctx, minX, minY, minX, midY, rad);
    CGContextClosePath(ctx);
}

static void NEFAddFivePointStarPath(CGContextRef ctx,
                                    CGFloat cx,
                                    CGFloat cy,
                                    CGFloat outerR,
                                    CGFloat innerR) {
    CGContextBeginPath(ctx);
    for (int i = 0; i < 10; i++) {
        CGFloat r = (i % 2 == 0) ? outerR : innerR;
        /* Start pointing straight up (+PI/2 in CoreGraphics bottom-left coordinates) */
        CGFloat angle = (CGFloat)(M_PI * 0.5) + (CGFloat)i * (CGFloat)(M_PI / 5.0);
        CGFloat x = cx + cos(angle) * r;
        CGFloat y = cy + sin(angle) * r;
        if (i == 0) {
            CGContextMoveToPoint(ctx, x, y);
        } else {
            CGContextAddLineToPoint(ctx, x, y);
        }
    }
    CGContextClosePath(ctx);
}

void NEFDrawFormatBadgeInContext(CGContextRef context,
                                 CGFloat drawW,
                                 CGFloat drawH,
                                 size_t bitmapPixelW,
                                 size_t bitmapPixelH,
                                 NEFBadgeKind kind) {
    if (!context || kind == NEFBadgeKindNone) return;
    /* Keep tiny List / Column icons (< 96px long edge or < 52px short edge) completely uncluttered,
     * while cleanly supporting macOS Finder's default 64pt@2x Icon View (128x86 px). */
    if (bitmapPixelW > 0 && bitmapPixelH > 0 &&
        (MAX(bitmapPixelW, bitmapPixelH) < 96 || MIN(bitmapPixelW, bitmapPixelH) < 52)) {
        return;
    }
    if (drawW < 44.0 || drawH < 44.0) return;

    CGFloat ctmScale = (bitmapPixelW > 0 && drawW > 1.0) ? ((CGFloat)bitmapPixelW / drawW) : 1.0;
    if (ctmScale < 0.25) ctmScale = 1.0;

    CGFloat shortEdge = MIN(drawW, drawH);
    CGFloat minFont = 11.0 / ctmScale;
    CGFloat maxFont = 24.0 / ctmScale;
    CGFloat fontSize = floor(shortEdge * 0.082 + 0.5);
    if (fontSize < minFont) fontSize = minFont;
    if (fontSize > maxFont) fontSize = maxFont;

    CTFontRef font = NEFCreateBadgeMonoFont(fontSize);
    if (!font) return;

    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (!srgb) {
        CFRelease(font);
        return;
    }

    const CGFloat whiteComp[4]  = { 0.957, 0.969, 0.984, 0.95 }; /* #F4F7FB */
    const CGFloat yellowComp[4] = { 0.980, 0.804, 0.118, 1.00 }; /* #FACD1E Crisp Nikon Yellow */
    const CGFloat goldComp[4]   = { 0.898, 0.663, 0.235, 1.00 }; /* #E5A93C Nikon Warm Gold */
    const CGFloat iceComp[4]    = { 0.545, 0.824, 0.988, 0.96 }; /* #8BD2FC HDR HLG */
    const CGFloat fillComp[4]   = { 0.031, 0.043, 0.067, 0.78 }; /* #080B11 Anodized Obsidian Glass */
    const CGFloat rimComp[4]    = { 1.000, 1.000, 1.000, 0.18 }; /* 1px machined hairline */

    CGColorRef colWhite  = CGColorCreate(srgb, whiteComp);
    CGColorRef colYellow = CGColorCreate(srgb, yellowComp);
    CGColorRef colGold   = CGColorCreate(srgb, goldComp);
    CGColorRef colIce    = CGColorCreate(srgb, iceComp);
    CGColorRef colFill   = CGColorCreate(srgb, fillComp);
    CGColorRef colRim    = CGColorCreate(srgb, rimComp);

    NSDictionary *baseAttrs = @{
        (id)kCTFontAttributeName: (__bridge id)font,
        (id)kCTForegroundColorAttributeName: (__bridge id)colWhite,
        (id)kCTKernAttributeName: @(fontSize * 0.055)
    };
    NSDictionary *goldAttrs = @{
        (id)kCTFontAttributeName: (__bridge id)font,
        (id)kCTForegroundColorAttributeName: (__bridge id)colGold,
        (id)kCTKernAttributeName: @(fontSize * 0.02)
    };
    NSDictionary *iceAttrs = @{
        (id)kCTFontAttributeName: (__bridge id)font,
        (id)kCTForegroundColorAttributeName: (__bridge id)colIce,
        (id)kCTKernAttributeName: @(fontSize * 0.055)
    };

    BOOL drawSolidYellowStar  = (kind == NEFBadgeKindHEStar);
    BOOL drawHollowYellowStar = (kind == NEFBadgeKindHE);
    BOOL hasVectorStar = (drawSolidYellowStar || drawHollowYellowStar);

    NSMutableAttributedString *label = [[NSMutableAttributedString alloc] init];
    switch (kind) {
        case NEFBadgeKindHEStar:
        case NEFBadgeKindHE:
            [label appendAttributedString:[[NSAttributedString alloc] initWithString:@"HE" attributes:baseAttrs]];
            break;
        case NEFBadgeKindHLG:
            [label appendAttributedString:[[NSAttributedString alloc] initWithString:@"HLG" attributes:iceAttrs]];
            break;
        case NEFBadgeKindNEFX:
            [label appendAttributedString:[[NSAttributedString alloc] initWithString:@"NEF" attributes:baseAttrs]];
            [label appendAttributedString:[[NSAttributedString alloc] initWithString:@"X" attributes:goldAttrs]];
            break;
        case NEFBadgeKindNRW:
            [label appendAttributedString:[[NSAttributedString alloc] initWithString:@"NRW" attributes:baseAttrs]];
            break;
        case NEFBadgeKindNEF:
        default:
            [label appendAttributedString:[[NSAttributedString alloc] initWithString:@"NEF" attributes:baseAttrs]];
            break;
    }

    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)label);
    if (line) {
        CGRect glyphBounds = CTLineGetBoundsWithOptions(line, kCTLineBoundsUseGlyphPathBounds);
        CGFloat textW = ceil(CGRectGetWidth(glyphBounds));
        CGFloat textH = ceil(CGRectGetHeight(glyphBounds));

        CGFloat starOuterR = hasVectorStar ? MAX(3.8 / ctmScale, textH * 0.56) : 0.0;
        CGFloat starInnerR = starOuterR * 0.42;
        CGFloat starGap    = hasVectorStar ? MAX(2.5 / ctmScale, fontSize * 0.25) : 0.0;
        CGFloat contentW   = textW + (hasVectorStar ? (starGap + starOuterR * 2.0) : 0.0);

        CGFloat padX = floor(fontSize * 0.52 + 0.5);
        CGFloat pillH = floor(MAX(fontSize * 1.62, textH + fontSize * 0.68) + 0.5);
        CGFloat pillW = floor(contentW + padX * 2.0 + 0.5);
        CGFloat margin = floor(shortEdge * 0.044 + 0.5);
        CGFloat cornerR = pillH * 0.30; /* Machined squircle matching toolbar nameplate */
        CGFloat strokeW = MAX(1.0 / ctmScale, shortEdge * 0.0038);

        /* Ensure badge remains restrained even on extreme narrow panoramas */
        if (pillW <= drawW * 0.52 && pillH <= drawH * 0.34) {
            CGRect pillRect = CGRectMake(floor(drawW - margin - pillW),
                                         floor(margin),
                                         pillW,
                                         pillH);

            CGContextSaveGState(context);
            CGContextSetAllowsAntialiasing(context, true);
            CGContextSetShouldAntialias(context, true);
            CGContextSetAllowsFontSmoothing(context, true);
            CGContextSetShouldSmoothFonts(context, false);

            /* Matte anodized obsidian translucent fill (zero drop shadow, pure Apple Industrial) */
            NEFAddRoundedRectPath(context, pillRect, cornerR);
            CGContextSetFillColorWithColor(context, colFill);
            CGContextFillPath(context);

            /* Crisp 1px inset hairline border */
            CGRect rimRect = CGRectInset(pillRect, strokeW * 0.5, strokeW * 0.5);
            NEFAddRoundedRectPath(context, rimRect, MAX(cornerR - strokeW * 0.5, 1.0));
            CGContextSetStrokeColorWithColor(context, colRim);
            CGContextSetLineWidth(context, strokeW);
            CGContextStrokePath(context);

            /* Optically center text (+ optional yellow 5-point vector star) inside pill */
            CGFloat startX = pillRect.origin.x + (pillRect.size.width - contentW) * 0.5;
            CGFloat textX = startX - glyphBounds.origin.x;
            CGFloat textY = pillRect.origin.y + (pillRect.size.height - glyphBounds.size.height) * 0.5 - glyphBounds.origin.y;
            CGContextSetTextMatrix(context, CGAffineTransformIdentity);
            CGContextSetTextPosition(context, textX, textY);
            CTLineDraw(line, context);

            if (hasVectorStar) {
                CGFloat starCX = startX + textW + starGap + starOuterR;
                /* Slight -0.04*R offset aligns 5-point star optical weight with cap-height center */
                CGFloat starCY = CGRectGetMidY(pillRect) - starOuterR * 0.04;
                if (drawSolidYellowStar) {
                    NEFAddFivePointStarPath(context, starCX, starCY, starOuterR, starInnerR);
                    CGContextSetFillColorWithColor(context, colYellow);
                    CGContextFillPath(context);
                } else {
                    CGFloat starStroke = MAX(1.15 / ctmScale, starOuterR * 0.24);
                    NEFAddFivePointStarPath(context, starCX, starCY,
                                            starOuterR - starStroke * 0.45,
                                            (starOuterR - starStroke * 0.45) * 0.44);
                    CGContextSetStrokeColorWithColor(context, colYellow);
                    CGContextSetLineWidth(context, starStroke);
                    CGContextSetLineJoin(context, kCGLineJoinRound);
                    CGContextStrokePath(context);
                }
            }

            CGContextRestoreGState(context);
        }
        CFRelease(line);
    }

    CGColorRelease(colWhite);
    CGColorRelease(colYellow);
    CGColorRelease(colGold);
    CGColorRelease(colIce);
    CGColorRelease(colFill);
    CGColorRelease(colRim);
    CGColorSpaceRelease(srgb);
    CFRelease(font);
}

#pragma mark - Preview / Thumbnail Extraction

static void NEFApplyExtensionHints(NSURL *fileURL, nef_metadata_t *meta) {
    if (!fileURL || !meta) return;
    if ([fileURL.pathExtension.lowercaseString isEqualToString:@"nefx"]) {
        meta->is_pixel_shift = 1;
    }
}

NSData * _Nullable NEFExtractJPEGDataFromFD(int fd,
                                            const nef_metadata_t *meta,
                                            int candidateIdx) {
    if (fd < 0 || !meta || candidateIdx < 0 ||
        (size_t)candidateIdx >= meta->candidate_count) {
        return nil;
    }

    const nef_jpeg_candidate_t *cand = &meta->candidates[candidateIdx];
    NSData *adobeICC = (!cand->is_heif && meta->color_space == NEF_COLORSPACE_ADOBE_RGB && !cand->has_icc_app2)
                       ? NEFAdobeRGBICCData() : nil;

    uint8_t *buf = NULL;
    size_t len = 0;
    int rc = nef_extract_patched_jpeg_fd(fd, meta, candidateIdx,
                                         (const uint8_t *)adobeICC.bytes,
                                         adobeICC.length,
                                         &buf, &len);
    if (rc != 0 || !buf || len == 0) {
        free(buf);
        return nil;
    }

    return [NSData dataWithBytesNoCopy:buf length:len freeWhenDone:YES];
}

NSData * _Nullable NEFExtractPreviewDataWithOptions(NSURL *fileURL,
                                                    BOOL forPreview,
                                                    uint32_t targetMaxPixels,
                                                    BOOL allowRemoteFastMode,
                                                    CGSize * _Nullable outOrientedSize,
                                                    BOOL * _Nullable outIsHEIF,
                                                    BOOL * _Nullable outIsRemoteVolume,
                                                    nef_metadata_t * _Nullable outMeta) {
    if (outIsHEIF) *outIsHEIF = NO;
    if (outIsRemoteVolume) *outIsRemoteVolume = NO;
    if (!fileURL || !fileURL.isFileURL) return nil;

    NEFScopedFileDescriptor *scopedFD = [NEFScopedFileDescriptor openReadOnlyURL:fileURL];
    if (!scopedFD) return nil;

    BOOL isRemote = scopedFD.isRemoteVolume;
    if (outIsRemoteVolume) *outIsRemoteVolume = isRemote;

    nef_metadata_t meta;
    if (nef_parse_fd(scopedFD.fd, &meta) != 0) {
        [scopedFD closeNow];
        return nil;
    }
    NEFApplyExtensionHints(fileURL, &meta);

    if (outMeta) {
        *outMeta = meta;
    }

    bool preferLowBw = (!forPreview && allowRemoteFastMode && isRemote);
    int idx = forPreview ? nef_select_for_preview(&meta)
                         : nef_select_for_thumbnail_ex(&meta, targetMaxPixels, preferLowBw);
    if (idx < 0) {
        [scopedFD closeNow];
        return nil;
    }

    const nef_jpeg_candidate_t *cand = &meta.candidates[idx];
    if (outIsHEIF) *outIsHEIF = (cand->is_heif != 0);

    uint32_t ow = 0, oh = 0;
    nef_candidate_display_dimensions(cand, meta.orientation, &ow, &oh);
    if (outOrientedSize) {
        *outOrientedSize = CGSizeMake((CGFloat)ow, (CGFloat)oh);
    }

    NSData *result = NEFExtractJPEGDataFromFD(scopedFD.fd, &meta, idx);
    [scopedFD closeNow];
    return result;
}

NSData * _Nullable NEFExtractPreviewData(NSURL *fileURL,
                                         BOOL forPreview,
                                         uint32_t targetMaxPixels,
                                         CGSize * _Nullable outOrientedSize,
                                         BOOL * _Nullable outIsHEIF,
                                         nef_metadata_t * _Nullable outMeta) {
    return NEFExtractPreviewDataWithOptions(fileURL, forPreview, targetMaxPixels, NO,
                                            outOrientedSize, outIsHEIF, NULL, outMeta);
}

NSData * _Nullable NEFExtractJPEGData(NSURL *fileURL,
                                      BOOL forPreview,
                                      uint32_t targetMaxPixels,
                                      CGSize * _Nullable outOrientedSize,
                                      nef_metadata_t * _Nullable outMeta) {
    return NEFExtractPreviewDataWithOptions(fileURL, forPreview, targetMaxPixels, NO,
                                            outOrientedSize, NULL, NULL, outMeta);
}

NSData * _Nullable NEFExtractJPEGDataForParsedMeta(NSURL *fileURL,
                                                   const nef_metadata_t *meta,
                                                   int candidateIdx) {
    if (!fileURL || !fileURL.isFileURL || !meta || candidateIdx < 0 ||
        (size_t)candidateIdx >= meta->candidate_count) {
        return nil;
    }

    NEFScopedFileDescriptor *scopedFD = [NEFScopedFileDescriptor openReadOnlyURL:fileURL];
    if (!scopedFD) return nil;

    NSData *result = NEFExtractJPEGDataFromFD(scopedFD.fd, meta, candidateIdx);
    [scopedFD closeNow];
    return result;
}

#pragma mark - Hardware ImageIO Downsampler & Fallbacks

CGImageRef _Nullable NEFCreateDownsampledThumbnailForFormat(NSData *imageData,
                                                            BOOL isHEIF,
                                                            uint32_t maxPixelSize) {
    if (!imageData || imageData.length < 128) return NULL;
    if (maxPixelSize < 16) maxPixelSize = 16;

    NSDictionary *srcOpts = @{
        (id)kCGImageSourceShouldCache: @NO,
        (id)kCGImageSourceTypeIdentifierHint: (isHEIF ? UTTypeHEIC.identifier : UTTypeJPEG.identifier)
    };
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)imageData,
                                                       (__bridge CFDictionaryRef)srcOpts);
    if (!src) return NULL;

    NSDictionary *thumbOpts = @{
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize: @(maxPixelSize),
        (id)kCGImageSourceShouldCacheImmediately: @YES,
        (id)kCGImageSourceShouldCache: @NO
    };
    CGImageRef image = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)thumbOpts);
    CFRelease(src);
    return image;
}

CGImageRef _Nullable NEFCreateDownsampledThumbnail(NSData *jpegData,
                                                   uint32_t maxPixelSize) {
    return NEFCreateDownsampledThumbnailForFormat(jpegData, NO, maxPixelSize);
}

CGImageRef _Nullable NEFFallbackThumbnailFromImageIO(NSURL *fileURL,
                                                     uint32_t maxPixelSize,
                                                     CGSize * _Nullable outOrientedSize) {
    if (!fileURL || !fileURL.isFileURL) return NULL;
    if (maxPixelSize < 16) maxPixelSize = 16;

    BOOL accessed = [fileURL startAccessingSecurityScopedResource];
    NSDictionary *srcOpts = @{ (id)kCGImageSourceShouldCache: @NO };
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)fileURL,
                                                      (__bridge CFDictionaryRef)srcOpts);
    if (!src) {
        if (accessed) [fileURL stopAccessingSecurityScopedResource];
        return NULL;
    }

    NSDictionary *thumbOpts = @{
        (id)kCGImageSourceCreateThumbnailFromImageIfAbsent: @YES,
        (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize: @(maxPixelSize),
        (id)kCGImageSourceShouldCacheImmediately: @YES,
        (id)kCGImageSourceShouldCache: @NO
    };
    CGImageRef image = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)thumbOpts);
    CFRelease(src);
    if (accessed) [fileURL stopAccessingSecurityScopedResource];

    if (image && outOrientedSize) {
        *outOrientedSize = CGSizeMake((CGFloat)CGImageGetWidth(image), (CGFloat)CGImageGetHeight(image));
    }
    return image;
}

NSData * _Nullable NEFFallbackJPEGDataFromImageIO(NSURL *fileURL,
                                                  CGSize * _Nullable outOrientedSize) {
    if (!fileURL || !fileURL.isFileURL) return nil;

    BOOL accessed = [fileURL startAccessingSecurityScopedResource];
    NSDictionary *srcOpts = @{ (id)kCGImageSourceShouldCache: @NO };
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)fileURL,
                                                      (__bridge CFDictionaryRef)srcOpts);
    if (!src) {
        if (accessed) [fileURL stopAccessingSecurityScopedResource];
        return nil;
    }

    NSDictionary *opts = @{
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize: @(4096),
        (id)kCGImageSourceShouldCache: @NO
    };
    CGImageRef image = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
    CFRelease(src);
    if (accessed) [fileURL stopAccessingSecurityScopedResource];
    if (!image) return nil;

    if (outOrientedSize) {
        *outOrientedSize = CGSizeMake((CGFloat)CGImageGetWidth(image), (CGFloat)CGImageGetHeight(image));
    }

    NSMutableData *outData = [NSMutableData data];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)outData,
                                                                  (__bridge CFStringRef)UTTypeJPEG.identifier,
                                                                  1, NULL);
    if (!dest) {
        CGImageRelease(image);
        return nil;
    }
    NSDictionary *destOpts = @{ (id)kCGImageDestinationLossyCompressionQuality: @(0.92) };
    CGImageDestinationAddImage(dest, image, (__bridge CFDictionaryRef)destOpts);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CGImageRelease(image);

    return ok && outData.length > 0 ? outData : nil;
}

CGSize NEFFitAspectSize(CGSize imageSize, CGSize maxSize, CGSize minSize) {
    CGFloat maxW = MAX(maxSize.width, 1.0);
    CGFloat maxH = MAX(maxSize.height, 1.0);
    if (imageSize.width <= 0.0 || imageSize.height <= 0.0) {
        return CGSizeMake(maxW, maxH);
    }

    CGFloat scale = MIN(maxW / imageSize.width, maxH / imageSize.height);
    CGFloat w = floor(imageSize.width * scale + 0.5);
    CGFloat h = floor(imageSize.height * scale + 0.5);

    if (minSize.width > 0.0 && w < minSize.width)   w = MIN(minSize.width, maxW);
    if (minSize.height > 0.0 && h < minSize.height) h = MIN(minSize.height, maxH);

    w = MAX(1.0, MIN(w, maxW));
    h = MAX(1.0, MIN(h, maxH));
    return CGSizeMake(w, h);
}
