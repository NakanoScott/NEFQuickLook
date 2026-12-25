#ifndef NEF_PARSER_H
#define NEF_PARSER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define NEF_MAX_CANDIDATES 16

typedef enum {
    NEF_SOURCE_UNKNOWN = 0,
    NEF_SOURCE_IFD0 = 1,
    NEF_SOURCE_IFD_CHAIN = 2,
    NEF_SOURCE_SUBIFD = 3,
    NEF_SOURCE_MAKERNOTE_PREVIEW = 4,
    NEF_SOURCE_STRIP_JPEG = 5
} nef_candidate_source_t;

typedef enum {
    NEF_COLORSPACE_UNKNOWN = 0,
    NEF_COLORSPACE_SRGB = 1,
    NEF_COLORSPACE_ADOBE_RGB = 2,
    NEF_COLORSPACE_EMBEDDED_ICC = 3
} nef_colorspace_t;

typedef struct {
    uint64_t offset;
    uint64_t length;
    uint32_t width;              /* Raw pixel width (JPEG SOF or HEIF ispe, before orientation/irot) */
    uint32_t height;             /* Raw pixel height (JPEG SOF or HEIF ispe, before orientation/irot) */
    uint32_t clap_width;         /* HEIF clean aperture (clap) cropped width if has_heif_clap == 1 */
    uint32_t clap_height;        /* HEIF clean aperture (clap) cropped height if has_heif_clap == 1 */
    uint8_t  has_exif_app1;      /* 1 if embedded JPEG already contains an APP1 Exif segment */
    uint8_t  has_icc_app2;       /* 1 if embedded JPEG already contains an APP2 ICC_PROFILE segment */
    uint8_t  jpeg_orientation;   /* Orientation inside JPEG APP1 if present, else 0 */
    uint8_t  source;             /* nef_candidate_source_t */
    uint8_t  is_heif;            /* 1 if embedded preview is ISO BMFF HEIF/HEIC (Nikon HLG 10-bit) */
    uint8_t  has_heif_irot;      /* 1 if HEIF primary item explicitly defines an irot box */
    uint8_t  heif_irot;          /* HEIF irot angle (0=0, 1=90 CCW, 2=180, 3=270 CCW / 90 CW) */
    uint8_t  has_heif_clap;      /* 1 if HEIF primary item defines a valid clap box */
    uint8_t  is_edited_preview;  /* 1 if stream is an NX Studio / Capture NX updated preview */
    uint8_t  order_index;        /* Discovery sequence index (0..NEF_MAX_CANDIDATES-1) */
} nef_jpeg_candidate_t;

typedef struct {
    uint64_t file_size;
    uint64_t raw_offset;         /* Primary RAW sensor data offset (NewSubfileType == 0), 0 if unknown */
    uint64_t raw_byte_count;     /* Primary RAW sensor data byte count (0x0117), 0 if unknown */
    uint16_t orientation;        /* Master TIFF IFD0 orientation (1..8), defaults to 1 */
    uint16_t nef_compression;    /* Nikon MakerNote tag 0x0093 (13=HE, 14=HE*, 3=Lossless, etc.) */
    uint16_t raw_compression;    /* Primary RAW SubIFD TIFF Compression tag (e.g. 34713, 34892) */
    uint32_t raw_width;          /* Primary RAW sensor width if detected */
    uint32_t raw_height;         /* Primary RAW sensor height if detected */
    nef_colorspace_t color_space;
    uint64_t icc_offset;         /* Embedded TIFF tag 0x8773 ICC profile offset, if present */
    uint64_t icc_length;         /* Embedded TIFF tag 0x8773 ICC profile byte length */
    uint32_t read_syscalls;      /* Telemetry: number of pread() syscalls used during header parse */
    uint8_t  is_big_endian;
    uint8_t  is_bigtiff;
    uint8_t  is_nx_edited;       /* 1 if Software tag indicates NX Studio / Capture NX processing */
    uint8_t  is_pixel_shift;     /* 1 if Nikon Pixel Shift merged RAW (.NEFX / merged BigTIFF) */
    char     make[64];
    char     model[64];
    char     software[64];
    size_t   candidate_count;
    nef_jpeg_candidate_t candidates[NEF_MAX_CANDIDATES];
} nef_metadata_t;

/**
 * Parse a Nikon NEF / NRW / NEFX (or TIFF-based RAW) file using coalesced pread() I/O.
 * Performs a single 64 KB header prefetch (plus a bounded 16 KB sliding window) so
 * NAS / SMB / card-reader parses complete in ~1-2 syscalls without reading RAW pixel payloads.
 *
 * Returns 0 on success (even if candidate_count == 0), or -1 on invalid/unreadable file.
 */
int nef_parse_fd(int fd, nef_metadata_t *out_meta);
int nef_parse_file(const char *path, nef_metadata_t *out_meta);

/**
 * Returns true if fd resides on a remote/network filesystem (SMB, NFS, AFP, WebDAV, etc.)
 * via fstatfs() (MNT_LOCAL == 0).
 */
bool nef_is_remote_volume_fd(int fd);

/**
 * Select the fastest embedded preview candidate suitable for a Finder thumbnail
 * of target_max_px (already multiplied by backing scale factor).
 *
 * When prefer_low_bandwidth is true (e.g. NAS / SMB remote volume), prefers medium
 * preview streams (>= 800 px, <= 1.5 MB such as Nikon's ~200 KB 1632x1088 PreviewImage)
 * over multi-megabyte full-resolution JpgFromRaw streams even for large Gallery icons.
 *
 * When meta->is_nx_edited is set and edited preview candidates exist, prioritizes
 * edited previews over stale pre-edit streams.
 */
int nef_select_for_thumbnail_ex(const nef_metadata_t *meta,
                                uint32_t target_max_px,
                                bool prefer_low_bandwidth);

int nef_select_for_thumbnail(const nef_metadata_t *meta, uint32_t target_max_px);

/**
 * Select the highest-resolution embedded preview candidate for Spacebar large preview.
 * Prioritizes NX Studio edited streams when present; otherwise chooses the largest
 * pixel area (width * height), breaking ties by latest stream / byte length.
 *
 * Returns index into meta->candidates, or -1 if no candidates exist.
 */
int nef_select_for_preview(const nef_metadata_t *meta);

/**
 * Compute display (oriented) dimensions taking EXIF orientation (1..8) into account.
 * Orientations 5, 6, 7, 8 swap width and height.
 */
void nef_oriented_dimensions(uint32_t raw_w, uint32_t raw_h, uint16_t orientation,
                             uint32_t *out_w, uint32_t *out_h);

/**
 * Compute accurate display dimensions for a specific candidate:
 *  - For JPEG: applies master TIFF EXIF orientation (1..8) since nef_jpeg_patch guarantees
 *    the extracted JPEG APP1 orientation matches meta->orientation.
 *  - For HLG HEIF/HEIC: applies HEIF clean aperture (clap) if present, then HEIF irot
 *    (angle 1 or 3 swaps dimensions). Never double-rotates by blindly re-applying outer
 *    TIFF orientation when the HEIF container already carries its own irot/portrait layout.
 */
void nef_candidate_display_dimensions(const nef_jpeg_candidate_t *cand,
                                      uint16_t tiff_orientation,
                                      uint32_t *out_w, uint32_t *out_h);

/**
 * Human-readable description of Nikon MakerNote 0x0093 NEFCompression code.
 */
const char *nef_compression_name(uint16_t nef_compression, uint16_t raw_compression);

/**
 * Human-readable description of candidate source.
 */
const char *nef_source_name(uint8_t source);

#ifdef __cplusplus
}
#endif

#endif /* NEF_PARSER_H */
