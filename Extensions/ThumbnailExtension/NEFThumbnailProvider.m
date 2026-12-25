#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <QuickLookThumbnailing/QuickLookThumbnailing.h>
#import <math.h>

#import "NEFBridge.h"
#import "NEFPrefs.h"

static NSError *NEFThumbnailError(NSInteger code, NSString *desc) {
    return [NSError errorWithDomain:@"app.nefquicklook.thumbnail"
                               code:code
                           userInfo:@{ NSLocalizedDescriptionKey: desc }];
}

/*
 * Draws `img` filling 100% of the Quick Look bitmap context on all backing scales
 * (1x, 2x Retina, 3x) regardless of whether macOS pre-scaled the context CTM or
 * left it as an identity matrix in raw pixels, then optionally draws the restrained
 * Apple Industrial format micro-badge in the bottom-right corner.
 */
static BOOL NEFDrawImageFillingContext(CGContextRef context,
                                       CGSize fallbackSize,
                                       CGImageRef img,
                                       NEFBadgeKind badgeKind) {
    if (!context || !img) return NO;

    size_t bmpW = CGBitmapContextGetWidth(context);
    size_t bmpH = CGBitmapContextGetHeight(context);
    CGFloat drawW = fallbackSize.width;
    CGFloat drawH = fallbackSize.height;

    if (bmpW > 0 && bmpH > 0) {
        CGAffineTransform ctm = CGContextGetCTM(context);
        CGFloat scaleX = hypot(ctm.a, ctm.b);
        CGFloat scaleY = hypot(ctm.c, ctm.d);
        if (scaleX > 0.01 && scaleY > 0.01) {
            drawW = (CGFloat)bmpW / scaleX;
            drawH = (CGFloat)bmpH / scaleY;
        } else {
            drawW = (CGFloat)bmpW;
            drawH = (CGFloat)bmpH;
        }
    }

    CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
    CGContextDrawImage(context, CGRectMake(0.0, 0.0, drawW, drawH), img);

    if (badgeKind != NEFBadgeKindNone) {
        NEFDrawFormatBadgeInContext(context, drawW, drawH, bmpW, bmpH, badgeKind);
    }
    return YES;
}

@interface NEFThumbnailProvider : QLThumbnailProvider
@end

@implementation NEFThumbnailProvider

- (void)provideThumbnailForFileRequest:(QLFileThumbnailRequest *)request
                     completionHandler:(void (^)(QLThumbnailReply * _Nullable, NSError * _Nullable))handler {
    @autoreleasepool {
        NSURL *fileURL = request.fileURL;
        if (!fileURL) {
            handler(nil, NEFThumbnailError(1, @"Missing file URL"));
            return;
        }

        CGFloat scale = MAX(request.scale, 1.0);
        CGFloat maxDimPt = MAX(request.maximumSize.width, request.maximumSize.height);
        uint32_t targetMaxPx = (uint32_t)ceil(MAX(maxDimPt * scale, 16.0));
        if (targetMaxPx > 2048) targetMaxPx = 2048; /* Guard against OOM on extreme requests */

        BOOL badgeEnabled = NEFPrefsThumbnailBadgeEnabled();
        BOOL remoteFastMode = NEFPrefsRemoteVolumeFastMode();

        CGSize orientedSize = CGSizeZero;
        CGImageRef cgImage = NULL;

        /* Fast path: coalesced C pread() of embedded Nikon PreviewImage / JpgFromRaw / HLG HEIF */
        BOOL isHEIF = NO;
        nef_metadata_t meta;
        memset(&meta, 0, sizeof(meta));
        NSData *previewData = NEFExtractPreviewDataWithOptions(fileURL,
                                                               NO,
                                                               targetMaxPx,
                                                               remoteFastMode,
                                                               &orientedSize,
                                                               &isHEIF,
                                                               NULL,
                                                               &meta);
        if (previewData) {
            CGSize contextSize = NEFFitAspectSize(orientedSize, request.maximumSize, request.minimumSize);
            uint32_t decodePx = (uint32_t)ceil(MAX(contextSize.width, contextSize.height) * scale);
            if (decodePx > 2048) decodePx = 2048;
            cgImage = NEFCreateDownsampledThumbnailForFormat(previewData, isHEIF, decodePx);
            previewData = nil; /* Release compressed buffer immediately before drawing block */
            if (cgImage) {
                /* Use actual decoded CGImage aspect in case EXIF orientation / HEIF irot+clap changed dims */
                CGSize decodedSize = CGSizeMake((CGFloat)CGImageGetWidth(cgImage),
                                                (CGFloat)CGImageGetHeight(cgImage));
                contextSize = NEFFitAspectSize(decodedSize, request.maximumSize, request.minimumSize);

                NEFBadgeKind badgeKind = badgeEnabled
                    ? NEFBadgeKindForMetadata(&meta, isHEIF, fileURL)
                    : NEFBadgeKindNone;

                /* Transfer ownership to ARC so Quick Look cancellation never leaks CGImage */
                id imageHolder = CFBridgingRelease(cgImage);
                QLThumbnailReply *reply = [QLThumbnailReply replyWithContextSize:contextSize
                                                                    drawingBlock:^BOOL(CGContextRef context) {
                    @autoreleasepool {
                        return NEFDrawImageFillingContext(context,
                                                          contextSize,
                                                          (__bridge CGImageRef)imageHolder,
                                                          badgeKind);
                    }
                }];
                handler(reply, nil);
                return;
            }
        }

        /* Fallback path: native macOS ImageIO for non-standard/legacy NEF without embedded preview */
        cgImage = NEFFallbackThumbnailFromImageIO(fileURL, targetMaxPx, &orientedSize);
        if (cgImage) {
            CGSize contextSize = NEFFitAspectSize(orientedSize, request.maximumSize, request.minimumSize);
            NEFBadgeKind badgeKind = badgeEnabled
                ? NEFBadgeKindForMetadata(NULL, NO, fileURL)
                : NEFBadgeKindNone;
            id imageHolder = CFBridgingRelease(cgImage);
            QLThumbnailReply *reply = [QLThumbnailReply replyWithContextSize:contextSize
                                                                drawingBlock:^BOOL(CGContextRef context) {
                return NEFDrawImageFillingContext(context,
                                                  contextSize,
                                                  (__bridge CGImageRef)imageHolder,
                                                  badgeKind);
            }];
            handler(reply, nil);
            return;
        }

        handler(nil, NEFThumbnailError(2, @"Unable to extract Nikon NEF thumbnail"));
    }
}

@end
