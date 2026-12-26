// iOS-Kompatibilitaets-Header fuer <EGL/egl.h>.
// iOS nutzt EAGLContext (OpenGLES.framework) statt EGL.
// Thumbnails.cpp rendert offscreen in ein eigenes FBO/Renderbuffer, sodass
// ein eigener EAGLContext (ohne Pbuffer-Surface) alle Vorschaubilder erzeugt.
#pragma once
#include <cstdint>

typedef int32_t EGLint;
typedef unsigned int EGLBoolean;
typedef void *EGLDisplay;
typedef void *EGLContext;
typedef void *EGLSurface;
typedef void *EGLConfig;

#define EGL_FALSE 0
#define EGL_TRUE  1
#define EGL_DEFAULT_DISPLAY ((void *)0)
#define EGL_NO_DISPLAY ((EGLDisplay)0)
#define EGL_NO_CONTEXT ((EGLContext)0)
#define EGL_NO_SURFACE ((EGLSurface)0)
#define EGL_SURFACE_TYPE 0x3033
#define EGL_PBUFFER_BIT  0x0001
#define EGL_RENDERABLE_TYPE 0x3040
#define EGL_RED_SIZE   0x3024
#define EGL_GREEN_SIZE 0x3023
#define EGL_BLUE_SIZE  0x3022
#define EGL_ALPHA_SIZE 0x3021
#define EGL_DEPTH_SIZE 0x3025
#define EGL_WIDTH  0x3057
#define EGL_HEIGHT 0x3056
#define EGL_CONTEXT_CLIENT_VERSION 0x3098
#define EGL_NONE   0x3038

#ifdef __cplusplus
extern "C" {
#endif

EGLContext ms_ios_current_eagl_context(void);
EGLContext ms_ios_create_eagl_context(void);
EGLBoolean ms_ios_make_eagl_context_current(EGLContext ctx);
void       ms_ios_destroy_eagl_context(EGLContext ctx);

static inline EGLContext eglGetCurrentContext(void) { return ms_ios_current_eagl_context(); }
static inline EGLDisplay eglGetCurrentDisplay(void) { return EGL_NO_DISPLAY; }
static inline EGLDisplay eglGetDisplay(void *) { return (EGLDisplay)(uintptr_t)1; }
static inline EGLBoolean eglInitialize(EGLDisplay dpy, EGLint *major, EGLint *minor) {
    if (dpy == EGL_NO_DISPLAY) return EGL_FALSE;
    if (major) *major = 1;
    if (minor) *minor = 4;
    return EGL_TRUE;
}
static inline EGLBoolean eglChooseConfig(EGLDisplay dpy, const EGLint *, EGLConfig *configs, EGLint config_size, EGLint *num) {
    if (dpy == EGL_NO_DISPLAY || !num) return EGL_FALSE;
    if (configs && config_size >= 1) configs[0] = (EGLConfig)(uintptr_t)1;
    *num = 1;
    return EGL_TRUE;
}
/* Offscreen-Thumbnails nutzen eigene FBOs + Renderbuffer, daher Sentinel-Surface. */
static inline EGLSurface eglCreatePbufferSurface(EGLDisplay dpy, EGLConfig, const EGLint *) {
    return dpy == EGL_NO_DISPLAY ? EGL_NO_SURFACE : (EGLSurface)(uintptr_t)1;
}
static inline EGLContext eglCreateContext(EGLDisplay dpy, EGLConfig, EGLContext, const EGLint *) {
    return dpy == EGL_NO_DISPLAY ? EGL_NO_CONTEXT : ms_ios_create_eagl_context();
}
static inline EGLBoolean eglMakeCurrent(EGLDisplay, EGLSurface, EGLSurface, EGLContext ctx) {
    return ms_ios_make_eagl_context_current(ctx);
}
static inline EGLBoolean eglDestroyContext(EGLDisplay, EGLContext ctx) {
    ms_ios_destroy_eagl_context(ctx);
    return EGL_TRUE;
}
static inline EGLBoolean eglSwapInterval(EGLDisplay, EGLint) { return EGL_FALSE; }
static inline EGLint eglGetError(void) { return 0x3000; }

#ifdef __cplusplus
}
#endif
