// Clearlook's plumbing in C (see clearlook_core.h). Same file format as before: segment files
// "%012d.q" of whole JSON lines; a last line without its newline was torn by a crash and is dropped.
#include "include/clearlook_core.h"
#include <compression.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

typedef struct { int id, count; long bytes; } seg;

struct cl_queue {
    char dir[1024];
    int max_events, per_segment, dropped;
    long max_bytes;
    seg *segs;
    int nsegs, cap;
};

static void path_of(const cl_queue *q, int id, char *buf, size_t n) { snprintf(buf, n, "%s/%012d.q", q->dir, id); }

static char *slurp(const char *path, size_t *len) {
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return NULL;
    struct stat st;
    if (fstat(fd, &st) != 0) { close(fd); return NULL; }
    char *b = malloc((size_t)st.st_size + 1);
    if (!b) { close(fd); return NULL; }
    size_t got = 0;
    while (got < (size_t)st.st_size) {
        ssize_t r = read(fd, b + got, (size_t)st.st_size - got);
        if (r <= 0) break;
        got += (size_t)r;
    }
    close(fd);
    b[got] = 0;
    *len = got;
    return b;
}

static int write_all(const char *path, const char *b, size_t n) {
    char tmp[1100];
    snprintf(tmp, sizeof tmp, "%s.tmp", path);
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
    if (fd < 0) return -1;
    size_t off = 0;
    while (off < n) {
        ssize_t w = write(fd, b + off, n - off);
        if (w <= 0) { close(fd); unlink(tmp); return -1; }
        off += (size_t)w;
    }
    close(fd);
    return rename(tmp, path);
}

/* the whole lines of a segment: a line counts when it is {...} and ends with a newline.
   Returns a malloc'd buffer of the kept lines (each ending in \n), and their count and bytes;
   rewrites the file when something was torn. */
static char *lines_of(cl_queue *q, int id, int *count, long *bytes) {
    char p[1100];
    path_of(q, id, p, sizeof p);
    size_t len = 0;
    char *b = slurp(p, &len);
    *count = 0; *bytes = 0;
    if (!b) return NULL;
    char *out = malloc(len + 1);
    if (!out) { free(b); return NULL; }
    size_t o = 0, i = 0;
    int torn = 0;
    while (i < len) {
        char *nl = memchr(b + i, '\n', len - i);
        if (!nl) { torn = 1; break; }
        size_t l = (size_t)(nl - (b + i));
        if (l >= 2 && b[i] == '{' && b[i + l - 1] == '}') {
            memcpy(out + o, b + i, l + 1);
            o += l + 1;
            (*count)++;
        } else if (l > 0) torn = 1;
        i += l + 1;
    }
    free(b);
    *bytes = (long)o;
    if (torn) { if (o) write_all(p, out, o); else unlink(p); }
    out[o] = 0;
    return out;
}

static void push_seg(cl_queue *q, seg s) {
    if (q->nsegs == q->cap) {
        int nc = q->cap ? q->cap * 2 : 16;
        seg *ns = realloc(q->segs, sizeof(seg) * (size_t)nc);
        if (!ns) return;
        q->segs = ns; q->cap = nc;
    }
    q->segs[q->nsegs++] = s;
}

static void drop_first_seg(cl_queue *q) {
    if (!q->nsegs) return;
    memmove(q->segs, q->segs + 1, sizeof(seg) * (size_t)(q->nsegs - 1));
    q->nsegs--;
}

static int cmp_int(const void *a, const void *b) { return *(const int *)a - *(const int *)b; }

int cl_queue_count(const cl_queue *q) { int c = 0; for (int i = 0; i < q->nsegs; i++) c += q->segs[i].count; return c; }
long cl_queue_bytes(const cl_queue *q) { long c = 0; for (int i = 0; i < q->nsegs; i++) c += q->segs[i].bytes; return c; }
int cl_queue_dropped(const cl_queue *q) { return q->dropped; }
int cl_queue_segments(const cl_queue *q) { return q->nsegs; }
int cl_queue_segment_id(const cl_queue *q, int i) { return i >= 0 && i < q->nsegs ? q->segs[i].id : 0; }

/* drops the oldest events until the queue fits its caps */
static void trim(cl_queue *q) {
    while ((cl_queue_count(q) > q->max_events || cl_queue_bytes(q) > q->max_bytes) && q->nsegs) {
        int over_c = cl_queue_count(q) - q->max_events;
        long over_b = cl_queue_bytes(q) - q->max_bytes;
        seg first = q->segs[0];
        char p[1100];
        path_of(q, first.id, p, sizeof p);
        if ((over_c >= first.count || over_b >= first.bytes) && q->nsegs > 1) {
            unlink(p);
            drop_first_seg(q);
            q->dropped += first.count;
            continue;
        }
        int n; long bytes;
        char *b = lines_of(q, first.id, &n, &bytes);
        if (!b) break;
        int c = 0; long cut = 0;
        while (c < n && (c < over_c || cut < over_b)) {
            char *nl = strchr(b + cut, '\n');
            if (!nl) break;
            cut = (long)(nl - b) + 1;
            c++;
        }
        if (c == 0) { free(b); break; }
        q->dropped += c;
        if (bytes - cut > 0) {
            write_all(p, b + cut, (size_t)(bytes - cut));
            q->segs[0].count = n - c;
            q->segs[0].bytes = bytes - cut;
        } else {
            unlink(p);
            drop_first_seg(q);
        }
        free(b);
    }
}

cl_queue *cl_queue_open(const char *dir, int max_events, long max_bytes, int per_segment) {
    cl_queue *q = calloc(1, sizeof *q);
    if (!q) return NULL;
    snprintf(q->dir, sizeof q->dir, "%s", dir);
    q->max_events = max_events < 1 ? 1 : max_events;
    q->max_bytes = max_bytes < 1024 ? 1024 : max_bytes;
    q->per_segment = per_segment < 1 ? 1 : per_segment;
    mkdir(dir, 0700);
    DIR *d = opendir(dir);
    int *ids = NULL, nids = 0, cap = 0;
    if (d) {
        struct dirent *e;
        while ((e = readdir(d))) {
            size_t l = strlen(e->d_name);
            if (l < 3 || strcmp(e->d_name + l - 2, ".q") != 0) continue;
            char *end;
            long id = strtol(e->d_name, &end, 10);
            if (end != e->d_name + l - 2 || id <= 0) continue;
            if (nids == cap) { cap = cap ? cap * 2 : 32; int *n2 = realloc(ids, sizeof(int) * (size_t)cap); if (!n2) break; ids = n2; }
            ids[nids++] = (int)id;
        }
        closedir(d);
    }
    qsort(ids, (size_t)nids, sizeof(int), cmp_int);
    for (int i = 0; i < nids; i++) {
        int n; long bytes;
        char *b = lines_of(q, ids[i], &n, &bytes);
        free(b);
        char p[1100];
        path_of(q, ids[i], p, sizeof p);
        if (n == 0) { unlink(p); continue; }
        push_seg(q, (seg){ids[i], n, bytes});
    }
    free(ids);
    trim(q);
    return q;
}

void cl_queue_close(cl_queue *q) { if (q) { free(q->segs); free(q); } }

void cl_queue_append(cl_queue *q, const char *line, size_t len) {
    if (!q || !len || memchr(line, '\n', len)) return;
    char p[1100];
    if (q->nsegs && q->segs[q->nsegs - 1].count < q->per_segment) {
        seg *s = &q->segs[q->nsegs - 1];
        path_of(q, s->id, p, sizeof p);
        int fd = open(p, O_WRONLY | O_APPEND | O_CLOEXEC);
        if (fd < 0) return;
        // one write of the line and its newline, so a crash can only tear the very last line
        char *rec = malloc(len + 1);
        if (!rec) { close(fd); return; }
        memcpy(rec, line, len);
        rec[len] = '\n';
        ssize_t w = write(fd, rec, len + 1);
        free(rec);
        close(fd);
        if (w != (ssize_t)(len + 1)) return;
        s->count++;
        s->bytes += (long)len + 1;
    } else {
        int id = (q->nsegs ? q->segs[q->nsegs - 1].id : 0) + 1;
        path_of(q, id, p, sizeof p);
        char *rec = malloc(len + 1);
        if (!rec) return;
        memcpy(rec, line, len);
        rec[len] = '\n';
        int ok = write_all(p, rec, len + 1) == 0;
        free(rec);
        if (!ok) return;
        push_seg(q, (seg){id, 1, (long)len + 1});
    }
    trim(q);
}

int cl_queue_peek(cl_queue *q, int n, char **out, size_t *out_len) {
    *out = NULL; *out_len = 0;
    size_t cap = 0, o = 0;
    char *buf = NULL;
    int got = 0;
    for (int i = 0; i < q->nsegs && got < n; i++) {
        int c; long bytes;
        char *b = lines_of(q, q->segs[i].id, &c, &bytes);
        if (!b) continue;
        long pos = 0;
        while (got < n && pos < bytes) {
            char *nl = strchr(b + pos, '\n');
            if (!nl) break;
            size_t l = (size_t)(nl - (b + pos)) + 1;
            if (o + l + 1 > cap) {
                cap = (o + l + 1) * 2;
                char *nb = realloc(buf, cap);
                if (!nb) { free(b); free(buf); return 0; }
                buf = nb;
            }
            memcpy(buf + o, b + pos, l);
            o += l;
            pos += (long)l;
            got++;
        }
        free(b);
    }
    if (buf) buf[o] = 0;
    *out = buf; *out_len = o;
    return got;
}

void cl_queue_remove(cl_queue *q, int n) {
    while (n > 0 && q->nsegs) {
        seg first = q->segs[0];
        char p[1100];
        path_of(q, first.id, p, sizeof p);
        if (first.count <= n) {
            unlink(p);
            drop_first_seg(q);
            n -= first.count;
            continue;
        }
        int c; long bytes;
        char *b = lines_of(q, first.id, &c, &bytes);
        if (!b) return;
        long cut = 0;
        for (int k = 0; k < n; k++) {
            char *nl = strchr(b + cut, '\n');
            if (!nl) break;
            cut = (long)(nl - b) + 1;
        }
        write_all(p, b + cut, (size_t)(bytes - cut));
        q->segs[0].count = c - n;
        q->segs[0].bytes = bytes - cut;
        free(b);
        n = 0;
    }
}

void cl_queue_clear(cl_queue *q) {
    char p[1100];
    for (int i = 0; i < q->nsegs; i++) { path_of(q, q->segs[i].id, p, sizeof p); unlink(p); }
    q->nsegs = 0;
}

/* ── gzip and CRC-32 ── */

static uint32_t crc_table[256];
static int crc_ready;

uint32_t cl_crc32(const uint8_t *p, size_t n) {
    if (!crc_ready) {
        for (uint32_t i = 0; i < 256; i++) {
            uint32_t c = i;
            for (int k = 0; k < 8; k++) c = (c & 1) ? 0xEDB88320u ^ (c >> 1) : c >> 1;
            crc_table[i] = c;
        }
        crc_ready = 1;
    }
    uint32_t c = 0xffffffffu;
    for (size_t i = 0; i < n; i++) c = crc_table[(c ^ p[i]) & 0xff] ^ (c >> 8);
    return c ^ 0xffffffffu;
}

static void le32(uint8_t *p, uint32_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); p[2] = (uint8_t)(v >> 16); p[3] = (uint8_t)(v >> 24); }

size_t cl_gzip(const uint8_t *in, size_t n, uint8_t **out) {
    size_t cap = n + n / 8 + 1024;
    uint8_t *b = malloc(cap + 18);
    if (!b) return 0;
    static const uint8_t head[10] = {0x1f, 0x8b, 0x08, 0, 0, 0, 0, 0, 0, 0xff};
    memcpy(b, head, 10);
    size_t z;
    if (n == 0) { b[10] = 0x03; b[11] = 0x00; z = 2; }
    else {
        // Apple's ZLIB algorithm writes raw DEFLATE: the gzip header and trailer are ours
        z = compression_encode_buffer(b + 10, cap, in, n, NULL, COMPRESSION_ZLIB);
        if (z == 0) { free(b); return 0; }
    }
    le32(b + 10 + z, cl_crc32(in, n));
    le32(b + 14 + z, (uint32_t)n);
    *out = b;
    return z + 18;
}

size_t cl_gunzip(const uint8_t *in, size_t n, uint8_t **out) {
    *out = NULL;
    if (n < 18 || in[0] != 0x1f || in[1] != 0x8b) return 0;
    uint32_t size = (uint32_t)in[n - 4] | (uint32_t)in[n - 3] << 8 | (uint32_t)in[n - 2] << 16 | (uint32_t)in[n - 1] << 24;
    uint32_t crc = (uint32_t)in[n - 8] | (uint32_t)in[n - 7] << 8 | (uint32_t)in[n - 6] << 16 | (uint32_t)in[n - 5] << 24;
    if (size == 0) return 0;
    uint8_t *b = malloc((size_t)size + 1);
    if (!b) return 0;
    size_t got = compression_decode_buffer(b, (size_t)size + 1, in + 10, n - 18, NULL, COMPRESSION_ZLIB);
    if (got != size || cl_crc32(b, got) != crc) { free(b); return 0; }
    *out = b;
    return got;
}

/* ── crash reports: the handler's text file → the report JSON ── */
#include "include/clearlook_crash.h"
#include <stdarg.h>
#include <stdlib.h>
#include <time.h>

typedef struct { char *b; size_t n, cap; } sb;

static void sb_put(sb *s, const char *p, size_t n) {
    if (s->n + n + 1 > s->cap) {
        size_t c = (s->n + n + 1) * 2;
        char *nb = realloc(s->b, c);
        if (!nb) return;
        s->b = nb; s->cap = c;
    }
    memcpy(s->b + s->n, p, n);
    s->n += n;
    s->b[s->n] = 0;
}
static void sb_cat(sb *s, const char *p) { sb_put(s, p, strlen(p)); }
static void sb_fmt(sb *s, const char *f, ...) {
    char tmp[256];
    va_list a;
    va_start(a, f);
    int n = vsnprintf(tmp, sizeof tmp, f, a);
    va_end(a);
    if (n > 0) sb_put(s, tmp, (size_t)n < sizeof tmp ? (size_t)n : sizeof tmp - 1);
}
/* a JSON string, escaped */
static void sb_str(sb *s, const char *p, size_t n) {
    sb_cat(s, "\"");
    for (size_t i = 0; i < n; i++) {
        unsigned char c = (unsigned char)p[i];
        if (c == '"' || c == '\\') { char e[2] = {'\\', (char)c}; sb_put(s, e, 2); }
        else if (c == '\n') sb_cat(s, "\\n");
        else if (c == '\r') sb_cat(s, "\\r");
        else if (c == '\t') sb_cat(s, "\\t");
        else if (c < 0x20) sb_fmt(s, "\\u%04x", c);
        else sb_put(s, (const char *)&c, 1);
    }
    sb_cat(s, "\"");
}

typedef struct { uintptr_t load, size; char uuid[40]; const char *path; size_t path_len; } img;

static int in_app(const char *path, size_t len, const char *app) {
    if (!app || !*app) return 0;
    char needle[300];
    snprintf(needle, sizeof needle, "/%s/", app);
    size_t nl = strlen(needle);
    for (size_t i = 0; i + nl <= len; i++) if (memcmp(path + i, needle, nl) == 0) return 1;
    return 0;
}

static void frame_json(sb *s, uintptr_t a, const img *im, const char *app) {
    sb_fmt(s, "{\"address\":\"0x%lx\"", (unsigned long)a);
    if (im) {
        const char *base = im->path;
        for (size_t i = 0; i < im->path_len; i++) if (im->path[i] == '/') base = im->path + i + 1;
        sb_cat(s, ",\"module\":");
        sb_str(s, base, (size_t)(im->path + im->path_len - base));
        sb_fmt(s, ",\"function\":\"0x%lx\",\"image_addr\":\"0x%lx\"", (unsigned long)(a - im->load), (unsigned long)im->load);
        if (im->uuid[0]) { sb_cat(s, ",\"image_uuid\":"); sb_str(s, im->uuid, strlen(im->uuid)); }
        sb_cat(s, in_app(im->path, im->path_len, app) ? ",\"in_app\":true}" : ",\"in_app\":false}");
    } else {
        sb_fmt(s, ",\"function\":\"0x%lx\",\"in_app\":false}", (unsigned long)a);
    }
}

static const char *signal_text(const char *name) {
    if (!strcmp(name, "SIGSEGV")) return "Segmentation fault: bad access at ";
    if (!strcmp(name, "SIGBUS")) return "Bus error: bad access at ";
    if (!strcmp(name, "SIGILL")) return "Illegal instruction";
    if (!strcmp(name, "SIGFPE")) return "Arithmetic error";
    if (!strcmp(name, "SIGTRAP")) return "Swift runtime failure or breakpoint (fatalError, force unwrap, index out of range)";
    if (!strcmp(name, "SIGABRT")) return "The app called abort()";
    return NULL;
}

static void iso_ms(char *buf, size_t n, long long ms) {
    time_t t = (time_t)(ms / 1000);
    struct tm g;
    gmtime_r(&t, &g);
    snprintf(buf, n, "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ", g.tm_year + 1900, g.tm_mon + 1, g.tm_mday, g.tm_hour, g.tm_min, g.tm_sec, (int)(ms % 1000));
}

static void uuid_v7(char *buf, long long ms) {
    uint8_t b[16];
    arc4random_buf(b, sizeof b);
    for (int k = 0; k < 6; k++) b[k] = (uint8_t)((unsigned long long)ms >> (40 - 8 * k));
    b[6] = (uint8_t)((b[6] & 0x0f) | 0x70);
    b[8] = (uint8_t)((b[8] & 0x3f) | 0x80);
    snprintf(buf, 37, "%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x", b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]);
}

#define MAXF 128
#define MAXI 64

int cl_crash_report(const char *t, size_t len, const char *app, int kids, char **out, size_t *out_len) {
    *out = NULL; *out_len = 0;
    if (!t || len < 20) return 0;
    int header = 0, test = 0, exception = 0;
    long long ms = 0;
    char sig[16] = "", type[256] = "", value[1024] = "", reason[1024] = "";
    unsigned long fault = 0;
    uintptr_t frames[MAXF]; int nf = 0;
    img imgs[MAXI]; int ni = 0;
    const char *ctx = NULL; size_t ctx_len = 0;
    size_t i = 0;
    while (i < len) {
        const char *nl = memchr(t + i, '\n', len - i);
        if (!nl) break;
        size_t l = (size_t)(nl - (t + i));
        char line[1200];
        size_t cl = l < sizeof line - 1 ? l : sizeof line - 1;
        memcpy(line, t + i, cl); line[cl] = 0;
        i += l + 1;
        char *sp = strchr(line, ' ');
        const char *rest = sp ? sp + 1 : "";
        if (sp) *sp = 0;
        if (!strcmp(line, "clearlook-crash")) header = 1;
        else if (!strcmp(line, "kind")) exception = !strcmp(rest, "exception");
        else if (!strcmp(line, "time")) ms = atoll(rest);
        else if (!strcmp(line, "signal")) { const char *n = strchr(rest, ' '); if (n) snprintf(sig, sizeof sig, "%s", n + 1); }
        else if (!strcmp(line, "fault")) fault = strtoul(rest, NULL, 16);
        else if (!strcmp(line, "type")) snprintf(type, sizeof type, "%s", rest);
        else if (!strcmp(line, "value")) snprintf(value, sizeof value, "%s", rest);
        else if (!strcmp(line, "reason")) snprintf(reason, sizeof reason, "%s", rest);
        else if (!strcmp(line, "test")) test = !strcmp(rest, "1");
        else if (!strcmp(line, "frame")) { if (nf < MAXF) frames[nf++] = (uintptr_t)strtoull(rest, NULL, 16); }
        else if (!strcmp(line, "image") && ni < MAXI) {
            // image <load> <size> <uuid or -> <path>; the path is the rest of the original line
            char *end;
            img im; memset(&im, 0, sizeof im);
            im.load = (uintptr_t)strtoull(rest, &end, 16);
            im.size = (uintptr_t)strtoull(end, &end, 16);
            while (*end == ' ') end++;
            char *uend = strchr(end, ' ');
            if (!uend) continue;
            if (!(uend - end == 1 && *end == '-')) snprintf(im.uuid, sizeof im.uuid, "%.*s", (int)(uend - end), end);
            size_t off = (size_t)(uend + 1 - line);
            im.path = t + (i - l - 1) + off;
            im.path_len = l > off ? l - off : 0;
            imgs[ni++] = im;
        }
        else if (!strcmp(line, "context")) {
            size_t n = (size_t)atol(rest);
            if (n > 0 && len - i >= n) { ctx = t + i; ctx_len = n; i += n; }
        }
        else if (!strcmp(line, "end")) break;
    }
    if (!header || (nf == 0 && !type[0])) return 0;
    if (!ms) ms = (long long)time(NULL) * 1000;
    sb s = {0};
    // the context's fields first, so ours (later in the object) are the ones that count
    if (ctx && ctx_len >= 2 && ctx[0] == '{') {
        size_t e = ctx_len;
        while (e > 1 && ctx[e - 1] != '}') e--;
        sb_put(&s, ctx, e - 1);
        if (e > 2) sb_cat(&s, ",");
    } else sb_cat(&s, "{");
    char ts[40], id[40];
    iso_ms(ts, sizeof ts, ms);
    uuid_v7(id, ms);
    sb_fmt(&s, "\"event\":\"$crash\",\"ts\":\"%s\",\"event_id\":\"%s\",\"platform\":\"ios\",\"os\":\"ios\",\"type\":\"native\",\"handled\":false,\"test\":%s,\"props\":{}", ts, id, test ? "true" : "false");
    if (kids) sb_cat(&s, ",\"breadcrumbs\":[]");
    sb_cat(&s, ",\"exceptions\":[{\"type\":");
    const char *name = sig[0] ? sig : "SIGNAL";
    if (exception) sb_str(&s, type[0] ? type : "NSException", strlen(type[0] ? type : "NSException"));
    else sb_str(&s, name, strlen(name));
    sb_cat(&s, ",\"value\":");
    if (exception) sb_str(&s, value, strlen(value));
    else if (reason[0]) sb_str(&s, reason, strlen(reason));
    else {
        char msg[160];
        const char *tx = signal_text(name);
        if (!tx) snprintf(msg, sizeof msg, "%s", name);
        else if (!strcmp(name, "SIGSEGV") || !strcmp(name, "SIGBUS")) snprintf(msg, sizeof msg, "%s0x%lx", tx, fault);
        else snprintf(msg, sizeof msg, "%s", tx);
        sb_str(&s, msg, strlen(msg));
    }
    sb_cat(&s, ",\"frames\":[");
    for (int k = 0; k < nf; k++) {
        if (k) sb_cat(&s, ",");
        const img *found = NULL;
        for (int j = 0; j < ni; j++) if (frames[k] >= imgs[j].load && frames[k] < imgs[j].load + imgs[j].size) { found = &imgs[j]; break; }
        frame_json(&s, frames[k], found, app);
    }
    sb_cat(&s, "]}]}");
    if (!s.b) return 0;
    *out = s.b; *out_len = s.n;
    return 1;
}

int cl_frames_json(const uintptr_t *addrs, int n, const char *app, char **out, size_t *out_len) {
    sb s = {0};
    sb_cat(&s, "[");
    for (int k = 0; k < n && k < MAXF; k++) {
        if (k) sb_cat(&s, ",");
        uintptr_t load = 0;
        char uuid[40] = "";
        const char *path = NULL;
        if (cl_image_for(addrs[k], &load, uuid, &path) == 1) {
            img im; memset(&im, 0, sizeof im);
            im.load = load;
            snprintf(im.uuid, sizeof im.uuid, "%s", uuid);
            im.path = path ? path : "";
            im.path_len = strlen(im.path);
            frame_json(&s, addrs[k], &im, app);
        } else frame_json(&s, addrs[k], NULL, app);
    }
    sb_cat(&s, "]");
    *out = s.b; *out_len = s.n;
    return s.b != NULL;
}
