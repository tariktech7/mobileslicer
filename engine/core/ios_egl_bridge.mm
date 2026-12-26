// EAGLContext-Bruecke fuer iOS OpenGL ES 3:
// 1. Shaders.cpp fragt eglGetCurrentContext() als Cache-Key ab.
// 2. Thumbnails.cpp erzeugt auf seinem GLWorker-Thread einen eigenen
//    Offscreen-EAGLContext fuer echte FBO-Vorschaubilder (u. a. Bambu Handy).
// 3. Hintergrund-Sperre (ms_ios_gl_set_background): haelt Offscreen-GL im Hintergrund an
//    und schliesst offene Befehle mit glFinish() ab, damit iOS die App nicht beendet.
#import <OpenGLES/EAGL.h>
#import <OpenGLES/ES3/gl.h>
#include <pthread.h>
#include <atomic>

static pthread_mutex_t g_bg_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t  g_bg_cv = PTHREAD_COND_INITIALIZER;
static bool            g_in_background = false;

extern "C" void ms_ios_gl_set_background(int paused)
{
    pthread_mutex_lock(&g_bg_mu);
    g_in_background = (paused != 0);
    if (!g_in_background) {
        pthread_cond_broadcast(&g_bg_cv);
    }
    pthread_mutex_unlock(&g_bg_mu);

    if (paused != 0) {
        EAGLContext *cur = [EAGLContext currentContext];
        if (cur) {
            glFinish();
        }
    }
}

static void wait_if_background(void)
{
    pthread_mutex_lock(&g_bg_mu);
    while (g_in_background) {
        pthread_cond_wait(&g_bg_cv, &g_bg_mu);
    }
    pthread_mutex_unlock(&g_bg_mu);
}

extern "C" void *ms_ios_current_eagl_context(void)
{
    return (__bridge void *)[EAGLContext currentContext];
}

extern "C" void *ms_ios_create_eagl_context(void)
{
    wait_if_background();
    EAGLContext *ctx = [[EAGLContext alloc] initWithAPI:kEAGLRenderingAPIOpenGLES3];
    if (!ctx) return nullptr;
    return (__bridge_retained void *)ctx;
}

extern "C" unsigned int ms_ios_make_eagl_context_current(void *ctx)
{
    if (!ctx) {
        return [EAGLContext setCurrentContext:nil] ? 1u : 0u;
    }
    wait_if_background();
    EAGLContext *eagl = (__bridge EAGLContext *)ctx;
    return [EAGLContext setCurrentContext:eagl] ? 1u : 0u;
}

extern "C" void ms_ios_destroy_eagl_context(void *ctx)
{
    if (!ctx) return;
    EAGLContext *eagl = (__bridge_transfer EAGLContext *)ctx;
    if ([EAGLContext currentContext] == eagl) {
        glFinish();
        [EAGLContext setCurrentContext:nil];
    }
    eagl = nil;
}
