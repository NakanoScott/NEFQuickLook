#include "nef_parser.h"

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/param.h>
#include <sys/stat.h>
#include <unistd.h>

/* TIFF Tag IDs */
#define TAG_NEW_SUBFILE_TYPE    0x00FE
#define TAG_IMAGE_WIDTH         0x0100
#define TAG_IMAGE_LENGTH        0x0101
#define TAG_COMPRESSION         0x0103
#define TAG_MAKE                0x010F
#define TAG_MODEL               0x0110
#define TAG_STRIP_OFFSETS       0x0111
#define TAG_ORIENTATION         0x0112
#define TAG_STRIP_BYTE_COUNTS   0x0117
#define TAG_SOFTWARE            0x0131
#define TAG_SUB_IFDS            0x014A
#define TAG_JPEG_INTERCHANGE    0x0201
#define TAG_JPEG_LENGTH         0x0202
#define TAG_EXIF_IFD            0x8769
#define TAG_ICC_PROFILE         0x8773
#define TAG_MAKER_NOTE          0x927C
#define TAG_COLOR_SPACE         0xA001
#define TAG_INTEROP_IFD         0xA005
#define TAG_INTEROP_INDEX       0x0001

/* Nikon MakerNote Tag IDs */
#define NIKON_TAG_PREVIEW_IFD   0x0011
#define NIKON_TAG_COLOR_SPACE   0x001E
#define NIKON_TAG_NEF_COMP      0x0093

/* TIFF Field Types */
#define TIFF_BYTE      1
#define TIFF_ASCII     2
#define TIFF_SHORT     3
#define TIFF_LONG      4
#define TIFF_RATIONAL  5
#define TIFF_SBYTE     6
#define TIFF_UNDEFINED 7
#define TIFF_SSHORT    8
#define TIFF_SLONG     9
#define TIFF_SRATIONAL 10
#define TIFF_FLOAT     11
#define TIFF_DOUBLE    12
#define TIFF_IFD       13
#define TIFF_LONG8     16
#define TIFF_SLONG8    17
#define TIFF_IFD8      18

#define MAX_VISITED_IFDS 64
#define MAX_SUBIFD_DEPTH 4

/* Coalesced I/O windows: 64 KB header prefetch + 16 KB sliding window for high-latency NAS/SMB */
#define NEF_PREFETCH_SIZE 65536
#define NEF_WINDOW_SIZE   16384

typedef struct {
    int fd;
    uint64_t file_size;
    nef_metadata_t *meta;
    uint64_t visited[MAX_VISITED_IFDS];
    size_t visited_count;

    uint8_t *prefetch_buf;
    size_t   prefetch_len;
    uint8_t *win_buf;
    uint64_t win_offset;
    size_t   win_len;
} parser_ctx_t;

static ssize_t pread_exact(int fd, void *buf, size_t len, uint64_t offset) {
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

static inline bool safe_add_u64(uint64_t a, uint64_t b, uint64_t *out) {
    if (a > UINT64_MAX - b) return false;
    *out = a + b;
    return true;
}

/*
 * Coalesced read: satisfies header reads from the 64 KB prefetch buffer or 16 KB
 * sliding window, reducing NAS/SMB round trips from ~25 small syscalls to ~1-2.
 */
static bool read_at(parser_ctx_t *ctx, uint64_t offset, void *buf, size_t len) {
    if (len == 0) return true;
    if (offset > ctx->file_size || len > ctx->file_size - offset) {
        return false;
    }

    /* Fast path 1: inside 64 KB initial header prefetch */
    if (ctx->prefetch_buf && offset < ctx->prefetch_len && len <= ctx->prefetch_len - offset) {
        memcpy(buf, ctx->prefetch_buf + offset, len);
        return true;
    }

    /* Fast path 2: inside 16 KB sliding window */
    if (ctx->win_buf && ctx->win_len > 0 && offset >= ctx->win_offset) {
        uint64_t rel = offset - ctx->win_offset;
        if (rel < ctx->win_len && len <= ctx->win_len - rel) {
            memcpy(buf, ctx->win_buf + rel, len);
            return true;
        }
    }

    /* Refill 16 KB sliding window for small/medium out-of-header reads */
    if (ctx->win_buf && len <= NEF_WINDOW_SIZE) {
        uint64_t avail = ctx->file_size - offset;
        size_t to_fetch = (avail < NEF_WINDOW_SIZE) ? (size_t)avail : NEF_WINDOW_SIZE;
        ssize_t got = pread_exact(ctx->fd, ctx->win_buf, to_fetch, offset);
        ctx->meta->read_syscalls++;
        if (got < (ssize_t)len) {
            ctx->win_len = 0;
            return false;
        }
        ctx->win_offset = offset;
        ctx->win_len = (size_t)got;
        memcpy(buf, ctx->win_buf, len);
        return true;
    }

    /* Direct read for large requests (> 16 KB) */
    ctx->meta->read_syscalls++;
    return pread_exact(ctx->fd, buf, len, offset) == (ssize_t)len;
}

static inline uint16_t rd16(const uint8_t *p, bool be) {
    return be ? (uint16_t)(((uint16_t)p[0] << 8) | p[1])
              : (uint16_t)(((uint16_t)p[1] << 8) | p[0]);
}

static inline uint32_t rd32(const uint8_t *p, bool be) {
    return be ? (((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
                 ((uint32_t)p[2] << 8)  | (uint32_t)p[3])
              : (((uint32_t)p[3] << 24) | ((uint32_t)p[2] << 16) |
                 ((uint32_t)p[1] << 8)  | (uint32_t)p[0]);
}

static inline uint64_t rd64(const uint8_t *p, bool be) {
    if (be) {
        return ((uint64_t)rd32(p, true) << 32) | rd32(p + 4, true);
    }
    return ((uint64_t)rd32(p + 4, false) << 32) | rd32(p, false);
}

static bool contains_ci(const char *haystack, const char *needle) {
    if (!haystack || !needle || !needle[0]) return false;
    size_t nlen = strlen(needle);
    for (const char *p = haystack; *p; p++) {
        size_t i = 0;
        while (i < nlen && p[i] &&
               tolower((unsigned char)p[i]) == tolower((unsigned char)needle[i])) {
            i++;
        }
        if (i == nlen) return true;
    }
    return false;
}

static size_t tiff_type_size(uint16_t type) {
    switch (type) {
        case TIFF_BYTE:
        case TIFF_ASCII:
        case TIFF_SBYTE:
        case TIFF_UNDEFINED: return 1;
        case TIFF_SHORT:
        case TIFF_SSHORT:    return 2;
        case TIFF_LONG:
        case TIFF_SLONG:
        case TIFF_FLOAT:
        case TIFF_IFD:       return 4;
        case TIFF_RATIONAL:
        case TIFF_SRATIONAL:
        case TIFF_DOUBLE:
        case TIFF_LONG8:
        case TIFF_SLONG8:
        case TIFF_IFD8:      return 8;
        default:             return 0;
    }
}

static bool mark_visited(parser_ctx_t *ctx, uint64_t offset) {
    for (size_t i = 0; i < ctx->visited_count; i++) {
        if (ctx->visited[i] == offset) return false;
    }
    if (ctx->visited_count >= MAX_VISITED_IFDS) return false;
    ctx->visited[ctx->visited_count++] = offset;
    return true;
}

typedef struct {
    uint16_t tag;
    uint16_t type;
    uint64_t count;
    uint8_t  inline_bytes[8];
    uint64_t value_offset; /* file offset if out-of-line */
    bool     is_inline;
} tiff_entry_t;

static bool entry_read_u64_at(parser_ctx_t *ctx, const tiff_entry_t *e,
                              bool be, uint64_t index, uint64_t *out) {
    if (index >= e->count) return false;
    size_t sz = tiff_type_size(e->type);
    if (sz == 0) return false;

    uint8_t tmp[8];
    const uint8_t *src = NULL;
    if (e->is_inline) {
        if (index * sz + sz > 8) return false;
        src = e->inline_bytes + index * sz;
    } else {
        if (index > UINT64_MAX / sz) return false;
        uint64_t pos = 0;
        if (!safe_add_u64(e->value_offset, index * sz, &pos)) return false;
        if (!read_at(ctx, pos, tmp, sz)) return false;
        src = tmp;
    }

    switch (e->type) {
        case TIFF_BYTE:
        case TIFF_UNDEFINED: *out = src[0]; return true;
        case TIFF_SHORT:     *out = rd16(src, be); return true;
        case TIFF_LONG:
        case TIFF_IFD:       *out = rd32(src, be); return true;
        case TIFF_LONG8:
        case TIFF_IFD8:      *out = rd64(src, be); return true;
        default:             return false;
    }
}

static void entry_read_string(parser_ctx_t *ctx, const tiff_entry_t *e,
                              char *dst, size_t dst_cap) {
    if (dst_cap == 0) return;
    dst[0] = '\0';
    if (e->type != TIFF_ASCII && e->type != TIFF_UNDEFINED) return;
    size_t n = (size_t)(e->count < dst_cap - 1 ? e->count : dst_cap - 1);
    if (n == 0) return;

    if (e->is_inline) {
        if (n > 8) n = 8;
        memcpy(dst, e->inline_bytes, n);
    } else {
        if (!read_at(ctx, e->value_offset, dst, n)) {
            dst[0] = '\0';
            return;
        }
    }
    dst[n] = '\0';
    while (n > 0 && (dst[n - 1] == '\0' || dst[n - 1] == ' ' || dst[n - 1] == '\r' || dst[n - 1] == '\n')) {
        dst[--n] = '\0';
    }
}

/* Parse orientation inside an EXIF APP1 payload (starting at "Exif\0\0") */
static uint8_t parse_app1_orientation(const uint8_t *payload, size_t len) {
    if (len < 14) return 0;
    if (memcmp(payload, "Exif\0\0", 6) != 0) return 0;
    const uint8_t *tiff = payload + 6;
    size_t tlen = len - 6;
    if (tlen < 8) return 0;

    bool be;
    if (tiff[0] == 'I' && tiff[1] == 'I') be = false;
    else if (tiff[0] == 'M' && tiff[1] == 'M') be = true;
    else return 0;

    if (rd16(tiff + 2, be) != 42) return 0;
    uint32_t ifd_off = rd32(tiff + 4, be);
    if ((size_t)ifd_off + 2 > tlen) return 0;

    uint16_t count = rd16(tiff + ifd_off, be);
    size_t pos = (size_t)ifd_off + 2;
    for (uint16_t i = 0; i < count; i++, pos += 12) {
        if (pos + 12 > tlen) break;
        uint16_t tag = rd16(tiff + pos, be);
        if (tag == TAG_ORIENTATION) {
            uint16_t type = rd16(tiff + pos + 2, be);
            uint32_t cnt  = rd32(tiff + pos + 4, be);
            if (type == TIFF_SHORT && cnt >= 1) {
                uint16_t val = rd16(tiff + pos + 8, be);
                if (val >= 1 && val <= 8) return (uint8_t)val;
            }
            return 0;
        }
    }
    return 0;
}

/* ============================================================================
 * ISO BMFF HEIF/HEIC Parser (Nikon HLG 10-bit: pitm + ipco + ipma + ispe/irot/clap)
 * ============================================================================ */

static bool is_heif_brand(const uint8_t b[4]) {
    return (memcmp(b, "heic", 4) == 0 || memcmp(b, "heix", 4) == 0 ||
            memcmp(b, "mif1", 4) == 0 || memcmp(b, "msf1", 4) == 0 ||
            memcmp(b, "hevc", 4) == 0 || memcmp(b, "hevx", 4) == 0 ||
            memcmp(b, "avif", 4) == 0);
}

#define HEIF_MAX_PROPS 64
#define HEIF_MAX_ITEMS 32

typedef enum {
    HEIF_PROP_OTHER = 0,
    HEIF_PROP_ISPE  = 1,
    HEIF_PROP_IROT  = 2,
    HEIF_PROP_CLAP  = 3
} heif_prop_kind_t;

typedef struct {
    uint8_t  kind;
    uint32_t w;
    uint32_t h;
    uint8_t  irot_angle;
} heif_prop_t;

typedef struct {
    uint32_t item_id;
    uint32_t ispe_w;
    uint32_t ispe_h;
    uint32_t clap_w;
    uint32_t clap_h;
    uint8_t  has_irot;
    uint8_t  irot_angle;
    uint8_t  has_clap;
} heif_item_props_t;

typedef struct {
    bool     has_pitm;
    uint32_t primary_item_id;

    size_t      prop_count; /* 1-based in ipma: props[idx - 1] */
    heif_prop_t props[HEIF_MAX_PROPS];

    size_t            item_count;
    heif_item_props_t items[HEIF_MAX_ITEMS];

    /* Direct fallback if ipma is missing/truncated */
    uint32_t fallback_w;
    uint32_t fallback_h;
    uint32_t fallback_clap_w;
    uint32_t fallback_clap_h;
    uint8_t  fallback_has_clap;
    uint8_t  fallback_has_irot;
    uint8_t  fallback_irot;
} heif_meta_state_t;

static void parse_heif_ipco(const uint8_t *buf, size_t start, size_t end, heif_meta_state_t *st) {
    size_t pos = start;
    int guard = HEIF_MAX_PROPS;
    while (pos + 8 <= end && guard-- > 0) {
        uint64_t box_sz = rd32(buf + pos, true);
        const uint8_t *type = buf + pos + 4;
        size_t hdr_sz = 8;
        if (box_sz == 1) {
            if (pos + 16 > end) break;
            box_sz = rd64(buf + pos + 8, true);
            hdr_sz = 16;
        } else if (box_sz == 0) {
            box_sz = (uint64_t)(end - pos);
        }
        if (box_sz < hdr_sz || box_sz > (uint64_t)(end - pos)) break;

        size_t body = pos + hdr_sz;
        size_t box_end = pos + (size_t)box_sz;

        heif_prop_t prop;
        memset(&prop, 0, sizeof(prop));

        if (memcmp(type, "ispe", 4) == 0 && body + 12 <= box_end) {
            /* FullBox: 4-byte version/flags + uint32 width + uint32 height */
            uint32_t w = rd32(buf + body + 4, true);
            uint32_t h = rd32(buf + body + 8, true);
            if (w > 0 && h > 0) {
                prop.kind = HEIF_PROP_ISPE;
                prop.w = w;
                prop.h = h;
                if ((uint64_t)w * (uint64_t)h > (uint64_t)st->fallback_w * (uint64_t)st->fallback_h) {
                    st->fallback_w = w;
                    st->fallback_h = h;
                }
            }
        } else if (memcmp(type, "irot", 4) == 0 && body + 1 <= box_end) {
            /* ISO/IEC 23008-12: irot is a plain Box (NOT FullBox), 1 byte: 6 reserved + 2 angle */
            uint8_t angle = (uint8_t)(buf[body] & 0x03);
            prop.kind = HEIF_PROP_IROT;
            prop.irot_angle = angle;
            if (!st->fallback_has_irot) {
                st->fallback_has_irot = 1;
                st->fallback_irot = angle;
            }
        } else if (memcmp(type, "clap", 4) == 0 && body + 32 <= box_end) {
            /* ISO/IEC 14496-12: clap is a plain Box (NOT FullBox), 32 bytes: wN, wD, hN, hD, ... */
            uint32_t wN = rd32(buf + body + 0, true);
            uint32_t wD = rd32(buf + body + 4, true);
            uint32_t hN = rd32(buf + body + 8, true);
            uint32_t hD = rd32(buf + body + 12, true);
            if (wD > 0 && hD > 0) {
                uint32_t cw = (uint32_t)(((uint64_t)wN + (uint64_t)(wD / 2)) / (uint64_t)wD);
                uint32_t ch = (uint32_t)(((uint64_t)hN + (uint64_t)(hD / 2)) / (uint64_t)hD);
                if (cw > 0 && ch > 0) {
                    prop.kind = HEIF_PROP_CLAP;
                    prop.w = cw;
                    prop.h = ch;
                    if (!st->fallback_has_clap) {
                        st->fallback_has_clap = 1;
                        st->fallback_clap_w = cw;
                        st->fallback_clap_h = ch;
                    }
                }
            }
        }

        if (st->prop_count < HEIF_MAX_PROPS) {
            st->props[st->prop_count++] = prop;
        }
        pos = box_end;
    }
}

static void parse_heif_ipma(const uint8_t *buf, size_t body, size_t box_end, heif_meta_state_t *st) {
    if (body + 8 > box_end) return;
    uint8_t version = buf[body];
    uint32_t flags = ((uint32_t)buf[body + 1] << 16) | ((uint32_t)buf[body + 2] << 8) | buf[body + 3];
    uint32_t entry_count = rd32(buf + body + 4, true);
    if (entry_count > 128) entry_count = 128;

    size_t pos = body + 8;
    for (uint32_t i = 0; i < entry_count; i++) {
        uint32_t item_id = 0;
        if (version < 1) {
            if (pos + 2 > box_end) break;
            item_id = rd16(buf + pos, true);
            pos += 2;
        } else {
            if (pos + 4 > box_end) break;
            item_id = rd32(buf + pos, true);
            pos += 4;
        }
        if (pos + 1 > box_end) break;
        uint8_t assoc_count = buf[pos++];

        heif_item_props_t *slot = NULL;
        for (size_t k = 0; k < st->item_count; k++) {
            if (st->items[k].item_id == item_id) {
                slot = &st->items[k];
                break;
            }
        }
        if (!slot && st->item_count < HEIF_MAX_ITEMS) {
            slot = &st->items[st->item_count++];
            memset(slot, 0, sizeof(*slot));
            slot->item_id = item_id;
        }

        for (uint8_t a = 0; a < assoc_count; a++) {
            uint16_t prop_idx = 0;
            if (flags & 1) {
                if (pos + 2 > box_end) return;
                prop_idx = (uint16_t)(rd16(buf + pos, true) & 0x7FFF);
                pos += 2;
            } else {
                if (pos + 1 > box_end) return;
                prop_idx = (uint16_t)(buf[pos++] & 0x7F);
            }
            if (slot && prop_idx >= 1 && (size_t)prop_idx <= st->prop_count) {
                const heif_prop_t *p = &st->props[prop_idx - 1];
                if (p->kind == HEIF_PROP_ISPE) {
                    slot->ispe_w = p->w;
                    slot->ispe_h = p->h;
                } else if (p->kind == HEIF_PROP_IROT) {
                    slot->has_irot = 1;
                    slot->irot_angle = p->irot_angle;
                } else if (p->kind == HEIF_PROP_CLAP) {
                    slot->has_clap = 1;
                    slot->clap_w = p->w;
                    slot->clap_h = p->h;
                }
            }
        }
    }
}

static void scan_heif_boxes(const uint8_t *buf, size_t start, size_t end, int depth,
                            heif_meta_state_t *st) {
    if (depth > 6 || start + 8 > end) return;
    size_t pos = start;
    int guard = 64;
    while (pos + 8 <= end && guard-- > 0) {
        uint64_t box_sz = rd32(buf + pos, true);
        const uint8_t *type = buf + pos + 4;
        size_t hdr_sz = 8;
        if (box_sz == 1) {
            if (pos + 16 > end) break;
            box_sz = rd64(buf + pos + 8, true);
            hdr_sz = 16;
        } else if (box_sz == 0) {
            box_sz = (uint64_t)(end - pos);
        }
        if (box_sz < hdr_sz || box_sz > (uint64_t)(end - pos)) break;

        size_t body = pos + hdr_sz;
        size_t box_end = pos + (size_t)box_sz;

        if (memcmp(type, "meta", 4) == 0 && body + 4 < box_end) {
            scan_heif_boxes(buf, body + 4, box_end, depth + 1, st);
        } else if (memcmp(type, "pitm", 4) == 0 && body + 6 <= box_end) {
            uint8_t ver = buf[body];
            if (ver == 0 && body + 6 <= box_end) {
                st->has_pitm = true;
                st->primary_item_id = rd16(buf + body + 4, true);
            } else if (ver >= 1 && body + 8 <= box_end) {
                st->has_pitm = true;
                st->primary_item_id = rd32(buf + body + 4, true);
            }
        } else if (memcmp(type, "iprp", 4) == 0) {
            scan_heif_boxes(buf, body, box_end, depth + 1, st);
        } else if (memcmp(type, "ipco", 4) == 0) {
            parse_heif_ipco(buf, body, box_end, st);
        } else if (memcmp(type, "ipma", 4) == 0) {
            parse_heif_ipma(buf, body, box_end, st);
        }

        pos = box_end;
    }
}

/* Probe embedded Nikon HLG 10-bit HEIF/HEIC preview (ispe + pitm + ipma + irot + clap) */
static bool probe_heif_candidate(parser_ctx_t *ctx, nef_jpeg_candidate_t *cand,
                                 const uint8_t *head, size_t head_len) {
    if (head_len < 16 || memcmp(head + 4, "ftyp", 4) != 0) return false;
    uint32_t ftyp_sz = rd32(head, true);
    if (ftyp_sz < 16 || ftyp_sz > head_len) return false;

    bool brand_ok = is_heif_brand(head + 8);
    if (!brand_ok) {
        for (size_t off = 16; off + 4 <= ftyp_sz; off += 4) {
            if (is_heif_brand(head + off)) {
                brand_ok = true;
                break;
            }
        }
    }
    if (!brand_ok) return false;

    heif_meta_state_t st;
    memset(&st, 0, sizeof(st));
    scan_heif_boxes(head, 0, head_len, 0, &st);

    /* If meta/iprp/ipma extends beyond 4 KB (common when Exif/thumbnail items precede iprp), read 32 KB */
    if ((st.fallback_w == 0 || st.fallback_h == 0 || st.item_count == 0) && cand->length > head_len) {
        uint8_t *ext_buf = (uint8_t *)malloc(32768);
        if (ext_buf) {
            size_t to_read = (size_t)(cand->length < 32768 ? cand->length : 32768);
            if (read_at(ctx, cand->offset, ext_buf, to_read)) {
                memset(&st, 0, sizeof(st));
                scan_heif_boxes(ext_buf, 0, to_read, 0, &st);
            }
            free(ext_buf);
        }
    }

    /* Select primary item properties via pitm + ipma, else largest ispe item, else fallback */
    const heif_item_props_t *chosen = NULL;
    if (st.has_pitm) {
        for (size_t i = 0; i < st.item_count; i++) {
            if (st.items[i].item_id == st.primary_item_id &&
                st.items[i].ispe_w > 0 && st.items[i].ispe_h > 0) {
                chosen = &st.items[i];
                break;
            }
        }
    }
    if (!chosen && st.item_count > 0) {
        uint64_t best_area = 0;
        for (size_t i = 0; i < st.item_count; i++) {
            uint64_t a = (uint64_t)st.items[i].ispe_w * (uint64_t)st.items[i].ispe_h;
            if (a > best_area) {
                best_area = a;
                chosen = &st.items[i];
            }
        }
    }

    uint32_t final_w = 0, final_h = 0;
    uint32_t clap_w = 0, clap_h = 0;
    uint8_t has_clap = 0, has_irot = 0, irot_angle = 0;

    if (chosen && chosen->ispe_w > 0 && chosen->ispe_h > 0) {
        final_w = chosen->ispe_w;
        final_h = chosen->ispe_h;
        has_irot = chosen->has_irot;
        irot_angle = chosen->irot_angle;
        has_clap = chosen->has_clap;
        clap_w = chosen->clap_w;
        clap_h = chosen->clap_h;
    } else if (st.fallback_w > 0 && st.fallback_h > 0) {
        final_w = st.fallback_w;
        final_h = st.fallback_h;
        has_irot = st.fallback_has_irot;
        irot_angle = st.fallback_irot;
        has_clap = st.fallback_has_clap;
        clap_w = st.fallback_clap_w;
        clap_h = st.fallback_clap_h;
    }

    if (final_w > 0 && final_h > 0) {
        cand->width = final_w;
        cand->height = final_h;
        cand->is_heif = 1;
        cand->has_heif_irot = has_irot;
        cand->heif_irot = irot_angle;
        if (has_clap && clap_w > 0 && clap_h > 0 &&
            clap_w <= final_w && clap_h <= final_h &&
            (clap_w < final_w || clap_h < final_h)) {
            cand->has_heif_clap = 1;
            cand->clap_width = clap_w;
            cand->clap_height = clap_h;
        }
        return true;
    }
    return false;
}

/* Probe JPEG (or HLG HEIF) markers via coalesced header reads without touching scan payloads */
static bool probe_jpeg_candidate(parser_ctx_t *ctx, nef_jpeg_candidate_t *cand) {
    if (cand->length < 128) return false;
    if (cand->offset >= ctx->file_size) return false;
    if (cand->length > ctx->file_size - cand->offset) {
        uint64_t avail = ctx->file_size - cand->offset;
        if (avail < 4096) return false;
        cand->length = avail;
    }

    uint8_t head[4096];
    size_t head_len = (size_t)(cand->length < sizeof(head) ? cand->length : sizeof(head));
    if (!read_at(ctx, cand->offset, head, head_len)) return false;

    if (head_len >= 16 && memcmp(head + 4, "ftyp", 4) == 0) {
        return probe_heif_candidate(ctx, cand, head, head_len);
    }

    if (head_len < 4 || head[0] != 0xFF || head[1] != 0xD8) {
        return false;
    }

    uint64_t pos = 2;
    int max_markers = 64;

    while (pos + 4 <= cand->length && max_markers-- > 0) {
        uint8_t mhdr[4];
        if (pos + 4 <= head_len) {
            memcpy(mhdr, head + pos, 4);
        } else {
            if (!read_at(ctx, cand->offset + pos, mhdr, 4)) break;
        }

        if (mhdr[0] != 0xFF) break;
        if (mhdr[1] == 0xFF) {
            pos++;
            continue;
        }

        uint8_t marker = mhdr[1];
        pos += 2;

        if (marker == 0x00 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD9)) {
            if (marker == 0xD9) break;
            continue;
        }
        if (marker == 0xDA) break;

        uint16_t seg_len = (uint16_t)(((uint16_t)mhdr[2] << 8) | mhdr[3]);
        if (seg_len < 2 || pos + seg_len > cand->length) break;

        if ((marker == 0xC0 || marker == 0xC1 || marker == 0xC2 || marker == 0xC3) && seg_len >= 7) {
            uint8_t sof[7];
            if (pos + 7 <= head_len) {
                memcpy(sof, head + pos, 7);
            } else {
                if (!read_at(ctx, cand->offset + pos, sof, 7)) break;
            }
            cand->height = (uint32_t)(((uint32_t)sof[3] << 8) | sof[4]);
            cand->width  = (uint32_t)(((uint32_t)sof[5] << 8) | sof[6]);
            if (cand->width > 0 && cand->height > 0) {
                return true;
            }
            break;
        }

        if (marker == 0xE1 && seg_len >= 16) {
            uint8_t exif_buf[2048];
            size_t payload_len = (size_t)(seg_len - 2);
            size_t to_read = payload_len < sizeof(exif_buf) ? payload_len : sizeof(exif_buf);
            if (pos + 2 + to_read <= head_len) {
                memcpy(exif_buf, head + pos + 2, to_read);
            } else if (!read_at(ctx, cand->offset + pos + 2, exif_buf, to_read)) {
                to_read = 0;
            }
            if (to_read >= 6 && memcmp(exif_buf, "Exif\0\0", 6) == 0) {
                cand->has_exif_app1 = 1;
                uint8_t ori = parse_app1_orientation(exif_buf, to_read);
                if (ori >= 1 && ori <= 8) {
                    cand->jpeg_orientation = ori;
                }
            }
        }

        if (marker == 0xE2 && seg_len >= 16) {
            uint8_t sig[12];
            bool ok = false;
            if (pos + 2 + 12 <= head_len) {
                memcpy(sig, head + pos + 2, 12);
                ok = true;
            } else {
                ok = read_at(ctx, cand->offset + pos + 2, sig, 12);
            }
            if (ok && memcmp(sig, "ICC_PROFILE\0", 12) == 0) {
                cand->has_icc_app2 = 1;
            }
        }

        pos += seg_len;
    }

    return (cand->width > 0 && cand->height > 0);
}

static void add_candidate(parser_ctx_t *ctx, uint64_t offset, uint64_t length, uint8_t source) {
    if (ctx->meta->candidate_count >= NEF_MAX_CANDIDATES) return;
    if (length < 128 || offset >= ctx->file_size) return;

    for (size_t i = 0; i < ctx->meta->candidate_count; i++) {
        if (ctx->meta->candidates[i].offset == offset) {
            if (length > ctx->meta->candidates[i].length) {
                ctx->meta->candidates[i].length = length;
            }
            return;
        }
    }

    nef_jpeg_candidate_t cand;
    memset(&cand, 0, sizeof(cand));
    cand.offset = offset;
    cand.length = length;
    cand.source = source;
    cand.order_index = (uint8_t)ctx->meta->candidate_count;

    if (probe_jpeg_candidate(ctx, &cand)) {
        ctx->meta->candidates[ctx->meta->candidate_count++] = cand;
    }
}

static uint64_t parse_ifd(parser_ctx_t *ctx, uint64_t ifd_offset, uint64_t base_offset,
                          bool be, bool bigtiff, uint8_t source_hint, int depth);

static void parse_interop_ifd(parser_ctx_t *ctx, uint64_t ifd_offset, uint64_t base_offset,
                              bool be, bool bigtiff) {
    if (!mark_visited(ctx, ifd_offset)) return;
    uint8_t cnt_buf[8];
    size_t cnt_sz = bigtiff ? 8 : 2;
    size_t ent_sz = bigtiff ? 20 : 12;
    if (!read_at(ctx, ifd_offset, cnt_buf, cnt_sz)) return;
    uint64_t count = bigtiff ? rd64(cnt_buf, be) : rd16(cnt_buf, be);
    if (count == 0 || count > 64) return;

    uint8_t buf[64 * 20];
    if (!read_at(ctx, ifd_offset + cnt_sz, buf, (size_t)count * ent_sz)) return;

    for (uint64_t i = 0; i < count; i++) {
        const uint8_t *p = buf + i * ent_sz;
        uint16_t tag = rd16(p, be);
        if (tag == TAG_INTEROP_INDEX) {
            tiff_entry_t e;
            memset(&e, 0, sizeof(e));
            e.tag = tag;
            e.type = rd16(p + 2, be);
            e.count = bigtiff ? rd64(p + 4, be) : rd32(p + 4, be);
            size_t inline_cap = bigtiff ? 8 : 4;
            size_t tsz = tiff_type_size(e.type);
            uint64_t total = (tsz > 0 && e.count <= (UINT64_MAX / tsz)) ? e.count * tsz : UINT64_MAX;
            e.is_inline = (total <= inline_cap);
            if (e.is_inline) {
                memcpy(e.inline_bytes, p + (bigtiff ? 12 : 8), inline_cap);
            } else {
                uint64_t rel = bigtiff ? rd64(p + 12, be) : rd32(p + 8, be);
                if (!safe_add_u64(base_offset, rel, &e.value_offset)) continue;
            }
            char idx[16];
            entry_read_string(ctx, &e, idx, sizeof(idx));
            if (strncmp(idx, "R03", 3) == 0 && ctx->meta->color_space != NEF_COLORSPACE_EMBEDDED_ICC) {
                ctx->meta->color_space = NEF_COLORSPACE_ADOBE_RGB;
            } else if (strncmp(idx, "R98", 3) == 0 && ctx->meta->color_space == NEF_COLORSPACE_UNKNOWN) {
                ctx->meta->color_space = NEF_COLORSPACE_SRGB;
            }
        }
    }
}

static void parse_nikon_preview_ifd(parser_ctx_t *ctx, uint64_t ifd_offset,
                                    uint64_t mn_tiff_base, bool be) {
    if (!mark_visited(ctx, ifd_offset)) return;
    uint8_t cnt_buf[2];
    if (!read_at(ctx, ifd_offset, cnt_buf, 2)) return;
    uint16_t count = rd16(cnt_buf, be);
    if (count == 0 || count > 64) return;

    uint8_t buf[64 * 12];
    if (!read_at(ctx, ifd_offset + 2, buf, (size_t)count * 12)) return;

    uint64_t jpeg_start = 0;
    uint64_t jpeg_len = 0;
    bool has_start = false;
    bool has_len = false;

    for (uint16_t i = 0; i < count; i++) {
        const uint8_t *p = buf + (size_t)i * 12;
        tiff_entry_t e;
        memset(&e, 0, sizeof(e));
        e.tag = rd16(p, be);
        e.type = rd16(p + 2, be);
        e.count = rd32(p + 4, be);
        size_t tsz = tiff_type_size(e.type);
        uint64_t total = (tsz > 0 && e.count <= (UINT64_MAX / tsz)) ? e.count * tsz : UINT64_MAX;
        e.is_inline = (total <= 4);
        if (e.is_inline) {
            memcpy(e.inline_bytes, p + 8, 4);
        } else {
            e.value_offset = mn_tiff_base + rd32(p + 8, be);
        }

        if (e.tag == TAG_JPEG_INTERCHANGE) {
            if (entry_read_u64_at(ctx, &e, be, 0, &jpeg_start)) has_start = true;
        } else if (e.tag == TAG_JPEG_LENGTH) {
            if (entry_read_u64_at(ctx, &e, be, 0, &jpeg_len)) has_len = true;
        }
    }

    if (has_start && has_len && jpeg_len >= 128) {
        uint8_t magic[8] = {0};
        uint64_t rel_off = 0;
        if (safe_add_u64(mn_tiff_base, jpeg_start, &rel_off) &&
            read_at(ctx, rel_off, magic, 8) &&
            ((magic[0] == 0xFF && magic[1] == 0xD8) || memcmp(magic + 4, "ftyp", 4) == 0)) {
            add_candidate(ctx, rel_off, jpeg_len, NEF_SOURCE_MAKERNOTE_PREVIEW);
        } else if (read_at(ctx, jpeg_start, magic, 8) &&
                   ((magic[0] == 0xFF && magic[1] == 0xD8) || memcmp(magic + 4, "ftyp", 4) == 0)) {
            add_candidate(ctx, jpeg_start, jpeg_len, NEF_SOURCE_MAKERNOTE_PREVIEW);
        }
    }
}

static void parse_nikon_makernote(parser_ctx_t *ctx, uint64_t mn_offset, uint64_t mn_length,
                                  uint64_t root_base, bool root_be) {
    if (mn_length < 18 || mn_offset >= ctx->file_size) return;

    uint8_t hdr[18];
    if (!read_at(ctx, mn_offset, hdr, sizeof(hdr))) return;

    uint64_t mn_base = root_base;
    uint64_t mn_ifd_off = 0;
    bool mn_be = root_be;

    if (memcmp(hdr, "Nikon\0", 6) == 0) {
        if ((hdr[10] == 'I' && hdr[11] == 'I') || (hdr[10] == 'M' && hdr[11] == 'M')) {
            mn_be = (hdr[10] == 'M');
            uint16_t magic = rd16(hdr + 12, mn_be);
            if (magic != 42) return;
            uint32_t rel_ifd = rd32(hdr + 14, mn_be);
            mn_base = mn_offset + 10;
            mn_ifd_off = mn_base + rel_ifd;
        } else {
            mn_base = root_base;
            mn_ifd_off = mn_offset + 8;
        }
    } else {
        mn_base = root_base;
        mn_ifd_off = mn_offset;
    }

    if (!mark_visited(ctx, mn_ifd_off)) return;

    uint8_t cnt_buf[2];
    if (!read_at(ctx, mn_ifd_off, cnt_buf, 2)) return;
    uint16_t count = rd16(cnt_buf, mn_be);
    if (count == 0 || count > 512) return;

    uint8_t chunk[64 * 12];
    uint16_t idx = 0;
    while (idx < count) {
        uint16_t batch = (uint16_t)((count - idx) < 64 ? (count - idx) : 64);
        if (!read_at(ctx, mn_ifd_off + 2 + (uint64_t)idx * 12, chunk, (size_t)batch * 12)) break;

        for (uint16_t i = 0; i < batch; i++) {
            const uint8_t *p = chunk + (size_t)i * 12;
            tiff_entry_t e;
            memset(&e, 0, sizeof(e));
            e.tag = rd16(p, mn_be);
            e.type = rd16(p + 2, mn_be);
            e.count = rd32(p + 4, mn_be);
            size_t tsz = tiff_type_size(e.type);
            uint64_t total = (tsz > 0 && e.count <= (UINT64_MAX / tsz)) ? e.count * tsz : UINT64_MAX;
            e.is_inline = (total <= 4);
            if (e.is_inline) {
                memcpy(e.inline_bytes, p + 8, 4);
            } else {
                e.value_offset = mn_base + rd32(p + 8, mn_be);
            }

            if (e.tag == NIKON_TAG_PREVIEW_IFD) {
                uint64_t rel = 0;
                if (entry_read_u64_at(ctx, &e, mn_be, 0, &rel) && rel > 0) {
                    parse_nikon_preview_ifd(ctx, mn_base + rel, mn_base, mn_be);
                }
            } else if (e.tag == NIKON_TAG_COLOR_SPACE) {
                uint64_t cs = 0;
                if (entry_read_u64_at(ctx, &e, mn_be, 0, &cs)) {
                    if (ctx->meta->color_space != NEF_COLORSPACE_EMBEDDED_ICC) {
                        if (cs == 2) ctx->meta->color_space = NEF_COLORSPACE_ADOBE_RGB;
                        else if (cs == 1 && ctx->meta->color_space == NEF_COLORSPACE_UNKNOWN)
                            ctx->meta->color_space = NEF_COLORSPACE_SRGB;
                    }
                }
            } else if (e.tag == NIKON_TAG_NEF_COMP) {
                uint64_t comp = 0;
                if (entry_read_u64_at(ctx, &e, mn_be, 0, &comp)) {
                    ctx->meta->nef_compression = (uint16_t)comp;
                }
            }
        }
        idx += batch;
    }
}

static void parse_exif_ifd(parser_ctx_t *ctx, uint64_t ifd_offset, uint64_t base_offset,
                           bool be, bool bigtiff) {
    if (!mark_visited(ctx, ifd_offset)) return;
    size_t cnt_sz = bigtiff ? 8 : 2;
    size_t ent_sz = bigtiff ? 20 : 12;
    size_t inline_cap = bigtiff ? 8 : 4;

    uint8_t cnt_buf[8];
    if (!read_at(ctx, ifd_offset, cnt_buf, cnt_sz)) return;
    uint64_t count = bigtiff ? rd64(cnt_buf, be) : rd16(cnt_buf, be);
    if (count == 0 || count > 512) return;

    uint64_t makernote_off = 0, makernote_len = 0;
    uint64_t interop_off = 0;

    uint8_t chunk[64 * 20];
    uint64_t idx = 0;
    while (idx < count) {
        uint64_t batch = (count - idx) < 64 ? (count - idx) : 64;
        if (!read_at(ctx, ifd_offset + cnt_sz + idx * ent_sz, chunk, (size_t)batch * ent_sz)) break;

        for (uint64_t i = 0; i < batch; i++) {
            const uint8_t *p = chunk + i * ent_sz;
            tiff_entry_t e;
            memset(&e, 0, sizeof(e));
            e.tag = rd16(p, be);
            e.type = rd16(p + 2, be);
            e.count = bigtiff ? rd64(p + 4, be) : rd32(p + 4, be);
            size_t tsz = tiff_type_size(e.type);
            uint64_t total = (tsz > 0 && e.count <= (UINT64_MAX / tsz)) ? e.count * tsz : UINT64_MAX;
            e.is_inline = (total <= inline_cap);
            if (e.is_inline) {
                memcpy(e.inline_bytes, p + (bigtiff ? 12 : 8), inline_cap);
            } else {
                uint64_t rel = bigtiff ? rd64(p + 12, be) : rd32(p + 8, be);
                if (!safe_add_u64(base_offset, rel, &e.value_offset)) continue;
            }

            if (e.tag == TAG_COLOR_SPACE) {
                uint64_t cs = 0;
                if (entry_read_u64_at(ctx, &e, be, 0, &cs)) {
                    if (ctx->meta->color_space == NEF_COLORSPACE_UNKNOWN) {
                        if (cs == 1) ctx->meta->color_space = NEF_COLORSPACE_SRGB;
                        else if (cs == 2) ctx->meta->color_space = NEF_COLORSPACE_ADOBE_RGB;
                    }
                }
            } else if (e.tag == TAG_MAKER_NOTE && !e.is_inline) {
                makernote_off = e.value_offset;
                makernote_len = e.count;
            } else if (e.tag == TAG_INTEROP_IFD) {
                uint64_t rel = 0;
                if (entry_read_u64_at(ctx, &e, be, 0, &rel) && rel > 0) {
                    interop_off = base_offset + rel;
                }
            }
        }
        idx += batch;
    }

    if (interop_off > 0) {
        parse_interop_ifd(ctx, interop_off, base_offset, be, bigtiff);
    }
    if (makernote_off > 0 && makernote_len >= 18) {
        parse_nikon_makernote(ctx, makernote_off, makernote_len, base_offset, be);
    }
}

static uint64_t parse_ifd(parser_ctx_t *ctx, uint64_t ifd_offset, uint64_t base_offset,
                          bool be, bool bigtiff, uint8_t source_hint, int depth) {
    if (depth > MAX_SUBIFD_DEPTH) return 0;
    if (!mark_visited(ctx, ifd_offset)) return 0;

    size_t cnt_sz = bigtiff ? 8 : 2;
    size_t ent_sz = bigtiff ? 20 : 12;
    size_t inline_cap = bigtiff ? 8 : 4;

    uint8_t cnt_buf[8];
    if (!read_at(ctx, ifd_offset, cnt_buf, cnt_sz)) return 0;
    uint64_t count = bigtiff ? rd64(cnt_buf, be) : rd16(cnt_buf, be);
    if (count == 0 || count > 512) return 0;

    uint64_t new_subfile = 0xFFFFFFFFULL;
    uint64_t width = 0, height = 0;
    uint64_t compression = 0;
    uint64_t jpeg_start = 0, jpeg_len = 0;
    bool has_jpeg_start = false, has_jpeg_len = false;
    uint64_t strip_off = 0, strip_len = 0;
    uint64_t strip_first_off = 0, strip_first_len = 0;
    uint64_t strip_off_count = 0, strip_len_count = 0;

    uint64_t subifd_offsets[16];
    size_t subifd_count = 0;
    uint64_t exif_ifd_off = 0;

    uint8_t chunk[64 * 20];
    uint64_t idx = 0;
    while (idx < count) {
        uint64_t batch = (count - idx) < 64 ? (count - idx) : 64;
        if (!read_at(ctx, ifd_offset + cnt_sz + idx * ent_sz, chunk, (size_t)batch * ent_sz)) break;

        for (uint64_t i = 0; i < batch; i++) {
            const uint8_t *p = chunk + i * ent_sz;
            tiff_entry_t e;
            memset(&e, 0, sizeof(e));
            e.tag = rd16(p, be);
            e.type = rd16(p + 2, be);
            e.count = bigtiff ? rd64(p + 4, be) : rd32(p + 4, be);
            size_t tsz = tiff_type_size(e.type);
            uint64_t total = (tsz > 0 && e.count <= (UINT64_MAX / tsz)) ? e.count * tsz : UINT64_MAX;
            e.is_inline = (total <= inline_cap);
            if (e.is_inline) {
                memcpy(e.inline_bytes, p + (bigtiff ? 12 : 8), inline_cap);
            } else {
                uint64_t rel = bigtiff ? rd64(p + 12, be) : rd32(p + 8, be);
                if (!safe_add_u64(base_offset, rel, &e.value_offset)) continue;
            }

            switch (e.tag) {
                case TAG_NEW_SUBFILE_TYPE:
                    entry_read_u64_at(ctx, &e, be, 0, &new_subfile);
                    break;
                case TAG_IMAGE_WIDTH:
                    entry_read_u64_at(ctx, &e, be, 0, &width);
                    break;
                case TAG_IMAGE_LENGTH:
                    entry_read_u64_at(ctx, &e, be, 0, &height);
                    break;
                case TAG_COMPRESSION:
                    entry_read_u64_at(ctx, &e, be, 0, &compression);
                    break;
                case TAG_ORIENTATION: {
                    uint64_t ori = 0;
                    if (entry_read_u64_at(ctx, &e, be, 0, &ori) && ori >= 1 && ori <= 8) {
                        if (source_hint == NEF_SOURCE_IFD0 || ctx->meta->orientation == 0) {
                            ctx->meta->orientation = (uint16_t)ori;
                        }
                    }
                    break;
                }
                case TAG_MAKE:
                    if (ctx->meta->make[0] == '\0') {
                        entry_read_string(ctx, &e, ctx->meta->make, sizeof(ctx->meta->make));
                    }
                    break;
                case TAG_MODEL:
                    if (ctx->meta->model[0] == '\0') {
                        entry_read_string(ctx, &e, ctx->meta->model, sizeof(ctx->meta->model));
                    }
                    break;
                case TAG_SOFTWARE:
                    if (ctx->meta->software[0] == '\0') {
                        entry_read_string(ctx, &e, ctx->meta->software, sizeof(ctx->meta->software));
                        if (contains_ci(ctx->meta->software, "NX Studio") ||
                            contains_ci(ctx->meta->software, "Capture NX") ||
                            contains_ci(ctx->meta->software, "ViewNX")) {
                            ctx->meta->is_nx_edited = 1;
                        }
                        if (contains_ci(ctx->meta->software, "Pixel Shift")) {
                            ctx->meta->is_pixel_shift = 1;
                        }
                    }
                    break;
                case TAG_JPEG_INTERCHANGE:
                    if (entry_read_u64_at(ctx, &e, be, 0, &jpeg_start)) has_jpeg_start = true;
                    break;
                case TAG_JPEG_LENGTH:
                    if (entry_read_u64_at(ctx, &e, be, 0, &jpeg_len)) has_jpeg_len = true;
                    break;
                case TAG_STRIP_OFFSETS:
                    strip_off_count = e.count;
                    if (e.count >= 1) entry_read_u64_at(ctx, &e, be, 0, &strip_first_off);
                    if (e.count == 1) strip_off = strip_first_off;
                    break;
                case TAG_STRIP_BYTE_COUNTS:
                    strip_len_count = e.count;
                    if (e.count >= 1) entry_read_u64_at(ctx, &e, be, 0, &strip_first_len);
                    if (e.count == 1) strip_len = strip_first_len;
                    break;
                case TAG_SUB_IFDS: {
                    uint64_t n = e.count < 16 ? e.count : 16;
                    for (uint64_t j = 0; j < n && subifd_count < 16; j++) {
                        uint64_t rel = 0;
                        if (entry_read_u64_at(ctx, &e, be, j, &rel) && rel > 0) {
                            subifd_offsets[subifd_count++] = base_offset + rel;
                        }
                    }
                    break;
                }
                case TAG_EXIF_IFD: {
                    uint64_t rel = 0;
                    if (entry_read_u64_at(ctx, &e, be, 0, &rel) && rel > 0) {
                        exif_ifd_off = base_offset + rel;
                    }
                    break;
                }
                case TAG_ICC_PROFILE:
                    if (!e.is_inline && e.count >= 128 && e.count <= 4 * 1024 * 1024 &&
                        ctx->meta->icc_length == 0) {
                        ctx->meta->icc_offset = e.value_offset;
                        ctx->meta->icc_length = e.count;
                        ctx->meta->color_space = NEF_COLORSPACE_EMBEDDED_ICC;
                    }
                    break;
                default:
                    break;
            }
        }
        idx += batch;
    }

    /* Record primary RAW SubIFD metadata (NewSubfileType == 0) */
    if (new_subfile == 0 && width > ctx->meta->raw_width) {
        ctx->meta->raw_width = (uint32_t)width;
        ctx->meta->raw_height = (uint32_t)height;
        ctx->meta->raw_compression = (uint16_t)compression;
        if (strip_first_off > 0) {
            uint64_t roff = 0;
            if (safe_add_u64(base_offset, strip_first_off, &roff)) {
                ctx->meta->raw_offset = roff;
            }
        }
        if (strip_first_len > 0) {
            ctx->meta->raw_byte_count = strip_first_len;
        }
    }

    /* Record embedded JPEG / HLG HEIF preview from 0x0201 / 0x0202 */
    if (has_jpeg_start && has_jpeg_len && jpeg_len >= 128) {
        uint64_t cand_off = 0;
        if (safe_add_u64(base_offset, jpeg_start, &cand_off)) {
            add_candidate(ctx, cand_off, jpeg_len, source_hint);
        }
    }

    /* Record single-strip JPEG or HEIF preview (Compression == 6/7/34892) */
    if ((compression == 6 || compression == 7 || compression == 34892) &&
        strip_off_count == 1 && strip_len_count == 1 && strip_len >= 128) {
        uint64_t cand_off = 0;
        if (safe_add_u64(base_offset, strip_off, &cand_off)) {
            add_candidate(ctx, cand_off, strip_len, NEF_SOURCE_STRIP_JPEG);
        }
    }

    /* Traverse child SubIFDs */
    for (size_t i = 0; i < subifd_count; i++) {
        uint64_t next_sub = parse_ifd(ctx, subifd_offsets[i], base_offset,
                                      be, bigtiff, NEF_SOURCE_SUBIFD, depth + 1);
        int chain_guard = 4;
        while (next_sub != 0 && chain_guard-- > 0) {
            next_sub = parse_ifd(ctx, base_offset + next_sub, base_offset,
                                 be, bigtiff, NEF_SOURCE_SUBIFD, depth + 1);
        }
    }

    /* Traverse ExifIFD -> MakerNote -> PreviewIFD */
    if (exif_ifd_off > 0) {
        parse_exif_ifd(ctx, exif_ifd_off, base_offset, be, bigtiff);
    }

    uint8_t next_buf[8];
    size_t next_sz = bigtiff ? 8 : 4;
    uint64_t next_pos = ifd_offset + cnt_sz + count * ent_sz;
    if (!read_at(ctx, next_pos, next_buf, next_sz)) return 0;
    return bigtiff ? rd64(next_buf, be) : rd32(next_buf, be);
}

/*
 * Classify NX Studio / Capture NX updated preview streams so edited crops,
 * Picture Control changes, and monochrome conversions take priority over
 * stale pre-edit camera previews.
 */
static void classify_nx_edited_candidates(nef_metadata_t *meta) {
    if (!meta || !meta->is_nx_edited || meta->candidate_count <= 1) return;

    bool has_non_tiny_without_app1 = false;
    bool has_non_tiny_with_app1 = false;
    for (size_t i = 0; i < meta->candidate_count; i++) {
        const nef_jpeg_candidate_t *c = &meta->candidates[i];
        uint32_t md = c->width > c->height ? c->width : c->height;
        if (md < 400) continue;
        if (c->has_exif_app1) has_non_tiny_with_app1 = true;
        else has_non_tiny_without_app1 = true;
    }

    for (size_t i = 0; i < meta->candidate_count; i++) {
        nef_jpeg_candidate_t *c = &meta->candidates[i];
        uint32_t md = c->width > c->height ? c->width : c->height;
        if (md < 400) continue;

        /* 1. Non-destructive NX Studio append after original RAW sensor payload */
        if (meta->raw_offset > 0 && c->offset > meta->raw_offset) {
            c->is_edited_preview = 1;
            continue;
        }
        /* 2. Appended root IFD-Chain preview entry */
        if (c->source == NEF_SOURCE_IFD_CHAIN) {
            c->is_edited_preview = 1;
            continue;
        }
        /* 3. Re-encoded preview carrying APP1 Exif alongside camera APP1-less JpgFromRaw */
        if (has_non_tiny_with_app1 && has_non_tiny_without_app1 && c->has_exif_app1) {
            c->is_edited_preview = 1;
            continue;
        }
    }
}

/*
 * Real EXPEED 7 Nikon bodies (Z9 / Z8 / Z6III / Zf / Z50II / Z5II) omit MakerNote 0x0093
 * for High Efficiency RAW and instead embed an intoPIX TicoRAW (JPEG XS) header starting
 * with FF 10 FF 50 ... "CONTACT_INTOPIX_" at raw_offset, using CBR ~5.0 bpp for HE* (14)
 * and ~3.3-3.5 bpp for HE (13). Probe just 64 bytes at raw_offset when 0x0093 is absent.
 */
static void probe_ticoraw_he_compression(int fd, nef_metadata_t *meta) {
    if (!meta || meta->nef_compression != 0) return;
    if (meta->raw_compression != 34713 && meta->raw_compression != 34892) return;
    if (meta->raw_offset == 0 || meta->raw_offset > meta->file_size ||
        meta->file_size - meta->raw_offset < 24) {
        return;
    }

    uint8_t hdr[64];
    size_t to_read = (meta->file_size - meta->raw_offset < sizeof(hdr))
                     ? (size_t)(meta->file_size - meta->raw_offset)
                     : sizeof(hdr);
    ssize_t got = pread_exact(fd, hdr, to_read, meta->raw_offset);
    meta->read_syscalls++;
    if (got < 24) return;

    /* Must start with JPEG XS / TicoRAW SOC (FF 10) + marker (FF 50) or CONTACT_INTOPIX signature */
    bool is_soc = (hdr[0] == 0xFF && hdr[1] == 0x10 && hdr[2] == 0xFF);
    bool has_intopix = false;
    for (size_t i = 0; i + 15 <= (size_t)got; i++) {
        if (memcmp(hdr + i, "CONTACT_INTOPIX", 15) == 0) {
            has_intopix = true;
            break;
        }
    }
    if (!is_soc && !has_intopix) return;

    /* Extract codestream byte budget (L_cod) from PIH marker (FF 12) if present, else raw_byte_count */
    uint64_t cod_bytes = meta->raw_byte_count;
    for (size_t i = 4; i + 8 <= (size_t)got; i++) {
        if (hdr[i] == 0xFF && hdr[i + 1] == 0x12) {
            uint32_t l_cod = rd32(hdr + i + 4, true);
            if (l_cod > 0) {
                cod_bytes = l_cod;
            }
            break;
        }
    }

    uint64_t pixels = (uint64_t)meta->raw_width * (uint64_t)meta->raw_height;
    if (pixels > 0 && cod_bytes > 0) {
        double bpp = ((double)cod_bytes * 8.0) / (double)pixels;
        meta->nef_compression = (bpp >= 4.2) ? 14 : 13; /* 14 = HE* (~5.0 bpp), 13 = HE (~3.4 bpp) */
    } else {
        meta->nef_compression = 14;
    }
}

int nef_parse_fd(int fd, nef_metadata_t *out_meta) {
    if (fd < 0 || !out_meta) return -1;
    memset(out_meta, 0, sizeof(*out_meta));

    struct stat st;
    if (fstat(fd, &st) != 0 || st.st_size < 16) return -1;

    parser_ctx_t ctx;
    memset(&ctx, 0, sizeof(ctx));
    ctx.fd = fd;
    ctx.file_size = (uint64_t)st.st_size;
    ctx.meta = out_meta;
    out_meta->file_size = ctx.file_size;

    /* Single heap allocation for 64 KB header prefetch + 16 KB sliding window (stack-safe in appex) */
    uint8_t *io_slab = (uint8_t *)malloc(NEF_PREFETCH_SIZE + NEF_WINDOW_SIZE);
    if (io_slab) {
        ctx.prefetch_buf = io_slab;
        ctx.win_buf = io_slab + NEF_PREFETCH_SIZE;
        size_t initial_len = (ctx.file_size < NEF_PREFETCH_SIZE)
                             ? (size_t)ctx.file_size : NEF_PREFETCH_SIZE;
        ssize_t got = pread_exact(fd, ctx.prefetch_buf, initial_len, 0);
        out_meta->read_syscalls++;
        if (got > 0) {
            ctx.prefetch_len = (size_t)got;
        }
    }

    uint8_t hdr[16];
    if (!read_at(&ctx, 0, hdr, 16)) {
        free(io_slab);
        return -1;
    }

    bool be = false;
    if (hdr[0] == 'I' && hdr[1] == 'I') be = false;
    else if (hdr[0] == 'M' && hdr[1] == 'M') be = true;
    else {
        free(io_slab);
        return -1;
    }

    out_meta->is_big_endian = be ? 1 : 0;

    uint16_t magic = rd16(hdr + 2, be);
    bool bigtiff = false;
    uint64_t first_ifd = 0;

    if (magic == 42) {
        bigtiff = false;
        first_ifd = rd32(hdr + 4, be);
    } else if (magic == 43) {
        bigtiff = true;
        uint16_t off_sz = rd16(hdr + 4, be);
        uint16_t zero = rd16(hdr + 6, be);
        if (off_sz != 8 || zero != 0) {
            free(io_slab);
            return -1;
        }
        first_ifd = rd64(hdr + 8, be);
    } else {
        free(io_slab);
        return -1;
    }

    out_meta->is_bigtiff = bigtiff ? 1 : 0;

    uint64_t cur_ifd = first_ifd;
    int chain_guard = 8;
    bool first = true;
    while (cur_ifd != 0 && chain_guard-- > 0) {
        cur_ifd = parse_ifd(&ctx, cur_ifd, 0, be, bigtiff,
                            first ? NEF_SOURCE_IFD0 : NEF_SOURCE_IFD_CHAIN, 0);
        first = false;
    }

    free(io_slab);

    if (out_meta->orientation < 1 || out_meta->orientation > 8) {
        out_meta->orientation = 1;
    }

    /* BigTIFF + NX Studio with high-res merged sensor dimensions indicates Pixel Shift (.NEFX) */
    if (out_meta->is_bigtiff && out_meta->is_nx_edited && out_meta->raw_width >= 8000) {
        out_meta->is_pixel_shift = 1;
    }

    probe_ticoraw_he_compression(fd, out_meta);
    classify_nx_edited_candidates(out_meta);
    return 0;
}

int nef_parse_file(const char *path, nef_metadata_t *out_meta) {
    if (!path || !out_meta) return -1;
    int fd = open(path, O_RDONLY);
    if (fd < 0) return -1;
    int rc = nef_parse_fd(fd, out_meta);
    close(fd);
    return rc;
}

bool nef_is_remote_volume_fd(int fd) {
    if (fd < 0) return false;
    struct statfs sfs;
    if (fstatfs(fd, &sfs) != 0) return false;
    return (sfs.f_flags & MNT_LOCAL) == 0;
}

static inline uint32_t candidate_eff_w(const nef_jpeg_candidate_t *c) {
    return (c->is_heif && c->has_heif_clap && c->clap_width > 0) ? c->clap_width : c->width;
}

static inline uint32_t candidate_eff_h(const nef_jpeg_candidate_t *c) {
    return (c->is_heif && c->has_heif_clap && c->clap_height > 0) ? c->clap_height : c->height;
}

int nef_select_for_thumbnail_ex(const nef_metadata_t *meta,
                                uint32_t target_max_px,
                                bool prefer_low_bandwidth) {
    if (!meta || meta->candidate_count == 0) return -1;

    /* If NX Studio wrote updated edited preview stream(s) >= 400px, restrict to edited streams */
    bool restrict_edited = false;
    for (size_t i = 0; i < meta->candidate_count; i++) {
        const nef_jpeg_candidate_t *c = &meta->candidates[i];
        uint32_t d = candidate_eff_w(c) > candidate_eff_h(c) ? candidate_eff_w(c) : candidate_eff_h(c);
        if (c->is_edited_preview && d >= 400) {
            restrict_edited = true;
            break;
        }
    }

    bool has_non_tiny = false;
    for (size_t i = 0; i < meta->candidate_count; i++) {
        const nef_jpeg_candidate_t *c = &meta->candidates[i];
        if (restrict_edited && !c->is_edited_preview) continue;
        uint32_t d = candidate_eff_w(c) > candidate_eff_h(c) ? candidate_eff_w(c) : candidate_eff_h(c);
        if (d >= 400) {
            has_non_tiny = true;
            break;
        }
    }

    /*
     * High-latency NAS / SMB fast mode:
     * Avoid pulling 4-20 MB full-res JpgFromRaw streams over network just for Finder
     * Gallery/Large thumbnails when a crisp >= 800px medium preview (<= 1.5 MB, e.g.
     * Nikon's ~200 KB 1632x1088 PreviewImage) is available.
     */
    if (prefer_low_bandwidth) {
        const uint64_t kLowBwMaxBytes = 1536ULL * 1024ULL;
        uint32_t capped_target = target_max_px > 1024 ? 1024 : target_max_px;
        int best_bw = -1;
        uint64_t best_bw_bytes = UINT64_MAX;
        uint64_t best_bw_area = 0;

        for (size_t i = 0; i < meta->candidate_count; i++) {
            const nef_jpeg_candidate_t *c = &meta->candidates[i];
            if (restrict_edited && !c->is_edited_preview) continue;
            uint32_t cw = candidate_eff_w(c), ch = candidate_eff_h(c);
            uint32_t max_dim = cw > ch ? cw : ch;
            if (max_dim < 800 || max_dim < capped_target) continue;
            if (c->length > kLowBwMaxBytes) continue;

            uint64_t area = (uint64_t)cw * (uint64_t)ch;
            if (c->length < best_bw_bytes ||
                (c->length == best_bw_bytes && area > best_bw_area)) {
                best_bw = (int)i;
                best_bw_bytes = c->length;
                best_bw_area = area;
            }
        }
        if (best_bw >= 0) return best_bw;
    }

    int best_fit = -1;
    uint64_t best_fit_area = UINT64_MAX;
    uint64_t best_fit_bytes = UINT64_MAX;

    int largest = -1;
    uint64_t largest_area = 0;
    uint64_t largest_bytes = 0;

    for (size_t i = 0; i < meta->candidate_count; i++) {
        const nef_jpeg_candidate_t *c = &meta->candidates[i];
        if (restrict_edited && !c->is_edited_preview) continue;
        uint32_t cw = candidate_eff_w(c), ch = candidate_eff_h(c);
        uint32_t max_dim = cw > ch ? cw : ch;
        if (has_non_tiny && max_dim < 400) continue;

        uint64_t area = (uint64_t)cw * (uint64_t)ch;
        if (max_dim >= target_max_px) {
            if (area < best_fit_area ||
                (area == best_fit_area && c->length < best_fit_bytes)) {
                best_fit = (int)i;
                best_fit_area = area;
                best_fit_bytes = c->length;
            }
        }
        if (area > largest_area ||
            (area == largest_area && c->length > largest_bytes)) {
            largest = (int)i;
            largest_area = area;
            largest_bytes = c->length;
        }
    }

    return (best_fit >= 0) ? best_fit : largest;
}

int nef_select_for_thumbnail(const nef_metadata_t *meta, uint32_t target_max_px) {
    return nef_select_for_thumbnail_ex(meta, target_max_px, false);
}

int nef_select_for_preview(const nef_metadata_t *meta) {
    if (!meta || meta->candidate_count == 0) return -1;

    /* If NX Studio wrote edited preview stream(s) >= 400px, prefer edited streams over stale ones */
    bool restrict_edited = false;
    for (size_t i = 0; i < meta->candidate_count; i++) {
        const nef_jpeg_candidate_t *c = &meta->candidates[i];
        uint32_t d = candidate_eff_w(c) > candidate_eff_h(c) ? candidate_eff_w(c) : candidate_eff_h(c);
        if (c->is_edited_preview && d >= 400) {
            restrict_edited = true;
            break;
        }
    }

    int best = -1;
    uint64_t best_area = 0;
    uint64_t best_offset = 0;
    uint64_t best_bytes = 0;
    uint8_t  best_order = 0;

    for (size_t i = 0; i < meta->candidate_count; i++) {
        const nef_jpeg_candidate_t *c = &meta->candidates[i];
        if (restrict_edited && !c->is_edited_preview) continue;
        uint64_t area = (uint64_t)candidate_eff_w(c) * (uint64_t)candidate_eff_h(c);
        bool better = false;
        if (best < 0 || area > best_area) {
            better = true;
        } else if (area == best_area) {
            /* For equal-dimension streams, prefer later/appended edited stream, else larger byte count */
            if (meta->is_nx_edited) {
                if (c->order_index > best_order ||
                    (c->order_index == best_order && c->offset > best_offset)) {
                    better = true;
                }
            } else if (c->length > best_bytes) {
                better = true;
            }
        }
        if (better) {
            best = (int)i;
            best_area = area;
            best_offset = c->offset;
            best_bytes = c->length;
            best_order = c->order_index;
        }
    }
    return best;
}

void nef_oriented_dimensions(uint32_t raw_w, uint32_t raw_h, uint16_t orientation,
                             uint32_t *out_w, uint32_t *out_h) {
    if (orientation >= 5 && orientation <= 8) {
        if (out_w) *out_w = raw_h;
        if (out_h) *out_h = raw_w;
    } else {
        if (out_w) *out_w = raw_w;
        if (out_h) *out_h = raw_h;
    }
}

void nef_candidate_display_dimensions(const nef_jpeg_candidate_t *cand,
                                      uint16_t tiff_orientation,
                                      uint32_t *out_w, uint32_t *out_h) {
    if (!cand) {
        if (out_w) *out_w = 0;
        if (out_h) *out_h = 0;
        return;
    }

    if (!cand->is_heif) {
        nef_oriented_dimensions(cand->width, cand->height, tiff_orientation, out_w, out_h);
        return;
    }

    /*
     * ISO/IEC 23008-12 HEIF transform order:
     *   1. Clean aperture crop (clap) applied to ispe coded dimensions
     *   2. Image rotation (irot: 1 = 90 CCW, 3 = 270 CCW / 90 CW swaps width & height)
     * Never double-rotate by re-applying outer TIFF IFD0 orientation to a raw HEIF container.
     */
    uint32_t w = (cand->has_heif_clap && cand->clap_width > 0) ? cand->clap_width : cand->width;
    uint32_t h = (cand->has_heif_clap && cand->clap_height > 0) ? cand->clap_height : cand->height;

    if (cand->has_heif_irot && (cand->heif_irot == 1 || cand->heif_irot == 3)) {
        uint32_t tmp = w;
        w = h;
        h = tmp;
    }

    if (out_w) *out_w = w;
    if (out_h) *out_h = h;
}

const char *nef_compression_name(uint16_t nef_compression, uint16_t raw_compression) {
    switch (nef_compression) {
        case 1:  return "Lossy (Type 1)";
        case 2:  return "Uncompressed";
        case 3:  return "Lossless";
        case 4:  return "Lossy (Type 2)";
        case 5:  return "Striped Packed 12-bit";
        case 6:  return "Uncompressed (Reduced)";
        case 7:  return "Unpacked 12-bit";
        case 8:  return "Small";
        case 9:  return "Packed 12-bit";
        case 10: return "Packed 14-bit";
        case 13: return "High Efficiency (HE)";
        case 14: return "High Efficiency★ (HE*)";
        case 15: return "High Efficiency (Variant)";
        default: break;
    }
    if (raw_compression == 34713) return "Nikon Compressed / HE";
    if (raw_compression == 34892) return "Nikon Lossy / HE";
    if (raw_compression == 1)     return "Uncompressed";
    return "Standard NEF";
}

const char *nef_source_name(uint8_t source) {
    switch (source) {
        case NEF_SOURCE_IFD0:              return "IFD0";
        case NEF_SOURCE_IFD_CHAIN:         return "IFD-Chain";
        case NEF_SOURCE_SUBIFD:            return "SubIFD (JpgFromRaw)";
        case NEF_SOURCE_MAKERNOTE_PREVIEW: return "MakerNote PreviewIFD";
        case NEF_SOURCE_STRIP_JPEG:        return "Strip-JPEG";
        default:                           return "Unknown";
    }
}
