#ifndef NEF_JPEG_PATCH_H
#define NEF_JPEG_PATCH_H

#include "nef_parser.h"
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/**
 * Extract an embedded JPEG candidate from an open NEF file descriptor with ZERO
 * pixel decoding and ZERO re-encoding, while ensuring:
 *
 *  1. Master EXIF Orientation (meta->orientation, 1..8) is accurately reflected
 *     in the JPEG's APP1 EXIF header (either by splicing a canonical 36-byte
 *     APP1 segment right after SOI, or patching tag 0x0112 in-place if APP1
 *     already exists).
 *  2. Color profile accuracy: if the embedded JPEG lacks an APP2 ICC_PROFILE
 *     segment, splices either:
 *       - the NEF's own embedded TIFF tag 0x8773 ICC profile, OR
 *       - fallback_icc (e.g. macOS system AdobeRGB1998.icc) when
 *         meta->color_space == NEF_COLORSPACE_ADOBE_RGB.
 *
 * Allocates a single contiguous malloc() buffer in *out_buf (caller frees via free()).
 * Returns 0 on success, -1 on error.
 */
int nef_extract_patched_jpeg_fd(int fd,
                                const nef_metadata_t *meta,
                                int candidate_idx,
                                const uint8_t *fallback_adobe_icc,
                                size_t fallback_adobe_icc_len,
                                uint8_t **out_buf,
                                size_t *out_len);

int nef_extract_patched_jpeg_file(const char *path,
                                  const nef_metadata_t *meta,
                                  int candidate_idx,
                                  const uint8_t *fallback_adobe_icc,
                                  size_t fallback_adobe_icc_len,
                                  uint8_t **out_buf,
                                  size_t *out_len);

#ifdef __cplusplus
}
#endif

#endif /* NEF_JPEG_PATCH_H */
