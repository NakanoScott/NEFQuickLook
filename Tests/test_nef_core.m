/*
 * Comprehensive automated test & benchmark suite for NEFQuickLook Core + Bridge.
 * Generates realistic synthetic Nikon Z8/Z9 HE* NEF files (including 30MB TicoRAW
 * payload, SubIFDs, Nikon Type-3 MakerNote PreviewIFD, all 8 EXIF orientations,
 * Adobe RGB, custom embedded ICC, Big-Endian, BigTIFF, and corrupt inputs) and
 * validates extraction + Apple ImageIO decoding end-to-end.
 */
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <assert.h>
#import <fcntl.h>
#import <mach/mach.h>
#import <mach/mach_time.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>

#import "NEFBridge.h"
#import "NEFPrefs.h"
#import "nef_jpeg_patch.h"
#import "nef_parser.h"

static int gTestsPassed = 0;
static int gTestsFailed = 0;

#define CHECK(cond, msg, ...) do { \
    if (!(cond)) { \
        fprintf(stderr, "  [FAIL] %s:%d: " msg "\n", __FILE__, __LINE__, ##__VA_ARGS__); \
        gTestsFailed++; \
        return; \
    } \
} while (0)

#define PASS(name) do { \
    printf("  [PASS] %s\n", name); \
    gTestsPassed++; \
} while (0)

static double now_ms(void) {
    static mach_timebase_info_data_t info;
    if (info.denom == 0) mach_timebase_info(&info);
    return ((double)mach_absolute_time() * (double)info.numer / (double)info.denom) / 1e6;
}

/* Generate a valid JPEG with distinct top-left red quadrant & bottom-right blue quadrant */
static NSData *makeTestJPEG(int w, int h, BOOL stripAllAppMarkers, uint16_t embeddedApp1Orientation) {
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)w, (size_t)h, 8, (size_t)w * 4,
                                             cs, kCGImageAlphaPremultipliedLast);
    /* Fill background dark gray */
    CGContextSetRGBFillColor(ctx, 0.15, 0.15, 0.18, 1.0);
    CGContextFillRect(ctx, CGRectMake(0, 0, w, h));
    /* Top-left (in CG coords: y = h/2..h) bright RED */
    CGContextSetRGBFillColor(ctx, 0.95, 0.1, 0.1, 1.0);
    CGContextFillRect(ctx, CGRectMake(0, h / 2.0, w / 2.0, h / 2.0));
    /* Top-right bright GREEN */
    CGContextSetRGBFillColor(ctx, 0.1, 0.9, 0.15, 1.0);
    CGContextFillRect(ctx, CGRectMake(w / 2.0, h / 2.0, w / 2.0, h / 2.0));
    /* Bottom-right bright BLUE */
    CGContextSetRGBFillColor(ctx, 0.1, 0.2, 0.95, 1.0);
    CGContextFillRect(ctx, CGRectMake(w / 2.0, 0, w / 2.0, h / 2.0));

    CGImageRef img = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);

    NSMutableData *jpg = [NSMutableData data];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)jpg,
                                                                  (__bridge CFStringRef)UTTypeJPEG.identifier,
                                                                  1, NULL);
    NSMutableDictionary *props = [NSMutableDictionary dictionaryWithObject:@(0.85)
                                                                    forKey:(id)kCGImageDestinationLossyCompressionQuality];
    if (embeddedApp1Orientation >= 1 && embeddedApp1Orientation <= 8) {
        props[(id)kCGImagePropertyOrientation] = @(embeddedApp1Orientation);
    }
    CGImageDestinationAddImage(dest, img, (__bridge CFDictionaryRef)props);
    CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CGImageRelease(img);

    if (!stripAllAppMarkers) {
        return jpg;
    }

    /* Strip APP0/APP1/APP2 segments so JPEG starts FF D8 FF DB (just like Nikon raw JpgFromRaw!) */
    const uint8_t *b = (const uint8_t *)jpg.bytes;
    size_t len = jpg.length;
    NSMutableData *stripped = [NSMutableData dataWithCapacity:len];
    [stripped appendBytes:b length:2]; /* FF D8 */
    size_t pos = 2;
    while (pos + 4 <= len && b[pos] == 0xFF) {
        uint8_t m = b[pos + 1];
        if (m == 0xDA) {
            [stripped appendBytes:b + pos length:len - pos];
            break;
        }
        uint16_t slen = (uint16_t)(((uint16_t)b[pos + 2] << 8) | b[pos + 3]);
        if (m >= 0xE0 && m <= 0xEF) {
            pos += 2 + slen;
        } else {
            [stripped appendBytes:b + pos length:2 + slen];
            pos += 2 + slen;
        }
    }
    return stripped;
}

/* Helper buffer builder for synthetic TIFF/NEF construction */
static void put16(NSMutableData *d, uint16_t v, BOOL be) {
    uint8_t b[2];
    if (be) { b[0] = (uint8_t)(v >> 8); b[1] = (uint8_t)v; }
    else    { b[0] = (uint8_t)v;        b[1] = (uint8_t)(v >> 8); }
    [d appendBytes:b length:2];
}
static void put32(NSMutableData *d, uint32_t v, BOOL be) {
    uint8_t b[4];
    if (be) { b[0] = (uint8_t)(v >> 24); b[1] = (uint8_t)(v >> 16); b[2] = (uint8_t)(v >> 8); b[3] = (uint8_t)v; }
    else    { b[0] = (uint8_t)v;         b[1] = (uint8_t)(v >> 8);  b[2] = (uint8_t)(v >> 16); b[3] = (uint8_t)(v >> 24); }
    [d appendBytes:b length:4];
}
static void putEntry(NSMutableData *d, uint16_t tag, uint16_t type, uint32_t count, uint32_t valOrOff, BOOL be) {
    put16(d, tag, be);
    put16(d, type, be);
    put32(d, count, be);
    if (type == 3 && count == 1) {
        /* SHORT inline value left-justified per TIFF spec */
        put16(d, (uint16_t)valOrOff, be);
        put16(d, 0, be);
    } else {
        put32(d, valOrOff, be);
    }
}
static void patch32(NSMutableData *d, size_t at, uint32_t v, BOOL be) {
    uint8_t *p = (uint8_t *)d.mutableBytes + at;
    if (be) { p[0] = (uint8_t)(v >> 24); p[1] = (uint8_t)(v >> 16); p[2] = (uint8_t)(v >> 8); p[3] = (uint8_t)v; }
    else    { p[0] = (uint8_t)v;         p[1] = (uint8_t)(v >> 8);  p[2] = (uint8_t)(v >> 16); p[3] = (uint8_t)(v >> 24); }
}

typedef struct {
    BOOL bigEndian;
    uint16_t orientation;
    uint16_t nefCompression;     /* 14 = HE*, 13 = HE, 3 = Lossless */
    uint16_t nikonColorSpace;    /* 1 = sRGB, 2 = Adobe RGB */
    NSData *embeddedICC;         /* Optional TIFF tag 0x8773 */
    NSData *tinyThumbJPEG;       /* 160x120 SubIFD2 */
    NSData *previewJPEG;         /* 1632x1088 MakerNote PreviewIFD */
    NSData *fullJPEG;            /* 3000x2000 SubIFD1 JpgFromRaw */
    size_t rawDummyBytes;        /* Simulated 30MB TicoRAW payload */
} SynthNEFOpts;

/* Build a realistic Nikon Z8/Z9 HE* NEF file matching real Expeed 7 structure */
static NSString *writeSyntheticNikonNEF(NSString *filename, SynthNEFOpts opts) {
    BOOL be = opts.bigEndian;
    NSMutableData *f = [NSMutableData data];

    /* 0: TIFF Header (8 bytes) */
    [f appendBytes:(be ? "MM" : "II") length:2];
    put16(f, 42, be);
    put32(f, 8, be); /* IFD0 at offset 8 */

    /* IFD0: Make, Model, Orientation, SubIFDs(3), ExifIFD, [optional ICC] */
    uint16_t ifd0Count = opts.embeddedICC ? 6 : 5;
    put16(f, ifd0Count, be);

    const char *makeStr = "NIKON CORPORATION";
    const char *modelStr = "NIKON Z 8";

    size_t makeOffPos = f.length + 8;
    putEntry(f, 0x010F, 2, (uint32_t)strlen(makeStr) + 1, 0, be);
    size_t modelOffPos = f.length + 8;
    putEntry(f, 0x0110, 2, (uint32_t)strlen(modelStr) + 1, 0, be);
    putEntry(f, 0x0112, 3, 1, opts.orientation, be);
    size_t subifdsOffPos = f.length + 8;
    putEntry(f, 0x014A, 4, 3, 0, be); /* 3 SubIFDs */
    size_t exifOffPos = f.length + 8;
    putEntry(f, 0x8769, 4, 1, 0, be);
    size_t iccOffPos = 0;
    if (opts.embeddedICC) {
        iccOffPos = f.length + 8;
        putEntry(f, 0x8773, 7, (uint32_t)opts.embeddedICC.length, 0, be);
    }
    put32(f, 0, be); /* Next IFD = 0 */

    /* Write Make & Model strings */
    patch32(f, makeOffPos, (uint32_t)f.length, be);
    [f appendBytes:makeStr length:strlen(makeStr) + 1];
    patch32(f, modelOffPos, (uint32_t)f.length, be);
    [f appendBytes:modelStr length:strlen(modelStr) + 1];
    while (f.length % 4) [f appendBytes:"" length:1];

    /* Optional embedded ICC profile */
    if (opts.embeddedICC) {
        patch32(f, iccOffPos, (uint32_t)f.length, be);
        [f appendData:opts.embeddedICC];
        while (f.length % 4) [f appendBytes:"" length:1];
    }

    /* SubIFDs array (3 x uint32) */
    size_t subifdArrayPos = f.length;
    patch32(f, subifdsOffPos, (uint32_t)subifdArrayPos, be);
    put32(f, 0, be); /* SubIFD0: RAW TicoRAW */
    put32(f, 0, be); /* SubIFD1: Full-res JpgFromRaw */
    put32(f, 0, be); /* SubIFD2: Tiny 160x120 thumbnail */

    /* SubIFD0: Primary RAW sensor stream (NewSubfileType=0, Compression=34713) */
    patch32(f, subifdArrayPos + 0, (uint32_t)f.length, be);
    put16(f, 4, be);
    putEntry(f, 0x00FE, 4, 1, 0, be);      /* NewSubfileType = 0 (Full RAW) */
    putEntry(f, 0x0100, 4, 1, 8280, be);   /* ImageWidth */
    putEntry(f, 0x0101, 4, 1, 5520, be);   /* ImageLength */
    putEntry(f, 0x0103, 3, 1, 34713, be);  /* Compression = 34713 (Nikon HE/HE*) */
    put32(f, 0, be);

    /* SubIFD1: Full-resolution JpgFromRaw */
    patch32(f, subifdArrayPos + 4, (uint32_t)f.length, be);
    put16(f, 4, be);
    putEntry(f, 0x00FE, 4, 1, 1, be); /* Reduced-res preview */
    putEntry(f, 0x0103, 3, 1, 6, be); /* JPEG */
    size_t fullJpgOffPos = f.length + 8;
    putEntry(f, 0x0201, 4, 1, 0, be);
    putEntry(f, 0x0202, 4, 1, (uint32_t)opts.fullJPEG.length, be);
    put32(f, 0, be);

    /* SubIFD2: Tiny 160x120 thumbnail */
    patch32(f, subifdArrayPos + 8, (uint32_t)f.length, be);
    put16(f, 4, be);
    putEntry(f, 0x00FE, 4, 1, 1, be);
    putEntry(f, 0x0103, 3, 1, 6, be);
    size_t tinyJpgOffPos = f.length + 8;
    putEntry(f, 0x0201, 4, 1, 0, be);
    putEntry(f, 0x0202, 4, 1, (uint32_t)opts.tinyThumbJPEG.length, be);
    put32(f, 0, be);

    /* ExifIFD */
    patch32(f, exifOffPos, (uint32_t)f.length, be);
    put16(f, 2, be);
    size_t mnCountPos = f.length + 4;
    size_t mnOffPos = f.length + 8;
    putEntry(f, 0x927C, 7, 0, 0, be); /* MakerNote */
    putEntry(f, 0xA001, 3, 1, opts.nikonColorSpace == 2 ? 0xFFFF : 1, be); /* ColorSpace */
    put32(f, 0, be);

    /* Nikon Type-3 MakerNote block */
    size_t mnStart = f.length;
    patch32(f, mnOffPos, (uint32_t)mnStart, be);
    const uint8_t nikonHdr[10] = { 'N','i','k','o','n',0x00, 0x02,0x10,0x00,0x00 };
    [f appendBytes:nikonHdr length:10];
    size_t mnTiffBase = f.length; /* Relative base for all Type-3 MakerNote offsets! */
    [f appendBytes:(be ? "MM" : "II") length:2];
    put16(f, 42, be);
    put32(f, 8, be); /* MakerNote IFD starts 8 bytes after mnTiffBase */

    /* MakerNote IFD: 0x0011 PreviewIFD, 0x001E ColorSpace, 0x0093 NEFCompression */
    put16(f, 3, be);
    size_t prevIfdRelPos = f.length + 8;
    putEntry(f, 0x0011, 4, 1, 0, be);
    putEntry(f, 0x001E, 3, 1, opts.nikonColorSpace, be);
    putEntry(f, 0x0093, 3, 1, opts.nefCompression, be);
    put32(f, 0, be);

    /* PreviewIFD inside MakerNote */
    patch32(f, prevIfdRelPos, (uint32_t)(f.length - mnTiffBase), be);
    put16(f, 2, be);
    size_t prevJpgRelPos = f.length + 8;
    putEntry(f, 0x0201, 4, 1, 0, be);
    putEntry(f, 0x0202, 4, 1, (uint32_t)opts.previewJPEG.length, be);
    put32(f, 0, be);

    /* PreviewImage JPEG payload (offset relative to mnTiffBase) */
    patch32(f, prevJpgRelPos, (uint32_t)(f.length - mnTiffBase), be);
    [f appendData:opts.previewJPEG];
    patch32(f, mnCountPos, (uint32_t)(f.length - mnStart), be);
    while (f.length % 4) [f appendBytes:"" length:1];

    /* Tiny 160x120 JPEG payload */
    patch32(f, tinyJpgOffPos, (uint32_t)f.length, be);
    [f appendData:opts.tinyThumbJPEG];
    while (f.length % 4) [f appendBytes:"" length:1];

    /* Full-resolution JpgFromRaw payload */
    patch32(f, fullJpgOffPos, (uint32_t)f.length, be);
    [f appendData:opts.fullJPEG];

    /* Optional 30MB TicoRAW sensor data dummy block (must NEVER be read by parser!) */
    if (opts.rawDummyBytes > 0) {
        [f increaseLengthBy:opts.rawDummyBytes];
    }

    NSString *path = [@"/tmp/nef_tests" stringByAppendingPathComponent:filename];
    [[NSFileManager defaultManager] createDirectoryAtPath:@"/tmp/nef_tests"
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    [f writeToFile:path atomically:YES];
    return path;
}

static void testLandscapeZ8HEStar(void) {
    NSData *tiny = makeTestJPEG(160, 120, YES, 0);
    NSData *prev = makeTestJPEG(1632, 1088, YES, 0);
    NSData *full = makeTestJPEG(3600, 2400, YES, 0);

    SynthNEFOpts opts = {
        .bigEndian = NO,
        .orientation = 1,
        .nefCompression = 14, /* High Efficiency* */
        .nikonColorSpace = 1, /* sRGB */
        .embeddedICC = nil,
        .tinyThumbJPEG = tiny,
        .previewJPEG = prev,
        .fullJPEG = full,
        .rawDummyBytes = 30 * 1024 * 1024 /* 30 MB TicoRAW payload */
    };
    NSString *path = writeSyntheticNikonNEF(@"z8_he_star_landscape.NEF", opts);
    NSURL *url = [NSURL fileURLWithPath:path];

    double t0 = now_ms();
    nef_metadata_t meta;
    CHECK(nef_parse_file(path.UTF8String, &meta) == 0, "parse failed");
    double tParse = now_ms() - t0;

    CHECK(strcmp(meta.make, "NIKON CORPORATION") == 0, "make mismatch: %s", meta.make);
    CHECK(strcmp(meta.model, "NIKON Z 8") == 0, "model mismatch: %s", meta.model);
    CHECK(meta.nef_compression == 14, "expected HE* (14), got %u", meta.nef_compression);
    CHECK(meta.raw_compression == 34713, "expected raw comp 34713, got %u", meta.raw_compression);
    CHECK(meta.orientation == 1, "expected orientation 1, got %u", meta.orientation);
    CHECK(meta.candidate_count == 3, "expected 3 candidates, got %zu", meta.candidate_count);

    /* Thumbnail selection for 512px must pick 1632x1088 PreviewImage (skipping 160x120 & avoiding 3600x2400!) */
    int thumbIdx = nef_select_for_thumbnail(&meta, 512);
    CHECK(thumbIdx >= 0 && meta.candidates[thumbIdx].width == 1632,
          "expected 1632px preview for 512px thumb, got %u",
          thumbIdx >= 0 ? meta.candidates[thumbIdx].width : 0);

    /* Thumbnail selection for tiny 64px list icon must ALSO skip 160x120 letterboxed thumb! */
    int smallIdx = nef_select_for_thumbnail(&meta, 64);
    CHECK(smallIdx >= 0 && meta.candidates[smallIdx].width == 1632,
          "expected 1632px preview (skipping 160x120), got %u",
          smallIdx >= 0 ? meta.candidates[smallIdx].width : 0);

    /* Preview selection must pick 3600x2400 JpgFromRaw */
    int prevIdx = nef_select_for_preview(&meta);
    CHECK(prevIdx >= 0 && meta.candidates[prevIdx].width == 3600,
          "expected 3600px full JpgFromRaw, got %u",
          prevIdx >= 0 ? meta.candidates[prevIdx].width : 0);

    /* Benchmark full thumbnail + preview extraction over 30MB file */
    double t1 = now_ms();
    CGSize thumbSize = CGSizeZero;
    NSData *thumbJPG = NEFExtractJPEGData(url, NO, 512, &thumbSize, NULL);
    CGImageRef cgThumb = NEFCreateDownsampledThumbnail(thumbJPG, 512);
    double tThumb = now_ms() - t1;
    CHECK(cgThumb != NULL, "thumbnail decode failed");
    CHECK(CGImageGetWidth(cgThumb) == 512 && CGImageGetHeight(cgThumb) == 341,
          "unexpected thumb dims %zux%zu", CGImageGetWidth(cgThumb), CGImageGetHeight(cgThumb));
    CGImageRelease(cgThumb);

    double t2 = now_ms();
    CGSize prevSize = CGSizeZero;
    NSData *prevJPG = NEFExtractJPEGData(url, YES, 0, &prevSize, NULL);
    double tPrev = now_ms() - t2;
    CHECK(prevJPG != NULL && prevSize.width == 3600 && prevSize.height == 2400,
          "preview extraction failed");

    printf("    [BENCH 30MB Z8 HE*] parse=%.3f ms | thumb(512px)=%.3f ms | full-preview=%.3f ms\n",
           tParse, tThumb, tPrev);
    CHECK(tParse < 5.0, "parse too slow: %.3f ms", tParse);
    CHECK(tPrev < 25.0, "preview extraction too slow: %.3f ms", tPrev);

    PASS("Z8 HE* 30MB Landscape + Smart Candidate Selection + Latency");
}

static void testPortraitOrientationsAndInPlacePatch(void) {
    /* Test BOTH raw APP1-less JPEG AND JPEG with stale APP1 Orientation=1 across all 8 orientations */
    for (int mode = 0; mode < 2; mode++) {
        BOOL stripApp = (mode == 0);
        uint16_t embeddedOri = (mode == 0) ? 0 : 1;

        NSData *tiny = makeTestJPEG(160, 120, stripApp, embeddedOri);
        NSData *prev = makeTestJPEG(1200, 800, stripApp, embeddedOri);
        NSData *full = makeTestJPEG(1800, 1200, stripApp, embeddedOri);

        for (uint16_t ori = 1; ori <= 8; ori++) {
            SynthNEFOpts opts = {
                .bigEndian = (ori % 2 == 0),
                .orientation = ori,
                .nefCompression = 14,
                .nikonColorSpace = 1,
                .embeddedICC = nil,
                .tinyThumbJPEG = tiny,
                .previewJPEG = prev,
                .fullJPEG = full,
                .rawDummyBytes = 0
            };
            NSString *name = [NSString stringWithFormat:@"z8_ori_%u_mode_%d.NEF", ori, mode];
            NSString *path = writeSyntheticNikonNEF(name, opts);
            NSURL *url = [NSURL fileURLWithPath:path];

            CGSize oriented = CGSizeZero;
            NSData *jpg = NEFExtractJPEGData(url, YES, 0, &oriented, NULL);
            CHECK(jpg != NULL, "extract failed for ori=%u mode=%d", ori, mode);

            BOOL swapped = (ori >= 5 && ori <= 8);
            CHECK(oriented.width == (swapped ? 1200 : 1800) &&
                  oriented.height == (swapped ? 1800 : 1200),
                  "oriented size mismatch for ori=%u: %.0fx%.0f", ori, oriented.width, oriented.height);

            /* Verify Apple ImageIO reads the exact EXIF Orientation and outputs upright CGImage! */
            CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)jpg, NULL);
            CHECK(src != NULL, "ImageIO could not open patched JPEG ori=%u mode=%d", ori, mode);
            NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL));
            NSNumber *gotOri = props[(id)kCGImagePropertyOrientation];
            uint16_t effectiveOri = gotOri ? gotOri.unsignedShortValue : 1;
            CHECK(effectiveOri == ori,
                  "ImageIO orientation mismatch for ori=%u mode=%d: got %u", ori, mode, effectiveOri);

            CGImageRef thumb = NEFCreateDownsampledThumbnail(jpg, 300);
            CHECK(thumb != NULL, "thumb decode failed ori=%u", ori);
            if (swapped) {
                CHECK(CGImageGetWidth(thumb) == 200 && CGImageGetHeight(thumb) == 300,
                      "portrait thumb not rotated! ori=%u got %zux%zu",
                      ori, CGImageGetWidth(thumb), CGImageGetHeight(thumb));
            } else {
                CHECK(CGImageGetWidth(thumb) == 300 && CGImageGetHeight(thumb) == 200,
                      "landscape thumb wrong dims! ori=%u got %zux%zu",
                      ori, CGImageGetWidth(thumb), CGImageGetHeight(thumb));
            }
            CGImageRelease(thumb);
            CFRelease(src);
        }
    }
    PASS("All 8 EXIF Orientations (Little/Big Endian, APP1 Splice + In-Place Patch)");
}

static void testAdobeRGBAndCustomICC(void) {
    NSData *tiny = makeTestJPEG(160, 120, YES, 0);
    NSData *prev = makeTestJPEG(1200, 800, YES, 0);
    NSData *full = makeTestJPEG(1600, 1066, YES, 0);

    /* Case 1: Nikon Adobe RGB (MakerNote 0x001E = 2) -> system Adobe RGB 1998 ICC injected */
    SynthNEFOpts opts1 = {
        .bigEndian = NO,
        .orientation = 6,
        .nefCompression = 13, /* HE */
        .nikonColorSpace = 2, /* Adobe RGB */
        .embeddedICC = nil,
        .tinyThumbJPEG = tiny,
        .previewJPEG = prev,
        .fullJPEG = full,
        .rawDummyBytes = 0
    };
    NSString *p1 = writeSyntheticNikonNEF(@"z9_he_adobergb.NEF", opts1);
    nef_metadata_t meta1;
    NSData *jpg1 = NEFExtractJPEGData([NSURL fileURLWithPath:p1], YES, 0, NULL, &meta1);
    CHECK(meta1.nef_compression == 13, "expected HE (13)");
    CHECK(meta1.color_space == NEF_COLORSPACE_ADOBE_RGB, "expected Adobe RGB");
    CHECK(jpg1 != NULL, "Adobe RGB extract failed");

    CGImageRef img1 = NEFCreateDownsampledThumbnail(jpg1, 400);
    CHECK(img1 != NULL, "Adobe RGB decode failed");
    CGColorSpaceRef cs1 = CGImageGetColorSpace(img1);
    CFStringRef name1 = CGColorSpaceCopyName(cs1);
    NSString *csName1 = name1 ? CFBridgingRelease(name1) : @"";
    /* Note: ICC-based color space may have nil CGColorSpaceName, so verify via ICC data match */
    CFDataRef gotICC1 = CGColorSpaceCopyICCData(cs1);
    CHECK(gotICC1 != NULL, "Decoded Adobe RGB image has no ICC profile! name=%s", csName1.UTF8String);
    NSData *gotICCData1 = CFBridgingRelease(gotICC1);
    CHECK([gotICCData1 isEqualToData:NEFAdobeRGBICCData()],
          "Decoded ICC does not match Adobe RGB 1998 (%lu vs %lu bytes)",
          (unsigned long)gotICCData1.length, (unsigned long)NEFAdobeRGBICCData().length);
    CGImageRelease(img1);

    /* Case 2: Embedded Display P3 ICC in TIFF tag 0x8773 */
    CGColorSpaceRef p3 = CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
    NSData *p3ICC = CFBridgingRelease(CGColorSpaceCopyICCData(p3));
    CGColorSpaceRelease(p3);

    SynthNEFOpts opts2 = opts1;
    opts2.embeddedICC = p3ICC;
    NSString *p2 = writeSyntheticNikonNEF(@"z8_embedded_p3.NEF", opts2);
    nef_metadata_t meta2;
    NSData *jpg2 = NEFExtractJPEGData([NSURL fileURLWithPath:p2], YES, 0, NULL, &meta2);
    CHECK(meta2.color_space == NEF_COLORSPACE_EMBEDDED_ICC, "expected embedded ICC");
    CGImageRef img2 = NEFCreateDownsampledThumbnail(jpg2, 400);
    CHECK(img2 != NULL, "Embedded ICC decode failed");
    NSData *gotICC2 = CFBridgingRelease(CGColorSpaceCopyICCData(CGImageGetColorSpace(img2)));
    CHECK([gotICC2 isEqualToData:p3ICC], "Embedded Display P3 ICC mismatch");
    CGImageRelease(img2);

    PASS("Adobe RGB Auto-ICC Injection + Embedded TIFF 0x8773 Display P3 ICC");
}

static void testAspectFitAndAdversarialFiles(void) {
    /* Verify aspect-ratio fitting never distorts 3:2 landscape or 2:3 portrait */
    CGSize land = NEFFitAspectSize(CGSizeMake(8256, 5504), CGSizeMake(256, 256), CGSizeMake(16, 16));
    CHECK(land.width == 256 && land.height == 171, "bad landscape fit: %.0fx%.0f", land.width, land.height);
    CGSize port = NEFFitAspectSize(CGSizeMake(5504, 8256), CGSizeMake(256, 256), CGSizeMake(16, 16));
    CHECK(port.width == 171 && port.height == 256, "bad portrait fit: %.0fx%.0f", port.width, port.height);

    /* Adversarial: truncated, random garbage, and self-referencing IFD cycle */
    NSString *bad1 = @"/tmp/nef_tests/garbage.NEF";
    uint8_t junk[64] = { 0x00, 0x11, 0x22, 0x33 };
    [[NSData dataWithBytes:junk length:sizeof(junk)] writeToFile:bad1 atomically:YES];
    nef_metadata_t m;
    CHECK(nef_parse_file(bad1.UTF8String, &m) == -1, "garbage should return -1");

    /* Infinite IFD cycle: IFD0 points nextIFD -> 8 (itself!) */
    NSMutableData *cyc = [NSMutableData data];
    [cyc appendBytes:"II" length:2];
    put16(cyc, 42, NO);
    put32(cyc, 8, NO);
    put16(cyc, 1, NO);
    putEntry(cyc, 0x0112, 3, 1, 6, NO);
    put32(cyc, 8, NO); /* Cycle back to IFD0! */
    NSString *bad2 = @"/tmp/nef_tests/cycle.NEF";
    [cyc writeToFile:bad2 atomically:YES];
    CHECK(nef_parse_file(bad2.UTF8String, &m) == 0 && m.candidate_count == 0,
          "IFD cycle must terminate cleanly");

    PASS("Aspect-Ratio Fitting + Adversarial / Corrupt / Cycle Safety");
}

static void testBigTIFFAndStripJPEGAndOrientationlessAPP1(void) {
    /* 1. BigTIFF (magic 43, 64-bit offsets) with single-strip Compression=6 JPEG */
    NSData *jpg = makeTestJPEG(1500, 1000, YES, 0);
    NSMutableData *bt = [NSMutableData data];
    [bt appendBytes:"II" length:2];
    put16(bt, 43, NO);       /* BigTIFF magic */
    put16(bt, 8, NO);        /* Offset byte size */
    put16(bt, 0, NO);        /* Reserved 0 */
    uint64_t ifdOff = 16;
    [bt appendBytes:&ifdOff length:8];

    uint64_t cnt = 4;
    [bt appendBytes:&cnt length:8];
    /* Helper for 20-byte BigTIFF entry */
    uint64_t jpgOff = 16 + 8 + 4 * 20 + 8;
    struct __attribute__((packed)) { uint16_t tag, type; uint64_t count, val; } ents[4] = {
        { 0x0103, 3, 1, 6 },               /* Compression = 6 (JPEG) */
        { 0x0111, 16, 1, jpgOff },         /* StripOffsets (LONG8) */
        { 0x0112, 3, 1, 8 },               /* Orientation = 8 (270 CW) */
        { 0x0117, 16, 1, jpg.length }      /* StripByteCounts (LONG8) */
    };
    [bt appendBytes:ents length:sizeof(ents)];
    uint64_t nextIfd = 0;
    [bt appendBytes:&nextIfd length:8];
    [bt appendData:jpg];

    NSString *btPath = @"/tmp/nef_tests/bigtiff_strip.NEF";
    [bt writeToFile:btPath atomically:YES];

    nef_metadata_t m;
    CHECK(nef_parse_file(btPath.UTF8String, &m) == 0, "BigTIFF parse failed");
    CHECK(m.is_bigtiff == 1, "expected is_bigtiff=1");
    CHECK(m.orientation == 8, "expected BigTIFF orientation 8, got %u", m.orientation);
    CHECK(m.candidate_count == 1 && m.candidates[0].width == 1500 && m.candidates[0].height == 1000,
          "BigTIFF strip JPEG candidate mismatch");

    CGSize oriSz = CGSizeZero;
    NSData *btOut = NEFExtractJPEGData([NSURL fileURLWithPath:btPath], YES, 0, &oriSz, NULL);
    CHECK(btOut != NULL && oriSz.width == 1000 && oriSz.height == 1500,
          "BigTIFF oriented size mismatch: %.0fx%.0f", oriSz.width, oriSz.height);

    /* 2. Embedded JPEG carrying an APP1 Exif block that has NO 0x0112 Orientation tag */
    NSData *rawJpg = makeTestJPEG(900, 600, YES, 0);
    NSMutableData *app1NoOri = [NSMutableData data];
    [app1NoOri appendBytes:(const uint8_t[]){0xFF, 0xD8} length:2];
    /* APP1 Exif with 1 non-orientation tag (0x010F Make = "N\0") */
    const uint8_t fakeApp1[36] = {
        0xFF, 0xE1, 0x00, 0x22,
        'E','x','i','f', 0x00, 0x00,
        'M','M', 0x00, 0x2A, 0x00, 0x00, 0x00, 0x08,
        0x00, 0x01,
        0x01, 0x0F, 0x00, 0x02, 0x00, 0x00, 0x00, 0x02, 'N', 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00
    };
    [app1NoOri appendBytes:fakeApp1 length:sizeof(fakeApp1)];
    [app1NoOri appendBytes:(const uint8_t *)rawJpg.bytes + 2 length:rawJpg.length - 2];

    SynthNEFOpts opts = {
        .bigEndian = NO,
        .orientation = 6,
        .nefCompression = 14,
        .nikonColorSpace = 1,
        .embeddedICC = nil,
        .tinyThumbJPEG = makeTestJPEG(160, 120, YES, 0),
        .previewJPEG = app1NoOri,
        .fullJPEG = app1NoOri,
        .rawDummyBytes = 0
    };
    NSString *pNoOri = writeSyntheticNikonNEF(@"z8_app1_no_ori.NEF", opts);
    NSData *patched = NEFExtractJPEGData([NSURL fileURLWithPath:pNoOri], YES, 0, NULL, NULL);
    CHECK(patched != NULL, "APP1-without-orientation extraction failed");

    CGImageRef img = NEFCreateDownsampledThumbnail(patched, 300);
    CHECK(img != NULL && CGImageGetWidth(img) == 200 && CGImageGetHeight(img) == 300,
          "APP1-without-orientation should rotate to 200x300, got %zux%zu",
          img ? CGImageGetWidth(img) : 0, img ? CGImageGetHeight(img) : 0);
    CGImageRelease(img);

    PASS("BigTIFF + Strip-JPEG + Orientationless APP1 Replacement");
}

static int countOpenFDs(void) {
    int count = 0;
    for (int fd = 0; fd < 256; fd++) {
        if (fcntl(fd, F_GETFD) != -1) count++;
    }
    return count;
}

static double currentFootprintMB(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t cnt = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &cnt) == KERN_SUCCESS) {
        return (double)info.phys_footprint / (1024.0 * 1024.0);
    }
    return 0.0;
}

static void test500IterationZeroLeakAndZeroDiskResidue(void) {
    NSURL *url = [NSURL fileURLWithPath:@"/tmp/nef_tests/z8_he_star_landscape.NEF"];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *beforeFiles = [fm contentsOfDirectoryAtPath:@"/tmp/nef_tests" error:nil];

    /* Warm up 20 iterations so ImageIO/CoreGraphics one-time static caches settle */
    for (int i = 0; i < 20; i++) {
        @autoreleasepool {
            NSData *tj = NEFExtractJPEGData(url, NO, 512, NULL, NULL);
            CGImageRef img = NEFCreateDownsampledThumbnail(tj, 512);
            if (img) CGImageRelease(img);
            NSData *pj = NEFExtractJPEGData(url, YES, 0, NULL, NULL);
            (void)pj;
        }
    }

    int fdsBefore = countOpenFDs();
    double memBefore = currentFootprintMB();

    /* Stress 500 consecutive full thumbnail + full preview extractions on 30MB Z8 HE* NEF */
    for (int i = 0; i < 500; i++) {
        @autoreleasepool {
            NSData *tj = NEFExtractJPEGData(url, NO, 512, NULL, NULL);
            CHECK(tj != NULL, "stress thumb extract failed at iter %d", i);
            CGImageRef img = NEFCreateDownsampledThumbnail(tj, 512);
            CHECK(img != NULL, "stress thumb decode failed at iter %d", i);
            CGImageRelease(img);

            NSData *pj = NEFExtractJPEGData(url, YES, 0, NULL, NULL);
            CHECK(pj != NULL, "stress preview extract failed at iter %d", i);
        }
    }

    int fdsAfter = countOpenFDs();
    double memAfter = currentFootprintMB();
    NSArray<NSString *> *afterFiles = [fm contentsOfDirectoryAtPath:@"/tmp/nef_tests" error:nil];

    printf("    [LEAK STRESS x500] FDs: %d -> %d | Memory: %.2f MB -> %.2f MB (delta %+.2f MB) | Files: %lu -> %lu\n",
           fdsBefore, fdsAfter, memBefore, memAfter, memAfter - memBefore,
           (unsigned long)beforeFiles.count, (unsigned long)afterFiles.count);

    CHECK(fdsAfter == fdsBefore, "FD leak detected! %d -> %d", fdsBefore, fdsAfter);
    CHECK((memAfter - memBefore) < 3.0, "Memory leak detected! %.2f MB -> %.2f MB", memBefore, memAfter);
    CHECK(afterFiles.count == beforeFiles.count, "Unexpected disk files created during previews!");

    PASS("500x Stress Test: Zero Memory Leak, Zero FD Leak, Zero Disk Residue");
}

static NSData *makeTestHEIC(int w, int h) {
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
    CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)w, (size_t)h, 8, (size_t)w * 4,
                                             cs, kCGImageAlphaPremultipliedLast);
    CGContextSetRGBFillColor(ctx, 0.12, 0.25, 0.48, 1.0);
    CGContextFillRect(ctx, CGRectMake(0, 0, w, h));
    CGContextSetRGBFillColor(ctx, 0.92, 0.68, 0.22, 1.0);
    CGContextFillRect(ctx, CGRectMake(w * 0.25, h * 0.25, w * 0.5, h * 0.5));
    CGImageRef img = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);

    NSMutableData *heic = [NSMutableData data];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)heic,
                                                                  (__bridge CFStringRef)UTTypeHEIC.identifier,
                                                                  1, NULL);
    if (!dest) {
        CGImageRelease(img);
        return nil;
    }
    NSDictionary *props = @{ (id)kCGImageDestinationLossyCompressionQuality: @(0.85) };
    CGImageDestinationAddImage(dest, img, (__bridge CFDictionaryRef)props);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CGImageRelease(img);
    return ok && heic.length > 0 ? heic : nil;
}

static void testHLG10BitHEIFEmbeddedPreview(void) {
    NSData *tiny = makeTestJPEG(160, 120, YES, 0);
    NSData *prevHeic = makeTestHEIC(1440, 960);
    NSData *fullHeic = makeTestHEIC(2400, 1600);
    CHECK(prevHeic != NULL && fullHeic != NULL, "macOS ImageIO failed to encode synthetic HEIC");

    SynthNEFOpts opts = {
        .bigEndian = NO,
        .orientation = 1,
        .nefCompression = 14, /* Z8/Z9 HE* HLG */
        .nikonColorSpace = 1,
        .embeddedICC = nil,
        .tinyThumbJPEG = tiny,
        .previewJPEG = prevHeic,
        .fullJPEG = fullHeic,
        .rawDummyBytes = 20 * 1024 * 1024 /* 20 MB TicoRAW sensor payload */
    };
    NSString *path = writeSyntheticNikonNEF(@"z8_hlg_heif.NEF", opts);
    NSURL *url = [NSURL fileURLWithPath:path];

    nef_metadata_t meta;
    CHECK(nef_parse_file(path.UTF8String, &meta) == 0, "HLG HEIF NEF parse failed");
    CHECK(meta.candidate_count == 3, "expected 3 candidates (160x120 JPEG + 2 HEIF), got %zu", meta.candidate_count);

    int prevIdx = nef_select_for_preview(&meta);
    CHECK(prevIdx >= 0 && meta.candidates[prevIdx].is_heif == 1 &&
          meta.candidates[prevIdx].width == 2400 && meta.candidates[prevIdx].height == 1600,
          "expected 2400x1600 HEIF preview, got %ux%u is_heif=%u",
          prevIdx >= 0 ? meta.candidates[prevIdx].width : 0,
          prevIdx >= 0 ? meta.candidates[prevIdx].height : 0,
          prevIdx >= 0 ? meta.candidates[prevIdx].is_heif : 0);

    int thumbIdx = nef_select_for_thumbnail(&meta, 512);
    CHECK(thumbIdx >= 0 && meta.candidates[thumbIdx].is_heif == 1 &&
          meta.candidates[thumbIdx].width == 1440,
          "expected 1440x960 HEIF thumbnail candidate, got %u",
          thumbIdx >= 0 ? meta.candidates[thumbIdx].width : 0);

    BOOL outIsHEIF = NO;
    CGSize oriented = CGSizeZero;
    NSData *extracted = NEFExtractPreviewData(url, YES, 0, &oriented, &outIsHEIF, NULL);
    CHECK(extracted != NULL && outIsHEIF == YES, "HEIF passthrough extraction failed");
    CHECK(oriented.width == 2400 && oriented.height == 1600, "HEIF oriented dims mismatch");
    CHECK([extracted isEqualToData:fullHeic], "HEIF passthrough must be bit-identical zero-reencode");

    CGImageRef decoded = NEFCreateDownsampledThumbnailForFormat(extracted, YES, 480);
    CHECK(decoded != NULL && CGImageGetWidth(decoded) == 480 && CGImageGetHeight(decoded) == 320,
          "HEIF hardware thumbnail decode failed: %zux%zu",
          decoded ? CGImageGetWidth(decoded) : 0, decoded ? CGImageGetHeight(decoded) : 0);
    CGImageRelease(decoded);

    PASS("Nikon HLG 10-bit Embedded HEIF/HEIC Zero-Reencode Passthrough");
}

static NSData *makeTestHEICWithOrientation(int w, int h, uint16_t orientation) {
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
    CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)w, (size_t)h, 8, (size_t)w * 4,
                                             cs, kCGImageAlphaPremultipliedLast);
    CGContextSetRGBFillColor(ctx, 0.14, 0.22, 0.40, 1.0);
    CGContextFillRect(ctx, CGRectMake(0, 0, w, h));
    CGContextSetRGBFillColor(ctx, 0.90, 0.55, 0.18, 1.0);
    CGContextFillRect(ctx, CGRectMake(0, h * 0.5, w * 0.4, h * 0.5));
    CGImageRef img = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);

    NSMutableData *heic = [NSMutableData data];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)heic,
                                                                  (__bridge CFStringRef)UTTypeHEIC.identifier,
                                                                  1, NULL);
    if (!dest) {
        CGImageRelease(img);
        return nil;
    }
    NSMutableDictionary *props = [NSMutableDictionary dictionaryWithObject:@(0.85)
                                                                    forKey:(id)kCGImageDestinationLossyCompressionQuality];
    if (orientation >= 1 && orientation <= 8) {
        props[(id)kCGImagePropertyOrientation] = @(orientation);
    }
    CGImageDestinationAddImage(dest, img, (__bridge CFDictionaryRef)props);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CGImageRelease(img);
    return ok && heic.length > 0 ? heic : nil;
}

static void appendBE32(NSMutableData *d, uint32_t v) {
    uint8_t b[4] = { (uint8_t)(v >> 24), (uint8_t)(v >> 16), (uint8_t)(v >> 8), (uint8_t)v };
    [d appendBytes:b length:4];
}

static NSData *makeBox(const char fourcc[4], NSData *body) {
    NSMutableData *out = [NSMutableData dataWithCapacity:8 + body.length];
    appendBE32(out, (uint32_t)(8 + body.length));
    [out appendBytes:fourcc length:4];
    if (body) [out appendData:body];
    return out;
}

static NSData *makeFullBox(const char fourcc[4], uint8_t ver, uint32_t flags, NSData *body) {
    NSMutableData *full = [NSMutableData dataWithCapacity:4 + body.length];
    uint8_t vf[4] = { ver, (uint8_t)(flags >> 16), (uint8_t)(flags >> 8), (uint8_t)flags };
    [full appendBytes:vf length:4];
    if (body) [full appendData:body];
    return makeBox(fourcc, full);
}

static void testHLGHEIFIrotAndClapBoxes(void) {
    /* Case A: Real macOS ImageIO portrait HEIC (orientation=6 -> irot=3) inside TIFF ori=6 NEF */
    NSData *tiny = makeTestJPEG(160, 120, YES, 0);
    NSData *portHeic = makeTestHEICWithOrientation(1800, 1200, 6);
    CHECK(portHeic != NULL, "Failed to generate portrait HEIC");

    SynthNEFOpts opts = {
        .bigEndian = NO,
        .orientation = 6, /* Portrait 90 CW in outer TIFF IFD0 as well! */
        .nefCompression = 14,
        .nikonColorSpace = 1,
        .embeddedICC = nil,
        .tinyThumbJPEG = tiny,
        .previewJPEG = portHeic,
        .fullJPEG = portHeic,
        .rawDummyBytes = 0
    };
    NSString *pathA = writeSyntheticNikonNEF(@"z8_hlg_portrait_irot.NEF", opts);
    nef_metadata_t metaA;
    CHECK(nef_parse_file(pathA.UTF8String, &metaA) == 0, "parse portrait HLG NEF failed");

    int idxA = nef_select_for_preview(&metaA);
    CHECK(idxA >= 0 && metaA.candidates[idxA].is_heif == 1, "expected HEIF candidate");

    /* Verify display dimensions match ImageIO decoded dimensions (NO double rotation!) */
    uint32_t dispW = 0, dispH = 0;
    nef_candidate_display_dimensions(&metaA.candidates[idxA], metaA.orientation, &dispW, &dispH);

    CGSize apiSize = CGSizeZero;
    BOOL isHEIF = NO;
    NSData *extA = NEFExtractPreviewData([NSURL fileURLWithPath:pathA], YES, 0, &apiSize, &isHEIF, NULL);
    CHECK(extA != NULL && isHEIF == YES, "portrait HEIF extract failed");
    CGImageRef decodedA = NEFCreateDownsampledThumbnailForFormat(extA, YES, 600);
    CHECK(decodedA != NULL, "portrait HEIF decode failed");
    BOOL decodedIsPortrait = CGImageGetHeight(decodedA) > CGImageGetWidth(decodedA);
    BOOL reportedIsPortrait = (dispH > dispW);
    CHECK(decodedIsPortrait == reportedIsPortrait,
          "HEIF orientation mismatch! decoded=%zux%zu reported=%ux%u (irot=%u has_irot=%u)",
          CGImageGetWidth(decodedA), CGImageGetHeight(decodedA),
          dispW, dispH, metaA.candidates[idxA].heif_irot, metaA.candidates[idxA].has_heif_irot);
    CHECK((uint32_t)apiSize.width == dispW && (uint32_t)apiSize.height == dispH,
          "bridge orientedSize mismatch: %.0fx%.0f vs %ux%u", apiSize.width, apiSize.height, dispW, dispH);
    CGImageRelease(decodedA);

    /* Case B: Synthetic ISO BMFF HEIF with pitm + ipco (thumb ispe + primary ispe + clap + irot=3) + ipma */
    NSMutableData *ftypBody = [NSMutableData data];
    [ftypBody appendBytes:"heic\x00\x00\x00\x00mif1heic" length:16];
    NSData *ftyp = makeBox("ftyp", ftypBody);

    /* pitm: primary item ID = 2 */
    uint8_t pitmBytes[2] = { 0x00, 0x02 };
    NSData *pitm = makeFullBox("pitm", 0, 0, [NSData dataWithBytes:pitmBytes length:2]);

    /* ipco property 1: thumbnail ispe 320x240 */
    NSMutableData *ispe1b = [NSMutableData data];
    appendBE32(ispe1b, 320); appendBE32(ispe1b, 240);
    NSData *ispe1 = makeFullBox("ispe", 0, 0, ispe1b);

    /* ipco property 2: primary ispe 4000x2400 */
    NSMutableData *ispe2b = [NSMutableData data];
    appendBE32(ispe2b, 4000); appendBE32(ispe2b, 2400);
    NSData *ispe2 = makeFullBox("ispe", 0, 0, ispe2b);

    /* ipco property 3: clap 3600/1 x 2400/1 (3:2 crop of 4000x2400) */
    NSMutableData *clapB = [NSMutableData data];
    appendBE32(clapB, 3600); appendBE32(clapB, 1);
    appendBE32(clapB, 2400); appendBE32(clapB, 1);
    appendBE32(clapB, 0);    appendBE32(clapB, 1);
    appendBE32(clapB, 0);    appendBE32(clapB, 1);
    NSData *clap = makeBox("clap", clapB);

    /* ipco property 4: irot = 3 (270 CCW = 90 CW -> swaps 3600x2400 to 2400x3600!) */
    uint8_t irotByte = 3;
    NSData *irot = makeBox("irot", [NSData dataWithBytes:&irotByte length:1]);

    NSMutableData *ipcoBody = [NSMutableData data];
    [ipcoBody appendData:ispe1];
    [ipcoBody appendData:ispe2];
    [ipcoBody appendData:clap];
    [ipcoBody appendData:irot];
    NSData *ipco = makeBox("ipco", ipcoBody);

    /* ipma: 2 items -> item 1 uses prop 1; item 2 (primary) uses props 2, 3, 4 */
    NSMutableData *ipmaBody = [NSMutableData data];
    appendBE32(ipmaBody, 2);
    uint8_t assocBytes[] = {
        0x00, 0x01, 1, 0x01,             /* item 1: [prop 1] */
        0x00, 0x02, 3, 0x02, 0x83, 0x84  /* item 2: [prop 2, essential prop 3, essential prop 4] */
    };
    [ipmaBody appendBytes:assocBytes length:sizeof(assocBytes)];
    NSData *ipma = makeFullBox("ipma", 0, 0, ipmaBody);

    NSMutableData *iprpBody = [NSMutableData data];
    [iprpBody appendData:ipco];
    [iprpBody appendData:ipma];
    NSData *iprp = makeBox("iprp", iprpBody);

    NSMutableData *metaBody = [NSMutableData data];
    [metaBody appendData:pitm];
    [metaBody appendData:iprp];
    NSData *metaBox = makeFullBox("meta", 0, 0, metaBody);

    NSMutableData *synthHeif = [NSMutableData data];
    [synthHeif appendData:ftyp];
    [synthHeif appendData:metaBox];
    /* Dummy mdat box so candidate length >= 256 */
    NSMutableData *mdatPad = [NSMutableData dataWithLength:256];
    [synthHeif appendData:makeBox("mdat", mdatPad)];

    SynthNEFOpts optsB = opts;
    optsB.previewJPEG = synthHeif;
    optsB.fullJPEG = synthHeif;
    NSString *pathB = writeSyntheticNikonNEF(@"z8_hlg_clap_irot.NEF", optsB);

    nef_metadata_t metaB;
    CHECK(nef_parse_file(pathB.UTF8String, &metaB) == 0, "parse clap+irot HEIF failed");
    int idxB = nef_select_for_preview(&metaB);
    CHECK(idxB >= 0, "no candidate in clap+irot test");
    const nef_jpeg_candidate_t *cb = &metaB.candidates[idxB];
    CHECK(cb->is_heif == 1 && cb->width == 4000 && cb->height == 2400,
          "primary ispe mismatch: %ux%u", cb->width, cb->height);
    CHECK(cb->has_heif_clap == 1 && cb->clap_width == 3600 && cb->clap_height == 2400,
          "clap mismatch: has=%u %ux%u", cb->has_heif_clap, cb->clap_width, cb->clap_height);
    CHECK(cb->has_heif_irot == 1 && cb->heif_irot == 3,
          "irot mismatch: has=%u angle=%u", cb->has_heif_irot, cb->heif_irot);

    uint32_t bw = 0, bh = 0;
    nef_candidate_display_dimensions(cb, 6, &bw, &bh);
    CHECK(bw == 2400 && bh == 3600,
          "expected clap(3600x2400)+irot(3) -> 2400x3600 (no double rotate!), got %ux%u", bw, bh);

    PASS("HLG 10-bit HEIF pitm/ipma/irot/clap Verification (Zero Double-Rotation)");
}

static void testNXStudioEditedStreamAndNEFXPixelShift(void) {
    /* Case A: NX Studio edited NEF with stale 3600x2400 pre-edit JpgFromRaw + appended 2400x2400 edited crop */
    NSData *origFull = makeTestJPEG(3600, 2400, YES, 0); /* Camera original (no APP1, before RAW) */
    NSData *nxEdited = makeTestJPEG(2400, 2400, NO, 1);  /* NX Studio 1:1 crop (with APP1, after RAW) */

    NSMutableData *f = [NSMutableData data];
    [f appendBytes:"II" length:2];
    put16(f, 42, NO);
    put32(f, 8, NO);

    /* IFD0: Make, Model, Software="NX Studio 1.8.0 M", SubIFDs(2), NextIFD -> IFD1 (edited) */
    put16(f, 4, NO);
    const char *modelStr = "NIKON Z f";
    const char *swStr = "NX Studio 1.8.0 M";
    size_t modelOff = f.length + 8; putEntry(f, 0x0110, 2, (uint32_t)strlen(modelStr) + 1, 0, NO);
    putEntry(f, 0x0112, 3, 1, 1, NO);
    size_t swOff = f.length + 8;    putEntry(f, 0x0131, 2, (uint32_t)strlen(swStr) + 1, 0, NO);
    size_t subOff = f.length + 8;   putEntry(f, 0x014A, 4, 2, 0, NO);
    size_t nextIfdPos = f.length;   put32(f, 0, NO);

    patch32(f, modelOff, (uint32_t)f.length, NO); [f appendBytes:modelStr length:strlen(modelStr) + 1];
    patch32(f, swOff, (uint32_t)f.length, NO);    [f appendBytes:swStr length:strlen(swStr) + 1];
    while (f.length % 4) [f appendBytes:"" length:1];

    size_t subArr = f.length;
    patch32(f, subOff, (uint32_t)subArr, NO);
    put32(f, 0, NO); /* SubIFD0: RAW */
    put32(f, 0, NO); /* SubIFD1: Stale original 3600x2400 */

    /* SubIFD0: RAW sensor data */
    patch32(f, subArr + 0, (uint32_t)f.length, NO);
    put16(f, 5, NO);
    putEntry(f, 0x00FE, 4, 1, 0, NO);
    putEntry(f, 0x0100, 4, 1, 6048, NO);
    putEntry(f, 0x0101, 4, 1, 4032, NO);
    putEntry(f, 0x0103, 3, 1, 34713, NO);
    size_t rawStripPos = f.length + 8; putEntry(f, 0x0111, 4, 1, 0, NO);
    put32(f, 0, NO);

    /* SubIFD1: Stale original JpgFromRaw placed BEFORE raw payload */
    patch32(f, subArr + 4, (uint32_t)f.length, NO);
    put16(f, 3, NO);
    putEntry(f, 0x00FE, 4, 1, 1, NO);
    size_t origOff = f.length + 8; putEntry(f, 0x0201, 4, 1, 0, NO);
    putEntry(f, 0x0202, 4, 1, (uint32_t)origFull.length, NO);
    put32(f, 0, NO);

    patch32(f, origOff, (uint32_t)f.length, NO);
    [f appendData:origFull];
    while (f.length % 4) [f appendBytes:"" length:1];

    /* RAW sensor payload */
    patch32(f, rawStripPos, (uint32_t)f.length, NO);
    [f increaseLengthBy:256 * 1024];

    /* IFD1 appended AFTER RAW payload by NX Studio with updated 2400x2400 1:1 cropped preview */
    patch32(f, nextIfdPos, (uint32_t)f.length, NO);
    put16(f, 3, NO);
    putEntry(f, 0x00FE, 4, 1, 1, NO);
    size_t editOff = f.length + 8; putEntry(f, 0x0201, 4, 1, 0, NO);
    putEntry(f, 0x0202, 4, 1, (uint32_t)nxEdited.length, NO);
    put32(f, 0, NO);
    patch32(f, editOff, (uint32_t)f.length, NO);
    [f appendData:nxEdited];

    NSString *nxPath = @"/tmp/nef_tests/zf_nx_studio_cropped.NEF";
    [f writeToFile:nxPath atomically:YES];

    nef_metadata_t nxMeta;
    CHECK(nef_parse_file(nxPath.UTF8String, &nxMeta) == 0, "NX edited NEF parse failed");
    CHECK(nxMeta.is_nx_edited == 1, "expected is_nx_edited=1");
    int nxPrev = nef_select_for_preview(&nxMeta);
    int nxThumb = nef_select_for_thumbnail(&nxMeta, 512);
    CHECK(nxPrev >= 0 && nxMeta.candidates[nxPrev].width == 2400 && nxMeta.candidates[nxPrev].height == 2400,
          "expected NX edited 2400x2400 preview, got %ux%u",
          nxPrev >= 0 ? nxMeta.candidates[nxPrev].width : 0,
          nxPrev >= 0 ? nxMeta.candidates[nxPrev].height : 0);
    CHECK(nxThumb >= 0 && nxMeta.candidates[nxThumb].width == 2400 && nxMeta.candidates[nxThumb].height == 2400,
          "expected NX edited 2400x2400 thumb, got %ux%u",
          nxThumb >= 0 ? nxMeta.candidates[nxThumb].width : 0,
          nxThumb >= 0 ? nxMeta.candidates[nxThumb].height : 0);

    /* Case B: Pixel Shift .NEFX BigTIFF (16512x11008) */
    NSData *nefxPrev = makeTestJPEG(2048, 1365, YES, 0);
    NSMutableData *bt = [NSMutableData data];
    [bt appendBytes:"II" length:2];
    put16(bt, 43, NO);
    put16(bt, 8, NO);
    put16(bt, 0, NO);
    uint64_t ifd0Off = 16;
    [bt appendBytes:&ifd0Off length:8];

    uint64_t cnt = 6;
    [bt appendBytes:&cnt length:8];
    const char *nefxSw = "NX Studio 1.8.0";
    uint64_t swPos = 16 + 8 + 6 * 20 + 8;
    uint64_t jpgPos = swPos + 32;
    struct __attribute__((packed)) { uint16_t tag, type; uint64_t count, val; } ents[6] = {
        { 0x00FE, 4, 1, 0 },
        { 0x0100, 4, 1, 16512 },
        { 0x0101, 4, 1, 11008 },
        { 0x0131, 2, (uint64_t)strlen(nefxSw) + 1, swPos },
        { 0x0201, 16, 1, jpgPos },
        { 0x0202, 16, 1, nefxPrev.length }
    };
    [bt appendBytes:ents length:sizeof(ents)];
    uint64_t zero64 = 0;
    [bt appendBytes:&zero64 length:8];
    [bt appendBytes:nefxSw length:strlen(nefxSw) + 1];
    while (bt.length < jpgPos) [bt appendBytes:"" length:1];
    [bt appendData:nefxPrev];

    NSString *nefxPath = @"/tmp/nef_tests/z8_pixel_shift_180mp.NEFX";
    [bt writeToFile:nefxPath atomically:YES];
    NSURL *nefxURL = [NSURL fileURLWithPath:nefxPath];

    nef_metadata_t nefxMeta;
    CGSize nefxSz = CGSizeZero;
    NSData *nefxOut = NEFExtractPreviewData(nefxURL, YES, 0, &nefxSz, NULL, &nefxMeta);
    CHECK(nefxOut != NULL, "NEFX extraction failed");
    CHECK(nefxMeta.is_bigtiff == 1 && nefxMeta.is_pixel_shift == 1,
          "expected BigTIFF Pixel Shift flags, got bigtiff=%u ps=%u",
          nefxMeta.is_bigtiff, nefxMeta.is_pixel_shift);
    CHECK(nefxSz.width == 2048 && nefxSz.height == 1365, "NEFX oriented size mismatch");
    CHECK(NEFBadgeKindForMetadata(&nefxMeta, NO, nefxURL) == NEFBadgeKindNEFX,
          "expected NEFBadgeKindNEFX");

    PASS("NX Studio Edited Stream Priority + Nikon Pixel Shift (.NEFX BigTIFF)");
}

static void testNASCoalescedIOAndLowBandwidthSelection(void) {
    NSString *path = @"/tmp/nef_tests/z8_he_star_landscape.NEF";
    NSURL *url = [NSURL fileURLWithPath:path];

    /* 1. Verify 64KB header prefetch + 16KB sliding window keeps header parse syscalls minimal */
    nef_metadata_t meta;
    CHECK(nef_parse_file(path.UTF8String, &meta) == 0, "parse failed");
    printf("    [NAS I/O COALESCING] 30MB Z8 HE* header parse used %u pread() syscalls\n",
           meta.read_syscalls);
    CHECK(meta.read_syscalls >= 1 && meta.read_syscalls <= 4,
          "expected <= 4 coalesced pread() syscalls, got %u", meta.read_syscalls);

    /* 2. Verify remote/NAS low-bandwidth policy picks 1632x1088 (~200KB) even for 2048px Gallery icon */
    int localIdx  = nef_select_for_thumbnail_ex(&meta, 2048, false);
    int remoteIdx = nef_select_for_thumbnail_ex(&meta, 2048, true);
    CHECK(localIdx >= 0 && meta.candidates[localIdx].width == 3600,
          "local 2048px should pick 3600px, got %u", localIdx >= 0 ? meta.candidates[localIdx].width : 0);
    CHECK(remoteIdx >= 0 && meta.candidates[remoteIdx].width == 1632,
          "remote/NAS 2048px fast mode should pick 1632px lightweight preview, got %u",
          remoteIdx >= 0 ? meta.candidates[remoteIdx].width : 0);

    /* 3. Verify NEFScopedFileDescriptor single-open extraction & deterministic FD cleanup */
    int fdsBefore = countOpenFDs();
    @autoreleasepool {
        NEFScopedFileDescriptor *sfd = [NEFScopedFileDescriptor openReadOnlyURL:url];
        CHECK(sfd != nil && sfd.fd >= 0, "scopedFD open failed");
        nef_metadata_t m2;
        CHECK(nef_parse_fd(sfd.fd, &m2) == 0, "scopedFD parse failed");
        int pidx = nef_select_for_preview(&m2);
        NSData *jpg = NEFExtractJPEGDataFromFD(sfd.fd, &m2, pidx);
        CHECK(jpg != nil && jpg.length > 1024, "scopedFD extract failed");
        /* Intentionally let ARC dealloc close sfd to test cancel-safety */
    }
    int fdsAfter = countOpenFDs();
    CHECK(fdsAfter == fdsBefore, "NEFScopedFileDescriptor leaked FD: %d -> %d", fdsBefore, fdsAfter);

    PASS("NAS/SMB Coalesced Header I/O + Low-Bandwidth Stream Selection + Scoped FD");
}

static void testThumbnailMicroBadgeRenderingAndSizeGuard(void) {
    /* Verify badge taxonomy */
    nef_metadata_t m;
    memset(&m, 0, sizeof(m));
    m.nef_compression = 14;
    CHECK(NEFBadgeKindForMetadata(&m, NO, [NSURL fileURLWithPath:@"/a/DSC_1.NEF"]) == NEFBadgeKindHEStar, "HE* badge");
    m.nef_compression = 13;
    CHECK(NEFBadgeKindForMetadata(&m, NO, [NSURL fileURLWithPath:@"/a/DSC_2.NEF"]) == NEFBadgeKindHE, "HE badge");
    CHECK(NEFBadgeKindForMetadata(&m, YES, [NSURL fileURLWithPath:@"/a/DSC_3.NEF"]) == NEFBadgeKindHLG, "HLG badge");
    CHECK(NEFBadgeKindForMetadata(&m, NO, [NSURL fileURLWithPath:@"/a/DSC_4.NEFX"]) == NEFBadgeKindNEFX, "NEFX badge");
    CHECK(NEFBadgeKindForMetadata(&m, NO, [NSURL fileURLWithPath:@"/a/DSC_5.NRW"]) == NEFBadgeKindNRW, "NRW badge");
    m.nef_compression = 3;
    CHECK(NEFBadgeKindForMetadata(&m, NO, [NSURL fileURLWithPath:@"/a/DSC_6.NEF"]) == NEFBadgeKindNEF, "NEF badge");

    /* 1. Tiny List View icon (64x43): badge MUST be suppressed (pixels 100% unchanged) */
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef tinyCtx = CGBitmapContextCreate(NULL, 64, 43, 8, 64 * 4, cs, kCGImageAlphaPremultipliedLast);
    CGContextSetRGBFillColor(tinyCtx, 0.4, 0.5, 0.6, 1.0);
    CGContextFillRect(tinyCtx, CGRectMake(0, 0, 64, 43));
    NSData *beforeTiny = [NSData dataWithBytes:CGBitmapContextGetData(tinyCtx) length:64 * 43 * 4];
    NEFDrawFormatBadgeInContext(tinyCtx, 64, 43, 64, 43, NEFBadgeKindHEStar);
    NSData *afterTiny = [NSData dataWithBytes:CGBitmapContextGetData(tinyCtx) length:64 * 43 * 4];
    CHECK([beforeTiny isEqualToData:afterTiny], "Micro-badge must be suppressed for tiny List icons!");
    CGContextRelease(tinyCtx);

    /* 2. Finder default 64pt@2x Icon View (128x86): badge MUST render cleanly! */
    CGContextRef defCtx = CGBitmapContextCreate(NULL, 128, 86, 8, 128 * 4, cs, kCGImageAlphaPremultipliedLast);
    CGContextSetRGBFillColor(defCtx, 0.72, 0.76, 0.80, 1.0);
    CGContextFillRect(defCtx, CGRectMake(0, 0, 128, 86));
    NSData *beforeDef = [NSData dataWithBytes:CGBitmapContextGetData(defCtx) length:128 * 86 * 4];
    NEFDrawFormatBadgeInContext(defCtx, 128, 86, 128, 86, NEFBadgeKindHEStar);
    const uint8_t *defPx = (const uint8_t *)CGBitmapContextGetData(defCtx);
    const uint8_t *defOrig = (const uint8_t *)beforeDef.bytes;
    int changedDef = 0;
    for (int y = 86 - 30; y < 86; y++) {
        for (int x = 128 - 55; x < 128; x++) {
            size_t off = ((size_t)y * 128 + (size_t)x) * 4;
            if (defPx[off] != defOrig[off] || defPx[off + 1] != defOrig[off + 1]) changedDef++;
        }
    }
    CHECK(changedDef > 150, "Expected micro-badge on Finder default 64pt@2x (128x86), got %d px", changedDef);
    CGContextRelease(defCtx);

    /* 3. Retina 512x341 thumbnail: badge renders cleanly in bottom-right without touching top-left */
    CGContextRef bigCtx = CGBitmapContextCreate(NULL, 512, 341, 8, 512 * 4, cs, kCGImageAlphaPremultipliedLast);
    CGContextSetRGBFillColor(bigCtx, 0.75, 0.78, 0.82, 1.0);
    CGContextFillRect(bigCtx, CGRectMake(0, 0, 512, 341));
    NSData *beforeBig = [NSData dataWithBytes:CGBitmapContextGetData(bigCtx) length:512 * 341 * 4];
    NEFDrawFormatBadgeInContext(bigCtx, 512, 341, 512, 341, NEFBadgeKindHEStar);
    const uint8_t *px = (const uint8_t *)CGBitmapContextGetData(bigCtx);
    const uint8_t *origPx = (const uint8_t *)beforeBig.bytes;

    /* Top-left row 0..30 must be completely untouched */
    CHECK(memcmp(px, origPx, 512 * 30 * 4) == 0, "Badge unexpectedly modified top area of thumbnail!");
    /* Bottom-right region must contain darkened anodized badge pixels */
    int changedBR = 0;
    for (int y = 341 - 60; y < 341; y++) {
        for (int x = 512 - 120; x < 512; x++) {
            size_t off = ((size_t)y * 512 + (size_t)x) * 4;
            if (px[off] != origPx[off] || px[off + 1] != origPx[off + 1] || px[off + 2] != origPx[off + 2]) {
                changedBR++;
            }
        }
    }
    CHECK(changedBR > 400, "Expected rendered micro-badge in bottom-right corner, got %d changed px", changedBR);
    CGContextRelease(bigCtx);
    CGColorSpaceRelease(cs);

    /* 4. Real EXPEED 7 Z8/Z9 HE* & HE detection via intoPIX TicoRAW header (when MakerNote 0x0093 is absent!) */
    for (int variant = 0; variant < 3; variant++) {
        /* 0 = HE* (5.0 bpp TicoRAW), 1 = HE (3.4 bpp TicoRAW), 2 = Lossless (no TicoRAW header) */
        NSData *jpg = makeTestJPEG(1200, 800, YES, 0);
        NSMutableData *f = [NSMutableData data];
        [f appendBytes:"II" length:2]; put16(f, 42, NO); put32(f, 8, NO);
        put16(f, 2, NO);
        putEntry(f, 0x0112, 3, 1, 1, NO);
        size_t subPos = f.length + 8; putEntry(f, 0x014A, 4, 2, 0, NO);
        put32(f, 0, NO);

        size_t subArr = f.length;
        patch32(f, subPos, (uint32_t)subArr, NO);
        put32(f, 0, NO); put32(f, 0, NO);

        /* SubIFD0: Preview JPEG */
        patch32(f, subArr, (uint32_t)f.length, NO);
        put16(f, 3, NO);
        putEntry(f, 0x00FE, 4, 1, 1, NO);
        size_t jpgOff = f.length + 8; putEntry(f, 0x0201, 4, 1, 0, NO);
        putEntry(f, 0x0202, 4, 1, (uint32_t)jpg.length, NO);
        put32(f, 0, NO);

        /* SubIFD1: Primary RAW (8280x5520, Compression=34713, NO MakerNote 0x0093!) */
        uint32_t rawBytes = (variant == 0) ? 28565504U : ((variant == 1) ? 19424880U : 52000000U);
        patch32(f, subArr + 4, (uint32_t)f.length, NO);
        put16(f, 6, NO);
        putEntry(f, 0x00FE, 4, 1, 0, NO);
        putEntry(f, 0x0100, 4, 1, 8280, NO);
        putEntry(f, 0x0101, 4, 1, 5520, NO);
        putEntry(f, 0x0103, 3, 1, 34713, NO);
        size_t rawOffPos = f.length + 8; putEntry(f, 0x0111, 4, 1, 0, NO);
        putEntry(f, 0x0117, 4, 1, rawBytes, NO);
        put32(f, 0, NO);

        patch32(f, jpgOff, (uint32_t)f.length, NO);
        [f appendData:jpg];
        while (f.length % 4) [f appendBytes:"" length:1];

        patch32(f, rawOffPos, (uint32_t)f.length, NO);
        if (variant == 0 || variant == 1) {
            uint8_t ticoHdr[64] = {
                0xFF, 0x10, 0xFF, 0x50, 0x00, 0x22,
                'C','O','N','T','A','C','T','_','I','N','T','O','P','I','X','_',
                0xEF, 0xC0, 0,0,0,0,0,0,0,0,0,0,0,0,0,0,
                0xFF, 0x12, 0x00, 0x27,
                (uint8_t)(rawBytes >> 24), (uint8_t)(rawBytes >> 16),
                (uint8_t)(rawBytes >> 8),  (uint8_t)(rawBytes)
            };
            [f appendBytes:ticoHdr length:sizeof(ticoHdr)];
        } else {
            uint8_t losslessHdr[64] = { 0x01, 0x02, 0x03, 0x04 };
            [f appendBytes:losslessHdr length:sizeof(losslessHdr)];
        }

        NSString *vp = [NSString stringWithFormat:@"/tmp/nef_tests/z8_expeed7_v%d.NEF", variant];
        [f writeToFile:vp atomically:YES];
        nef_metadata_t vm;
        CHECK(nef_parse_file(vp.UTF8String, &vm) == 0, "EXPEED 7 variant %d parse failed", variant);
        NEFBadgeKind bk = NEFBadgeKindForMetadata(&vm, NO, [NSURL fileURLWithPath:vp]);
        if (variant == 0) {
            CHECK(vm.nef_compression == 14 && bk == NEFBadgeKindHEStar,
                  "EXPEED 7 5.0bpp TicoRAW must detect HE* (14), got comp=%u badge=%ld", vm.nef_compression, (long)bk);
        } else if (variant == 1) {
            CHECK(vm.nef_compression == 13 && bk == NEFBadgeKindHE,
                  "EXPEED 7 3.4bpp TicoRAW must detect HE (13), got comp=%u badge=%ld", vm.nef_compression, (long)bk);
        } else {
            CHECK(vm.nef_compression == 0 && bk == NEFBadgeKindNEF,
                  "Non-TicoRAW 34713 must stay NEF (0), got comp=%u badge=%ld", vm.nef_compression, (long)bk);
        }
    }

    PASS("Restrained Obsidian Thumbnail Micro-Badge Rendering & EXPEED 7 TicoRAW HE/HE* Detection");
}

int main(void) {
    @autoreleasepool {
        printf("Running NEFQuickLook automated test suite...\n");
        testLandscapeZ8HEStar();
        testPortraitOrientationsAndInPlacePatch();
        testAdobeRGBAndCustomICC();
        testAspectFitAndAdversarialFiles();
        testBigTIFFAndStripJPEGAndOrientationlessAPP1();
        testHLG10BitHEIFEmbeddedPreview();
        testHLGHEIFIrotAndClapBoxes();
        testNXStudioEditedStreamAndNEFXPixelShift();
        testNASCoalescedIOAndLowBandwidthSelection();
        testThumbnailMicroBadgeRenderingAndSizeGuard();
        test500IterationZeroLeakAndZeroDiskResidue();

        printf("\nSummary: %d passed, %d failed\n", gTestsPassed, gTestsFailed);
        [[NSFileManager defaultManager] removeItemAtPath:@"/tmp/nef_tests" error:nil];
        return (gTestsFailed == 0) ? 0 : 1;
    }
}
