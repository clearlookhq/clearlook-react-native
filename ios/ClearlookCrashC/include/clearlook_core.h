// Clearlook's plumbing in C, so it weighs little in the app: the on-device event queue, gzip and
// CRC-32. Not called from signal handlers; the queue is used from the SDK's one serial queue.
#ifndef CLEARLOOK_CORE_H
#define CLEARLOOK_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct cl_queue cl_queue;

/// Opens the queue in dir (made if missing): numbered files of newline-ended JSON events.
cl_queue *cl_queue_open(const char *dir, int max_events, long max_bytes, int per_segment);
void cl_queue_close(cl_queue *q);
/// Adds one event (no newline inside). Drops the oldest when over a cap.
void cl_queue_append(cl_queue *q, const char *line, size_t len);
int cl_queue_count(const cl_queue *q);
long cl_queue_bytes(const cl_queue *q);
int cl_queue_dropped(const cl_queue *q);
int cl_queue_segments(const cl_queue *q);
int cl_queue_segment_id(const cl_queue *q, int i);
/// The oldest n events, newline-separated, in *out (free() it). Returns how many.
int cl_queue_peek(cl_queue *q, int n, char **out, size_t *out_len);
/// Removes the oldest n events.
void cl_queue_remove(cl_queue *q, int n);
void cl_queue_clear(cl_queue *q);

/// gzip (RFC 1952) of in into a malloc'd buffer (free() it). Returns its length, 0 on failure.
size_t cl_gzip(const uint8_t *in, size_t n, uint8_t **out);
/// Undoes cl_gzip (one member, no extra fields). Returns the length, 0 on failure or empty.
size_t cl_gunzip(const uint8_t *in, size_t n, uint8_t **out);
uint32_t cl_crc32(const uint8_t *p, size_t n);

/// The crash report (JSON, sdk/CONTRACT.md) for a crash file the handler wrote, in *out (free() it).
/// app_name ("Shop.app") marks the app's own frames; kids leaves the breadcrumbs out.
/// Returns 0 when the file holds no usable report.
int cl_crash_report(const char *text, size_t len, const char *app_name, int kids, char **out, size_t *out_len);
/// Frames (a JSON array) for return addresses in this process, from the live image table.
int cl_frames_json(const uintptr_t *addrs, int n, const char *app_name, char **out, size_t *out_len);

#ifdef __cplusplus
}
#endif
#endif
