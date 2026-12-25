#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import "nef_parser.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, NEFBadgeKind) {
    NEFBadgeKindNone   = 0,
    NEFBadgeKindNEF    = 1,
    NEFBadgeKindHE     = 2,
    NEFBadgeKindHEStar = 3,
    NEFBadgeKindHLG    = 4,
    NEFBadgeKindNEFX   = 5,
    NEFBadgeKindNRW    = 6
};

/**
 * RAII wrapper around an open file descriptor + security-scoped URL access.
 * Guarantees zero FD leaks even if Quick Look cancels a reply before invoking
 * its dataCreationBlock, while eliminating duplicate open()/close() round trips
 * on high-latency NAS / SMB / card-reader volumes.
 */
@interface NEFScopedFileDescriptor : NSObject
@property (nonatomic, readonly) int fd;
@property (nonatomic, readonly) BOOL isRemoteVolume;
+ (nullable instancetype)openReadOnlyURL:(NSURL *)fileURL;
- (void)closeNow;
@end

/**
 * Returns Apple's cached system Adobe RGB (1998) ICC profile data (once per process).
 */
NSData * _Nullable NEFAdobeRGBICCData(void);

/**
 * Classifies the minimalist format micro-badge for a parsed Nikon RAW file.
 */
NEFBadgeKind NEFBadgeKindForMetadata(const nef_metadata_t * _Nullable meta,
                                     BOOL isHEIF,
                                     NSURL * _Nullable fileURL);

/**
 * Draws a restrained Apple Industrial anodized-obsidian micro-badge in the bottom-right
 * corner of a thumbnail CGContext. Automatically suppressed when MIN(bitmapPixelW, bitmapPixelH) < 96
 * so small Finder List/Column icons stay 100% uncluttered.
 */
void NEFDrawFormatBadgeInContext(CGContextRef context,
                                 CGFloat drawW,
                                 CGFloat drawH,
                                 size_t bitmapPixelW,
                                 size_t bitmapPixelH,
                                 NEFBadgeKind kind);

/**
 * Extracts an embedded JPEG (with EXIF orientation + ICC patched/spliced in place)
 * OR an embedded Nikon HLG 10-bit HEIF/HEIC preview container (zero pixel decoding).
 *
 * - forPreview            : YES chooses highest-resolution (or NX edited) stream;
 *                           NO chooses optimal thumbnail stream.
 * - targetMaxPixels       : target thumbnail max dimension in pixels.
 * - allowRemoteFastMode   : when YES and file resides on a remote volume (NAS/SMB),
 *                           prefers lightweight medium previews (<= 1.5 MB) for thumbnails.
 */
NSData * _Nullable NEFExtractPreviewDataWithOptions(NSURL *fileURL,
                                                    BOOL forPreview,
                                                    uint32_t targetMaxPixels,
                                                    BOOL allowRemoteFastMode,
                                                    CGSize * _Nullable outOrientedSize,
                                                    BOOL * _Nullable outIsHEIF,
                                                    BOOL * _Nullable outIsRemoteVolume,
                                                    nef_metadata_t * _Nullable outMeta);

NSData * _Nullable NEFExtractPreviewData(NSURL *fileURL,
                                         BOOL forPreview,
                                         uint32_t targetMaxPixels,
                                         CGSize * _Nullable outOrientedSize,
                                         BOOL * _Nullable outIsHEIF,
                                         nef_metadata_t * _Nullable outMeta);

/**
 * Convenience wrapper returning JPEG/HEIF data without outIsHEIF.
 */
NSData * _Nullable NEFExtractJPEGData(NSURL *fileURL,
                                      BOOL forPreview,
                                      uint32_t targetMaxPixels,
                                      CGSize * _Nullable outOrientedSize,
                                      nef_metadata_t * _Nullable outMeta);

/**
 * Extracts a specific already-parsed candidate index from an already-open fd
 * (zero extra open()/close() syscalls — ideal for NAS / SMB previews).
 */
NSData * _Nullable NEFExtractJPEGDataFromFD(int fd,
                                            const nef_metadata_t *meta,
                                            int candidateIdx);

/**
 * Extracts a specific already-parsed candidate index from fileURL without re-parsing TIFF headers.
 */
NSData * _Nullable NEFExtractJPEGDataForParsedMeta(NSURL *fileURL,
                                                   const nef_metadata_t *meta,
                                                   int candidateIdx);

/**
 * Hardware-accelerated ImageIO downsampler supporting both JPEG and HLG HEIF/HEIC.
 * Returns a retained CGImageRef (caller must release via CGImageRelease or CFBridgingRelease).
 */
CGImageRef _Nullable NEFCreateDownsampledThumbnailForFormat(NSData *imageData,
                                                            BOOL isHEIF,
                                                            uint32_t maxPixelSize) CF_RETURNS_RETAINED;

CGImageRef _Nullable NEFCreateDownsampledThumbnail(NSData *jpegData,
                                                   uint32_t maxPixelSize) CF_RETURNS_RETAINED;

/**
 * Fallback thumbnail loader via macOS native ImageIO for exotic NEF files lacking embedded JPEGs.
 */
CGImageRef _Nullable NEFFallbackThumbnailFromImageIO(NSURL *fileURL,
                                                     uint32_t maxPixelSize,
                                                     CGSize * _Nullable outOrientedSize) CF_RETURNS_RETAINED;

/**
 * Fallback JPEG encoder via macOS native ImageIO when a file has no embedded JPEG preview.
 */
NSData * _Nullable NEFFallbackJPEGDataFromImageIO(NSURL *fileURL,
                                                  CGSize * _Nullable outOrientedSize);

/**
 * Fits imageSize inside maxSize while preserving exact aspect ratio and honoring minSize.
 */
CGSize NEFFitAspectSize(CGSize imageSize, CGSize maxSize, CGSize minSize);

NS_ASSUME_NONNULL_END
