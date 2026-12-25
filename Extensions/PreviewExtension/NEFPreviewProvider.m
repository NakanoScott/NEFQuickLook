#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <QuickLookUI/QuickLookUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#import "NEFBridge.h"
#import "nef_parser.h"

static NSError *NEFPreviewError(NSInteger code, NSString *desc) {
    return [NSError errorWithDomain:@"app.nefquicklook.preview"
                               code:code
                           userInfo:@{ NSLocalizedDescriptionKey: desc }];
}

@interface NEFPreviewProvider : QLPreviewProvider <QLPreviewingController>
@end

@implementation NEFPreviewProvider

- (void)providePreviewForFileRequest:(QLFilePreviewRequest *)request
                   completionHandler:(void (^)(QLPreviewReply * _Nullable, NSError * _Nullable))handler {
    @autoreleasepool {
        NSURL *fileURL = request.fileURL;
        if (!fileURL || !fileURL.isFileURL) {
            handler(nil, NEFPreviewError(1, @"Missing file URL"));
            return;
        }

        /*
         * Phase 1 (< 0.05ms local, 1-2 coalesced reads on NAS/SMB):
         * Open the file ONCE via NEFScopedFileDescriptor (RAII) and parse TIFF/BigTIFF/
         * SubIFD/MakerNote headers to locate the best full-resolution (or NX Studio edited)
         * stream and its exact display dimensions (respecting HEIF irot + clap).
         */
        NEFScopedFileDescriptor *scopedFD = [NEFScopedFileDescriptor openReadOnlyURL:fileURL];
        nef_metadata_t meta;
        int parseRC = scopedFD ? nef_parse_fd(scopedFD.fd, &meta) : -1;

        int bestIdx = (parseRC == 0) ? nef_select_for_preview(&meta) : -1;
        if (bestIdx >= 0 && scopedFD) {
            const nef_jpeg_candidate_t *cand = &meta.candidates[bestIdx];
            uint32_t ow = 0, oh = 0;
            nef_candidate_display_dimensions(cand, meta.orientation, &ow, &oh);
            CGSize contentSize = CGSizeMake((CGFloat)ow, (CGFloat)oh);

            /*
             * Phase 2 (~1-3ms): Reuse the already-open fd (zero duplicate open()/close()
             * round trips on SMB/NAS!) to extract the full-res JPEG (with EXIF Orientation
             * & ICC spliced in place) or intact Nikon HLG 10-bit HEIF/HEIC container.
             * If Quick Look cancels before running dataCreationBlock, ARC releases scopedFD
             * and deterministically closes the descriptor (0 FD leaks).
             */
            nef_metadata_t metaCopy = meta;
            UTType *replyType = cand->is_heif ? UTTypeHEIC : UTTypeJPEG;
            QLPreviewReply *reply = [[QLPreviewReply alloc]
                initWithDataOfContentType:replyType
                              contentSize:contentSize
                        dataCreationBlock:^NSData * _Nullable(QLPreviewReply * _Nonnull previewReply,
                                                              NSError * _Nullable * _Nullable error) {
                (void)previewReply;
                @autoreleasepool {
                    NSData *imgData = NEFExtractJPEGDataFromFD(scopedFD.fd, &metaCopy, bestIdx);
                    [scopedFD closeNow];
                    if (!imgData) {
                        if (error) {
                            *error = NEFPreviewError(2, @"Failed to extract embedded Nikon preview");
                        }
                        return nil;
                    }
                    return imgData;
                }
            }];

            handler(reply, nil);
            return;
        }

        [scopedFD closeNow];

        /* Fallback: exotic/legacy NEF without an embedded preview stream */
        CGSize fallbackSize = CGSizeZero;
        NSData *fallbackJPEG = NEFFallbackJPEGDataFromImageIO(fileURL, &fallbackSize);
        if (fallbackJPEG) {
            QLPreviewReply *reply = [[QLPreviewReply alloc]
                initWithDataOfContentType:UTTypeJPEG
                              contentSize:fallbackSize
                        dataCreationBlock:^NSData * _Nullable(QLPreviewReply * _Nonnull previewReply,
                                                              NSError * _Nullable * _Nullable error) {
                (void)previewReply;
                (void)error;
                return fallbackJPEG;
            }];
            handler(reply, nil);
            return;
        }

        handler(nil, NEFPreviewError(3, @"Unable to generate preview for Nikon NEF file"));
    }
}

@end
