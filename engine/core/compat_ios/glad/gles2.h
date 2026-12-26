// iOS-Kompatibilitaets-Header fuer <glad/gles2.h>.
// iOS linkt OpenGL ES 3 direkt ueber OpenGLES.framework (kein dynamischer GLAD-Loader noetig).
#pragma once
#include <OpenGLES/ES3/gl.h>
#include <OpenGLES/ES3/glext.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*GLADapiproc)(void);
typedef GLADapiproc (*GLADloadfunc)(const char *name);

#ifndef GLAD_MAKE_VERSION
#define GLAD_MAKE_VERSION(major, minor) ((major) * 10000 + (minor))
#endif

static inline int gladLoadGLES2(GLADloadfunc) { return GLAD_MAKE_VERSION(3, 0); }
static inline int gladLoaderLoadGLES2(void) { return GLAD_MAKE_VERSION(3, 0); }
static inline void gladLoaderUnloadGLES2(void) {}

#ifdef __cplusplus
}
#endif
