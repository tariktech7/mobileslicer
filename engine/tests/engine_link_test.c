#include "ms_engine.h"

#include <stdio.h>

static int on_progress(int progress, const char* status, void* user_data) {
    (void)user_data;
    printf("  [%3d%%] %s\n", progress, status ? status : "");
    return 0;
}

int main(int argc, char** argv) {
    printf("Engine: %s\n", ms_engine_version());

    ms_engine_t* eng = ms_engine_create();
    if (!eng) {
        fprintf(stderr, "ms_engine_create fehlgeschlagen\n");
        return 1;
    }

    if (argc < 3) {
        printf("Link-Test OK (keine STL/G-Code-Pfade uebergeben).\n");
        ms_engine_destroy(eng);
        return 0;
    }

    const char* stl_path = argv[1];
    const char* gcode_path = argv[2];

    ms_slice_options_t opt;
    ms_engine_default_options(&opt);

    if (ms_engine_load_model(eng, stl_path) != 0) {
        fprintf(stderr, "Laden fehlgeschlagen: %s\n", ms_engine_last_error(eng));
        ms_engine_destroy(eng);
        return 2;
    }
    int rc = ms_engine_slice(eng, &opt, on_progress, NULL);
    if (rc != 0) {
        fprintf(stderr, "Slicen fehlgeschlagen (rc=%d): %s\n", rc, ms_engine_last_error(eng));
        ms_engine_destroy(eng);
        return 3;
    }
    if (ms_engine_write_gcode(eng, gcode_path) != 0) {
        fprintf(stderr, "Schreiben fehlgeschlagen: %s\n", ms_engine_last_error(eng));
        ms_engine_destroy(eng);
        return 4;
    }

    printf("Erfolg: G-Code nach %s geschrieben.\n", gcode_path);
    ms_engine_destroy(eng);
    return 0;
}
