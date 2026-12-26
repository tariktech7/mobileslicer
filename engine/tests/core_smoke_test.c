/* Reines C-Testprogramm gegen app/Engine/include/orca_core.h ohne Fenster. */
#include "orca_core.h"

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef struct {
    pthread_mutex_t mu;
    pthread_cond_t  cv;
    int             slice_done;
    int             slice_events;
    int             slice_canceled;
    int             slice_error;
    char            last_slice_json[16384];
} test_state_t;

static char *dup_str(const char *s) {
    size_t n = strlen(s);
    char *p = (char *)malloc(n + 1);
    if (p) memcpy(p, s, n + 1);
    return p;
}

static void write_initial_conf(const char *data_dir) {
    char conf_path[2048];
    snprintf(conf_path, sizeof(conf_path), "%s/MobileSlicer.conf", data_dir);
    FILE *f = fopen(conf_path, "r");
    if (f) {
        fclose(f);
        return;
    }
    f = fopen(conf_path, "w");
    if (!f) return;
    /* Aktiviert das Herstellerpaket BBL mit Bambu Lab H2D (0.4 mm Duese) */
    fputs("{\n"
          "  \"header\": \"MobileSlicer 2.3.1\",\n"
          "  \"models\": [\n"
          "    {\n"
          "      \"model\": \"Bambu Lab H2D\",\n"
          "      \"nozzle_diameter\": \"0.4\",\n"
          "      \"vendor\": \"BBL\"\n"
          "    }\n"
          "  ],\n"
          "  \"presets\": {\n"
          "    \"machine\": \"Bambu Lab H2D 0.4 nozzle\"\n"
          "  }\n"
          "}\n", f);
    fclose(f);
}

static void on_event(void *ctx, const char *kind, const char *data_json) {
    test_state_t *st = (test_state_t *)ctx;
    if (!kind) return;
    if (strcmp(kind, "slice") == 0 && data_json) {
        pthread_mutex_lock(&st->mu);
        st->slice_events++;
        if (strstr(data_json, "\"state\":\"error\"")) st->slice_error = 1;
        if (strlen(data_json) < sizeof(st->last_slice_json)) {
            strcpy(st->last_slice_json, data_json);
        }
        pthread_mutex_unlock(&st->mu);
        if (st->slice_events <= 5 || strstr(data_json, "\"percent\":100") || strstr(data_json, "cancel") || strstr(data_json, "error") || strstr(data_json, "done")) {
            printf("  [event slice #%d] %.240s\n", st->slice_events, data_json);
            fflush(stdout);
        }
    } else if (strcmp(kind, "slice_finished") == 0) {
        pthread_mutex_lock(&st->mu);
        st->slice_done = 1;
        if (data_json && strstr(data_json, "true")) st->slice_canceled = 1;
        pthread_cond_broadcast(&st->cv);
        pthread_mutex_unlock(&st->mu);
        printf("  [event slice_finished] %s\n", data_json ? data_json : "{}");
        fflush(stdout);
    }
}

static char *on_ask(void *ctx, const char *request_json) {
    (void)ctx;
    printf("  [ask] %.260s\n", request_json ? request_json : "{}");
    fflush(stdout);
    if (request_json) {
        const char *id_pos = strstr(request_json, "\"id\":");
        if (id_pos) {
            int btn_id = atoi(id_pos + 5);
            char buf[64];
            snprintf(buf, sizeof(buf), "{\"id\":%d}", btn_id);
            return dup_str(buf);
        }
    }
    return dup_str("{}");
}

static void on_log(void *ctx, const char *msg) {
    (void)ctx;
    if (msg && msg[0]) fprintf(stderr, "  [core-log] %s\n", msg);
}

static int wait_slice(test_state_t *st, int timeout_sec) {
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    ts.tv_sec += timeout_sec;
    pthread_mutex_lock(&st->mu);
    while (!st->slice_done) {
        int rc = pthread_cond_timedwait(&st->cv, &st->mu, &ts);
        if (rc != 0) break;
    }
    int done = st->slice_done;
    pthread_mutex_unlock(&st->mu);
    return done;
}

static void reset_slice(test_state_t *st) {
    pthread_mutex_lock(&st->mu);
    st->slice_done = 0;
    st->slice_events = 0;
    st->slice_canceled = 0;
    st->slice_error = 0;
    st->last_slice_json[0] = '\0';
    pthread_mutex_unlock(&st->mu);
}

static char *call_checked(const char *cmd, const char *args, int allow_error) {
    char *res = orca_call(cmd, args ? args : "{}");
    if (!res) {
        fprintf(stderr, "FEHLER: %s gab NULL zurueck\n", cmd);
        exit(10);
    }
    int is_err = strncmp(res, "{\"error\"", 8) == 0;
    if (is_err && !allow_error) {
        fprintf(stderr, "FEHLER bei %s(%s): %s\n", cmd, args ? args : "{}", res);
        orca_string_free(res);
        exit(11);
    }
    return res;
}

int main(int argc, char **argv) {
    if (argc < 2) {
        printf("core_smoke_test (link-only OK)\n");
        return 0;
    }
    if (argc < 6) {
        fprintf(stderr, "Usage: %s <resources> <data> <cube.stl> <out.gcode.3mf> <out_project.3mf>\n", argv[0]);
        return 2;
    }
    const char *res_dir = argv[1];
    const char *data_dir = argv[2];
    const char *stl_path = argv[3];
    const char *sliced_3mf = argv[4];
    const char *proj_3mf = argv[5];

    write_initial_conf(data_dir);

    test_state_t st;
    memset(&st, 0, sizeof(st));
    pthread_mutex_init(&st.mu, NULL);
    pthread_cond_init(&st.cv, NULL);

    orca_host host = { &st, on_event, on_ask, on_log };
    char *r = orca_init(&host, res_dir, data_dir, "de");
    printf("1. orca_init: %s\n", r ? r : "NULL");
    fflush(stdout);
    if (!r || strncmp(r, "{\"error\"", 8) == 0) return 3;
    orca_string_free(r);

    /* Plugin-Befehl muss klaren Fehler liefern und nicht abstuerzen */
    r = call_checked("plugins.status", "{}", 1);
    printf("2. plugins.status (erwartet Fehler): %s\n", r);
    fflush(stdout);
    if (strncmp(r, "{\"error\"", 8) != 0) return 4;
    orca_string_free(r);

    /* Drucker: Bambu Lab H2D 0.4 nozzle */
    r = call_checked("presets.select", "{\"type\":\"printer\",\"name\":\"Bambu Lab H2D 0.4 nozzle\"}", 0);
    printf("3. presets.select printer: %.240s\n", r);
    fflush(stdout);
    orca_string_free(r);

    /* Filament: Bambu PLA Basic @BBL H2D (oder Generic PLA @BBL H2D) */
    r = call_checked("presets.select", "{\"type\":\"filament\",\"slot\":0,\"name\":\"Bambu PLA Basic @BBL H2D\"}", 1);
    if (strncmp(r, "{\"error\"", 8) == 0) {
        orca_string_free(r);
        r = call_checked("presets.select", "{\"type\":\"filament\",\"slot\":0,\"name\":\"Generic PLA @BBL H2D\"}", 0);
    }
    printf("4. presets.select filament: %.240s\n", r);
    fflush(stdout);
    orca_string_free(r);

    /* Prozessprofil: 0.20mm Standard @BBL H2D */
    r = call_checked("presets.select", "{\"type\":\"print\",\"name\":\"0.20mm Standard @BBL H2D\"}", 1);
    printf("5. presets.select print: %.240s\n", r);
    fflush(stdout);
    orca_string_free(r);

    /* Aktuellen Preset-Status ausgeben */
    r = call_checked("presets.state", "{}", 0);
    printf("6. presets.state: %.420s\n", r);
    fflush(stdout);
    orca_string_free(r);

    /* Neues Projekt + STL laden */
    r = call_checked("project.new", "{}", 0);
    orca_string_free(r);

    char args[2048];
    snprintf(args, sizeof(args), "{\"paths\":[\"%s\"]}", stl_path);
    r = call_checked("project.load", args, 0);
    printf("7. project.load STL: %.240s\n", r);
    fflush(stdout);
    orca_string_free(r);

    /* Verschieben (key: "obj", "inst", "offset") */
    r = call_checked("object.transform", "{\"obj\":0,\"inst\":0,\"offset\":[180,160,10]}", 0);
    printf("8. object.transform: %.240s\n", r);
    fflush(stdout);
    orca_string_free(r);

    /* Einstellung aendern (config.set) */
    r = call_checked("config.set", "{\"type\":\"print\",\"key\":\"sparse_infill_density\",\"value\":\"20%\"}", 0);
    printf("9. config.set (sparse_infill_density=20%%): %.180s\n", r);
    fflush(stdout);
    orca_string_free(r);

    /* Slicen mit Fortschritt */
    reset_slice(&st);
    r = call_checked("slice.start", "{\"plate\":0}", 0);
    printf("10. slice.start: %s\n", r);
    fflush(stdout);
    orca_string_free(r);
    if (!wait_slice(&st, 120)) {
        fprintf(stderr, "FEHLER: Timeout beim Slicen\n");
        return 12;
    }
    printf("    slice events=%d error=%d last=%.360s\n", st.slice_events, st.slice_error, st.last_slice_json);
    fflush(stdout);
    if (st.slice_error) {
        fprintf(stderr, "FEHLER: Slicen meldete Fehler!\n");
        return 13;
    }

    /* Export .gcode.3mf und Projekt-3MF */
    snprintf(args, sizeof(args), "{\"path\":\"%s\",\"plate\":0}", sliced_3mf);
    r = call_checked("project.export_sliced", args, 0);
    printf("11. project.export_sliced: %s\n", r);
    fflush(stdout);
    orca_string_free(r);

    snprintf(args, sizeof(args), "{\"path\":\"%s\"}", proj_3mf);
    r = call_checked("project.save", args, 0);
    printf("12. project.save: %.180s\n", r);
    fflush(stdout);
    orca_string_free(r);

    /* Abbruch testen */
    reset_slice(&st);
    r = call_checked("slice.start", "{\"plate\":0}", 1);
    orca_string_free(r);
    r = call_checked("slice.cancel", "{}", 1);
    printf("13. slice.cancel: %s\n", r);
    fflush(stdout);
    orca_string_free(r);
    wait_slice(&st, 60);
    printf("    cancel done=%d canceled=%d\n", st.slice_done, st.slice_canceled);
    fflush(stdout);

    /* Projekt-3MF wieder laden */
    r = call_checked("project.new", "{}", 0);
    orca_string_free(r);
    snprintf(args, sizeof(args), "{\"paths\":[\"%s\"]}", proj_3mf);
    r = call_checked("project.load", args, 0);
    printf("14. project.load (Projekt-3MF): %.240s\n", r);
    fflush(stdout);
    orca_string_free(r);

    /* Exportierte .gcode.3mf wieder laden */
    r = call_checked("project.new", "{}", 0);
    orca_string_free(r);
    snprintf(args, sizeof(args), "{\"paths\":[\"%s\"]}", sliced_3mf);
    r = call_checked("project.load", args, 1);
    printf("15. project.load (.gcode.3mf): %.240s\n", r);
    fflush(stdout);
    orca_string_free(r);

    /* Uebersetzung pruefen */
    r = orca_tr("Cancel", NULL);
    printf("16. orca_tr('Cancel'): %s\n", r ? r : "NULL");
    fflush(stdout);
    if (r) orca_string_free(r);

    printf("CORE_SMOKE_TEST_DONE\n");
    fflush(stdout);
    return 0;
}
