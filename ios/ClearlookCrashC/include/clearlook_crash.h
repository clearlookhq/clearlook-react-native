// Clearlook crash capture: the part that runs while the app is dying.
// Everything called from a signal handler here is async-signal-safe: no malloc, no locks, no
// Objective-C or Swift, only write() into a file opened at start.
#ifndef CLEARLOOK_CRASH_H
#define CLEARLOOK_CRASH_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Opens (and empties) the crash file and installs the POSIX signal handlers.
/// Call it after the previous crash file was read. Returns 0 on success.
int cl_crash_install(const char *path, int signals);

/// Removes the signal handlers again (tests, optOut).
void cl_crash_uninstall(void);

/// Starts tracking loaded images (load address, UUID, __TEXT size, path). Safe to call once.
void cl_images_start(void);

/// The JSON context (common event fields + breadcrumbs) written into a report if the app dies now.
void cl_crash_set_context(const char *json, size_t len);

/// A message to put in the next report (testCrash, fatal messages). Copied.
void cl_crash_set_reason(const char *reason);

/// Marks the next crash as a test crash.
void cl_crash_set_test(int on);

/// Writes an uncaught NSException report; the SIGABRT that follows will not write a second one.
int cl_crash_write_exception(const char *type, const char *reason, const uintptr_t *addrs, int count);

/// Remembers the main thread (call on the main thread) so a hang can sample its stack.
void cl_set_main_thread(void);

/// Samples the main thread's stack (suspends it for microseconds). Returns the frame count.
int cl_capture_main_thread(uintptr_t *out, int max);

/// Looks up the image containing addr. Returns 1 when found.
/// uuid gets 36 chars + NUL; name points into the image table and stays valid.
int cl_image_for(uintptr_t addr, uintptr_t *load, char *uuid, const char **path);

/// Strips pointer-authentication bits from a return address.
uintptr_t cl_strip(uintptr_t addr);

#ifdef __cplusplus
}
#endif

#endif
