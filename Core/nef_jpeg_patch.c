#include "nef_jpeg_patch.h"

#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define APP1_EXIF_SEGMENT_SIZE 36
#define ICC_MAX_CHUNK_DATA     65519 /* 65535 - 2(len) - 12("ICC_PROFILE\0") - 2(seq,cnt) */

static ssize_t pread_all(int fd, void *buf, size_t len, uint64_t offset) {
    uint8_t *p = (uint8_t *)buf;
    size_t total = 0;
    while (total < len) {
        ssize_t n = pread(fd, p + total, len - total, (off_t)(offset + total));
        if (n < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (n == 0) break;
        total += (size_t)n;
    }
    return (ssize_t)total;
}

static void build_minimal_exif_app1(uint8_t out[APP1_EXIF_SEGMENT_SIZE], uint16_t orientation) {
    if (orientation < 1 || orientation > 8) orientation = 1;
    const uint8_t tmpl[APP1_EXIF_SEGMENT_SIZE] = {
        0xFF, 0xE1,             /* APP1 marker */
        0x00, 0x22,             /* Segment length = 34 */
        'E', 'x', 'i', 'f', 0x00, 0x00,
        'M', 'M',               /* Big-endian TIFF header */
        0x00, 0x2A,             /* TIFF magic 42 */
        0x00, 0x00, 0x00, 0x08, /* IFD0 offset = 8 */
        0x00, 0x01,             /* 1 IFD entry */
        0x01, 0x12,             /* Tag 0x0112 (Orientation) */
        0x00, 0x03,             /* Type SHORT (3) */
        0x00, 0x00, 0x00, 0x01, /* Count = 1 */
        0x00, 0x01, 0x00, 0x00, /* Value = orientation (patched below) */
        0x00, 0x00, 0x00, 0x00  /* Next IFD offset = 0 */
    };
    memcpy(out, tmpl, APP1_EXIF_SEGMENT_SIZE);
    out[29] = (uint8_t)orientation;
}

static size_t compute_icc_app2_size(size_t icc_len) {
    if (icc_len == 0) return 0;
    size_t chunks = (icc_len + ICC_MAX_CHUNK_DATA - 1) / ICC_MAX_CHUNK_DATA;
    if (chunks > 255) return 0;
    return icc_len + chunks * 18; /* Each chunk has 2(FF E2) + 2(len) + 12(sig) + 2(seq,tot) */
}

static size_t write_icc_app2_segments(uint8_t *dst, const uint8_t *icc, size_t icc_len) {
    if (!icc || icc_len == 0) return 0;
    size_t chunks = (icc_len + ICC_MAX_CHUNK_DATA - 1) / ICC_MAX_CHUNK_DATA;
    if (chunks > 255) return 0;

    size_t written = 0;
    size_t offset = 0;
    for (size_t i = 0; i < chunks; i++) {
        size_t chunk_len = icc_len - offset;
        if (chunk_len > ICC_MAX_CHUNK_DATA) chunk_len = ICC_MAX_CHUNK_DATA;
        uint16_t seg_len = (uint16_t)(2 + 12 + 2 + chunk_len);

        dst[written++] = 0xFF;
        dst[written++] = 0xE2;
        dst[written++] = (uint8_t)((seg_len >> 8) & 0xFF);
        dst[written++] = (uint8_t)(seg_len & 0xFF);
        memcpy(dst + written, "ICC_PROFILE\0", 12);
        written += 12;
        dst[written++] = (uint8_t)(i + 1);
        dst[written++] = (uint8_t)chunks;
        memcpy(dst + written, icc + offset, chunk_len);
        written += chunk_len;
        offset += chunk_len;
    }
    return written;
}

/*
 * Patch tag 0x0112 (Orientation) in-place inside an existing JPEG buffer's APP1 Exif segment.
 * Returns:
 *   1 if orientation was patched in-place (or already matched),
 *   0 if APP1 Exif exists but has no 0x0112 tag (returns APP1 start/end offsets if requested),
 *  -1 if no APP1 Exif segment was found.
 */
static int patch_existing_app1_orientation(uint8_t *jpeg, size_t jpeg_len, uint16_t orientation,
                                           size_t *out_app1_start, size_t *out_app1_end) {
    if (jpeg_len < 4 || jpeg[0] != 0xFF || jpeg[1] != 0xD8) return -1;
    size_t pos = 2;
    int guard = 64;

    while (pos + 4 <= jpeg_len && guard-- > 0) {
        if (jpeg[pos] != 0xFF) break;
        if (jpeg[pos + 1] == 0xFF) { pos++; continue; }
        uint8_t marker = jpeg[pos + 1];
        if (marker == 0xDA || marker == 0xD9) break;
        if (marker == 0x00 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD8)) {
            pos += 2;
            continue;
        }
        uint16_t seg_len = (uint16_t)(((uint16_t)jpeg[pos + 2] << 8) | jpeg[pos + 3]);
        if (seg_len < 2 || pos + 2 + seg_len > jpeg_len) break;

        if (marker == 0xE1 && seg_len >= 16 &&
            memcmp(jpeg + pos + 4, "Exif\0\0", 6) == 0) {
            if (out_app1_start) *out_app1_start = pos;
            if (out_app1_end) *out_app1_end = pos + 2 + seg_len;

            uint8_t *tiff = jpeg + pos + 10;
            size_t tlen = (size_t)seg_len - 8;
            if (tlen < 8) return 0;

            bool be;
            if (tiff[0] == 'I' && tiff[1] == 'I') be = false;
            else if (tiff[0] == 'M' && tiff[1] == 'M') be = true;
            else return 0;

            uint16_t magic = be ? (uint16_t)(((uint16_t)tiff[2] << 8) | tiff[3])
                                : (uint16_t)(((uint16_t)tiff[3] << 8) | tiff[2]);
            if (magic != 42) return 0;

            uint32_t ifd_off = be
                ? (((uint32_t)tiff[4] << 24) | ((uint32_t)tiff[5] << 16) |
                   ((uint32_t)tiff[6] << 8)  | tiff[7])
                : (((uint32_t)tiff[7] << 24) | ((uint32_t)tiff[6] << 16) |
                   ((uint32_t)tiff[5] << 8)  | tiff[4]);
            if ((size_t)ifd_off + 2 > tlen) return 0;

            uint16_t count = be ? (uint16_t)(((uint16_t)tiff[ifd_off] << 8) | tiff[ifd_off + 1])
                                : (uint16_t)(((uint16_t)tiff[ifd_off + 1] << 8) | tiff[ifd_off]);
            size_t epos = (size_t)ifd_off + 2;
            for (uint16_t i = 0; i < count; i++, epos += 12) {
                if (epos + 12 > tlen) break;
                uint16_t tag = be ? (uint16_t)(((uint16_t)tiff[epos] << 8) | tiff[epos + 1])
                                  : (uint16_t)(((uint16_t)tiff[epos + 1] << 8) | tiff[epos]);
                if (tag == 0x0112) {
                    uint16_t type = be ? (uint16_t)(((uint16_t)tiff[epos + 2] << 8) | tiff[epos + 3])
                                       : (uint16_t)(((uint16_t)tiff[epos + 3] << 8) | tiff[epos + 2]);
                    if (type == 3) {
                        if (be) {
                            tiff[epos + 8] = (uint8_t)((orientation >> 8) & 0xFF);
                            tiff[epos + 9] = (uint8_t)(orientation & 0xFF);
                        } else {
                            tiff[epos + 8] = (uint8_t)(orientation & 0xFF);
                            tiff[epos + 9] = (uint8_t)((orientation >> 8) & 0xFF);
                        }
                        return 1;
                    }
                    return 0;
                }
            }
            return 0;
        }
        pos += 2 + seg_len;
    }
    return -1;
}

int nef_extract_patched_jpeg_fd(int fd,
                                const nef_metadata_t *meta,
                                int candidate_idx,
                                const uint8_t *fallback_adobe_icc,
                                size_t fallback_adobe_icc_len,
                                uint8_t **out_buf,
                                size_t *out_len) {
    if (fd < 0 || !meta || !out_buf || !out_len) return -1;
    if (candidate_idx < 0 || (size_t)candidate_idx >= meta->candidate_count) return -1;

    *out_buf = NULL;
    *out_len = 0;

    const nef_jpeg_candidate_t *cand = &meta->candidates[candidate_idx];
    if (cand->length < 128 || cand->length > 128 * 1024 * 1024) return -1;

    /*
     * HLG 10-bit HEIF/HEIC embedded preview: return intact ISO BMFF container
     * via a single zero-decode pread() without splicing JPEG APP1/APP2 markers.
     */
    if (cand->is_heif) {
        uint8_t *buf = (uint8_t *)malloc((size_t)cand->length);
        if (!buf) return -1;
        if (pread_all(fd, buf, (size_t)cand->length, cand->offset) != (ssize_t)cand->length) {
            free(buf);
            return -1;
        }
        *out_buf = buf;
        *out_len = (size_t)cand->length;
        return 0;
    }

    /* Determine whether we need to splice an ICC profile */
    uint8_t *loaded_icc = NULL;
    const uint8_t *icc_ptr = NULL;
    size_t icc_len = 0;

    if (!cand->has_icc_app2) {
        if (meta->color_space == NEF_COLORSPACE_EMBEDDED_ICC &&
            meta->icc_length >= 128 && meta->icc_length <= 4 * 1024 * 1024 &&
            meta->icc_offset <= meta->file_size &&
            meta->icc_length <= meta->file_size - meta->icc_offset) {
            loaded_icc = (uint8_t *)malloc((size_t)meta->icc_length);
            if (loaded_icc) {
                if (pread_all(fd, loaded_icc, (size_t)meta->icc_length, meta->icc_offset) ==
                    (ssize_t)meta->icc_length) {
                    icc_ptr = loaded_icc;
                    icc_len = (size_t)meta->icc_length;
                } else {
                    free(loaded_icc);
                    loaded_icc = NULL;
                }
            }
        } else if (meta->color_space == NEF_COLORSPACE_ADOBE_RGB &&
                   fallback_adobe_icc && fallback_adobe_icc_len >= 128) {
            icc_ptr = fallback_adobe_icc;
            icc_len = fallback_adobe_icc_len;
        }
    }

    size_t icc_app2_bytes = compute_icc_app2_size(icc_len);
    uint16_t orientation = (meta->orientation >= 1 && meta->orientation <= 8) ? meta->orientation : 1;

    /*
     * Case A (Fastest & most common for Nikon NEF JpgFromRaw/PreviewImage):
     * Embedded JPEG has NO APP1 Exif segment -> splice minimal 36-byte APP1 (if orientation != 1)
     * and optional APP2 ICC directly after FF D8 in a single pread() call!
     */
    if (!cand->has_exif_app1) {
        size_t app1_bytes = (orientation != 1) ? APP1_EXIF_SEGMENT_SIZE : 0;
        size_t total_len = (size_t)cand->length + app1_bytes + icc_app2_bytes;
        uint8_t *buf = (uint8_t *)malloc(total_len);
        if (!buf) {
            free(loaded_icc);
            return -1;
        }

        buf[0] = 0xFF;
        buf[1] = 0xD8;
        size_t cursor = 2;

        if (app1_bytes > 0) {
            build_minimal_exif_app1(buf + cursor, orientation);
            cursor += app1_bytes;
        }
        if (icc_app2_bytes > 0) {
            cursor += write_icc_app2_segments(buf + cursor, icc_ptr, icc_len);
        }

        size_t body_len = (size_t)cand->length - 2;
        if (pread_all(fd, buf + cursor, body_len, cand->offset + 2) != (ssize_t)body_len) {
            free(buf);
            free(loaded_icc);
            return -1;
        }

        free(loaded_icc);
        *out_buf = buf;
        *out_len = total_len;
        return 0;
    }

    /*
     * Case B: Embedded JPEG already contains an APP1 Exif segment.
     * Read JPEG with space reserved for optional APP2 ICC right after SOI,
     * then patch tag 0x0112 in-place if needed.
     */
    size_t max_len = (size_t)cand->length + icc_app2_bytes + APP1_EXIF_SEGMENT_SIZE;
    uint8_t *buf = (uint8_t *)malloc(max_len);
    if (!buf) {
        free(loaded_icc);
        return -1;
    }

    buf[0] = 0xFF;
    buf[1] = 0xD8;
    size_t cursor = 2;
    if (icc_app2_bytes > 0) {
        cursor += write_icc_app2_segments(buf + cursor, icc_ptr, icc_len);
    }

    size_t body_len = (size_t)cand->length - 2;
    if (pread_all(fd, buf + cursor, body_len, cand->offset + 2) != (ssize_t)body_len) {
        free(buf);
        free(loaded_icc);
        return -1;
    }

    size_t final_len = cursor + body_len;

    if (cand->jpeg_orientation != orientation) {
        size_t app1_start = 0, app1_end = 0;
        int rc = patch_existing_app1_orientation(buf, final_len, orientation, &app1_start, &app1_end);
        if (rc == 0 && orientation != 1 && app1_end > app1_start && app1_end <= final_len) {
            /* Rare: APP1 exists without tag 0x0112 -> replace that APP1 with our minimal EXIF APP1 */
            size_t old_sz = app1_end - app1_start;
            size_t tail_len = final_len - app1_end;
            memmove(buf + app1_start + APP1_EXIF_SEGMENT_SIZE, buf + app1_end, tail_len);
            build_minimal_exif_app1(buf + app1_start, orientation);
            final_len = final_len - old_sz + APP1_EXIF_SEGMENT_SIZE;
        }
    }

    free(loaded_icc);
    *out_buf = buf;
    *out_len = final_len;
    return 0;
}

int nef_extract_patched_jpeg_file(const char *path,
                                  const nef_metadata_t *meta,
                                  int candidate_idx,
                                  const uint8_t *fallback_adobe_icc,
                                  size_t fallback_adobe_icc_len,
                                  uint8_t **out_buf,
                                  size_t *out_len) {
    if (!path) return -1;
    int fd = open(path, O_RDONLY);
    if (fd < 0) return -1;
    int rc = nef_extract_patched_jpeg_fd(fd, meta, candidate_idx,
                                         fallback_adobe_icc, fallback_adobe_icc_len,
                                         out_buf, out_len);
    close(fd);
    return rc;
}
