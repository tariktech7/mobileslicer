#ifndef MOBILE_SLICER_ORCA_CORE_H
#define MOBILE_SLICER_ORCA_CORE_H
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Contract for the iOS adapter of mobile/core/src/{Jni.cpp,Host.hpp} at 16b00a0.
 * ABI only. One process-wide core. All strings are NUL-terminated UTF-8.
 * Inputs (including callback arguments) are borrowed until the call returns.
 * Every returned char * belongs to the caller, including translations and viewport
 * JSON. Release exactly once with orca_string_free on any thread. NULL means
 * allocation failure. No exceptions may cross this boundary. */
void orca_string_free(char *owned);

/* The core copies the table during init. Keep context and functions alive for
 * the lifetime of the core. Callbacks can arrive concurrently on arbitrary
 * threads. Copy event/log contents before dispatching asynchronously to UI.
 * ask blocks the calling worker until the user responds. Dispatch the question
 * to UI without re-entering the engine queue. Return a malloc-allocated JSON
 * object (e.g. {"id":...}) for the core to free with free(), or NULL for {}. */
typedef struct orca_host {
    void *context;
    void (*event)(void *context, const char *kind, const char *data_json);
    char *(*ask)(void *context, const char *request_json);
    void (*log)(void *context, const char *message);
} orca_host;

/* init once, then call serially on the same dedicated engine thread. Paths
 * identify the resources tree and writable data directory. args_json is an
 * object. init, call and pure return {"ok":value} or {"error":"message"}. */
char *orca_init(const orca_host *host, const char *resources, const char *data, const char *language);
char *orca_call(const char *command, const char *args_json);

/* Any thread after init, including during ask. Only PureCommands for pure.
 * tr returns plain text. Its translation context may be NULL. */
char *orca_pure(const char *command, const char *args_json);
char *orca_tr(const char *text, const char *translation_context);

/* GL thread with the matching ES 3 context current. Call created on each
 * context creation. Size and viewport coordinates are in drawable pixels. */
void orca_gl_created(void);
void orca_gl_resize(int32_t width, int32_t height);
bool orca_gl_draw(void);

/* Main/UI thread after init. JSON results here are raw values without the
 * command envelope. preview_set takes the Preview options JSON object. */
void orca_vp_orbit(double dx, double dy);
void orca_vp_pan(double dx, double dy);
void orca_vp_zoom(double factor, double x, double y);
char *orca_vp_pick(double x, double y);
bool orca_vp_drag_start(double x, double y);
void orca_vp_drag_move(double x, double y);
/* Running drag of a handle: 0-2 move X/Y/Z (mm), 4-6 rotate (degrees), 8-11 scale X/Y/Z/all (%), -1 none. */
int32_t orca_vp_drag_value(double *value);
char *orca_vp_drag_end(void);
bool orca_vp_layers_press(double x, double y);
void orca_vp_layers_move(double x, double y);
void orca_vp_layers_release(void);
void orca_vp_view(const char *name);
void orca_vp_zoom_to(const char *what);
void orca_vp_preview(bool on, int32_t plate);
void orca_preview_set(const char *args_json);
char *orca_vp_overlay(void);
void orca_vp_ui_scale(float scale);
void orca_vp_shift(bool down);
void orca_vp_single_sided(bool on);
bool orca_vp_com_tap(double x, double y);
bool orca_vp_nav_touch(float x, float y, int32_t action);
bool orca_vp_paint_tap(double x, double y);

#ifdef __cplusplus
}
#endif
#endif
