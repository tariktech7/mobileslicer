// Kleiner Kompatibilitaets-Header fuer <sys/system_properties.h> (Android-only in NetworkTest.cpp).
#pragma once

#define PROP_VALUE_MAX 92

static inline int __system_property_get(const char * /*name*/, char *value)
{
    if (value) value[0] = '\0';
    return 0;
}
