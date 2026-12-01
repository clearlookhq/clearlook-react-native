// Clearlook crash capture. See clearlook_crash.h.
//
// At crash time (inside a signal handler) this file only calls async-signal-safe functions:
// write, fsync, clock_gettime, sigaction, raise, and plain memory reads. The crash file is opened at
// start, the image table is filled ahead of time, and the JSON context is copied in by the SDK
// whenever it changes, so nothing has to be looked up or allocated while the app is dying.

#include "clearlook_crash.h"

#include <dlfcn.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach/mach.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define CL_MAX_FRAMES 128
#define CL_MAX_IMAGES 4096
#define CL_CONTEXT_MAX (48 * 1024)

/* ── images ── */

typedef struct {
    uintptr_t start, end;
    char uuid[37];
    const char *path;
    _Atomic int ready;
} cl_image;

static cl_image cl_images[CL_MAX_IMAGES];
static _Atomic int cl_image_reserved = 0;
static _Atomic int cl_images_started = 0;

static const char cl_hexdigits[] = "0123456789ABCDEF";

static void cl_add_image(const struct mach_header *mh, intptr_t slide) {
    (void)slide;
    if (mh == NULL || mh->magic != MH_MAGIC_64) return;
    const struct mach_header_64 *h = (const struct mach_header_64 *)mh;
    const uint8_t *p = (const uint8_t *)(h + 1);
    uint64_t text = 0;
    uint8_t uuid[16];
    int has_uuid = 0;
    for (uint32_t i = 0; i < h->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)p;
        if (lc->cmdsize == 0) break;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *s = (const struct segment_command_64 *)p;
            if (strncmp(s->segname, "__TEXT", 16) == 0) text = s->vmsize;
        } else if (lc->cmd == LC_UUID) {
            memcpy(uuid, ((const struct uuid_command *)p)->uuid, 16);
            has_uuid = 1;
        }
        p += lc->cmdsize;
    }
    if (text == 0) return;
    int i = atomic_fetch_add(&cl_image_reserved, 1);
    if (i >= CL_MAX_IMAGES) return;
    cl_image *img = &cl_images[i];
    img->start = (uintptr_t)mh;
    img->end = (uintptr_t)mh + (uintptr_t)text;
    if (has_uuid) {
        int o = 0;
        for (int b = 0; b < 16; b++) {
            if (b == 4 || b == 6 || b == 8 || b == 10) img->uuid[o++] = '-';
            img->uuid[o++] = cl_hexdigits[uuid[b] >> 4];
            img->uuid[o++] = cl_hexdigits[uuid[b] & 15];
        }
        img->uuid[o] = 0;
    } else {
        img->uuid[0] = 0;
    }
    Dl_info info;
    const char *path = "";
    if (dladdr(mh, &info) && info.dli_fname) {
        char *copy = strdup(info.dli_fname);
        if (copy) path = copy;
    }
    img->path = path;
    atomic_store(&img->ready, 1);
}

void cl_images_start(void) {
    if (atomic_exchange(&cl_images_started, 1)) return;
    _dyld_register_func_for_add_image(cl_add_image);
}

static int cl_image_index(uintptr_t addr) {
    int n = atomic_load(&cl_image_reserved);
    if (n > CL_MAX_IMAGES) n = CL_MAX_IMAGES;
    for (int i = 0; i < n; i++) {
        if (!atomic_load(&cl_images[i].ready)) continue;
        if (addr >= cl_images[i].start && addr < cl_images[i].end) return i;
    }
    return -1;
}

int cl_image_for(uintptr_t addr, uintptr_t *load, char *uuid, const char **path) {
    int i = cl_image_index(cl_strip(addr));
    if (i < 0) return 0;
    if (load) *load = cl_images[i].start;
    if (uuid) memcpy(uuid, cl_images[i].uuid, 37);
    if (path) *path = cl_images[i].path;
    return 1;
}

uintptr_t cl_strip(uintptr_t addr) {
#if defined(__arm64__) || defined(__aarch64__)
    return addr & 0x0000000FFFFFFFFFULL; // pointer authentication bits off
#else
    return addr;
#endif
}

/* ── stack walking (frame pointers; both arm64 and x86_64 keep them on Apple platforms) ── */

static int cl_walk(uintptr_t pc, uintptr_t lr, uintptr_t fp, uintptr_t lo, uintptr_t hi, uintptr_t *out, int max) {
    int n = 0;
    if (max <= 0) return 0;
    out[n++] = cl_strip(pc);
    uintptr_t link = lr ? cl_strip(lr) : 0;
    if (link == out[0]) link = 0; // a trap right after a call: the link register repeats the pc
    if (link && n < max) out[n++] = link;
    int first = 1;
    while (n < max && fp != 0 && (fp & 7) == 0) {
        if (hi > lo && (fp < lo || fp + 2 * sizeof(uintptr_t) > hi)) break;
        const uintptr_t *frame = (const uintptr_t *)fp;
        uintptr_t next = frame[0];
        uintptr_t ret = cl_strip(frame[1]);
        if (ret == 0) break;
        // the link register is usually also the first saved return address: keep it once
        if (!(first && link && ret == link)) out[n++] = ret;
        first = 0;
        if (next <= fp) break;
        if (hi <= lo && next - fp > 8 * 1024 * 1024) break;
        fp = next;
    }
    return n;
}

static void cl_stack_bounds(pthread_t t, uintptr_t *lo, uintptr_t *hi) {
    uintptr_t top = (uintptr_t)pthread_get_stackaddr_np(t);
    size_t size = pthread_get_stacksize_np(t);
    *hi = top;
    *lo = (top > size) ? top - size : 0;
}

/* ── the crash file and its writer ── */

static int cl_fd = -1;
static _Atomic int cl_handling = 0;
static _Atomic int cl_exception_written = 0;
static int cl_test = 0;
static char cl_reason[1024];

static char cl_context[2][CL_CONTEXT_MAX];
static size_t cl_context_len[2];
static _Atomic int cl_context_active = 0;

void cl_crash_set_context(const char *json, size_t len) {
    if (json == NULL) return;
    if (len > CL_CONTEXT_MAX) len = 0; // too big: better none than a cut JSON
    int next = 1 - atomic_load(&cl_context_active);
    memcpy(cl_context[next], json, len);
    cl_context_len[next] = len;
    atomic_store(&cl_context_active, next);
}

void cl_crash_set_reason(const char *reason) {
    if (reason == NULL) {
        cl_reason[0] = 0;
        return;
    }
    strncpy(cl_reason, reason, sizeof(cl_reason) - 1);
    cl_reason[sizeof(cl_reason) - 1] = 0;
}

void cl_crash_set_test(int on) { cl_test = on; }

static void cl_w(const char *s, size_t n) {
    while (n > 0 && cl_fd >= 0) {
        ssize_t k = write(cl_fd, s, n);
        if (k <= 0) return;
        s += k;
        n -= (size_t)k;
    }
}

static void cl_ws(const char *s) {
    if (s) cl_w(s, strlen(s));
}

// one line of free text: newlines and tabs become spaces
static void cl_wline(const char *s) {
    if (!s) return;
    char buf[256];
    size_t o = 0;
    for (const char *c = s; *c; c++) {
        buf[o++] = (*c == '\n' || *c == '\r' || *c == '\t') ? ' ' : *c;
        if (o == sizeof(buf)) {
            cl_w(buf, o);
            o = 0;
        }
    }
    cl_w(buf, o);
}

static void cl_wx(uintptr_t v) {
    char b[2 + 16];
    int n = 0;
    char tmp[16];
    do {
        tmp[n++] = "0123456789abcdef"[v & 15];
        v >>= 4;
    } while (v && n < 16);
    b[0] = '0';
    b[1] = 'x';
    for (int i = 0; i < n; i++) b[2 + i] = tmp[n - 1 - i];
    cl_w(b, (size_t)(2 + n));
}

static void cl_wd(long long v) {
    char tmp[24];
    int n = 0;
    int neg = v < 0;
    unsigned long long u = neg ? (unsigned long long)(-v) : (unsigned long long)v;
    do {
        tmp[n++] = (char)('0' + (u % 10));
        u /= 10;
    } while (u && n < 22);
    if (neg) tmp[n++] = '-';
    char b[24];
    for (int i = 0; i < n; i++) b[i] = tmp[n - 1 - i];
    cl_w(b, (size_t)n);
}

static long long cl_now_ms(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_REALTIME, &ts) != 0) return 0;
    return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static void cl_write_tail(const uintptr_t *frames, int n) {
    static unsigned char used[CL_MAX_IMAGES];
    memset(used, 0, sizeof(used));
    for (int i = 0; i < n; i++) {
        cl_ws("frame ");
        cl_wx(frames[i]);
        cl_ws("\n");
        int img = cl_image_index(frames[i]);
        if (img >= 0) used[img] = 1;
    }
    int count = atomic_load(&cl_image_reserved);
    if (count > CL_MAX_IMAGES) count = CL_MAX_IMAGES;
    for (int i = 0; i < count; i++) {
        if (!used[i] || !atomic_load(&cl_images[i].ready)) continue;
        cl_ws("image ");
        cl_wx(cl_images[i].start);
        cl_ws(" ");
        cl_wx(cl_images[i].end - cl_images[i].start);
        cl_ws(" ");
        cl_ws(cl_images[i].uuid[0] ? cl_images[i].uuid : "-");
        cl_ws(" ");
        cl_wline(cl_images[i].path);
        cl_ws("\n");
    }
    if (cl_test) cl_ws("test 1\n");
    if (cl_reason[0]) {
        cl_ws("reason ");
        cl_wline(cl_reason);
        cl_ws("\n");
    }
    int active = atomic_load(&cl_context_active);
    size_t len = cl_context_len[active];
    cl_ws("context ");
    cl_wd((long long)len);
    cl_ws("\n");
    cl_w(cl_context[active], len);
    cl_ws("\nend\n");
    if (cl_fd >= 0) fsync(cl_fd);
}

static const char *cl_signal_name(int sig) {
    switch (sig) {
    case SIGABRT: return "SIGABRT";
    case SIGSEGV: return "SIGSEGV";
    case SIGBUS: return "SIGBUS";
    case SIGILL: return "SIGILL";
    case SIGFPE: return "SIGFPE";
    case SIGTRAP: return "SIGTRAP";
    }
    return "SIGNAL";
}

static void cl_write_signal(int sig, siginfo_t *info, void *ucv) {
    uintptr_t frames[CL_MAX_FRAMES];
    int n = 0;
    ucontext_t *uc = (ucontext_t *)ucv;
    uintptr_t lo = 0, hi = 0;
    cl_stack_bounds(pthread_self(), &lo, &hi);
    if (uc && uc->uc_mcontext) {
#if defined(__arm64__) || defined(__aarch64__)
        uintptr_t pc = (uintptr_t)arm_thread_state64_get_pc(uc->uc_mcontext->__ss);
        uintptr_t lr = (uintptr_t)arm_thread_state64_get_lr(uc->uc_mcontext->__ss);
        uintptr_t fp = (uintptr_t)arm_thread_state64_get_fp(uc->uc_mcontext->__ss);
        n = cl_walk(pc, lr, fp, lo, hi, frames, CL_MAX_FRAMES);
#elif defined(__x86_64__)
        n = cl_walk((uintptr_t)uc->uc_mcontext->__ss.__rip, 0, (uintptr_t)uc->uc_mcontext->__ss.__rbp, lo, hi, frames, CL_MAX_FRAMES);
#endif
    }
    cl_ws("clearlook-crash 1\nkind signal\ntime ");
    cl_wd(cl_now_ms());
    cl_ws("\nsignal ");
    cl_wd(sig);
    cl_ws(" ");
    cl_ws(cl_signal_name(sig));
    cl_ws("\ncode ");
    cl_wd(info ? info->si_code : 0);
    cl_ws("\nfault ");
    cl_wx(info ? (uintptr_t)info->si_addr : 0);
    cl_ws("\n");
    cl_write_tail(frames, n);
}

int cl_crash_write_exception(const char *type, const char *reason, const uintptr_t *addrs, int count) {
    if (cl_fd < 0) return -1;
    if (atomic_exchange(&cl_exception_written, 1)) return 0;
    uintptr_t frames[CL_MAX_FRAMES];
    int n = 0;
    for (int i = 0; i < count && n < CL_MAX_FRAMES; i++) frames[n++] = cl_strip(addrs[i]);
    cl_ws("clearlook-crash 1\nkind exception\ntime ");
    cl_wd(cl_now_ms());
    cl_ws("\ntype ");
    cl_wline(type ? type : "NSException");
    cl_ws("\nvalue ");
    cl_wline(reason ? reason : "");
    cl_ws("\n");
    cl_write_tail(frames, n);
    return 0;
}

/* ── signal handlers ── */

static const int cl_signals[] = {SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP};
#define CL_NSIG ((int)(sizeof(cl_signals) / sizeof(cl_signals[0])))
static struct sigaction cl_previous[CL_NSIG];
static int cl_installed = 0;
static stack_t cl_altstack;

static void cl_restore(void) {
    for (int i = 0; i < CL_NSIG; i++) sigaction(cl_signals[i], &cl_previous[i], NULL);
}

static void cl_handler(int sig, siginfo_t *info, void *uc) {
    if (atomic_exchange(&cl_handling, 1) == 0 && !atomic_load(&cl_exception_written)) {
        cl_write_signal(sig, info, uc);
    }
    // hand the signal on: the previous handler (another SDK, or the system's default) still runs
    cl_restore();
    raise(sig);
}

int cl_crash_install(const char *path, int signals) {
    if (path == NULL) return -1;
    if (cl_fd < 0) {
        cl_fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0600);
        if (cl_fd < 0) return -1;
    }
    if (!signals || cl_installed) return 0;
    if (cl_altstack.ss_sp == NULL) {
        size_t size = 64 * 1024;
        void *mem = malloc(size);
        if (mem) {
            cl_altstack.ss_sp = mem;
            cl_altstack.ss_size = size;
            cl_altstack.ss_flags = 0;
            sigaltstack(&cl_altstack, NULL); // a stack overflow still gets a report (this thread)
        }
    }
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_sigaction = cl_handler;
    sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
    sigemptyset(&sa.sa_mask);
    for (int i = 0; i < CL_NSIG; i++) sigaction(cl_signals[i], &sa, &cl_previous[i]);
    cl_installed = 1;
    return 0;
}

void cl_crash_uninstall(void) {
    if (cl_installed) {
        cl_restore();
        cl_installed = 0;
    }
}

/* ── hangs: sample the main thread from the watchdog thread ── */

static mach_port_t cl_main_port = MACH_PORT_NULL;
static pthread_t cl_main_pthread;

void cl_set_main_thread(void) {
    cl_main_pthread = pthread_self();
    cl_main_port = pthread_mach_thread_np(cl_main_pthread);
}

int cl_capture_main_thread(uintptr_t *out, int max) {
    if (cl_main_port == MACH_PORT_NULL || out == NULL || max <= 0) return 0;
    if (pthread_mach_thread_np(pthread_self()) == cl_main_port) return 0;
    uintptr_t lo = 0, hi = 0;
    cl_stack_bounds(cl_main_pthread, &lo, &hi);
    if (thread_suspend(cl_main_port) != KERN_SUCCESS) return 0;
    int n = 0;
#if defined(__arm64__) || defined(__aarch64__)
    arm_thread_state64_t st;
    mach_msg_type_number_t cnt = ARM_THREAD_STATE64_COUNT;
    if (thread_get_state(cl_main_port, ARM_THREAD_STATE64, (thread_state_t)&st, &cnt) == KERN_SUCCESS) {
        n = cl_walk((uintptr_t)arm_thread_state64_get_pc(st), (uintptr_t)arm_thread_state64_get_lr(st),
                    (uintptr_t)arm_thread_state64_get_fp(st), lo, hi, out, max);
    }
#elif defined(__x86_64__)
    x86_thread_state64_t st;
    mach_msg_type_number_t cnt = x86_THREAD_STATE64_COUNT;
    if (thread_get_state(cl_main_port, x86_THREAD_STATE64, (thread_state_t)&st, &cnt) == KERN_SUCCESS) {
        n = cl_walk((uintptr_t)st.__rip, 0, (uintptr_t)st.__rbp, lo, hi, out, max);
    }
#endif
    thread_resume(cl_main_port);
    return n;
}
