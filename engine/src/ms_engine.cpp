#include "ms_engine.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <exception>
#include <filesystem>
#include <fstream>
#include <memory>
#include <sstream>
#include <string>

#ifdef MS_ENGINE_USE_LIBSLIC3R
#include "libslic3r/GCode/GCodeProcessor.hpp"
#include "libslic3r/Model.hpp"
#include "libslic3r/Print.hpp"
#include "libslic3r/PrintConfig.hpp"
#include "libslic3r/Utils.hpp"
#endif

struct ms_engine {
    std::string last_error;
    std::string model_path;
    std::string gcode_buffer;
    std::string gcode_file;
    std::atomic<bool> cancel_requested{false};
    bool has_model = false;
    bool has_gcode = false;
#ifdef MS_ENGINE_USE_LIBSLIC3R
    Slic3r::Model model;
#endif
};

static void set_error(ms_engine_t* e, const std::string& msg) {
    if (e) e->last_error = msg;
}

extern "C" {

void ms_engine_default_options(ms_slice_options_t* out_options) {
    if (!out_options) return;
    std::memset(out_options, 0, sizeof(*out_options));
    out_options->layer_height = 0.20;
    out_options->first_layer_height = 0.20;
    out_options->nozzle_diameter = 0.40;
    out_options->filament_diameter = 1.75;
    out_options->wall_loops = 2;
    out_options->top_layers = 4;
    out_options->bottom_layers = 3;
    out_options->infill_density = 0.15;
    out_options->print_speed = 120.0;
    out_options->nozzle_temp = 215;
    out_options->bed_temp = 55;
    out_options->supports_enabled = 0;
    out_options->brim_enabled = 0;
    out_options->bed_width = 256.0;
    out_options->bed_depth = 256.0;
}

const char* ms_engine_version(void) {
#ifdef MS_ENGINE_USE_LIBSLIC3R
    return "MobileSlicer Engine 0.1.0 (libslic3r Orca 1ee0b730)";
#else
    return "MobileSlicer Engine 0.1.0 (stub - libslic3r disabled)";
#endif
}

ms_engine_t* ms_engine_create(void) {
    try {
        return new ms_engine();
    } catch (...) {
        return nullptr;
    }
}

void ms_engine_destroy(ms_engine_t* engine) {
    delete engine;
}

int ms_engine_load_model(ms_engine_t* engine, const char* path) {
    if (!engine) return -1;
    if (!path || !path[0]) {
        set_error(engine, "Dateipfad ist leer.");
        return -2;
    }
    if (!std::filesystem::exists(path)) {
        set_error(engine, std::string("Datei nicht gefunden: ") + path);
        return -3;
    }
#ifdef MS_ENGINE_USE_LIBSLIC3R
    try {
        engine->model = Slic3r::Model::read_from_file(path);
        if (engine->model.objects.empty()) {
            set_error(engine, "Modell enthaelt keine Objekte.");
            engine->has_model = false;
            return -4;
        }
        engine->model.add_default_instances();
        engine->model_path = path;
        engine->has_model = true;
        engine->has_gcode = false;
        engine->last_error.clear();
        return 0;
    } catch (const std::exception& ex) {
        set_error(engine, std::string("Laden fehlgeschlagen: ") + ex.what());
        engine->has_model = false;
        return -5;
    }
#else
    set_error(engine, "libslic3r ist in diesem Build deaktiviert.");
    return -10;
#endif
}

int ms_engine_slice(
    ms_engine_t* engine,
    const ms_slice_options_t* options,
    ms_progress_fn progress_cb,
    void* user_data
) {
    if (!engine) return -1;
    if (!engine->has_model) {
        set_error(engine, "Kein Modell geladen.");
        return -2;
    }

    ms_slice_options_t opt;
    if (options) {
        opt = *options;
    } else {
        ms_engine_default_options(&opt);
    }

    engine->cancel_requested.store(false);

#ifdef MS_ENGINE_USE_LIBSLIC3R
    try {
        auto config = Slic3r::DynamicPrintConfig::full_print_config();
        Slic3r::ConfigSubstitutionContext subst(Slic3r::ForwardCompatibilitySubstitutionRule::EnableSilent);
        auto set_kv = [&](const char* k, const std::string& v) {
            config.set_deserialize(k, v, subst);
        };
        set_kv("layer_height", std::to_string(opt.layer_height));
        set_kv("initial_layer_print_height", std::to_string(opt.first_layer_height));
        set_kv("nozzle_diameter", std::to_string(opt.nozzle_diameter));
        set_kv("filament_diameter", std::to_string(opt.filament_diameter));
        set_kv("wall_loops", std::to_string(std::max(1, opt.wall_loops)));
        set_kv("top_shell_layers", std::to_string(std::max(0, opt.top_layers)));
        set_kv("bottom_shell_layers", std::to_string(std::max(0, opt.bottom_layers)));
        double infill_pct = std::clamp(opt.infill_density * 100.0, 0.0, 100.0);
        set_kv("sparse_infill_density", std::to_string(infill_pct) + "%");
        set_kv("outer_wall_speed", std::to_string(std::max(10.0, opt.print_speed)));
        set_kv("inner_wall_speed", std::to_string(std::max(10.0, opt.print_speed)));
        set_kv("sparse_infill_speed", std::to_string(std::max(10.0, opt.print_speed)));
        set_kv("nozzle_temperature", std::to_string(opt.nozzle_temp));
        set_kv("nozzle_temperature_initial_layer", std::to_string(opt.nozzle_temp));
        set_kv("textured_plate_temp", std::to_string(opt.bed_temp));
        set_kv("textured_plate_temp_initial_layer", std::to_string(opt.bed_temp));
        set_kv("enable_support", opt.supports_enabled ? "1" : "0");
        set_kv("brim_type", opt.brim_enabled ? "outer_only" : "no_brim");
        // Minimale Gueltigkeits-Defaults fuer Stand-alone-Slicing ohne Druckerprofil
        set_kv("layer_change_gcode", "G92 E0");
        set_kv("machine_start_gcode",
               "M140 S[bed_temperature_initial_layer_single]\n"
               "M104 S[nozzle_temperature_initial_layer]\n"
               "G28\n"
               "G92 E0");
        set_kv("machine_end_gcode",
               "M104 S0\n"
               "M140 S0\n"
               "G28 X0 Y0");
        config.normalize_fdm();

        // Modell auf Bettmitte platzieren und auf Z=0 ablegen
        Slic3r::Model model_copy = engine->model;
        for (Slic3r::ModelObject* obj : model_copy.objects) {
            obj->ensure_on_bed();
            auto bb = obj->bounding_box_exact();
            auto center = bb.center();
            for (Slic3r::ModelInstance* inst : obj->instances) {
                auto off = inst->get_offset();
                off.x() = opt.bed_width * 0.5 - center.x();
                off.y() = opt.bed_depth * 0.5 - center.y();
                inst->set_offset(off);
            }
        }
        model_copy.center_instances_around_point(Slic3r::Vec2d(opt.bed_width * 0.5, opt.bed_depth * 0.5));

        Slic3r::Print print;
        print.set_status_callback([&](const Slic3r::PrintBase::SlicingStatus& st) {
            if (progress_cb) {
                int stop = progress_cb(st.percent, st.text.c_str(), user_data);
                if (stop != 0) engine->cancel_requested.store(true);
            }
        });
        print.set_cancel_callback([&]() {
            return engine->cancel_requested.load();
        });

        if (progress_cb && progress_cb(5, "Konfiguration wird angewendet", user_data) != 0) {
            return 1;
        }

        print.apply(model_copy, config);
        auto invalid = print.validate();
        if (!invalid.string.empty()) {
            set_error(engine, "Ungueltige Konfiguration: " + invalid.string);
            return -3;
        }

        if (engine->cancel_requested.load()) return 1;

        print.process();
        if (engine->cancel_requested.load()) return 1;

        std::filesystem::path tmp_path = std::filesystem::temp_directory_path() / "ms_engine_out.gcode";
        Slic3r::GCodeProcessorResult result;
        engine->gcode_file = print.export_gcode(tmp_path.string(), &result);
        engine->has_gcode = !engine->gcode_file.empty() && std::filesystem::exists(engine->gcode_file);
        if (!engine->has_gcode) {
            set_error(engine, "G-Code konnte nicht erzeugt werden.");
            return -4;
        }
        if (progress_cb) progress_cb(100, "Fertig", user_data);
        engine->last_error.clear();
        return 0;
    } catch (const Slic3r::CanceledException&) {
        set_error(engine, "Slicen abgebrochen.");
        return 1;
    } catch (const std::exception& ex) {
        set_error(engine, std::string("Slicen fehlgeschlagen: ") + ex.what());
        return -5;
    }
#else
    set_error(engine, "libslic3r ist in diesem Build deaktiviert.");
    return -10;
#endif
}

int ms_engine_write_gcode(ms_engine_t* engine, const char* output_path) {
    if (!engine) return -1;
    if (!output_path || !output_path[0]) {
        set_error(engine, "Ausgabepfad ist leer.");
        return -2;
    }
    if (!engine->has_gcode) {
        set_error(engine, "Kein G-Code vorhanden. Zuerst ms_engine_slice aufrufen.");
        return -3;
    }
    try {
        std::ifstream in(engine->gcode_file, std::ios::binary);
        std::ofstream out(output_path, std::ios::binary);
        if (!in || !out) {
            set_error(engine, std::string("G-Code-Datei konnte nicht geschrieben werden: ") + output_path);
            return -4;
        }
        out << in.rdbuf();
        out.close();
        engine->last_error.clear();
        return 0;
    } catch (const std::exception& ex) {
        set_error(engine, std::string("Schreiben fehlgeschlagen: ") + ex.what());
        return -5;
    }
}

const char* ms_engine_last_error(const ms_engine_t* engine) {
    if (!engine) return "engine is null";
    return engine->last_error.c_str();
}

} // extern "C"
