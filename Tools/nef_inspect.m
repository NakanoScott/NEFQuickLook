/*
 * nef-inspect: Standalone diagnostic & latency benchmark CLI for Nikon NEF / HE* files.
 * Usage: nef-inspect [--extract-preview out.jpg] [--extract-thumb out.png] <file.NEF ...>
 */
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <mach/mach_time.h>
#import <stdio.h>

#import "NEFBridge.h"
#import "nef_parser.h"

static double now_ms(void) {
    static mach_timebase_info_data_t info;
    if (info.denom == 0) mach_timebase_info(&info);
    return ((double)mach_absolute_time() * (double)info.numer / (double)info.denom) / 1e6;
}

static BOOL writeCGImagePNG(CGImageRef img, NSString *path) {
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)url,
                                                                 (__bridge CFStringRef)UTTypePNG.identifier,
                                                                 1, NULL);
    if (!dest) return NO;
    CGImageDestinationAddImage(dest, img, NULL);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    return ok;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr,
                "Usage: nef-inspect [--extract-preview out.jpg] [--extract-thumb out.png] <file.NEF> [...]\n");
            return 1;
        }

        NSString *extractPreviewPath = nil;
        NSString *extractThumbPath = nil;
        NSMutableArray<NSString *> *files = [NSMutableArray array];

        for (int i = 1; i < argc; i++) {
            if (strcmp(argv[i], "--extract-preview") == 0 && i + 1 < argc) {
                extractPreviewPath = [NSString stringWithUTF8String:argv[++i]];
            } else if (strcmp(argv[i], "--extract-thumb") == 0 && i + 1 < argc) {
                extractThumbPath = [NSString stringWithUTF8String:argv[++i]];
            } else {
                [files addObject:[NSString stringWithUTF8String:argv[i]]];
            }
        }

        if (files.count == 0) {
            fprintf(stderr, "Error: no input files specified.\n");
            return 1;
        }

        double totalParse = 0, totalThumb = 0, totalPrev = 0;
        int okCount = 0;

        for (NSString *path in files) {
            NSURL *url = [NSURL fileURLWithPath:path];
            double t0 = now_ms();
            nef_metadata_t meta;
            int rc = nef_parse_file(url.fileSystemRepresentation, &meta);
            double tParse = now_ms() - t0;

            printf("============================================================\n");
            printf("File: %s\n", path.UTF8String);
            if (rc != 0) {
                printf("  [ERROR] Failed to parse as TIFF/NEF\n");
                continue;
            }

            const char *csName = "sRGB (default)";
            if (meta.color_space == NEF_COLORSPACE_ADOBE_RGB) csName = "Adobe RGB";
            else if (meta.color_space == NEF_COLORSPACE_EMBEDDED_ICC) csName = "Embedded ICC";

            printf("  Size:        %.2f MB (%llu bytes) | %s %s | %u I/O syscalls\n",
                   (double)meta.file_size / (1024.0 * 1024.0),
                   (unsigned long long)meta.file_size,
                   meta.is_big_endian ? "Big-Endian" : "Little-Endian",
                   meta.is_bigtiff ? "BigTIFF" : "TIFF",
                   meta.read_syscalls);
            printf("  Camera:      %s %s%s%s\n",
                   meta.make[0] ? meta.make : "(unknown)",
                   meta.model[0] ? meta.model : "(unknown)",
                   meta.is_nx_edited ? " [NX Edited]" : "",
                   meta.is_pixel_shift ? " [NEFX Pixel Shift]" : "");
            if (meta.software[0]) {
                printf("  Software:    %s\n", meta.software);
            }
            printf("  Compression: %s (MakerNote 0x0093=%u, TIFF=%u)\n",
                   nef_compression_name(meta.nef_compression, meta.raw_compression),
                   meta.nef_compression, meta.raw_compression);
            printf("  Orientation: %u | ColorSpace: %s\n", meta.orientation, csName);
            printf("  Candidates (%zu):\n", meta.candidate_count);
            for (size_t i = 0; i < meta.candidate_count; i++) {
                const nef_jpeg_candidate_t *c = &meta.candidates[i];
                uint32_t dw = 0, dh = 0;
                nef_candidate_display_dimensions(c, meta.orientation, &dw, &dh);
                printf("    [%zu] %ux%u (disp %ux%u) | %.1f KB | off=%llu | %s",
                       i, c->width, c->height, dw, dh, (double)c->length / 1024.0,
                       (unsigned long long)c->offset,
                       c->is_heif ? "HEIF" : "JPEG");
                if (c->is_heif) {
                    printf(" irot=%u(%u) clap=%u(%ux%u)",
                           c->has_heif_irot, c->heif_irot,
                           c->has_heif_clap, c->clap_width, c->clap_height);
                } else {
                    printf(" APP1=%u(ori=%u) APP2_ICC=%u",
                           c->has_exif_app1, c->jpeg_orientation, c->has_icc_app2);
                }
                printf("%s | %s\n",
                       c->is_edited_preview ? " [NX-EDIT]" : "",
                       nef_source_name(c->source));
            }

            double t1 = now_ms();
            CGSize thumbOriented = CGSizeZero;
            BOOL thumbIsHEIF = NO;
            NSData *thumbJPEG = NEFExtractPreviewData(url, NO, 512, &thumbOriented, &thumbIsHEIF, NULL);
            CGImageRef cgThumb = thumbJPEG ? NEFCreateDownsampledThumbnailForFormat(thumbJPEG, thumbIsHEIF, 512) : NULL;
            double tThumb = now_ms() - t1;

            double t2 = now_ms();
            CGSize prevOriented = CGSizeZero;
            BOOL prevIsHEIF = NO;
            NSData *prevJPEG = NEFExtractPreviewData(url, YES, 0, &prevOriented, &prevIsHEIF, NULL);
            double tPrev = now_ms() - t2;

            printf("  Timings:\n");
            printf("    Header parse:      %6.3f ms\n", tParse);
            printf("    Thumbnail (512px): %6.3f ms  -> %s",
                   tThumb, cgThumb ? "OK" : "FAIL");
            if (cgThumb) {
                printf(" (%zux%zu px from %.1f KB JPEG)\n",
                       CGImageGetWidth(cgThumb), CGImageGetHeight(cgThumb),
                       (double)thumbJPEG.length / 1024.0);
            } else {
                printf("\n");
            }
            printf("    Preview (full):    %6.3f ms  -> %s",
                   tPrev, prevJPEG ? "OK" : "FAIL");
            if (prevJPEG) {
                printf(" (%.0fx%.0f oriented, %.2f MB zero-reencode %s)\n",
                       prevOriented.width, prevOriented.height,
                       (double)prevJPEG.length / (1024.0 * 1024.0),
                       prevIsHEIF ? "HEIF" : "JPEG");
            } else {
                printf("\n");
            }

            if (extractPreviewPath && prevJPEG) {
                if ([prevJPEG writeToFile:extractPreviewPath atomically:YES]) {
                    printf("  Wrote preview JPEG -> %s\n", extractPreviewPath.UTF8String);
                }
            }
            if (extractThumbPath && cgThumb) {
                if (writeCGImagePNG(cgThumb, extractThumbPath)) {
                    printf("  Wrote thumbnail PNG -> %s\n", extractThumbPath.UTF8String);
                }
            }

            if (cgThumb) CGImageRelease(cgThumb);

            totalParse += tParse;
            totalThumb += tThumb;
            totalPrev += tPrev;
            okCount++;
        }

        if (okCount > 1) {
            printf("============================================================\n");
            printf("Average over %d files: parse=%.3f ms | thumb=%.3f ms | preview=%.3f ms\n",
                   okCount, totalParse / okCount, totalThumb / okCount, totalPrev / okCount);
        }
    }
    return 0;
}
