// Kleiner Kompatibilitaets-Header fuer Android-Log-Aufrufe in mobile/core (ohne Aenderung der Upstream-Quellen)
#pragma once

#include <cstdarg>
#include <cstdio>

enum android_LogPriority {
    ANDROID_LOG_UNKNOWN = 0,
    ANDROID_LOG_DEFAULT,
    ANDROID_LOG_VERBOSE,
    ANDROID_LOG_DEBUG,
    ANDROID_LOG_INFO,
    ANDROID_LOG_WARN,
    ANDROID_LOG_ERROR,
    ANDROID_LOG_FATAL,
    ANDROID_LOG_SILENT
};

static inline int __android_log_write(int /*prio*/, const char *tag, const char *text)
{
    return std::fprintf(stderr, "[%s] %s\n", tag ? tag : "orcacore", text ? text : "");
}

static inline int __android_log_print(int /*prio*/, const char *tag, const char *fmt, ...)
{
    char buf[1024];
    va_list ap;
    va_start(ap, fmt);
    std::vsnprintf(buf, sizeof(buf), fmt ? fmt : "", ap);
    va_end(ap);
    return std::fprintf(stderr, "[%s] %s\n", tag ? tag : "orcacore", buf);
}
