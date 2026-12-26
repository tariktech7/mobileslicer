#ifndef MS_ENGINE_H
#define MS_ENGINE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/** Undurchsichtiges Handle fuer eine Engine-Instanz. */
typedef struct ms_engine ms_engine_t;

/** Fortschritts-Callback waehrend des Slicens.
 *  progress: 0..100, status: kurzer UTF-8-Text.
 *  Gibt != 0 zurueck, um den Vorgang sauber abzubrechen. */
typedef int (*ms_progress_fn)(int progress, const char* status, void* user_data);

/** Grundlegende Slice-Parameter fuer die schmale C-Schnittstelle. */
typedef struct ms_slice_options {
    double layer_height;       /* mm, z. B. 0.20 */
    double first_layer_height; /* mm, z. B. 0.20 */
    double nozzle_diameter;    /* mm, z. B. 0.40 */
    double filament_diameter;  /* mm, z. B. 1.75 */
    int wall_loops;            /* Anzahl Waende, z. B. 2 */
    int top_layers;            /* Deckschichten, z. B. 4 */
    int bottom_layers;         /* Bodenschichten, z. B. 3 */
    double infill_density;     /* 0.0 .. 1.0, z. B. 0.15 */
    double print_speed;        /* mm/s, z. B. 120.0 */
    int nozzle_temp;           /* °C, z. B. 215 */
    int bed_temp;              /* °C, z. B. 55 */
    int supports_enabled;      /* 0 = aus, 1 = an */
    int brim_enabled;          /* 0 = aus, 1 = an */
    double bed_width;          /* mm, z. B. 256.0 */
    double bed_depth;          /* mm, z. B. 256.0 */
} ms_slice_options_t;

/** Standardwerte fuer ms_slice_options_t eintragen. */
void ms_engine_default_options(ms_slice_options_t* out_options);

/** Liefert die Versionszeichenkette (Engine + Backend). */
const char* ms_engine_version(void);

/** Erzeugt eine neue Engine-Instanz. */
ms_engine_t* ms_engine_create(void);

/** Gibt eine Engine-Instanz und ihre Puffer frei. */
void ms_engine_destroy(ms_engine_t* engine);

/** Laedt ein 3D-Modell (STL, OBJ, 3MF; optional STEP).
 *  Gibt 0 bei Erfolg zurueck, sonst != 0 (Grund via ms_engine_last_error). */
int ms_engine_load_model(ms_engine_t* engine, const char* path);

/** Slicet das geladene Modell mit Optionen, Fortschritt und Abbruch.
 *  Gibt 0 bei Erfolg zurueck, 1 bei Abbruch, < 0 bei Fehler. */
int ms_engine_slice(
    ms_engine_t* engine,
    const ms_slice_options_t* options,
    ms_progress_fn progress_cb,
    void* user_data
);

/** Schreibt den zuletzt erzeugten G-Code in die angegebene Datei.
 *  Gibt 0 bei Erfolg zurueck, sonst != 0. */
int ms_engine_write_gcode(ms_engine_t* engine, const char* output_path);

/** Liefert den letzten Fehlertext (UTF-8, Eigentum bleibt bei engine). */
const char* ms_engine_last_error(const ms_engine_t* engine);

#ifdef __cplusplus
}
#endif

#endif /* MS_ENGINE_H */
