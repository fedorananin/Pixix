#define GL_SILENCE_DEPRECATION 1
#include "CPlayer.h"

#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <OpenGL/OpenGL.h>
#include <OpenGL/CGLIOSurface.h>
#include <OpenGL/gl3.h>

static PixixMpv pixix_mpv;

const PixixMpv *pixix_mpv_api(void) { return &pixix_mpv; }

#define LOAD(field, symbol)                                                       \
    do {                                                                          \
        *(void **)(&pixix_mpv.field) = dlsym(handle, symbol);                     \
        if (!pixix_mpv.field) {                                                   \
            snprintf(error, error_size, "libmpv has no %s", symbol);              \
            return -1;                                                            \
        }                                                                         \
    } while (0)

int pixix_mpv_load(const char *path, char *error, size_t error_size) {
    if (pixix_mpv.create) return 0;
    void *handle = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!handle) {
        snprintf(error, error_size, "%s", dlerror());
        return -1;
    }
    LOAD(create, "mpv_create");
    LOAD(initialize, "mpv_initialize");
    LOAD(terminate_destroy, "mpv_terminate_destroy");
    LOAD(set_option_string, "mpv_set_option_string");
    LOAD(command, "mpv_command");
    LOAD(command_async, "mpv_command_async");
    LOAD(observe_property, "mpv_observe_property");
    LOAD(get_property, "mpv_get_property");
    LOAD(wait_event, "mpv_wait_event");
    LOAD(wakeup, "mpv_wakeup");
    LOAD(set_wakeup_callback, "mpv_set_wakeup_callback");
    LOAD(error_string, "mpv_error_string");
    LOAD(free_node_contents, "mpv_free_node_contents");
    LOAD(free, "mpv_free");
    LOAD(request_log_messages, "mpv_request_log_messages");
    LOAD(render_context_create, "mpv_render_context_create");
    LOAD(render_context_set_update_callback, "mpv_render_context_set_update_callback");
    LOAD(render_context_update, "mpv_render_context_update");
    LOAD(render_context_render, "mpv_render_context_render");
    LOAD(render_context_report_swap, "mpv_render_context_report_swap");
    LOAD(render_context_free, "mpv_render_context_free");
    return 0;
}

// MARK: OpenGL

struct PixixGL {
    CGLContextObj context;
};

PixixGL *pixix_gl_create(void) {
    CGLPixelFormatAttribute attributes[] = {
        kCGLPFAOpenGLProfile, (CGLPixelFormatAttribute)kCGLOGLPVersion_3_2_Core,
        kCGLPFAAccelerated,
        kCGLPFAAllowOfflineRenderers,
        kCGLPFAColorSize, (CGLPixelFormatAttribute)32,
        (CGLPixelFormatAttribute)0,
    };
    CGLPixelFormatObj format = NULL;
    GLint count = 0;
    if (CGLChoosePixelFormat(attributes, &format, &count) != kCGLNoError || !format) return NULL;
    CGLContextObj context = NULL;
    CGLError result = CGLCreateContext(format, NULL, &context);
    CGLReleasePixelFormat(format);
    if (result != kCGLNoError || !context) return NULL;
    PixixGL *gl = calloc(1, sizeof(PixixGL));
    gl->context = context;
    return gl;
}

void pixix_gl_destroy(PixixGL *gl) {
    if (!gl) return;
    CGLReleaseContext(gl->context);
    free(gl);
}

void pixix_gl_begin(PixixGL *gl) {
    CGLSetCurrentContext(gl->context);
    CGLLockContext(gl->context);
}

void pixix_gl_end(PixixGL *gl) {
    // The app shows the surface as soon as it hears of it, so the drawing must be done by then.
    glFinish();
    CGLUnlockContext(gl->context);
}

unsigned pixix_gl_framebuffer(PixixGL *gl, IOSurfaceRef surface, int width, int height, unsigned *texture) {
    GLuint name = 0, framebuffer = 0;
    glGenTextures(1, &name);
    glBindTexture(GL_TEXTURE_RECTANGLE, name);
    CGLError result = CGLTexImageIOSurface2D(gl->context, GL_TEXTURE_RECTANGLE, GL_RGBA, width, height,
                                             GL_BGRA, GL_UNSIGNED_INT_8_8_8_8_REV, surface, 0);
    glBindTexture(GL_TEXTURE_RECTANGLE, 0);
    if (result != kCGLNoError) {
        glDeleteTextures(1, &name);
        return 0;
    }
    glGenFramebuffers(1, &framebuffer);
    glBindFramebuffer(GL_FRAMEBUFFER, framebuffer);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_RECTANGLE, name, 0);
    GLenum status = glCheckFramebufferStatus(GL_FRAMEBUFFER);
    glBindFramebuffer(GL_FRAMEBUFFER, 0);
    if (status != GL_FRAMEBUFFER_COMPLETE) {
        glDeleteFramebuffers(1, &framebuffer);
        glDeleteTextures(1, &name);
        return 0;
    }
    *texture = name;
    return framebuffer;
}

void pixix_gl_delete_framebuffer(PixixGL *gl, unsigned framebuffer, unsigned texture) {
    (void)gl;
    GLuint f = framebuffer, t = texture;
    if (f) glDeleteFramebuffers(1, &f);
    if (t) glDeleteTextures(1, &t);
}

void *pixix_gl_get_proc_address(void *context, const char *name) {
    (void)context;
    static void *library;
    if (!library) library = dlopen("/System/Library/Frameworks/OpenGL.framework/OpenGL", RTLD_LAZY | RTLD_LOCAL);
    return library ? dlsym(library, name) : NULL;
}
