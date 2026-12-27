// C-Adapter fuer mobile/core nach app/Engine/include/orca_core.h (Ersatz fuer Jni.cpp).
// Header orca_core.h bleibt unveraendert.
#include "orca_core.h"

#include <atomic>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <string>

#include "Core.hpp"
#include "Gizmos.hpp"
#include "Host.hpp"
#include "I18n.hpp"
#include "LayersEditing.hpp"
#include "Preview.hpp"
#include "Viewport.hpp"

using orca::Viewport;
using orca::json;

namespace {

char *dup_cstr(const std::string &s)
{
    char *p = static_cast<char *>(std::malloc(s.size() + 1));
    if (!p) return nullptr;
    std::memcpy(p, s.data(), s.size());
    p[s.size()] = '\0';
    return p;
}

char *out_json(const json &j)
{
    try {
        return dup_cstr(j.dump(-1, ' ', false, json::error_handler_t::replace));
    } catch (...) {
        return nullptr;
    }
}

std::string safe_str(const char *s) { return s ? std::string(s) : std::string(); }

} // namespace

namespace orca {
extern std::atomic<bool> shift_down;
extern std::atomic<bool> single_sided_scale;
} // namespace orca

extern "C" {

void orca_string_free(char *owned)
{
    std::free(owned);
}

char *orca_init(const orca_host *host, const char *resources, const char *data, const char *language)
{
    try {
        orca::Host::attach(host);
        return out_json({{"ok", orca::Core::get().init(safe_str(resources), safe_str(data), safe_str(language))}});
    } catch (const std::exception &ex) {
        return out_json({{"error", ex.what()}});
    } catch (...) {
        return out_json({{"error", "unbekannter Fehler in orca_init"}});
    }
}

char *orca_call(const char *command, const char *args_json)
{
    const std::string cmd = safe_str(command);
    try {
        json a = args_json && args_json[0] ? json::parse(args_json, nullptr, false) : json::object();
        if (a.is_discarded() || !a.is_object()) a = json::object();
        return out_json({{"ok", orca::Core::get().call(cmd, a)}});
    } catch (const std::exception &ex) {
        orca::Host::log(cmd + ": " + ex.what());
        return out_json({{"error", ex.what()}});
    } catch (...) {
        return out_json({{"error", "unbekannter Fehler in orca_call"}});
    }
}

char *orca_pure(const char *command, const char *args_json)
{
    const std::string cmd = safe_str(command);
    try {
        json a = args_json && args_json[0] ? json::parse(args_json, nullptr, false) : json::object();
        if (a.is_discarded() || !a.is_object()) a = json::object();
        return out_json({{"ok", orca::Core::call_pure(cmd, a)}});
    } catch (const std::exception &ex) {
        return out_json({{"error", ex.what()}});
    } catch (...) {
        return out_json({{"error", "unbekannter Fehler in orca_pure"}});
    }
}

char *orca_tr(const char *text, const char *translation_context)
{
    try {
        const std::string msg = safe_str(text);
        const std::string ctx = safe_str(translation_context);
        return dup_cstr(ctx.empty() ? orca::translate(msg) : orca::translate_ctx(msg, ctx));
    } catch (...) {
        return dup_cstr(safe_str(text));
    }
}

void orca_gl_created(void)
{
    try { Viewport::get().gl_created(); } catch (...) {}
}

void orca_gl_resize(int32_t width, int32_t height)
{
    try { Viewport::get().resize(width, height); } catch (...) {}
}

bool orca_gl_draw(void)
{
    try { return Viewport::get().draw(); } catch (...) { return false; }
}

void orca_vp_orbit(double dx, double dy)
{
    try { Viewport::get().orbit(dx, dy); } catch (...) {}
}

void orca_vp_pan(double dx, double dy)
{
    try { Viewport::get().pan(dx, dy); } catch (...) {}
}

void orca_vp_zoom(double factor, double x, double y)
{
    try { Viewport::get().zoom(factor, x, y); } catch (...) {}
}

char *orca_vp_pick(double x, double y)
{
    try { return out_json(Viewport::get().pick(x, y)); } catch (...) { return nullptr; }
}

bool orca_vp_drag_start(double x, double y)
{
    try { return Viewport::get().drag_start(x, y); } catch (...) { return false; }
}

void orca_vp_drag_move(double x, double y)
{
    try { Viewport::get().drag_move(x, y); } catch (...) {}
}

int32_t orca_vp_drag_value(double *value)
{
    double v = 0;
    int32_t kind = -1;
    try { kind = orca::Gizmos::get().drag_value(v); } catch (...) {}
    if (value) *value = v;
    return kind;
}

char *orca_vp_drag_end(void)
{
    try { return out_json(Viewport::get().drag_end()); } catch (...) { return nullptr; }
}

bool orca_vp_layers_press(double x, double y)
{
    try { return orca::LayersEditing::get().press(x, y); } catch (...) { return false; }
}

void orca_vp_layers_move(double x, double y)
{
    try { orca::LayersEditing::get().move(x, y); } catch (...) {}
}

void orca_vp_layers_release(void)
{
    try { orca::LayersEditing::get().release(); } catch (...) {}
}

void orca_vp_view(const char *name)
{
    try { Viewport::get().set_view(safe_str(name)); } catch (...) {}
}

void orca_vp_zoom_to(const char *what)
{
    try { Viewport::get().zoom_to(safe_str(what)); } catch (...) {}
}

void orca_vp_preview(bool on, int32_t plate)
{
    try {
        Viewport::get().set_preview(on);
        if (on) orca::Preview::get().show_plate(plate);
    } catch (...) {}
}

void orca_preview_set(const char *args_json)
{
    try {
        json j = args_json && args_json[0] ? json::parse(args_json, nullptr, false) : json::object();
        if (!j.is_discarded()) orca::Preview::get().set(j);
    } catch (...) {}
}

char *orca_vp_overlay(void)
{
    try { return out_json(Viewport::get().overlay()); } catch (...) { return nullptr; }
}

void orca_vp_ui_scale(float scale)
{
    try { orca::Gizmos::get().set_ui_scale(scale); } catch (...) {}
}

void orca_vp_shift(bool down)
{
    orca::shift_down = down;
}

void orca_vp_single_sided(bool on)
{
    orca::single_sided_scale = on;
}

bool orca_vp_com_tap(double x, double y)
{
    try { return Viewport::get().center_of_mass_tap(x, y); } catch (...) { return false; }
}

bool orca_vp_nav_touch(float x, float y, int32_t action)
{
    try { return Viewport::get().navigator_touch(x, y, action); } catch (...) { return false; }
}

bool orca_vp_paint_tap(double x, double y)
{
    try { return Viewport::get().paint_tap(x, y); } catch (...) { return false; }
}

} // extern "C"
