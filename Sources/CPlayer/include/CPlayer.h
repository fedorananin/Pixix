// The player service's way to libmpv and to OpenGL.
//
// libmpv is not linked: it is opened with dlopen when the service starts, from the app's Frameworks folder.
// That keeps `swift build` and the tests independent of the media libraries, which take a while to build,
// and keeps them out of the main app's process entirely. The headers in mpv/ are mpv's own, under the ISC license.
#pragma once

#include <stddef.h>
#include <stdint.h>
#include <IOSurface/IOSurfaceRef.h>
#include "mpv/client.h"
#include "mpv/render.h"
#include "mpv/render_gl.h"

/// The functions of libmpv the service uses, filled in by `pixix_mpv_load`.
typedef struct {
    mpv_handle *(*create)(void);
    int (*initialize)(mpv_handle *ctx);
    void (*terminate_destroy)(mpv_handle *ctx);
    int (*set_option_string)(mpv_handle *ctx, const char *name, const char *data);
    int (*command)(mpv_handle *ctx, const char **args);
    int (*command_async)(mpv_handle *ctx, uint64_t reply_userdata, const char **args);
    int (*observe_property)(mpv_handle *ctx, uint64_t reply_userdata, const char *name, mpv_format format);
    int (*get_property)(mpv_handle *ctx, const char *name, mpv_format format, void *data);
    mpv_event *(*wait_event)(mpv_handle *ctx, double timeout);
    void (*wakeup)(mpv_handle *ctx);
    void (*set_wakeup_callback)(mpv_handle *ctx, void (*cb)(void *d), void *d);
    const char *(*error_string)(int error);
    void (*free_node_contents)(mpv_node *node);
    void (*free)(void *data);
    int (*request_log_messages)(mpv_handle *ctx, const char *min_level);
    int (*render_context_create)(mpv_render_context **res, mpv_handle *mpv, mpv_render_param *params);
    void (*render_context_set_update_callback)(mpv_render_context *ctx, mpv_render_update_fn callback, void *callback_ctx);
    uint64_t (*render_context_update)(mpv_render_context *ctx);
    int (*render_context_render)(mpv_render_context *ctx, mpv_render_param *params);
    void (*render_context_report_swap)(mpv_render_context *ctx);
    void (*render_context_free)(mpv_render_context *ctx);
} PixixMpv;

/// The table, once `pixix_mpv_load` has filled it.
const PixixMpv *pixix_mpv_api(void);

/// Opens libmpv at `path` and fills `pixix_mpv`. Returns 0, or -1 with the reason in `error`.
int pixix_mpv_load(const char *path, char *error, size_t error_size);

// MARK: OpenGL into IOSurfaces

typedef struct PixixGL PixixGL;

/// An offscreen OpenGL context. NULL if none could be made.
PixixGL *pixix_gl_create(void);
void pixix_gl_destroy(PixixGL *gl);
/// Makes the context current on the calling thread and locks it.
void pixix_gl_begin(PixixGL *gl);
/// Waits for the GPU to finish what was drawn, then unlocks the context.
void pixix_gl_end(PixixGL *gl);

/// A framebuffer whose color is the given IOSurface, which must be BGRA. Returns the framebuffer name,
/// or 0 on failure. Call between begin and end.
unsigned pixix_gl_framebuffer(PixixGL *gl, IOSurfaceRef surface, int width, int height, unsigned *texture);
void pixix_gl_delete_framebuffer(PixixGL *gl, unsigned framebuffer, unsigned texture);

/// For mpv's OpenGL renderer: looks up an OpenGL function by name.
void *pixix_gl_get_proc_address(void *context, const char *name);
