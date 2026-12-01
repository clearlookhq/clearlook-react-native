// Clearlook's native crash catcher (mobile PRD F2, NDK crashes).
//
// On SIGSEGV, SIGABRT, SIGBUS, SIGFPE, SIGILL or SIGTRAP it writes one small text report to a file
// opened at start (so nothing is allocated at crash time), then hands the signal back to whatever
// handled it before (the system's tombstone, other SDKs), so the app dies the normal way.
// The Kotlin side reads the report on the next launch and sends it as a crash of type "ndk".
//
// Report:  sig 11 SIGSEGV
//          fault 0x0
//          f <pc> <load base> <library path> <symbol or ->     (one line per frame, innermost first)

#include <jni.h>
#include <signal.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <dlfcn.h>
#include <unwind.h>
#include <stdint.h>

#define MAX_FRAMES 64
static const int SIGNALS[] = {SIGSEGV, SIGABRT, SIGBUS, SIGFPE, SIGILL, SIGTRAP};
#define NSIG_CL ((int)(sizeof(SIGNALS) / sizeof(SIGNALS[0])))
static struct sigaction previous[NSIG_CL];
static int fd = -1;
static volatile sig_atomic_t handling = 0;
static char path_buf[512];

typedef struct { uintptr_t pcs[MAX_FRAMES]; int n; } frames_t;

static _Unwind_Reason_Code step(struct _Unwind_Context *ctx, void *arg) {
    frames_t *f = (frames_t *)arg;
    uintptr_t pc = _Unwind_GetIP(ctx);
    if (pc && f->n < MAX_FRAMES) f->pcs[f->n++] = pc;
    return f->n >= MAX_FRAMES ? _URC_END_OF_STACK : _URC_NO_REASON;
}

static void put(const char *s) { if (fd >= 0) { size_t n = strlen(s); while (n > 0) { ssize_t w = write(fd, s, n); if (w <= 0) break; s += w; n -= (size_t)w; } } }

static void put_hex(uintptr_t v) {
    char b[2 + 16 + 1];
    int i = 18;
    b[i] = 0;
    do { b[--i] = "0123456789abcdef"[v & 0xf]; v >>= 4; } while (v && i > 2);
    b[--i] = 'x'; b[--i] = '0';
    put(&b[i]);
}

static void put_int(int v) {
    char b[12]; int i = 11; b[i] = 0;
    if (v == 0) b[--i] = '0';
    while (v > 0 && i > 0) { b[--i] = (char)('0' + v % 10); v /= 10; }
    put(&b[i]);
}

static const char *name_of(int sig) {
    switch (sig) {
        case SIGSEGV: return "SIGSEGV"; case SIGABRT: return "SIGABRT"; case SIGBUS: return "SIGBUS";
        case SIGFPE: return "SIGFPE"; case SIGILL: return "SIGILL"; case SIGTRAP: return "SIGTRAP";
        default: return "SIGNAL";
    }
}

static void handler(int sig, siginfo_t *info, void *uc) {
    if (!handling) {
        handling = 1;
        put("sig "); put_int(sig); put(" "); put(name_of(sig)); put("\n");
        put("fault "); put_hex((uintptr_t)(info ? info->si_addr : 0)); put("\n");
        frames_t f; f.n = 0;
        _Unwind_Backtrace(step, &f);
        for (int i = 0; i < f.n; i++) {
            Dl_info d;
            memset(&d, 0, sizeof d);
            put("f "); put_hex(f.pcs[i]); put(" ");
            if (dladdr((void *)f.pcs[i], &d) && d.dli_fname) {
                put_hex((uintptr_t)d.dli_fbase); put(" "); put(d.dli_fname); put(" "); put(d.dli_sname ? d.dli_sname : "-");
            } else {
                put("0x0 - -");
            }
            put("\n");
        }
        if (fd >= 0) { fsync(fd); close(fd); fd = -1; }
    }
    // hand the signal back: the previous handler (or the default) ends the process as usual
    for (int i = 0; i < NSIG_CL; i++) {
        if (SIGNALS[i] != sig) continue;
        sigaction(sig, &previous[i], NULL);
        if ((previous[i].sa_flags & SA_SIGINFO) && previous[i].sa_sigaction) { previous[i].sa_sigaction(sig, info, uc); return; }
        if (previous[i].sa_handler != SIG_DFL && previous[i].sa_handler != SIG_IGN && previous[i].sa_handler) { previous[i].sa_handler(sig); return; }
    }
    signal(sig, SIG_DFL);
    raise(sig);
}

JNIEXPORT jboolean JNICALL Java_dev_clearlook_internal_Ndk_install(JNIEnv *env, jclass cls, jstring file) {
    (void)cls;
    const char *p = (*env)->GetStringUTFChars(env, file, NULL);
    if (!p) return JNI_FALSE;
    strncpy(path_buf, p, sizeof(path_buf) - 1);
    (*env)->ReleaseStringUTFChars(env, file, p);
    // opened now, written only if a crash happens; an empty file means no crash
    fd = open(path_buf, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
    if (fd < 0) return JNI_FALSE;
    static char alt[32 * 1024];
    stack_t ss; ss.ss_sp = alt; ss.ss_size = sizeof alt; ss.ss_flags = 0;
    sigaltstack(&ss, NULL);
    struct sigaction sa;
    memset(&sa, 0, sizeof sa);
    sigemptyset(&sa.sa_mask);
    sa.sa_sigaction = handler;
    sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
    for (int i = 0; i < NSIG_CL; i++) sigaction(SIGNALS[i], &sa, &previous[i]);
    return JNI_TRUE;
}

JNIEXPORT void JNICALL Java_dev_clearlook_internal_Ndk_crashForTest(JNIEnv *env, jclass cls) {
    (void)env; (void)cls;
    volatile int *p = (int *)0;
    *p = 1;
}
