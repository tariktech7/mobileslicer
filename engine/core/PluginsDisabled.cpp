// Python-freier Ersatz fuer Plugins.cpp und PluginsUi.cpp (Auftrag 10, Punkt 3).
// Alle Python-/Plugin-Befehle liefern einen klaren Fehler statt abzustuerzen.
#include <GLES3/gl3.h>

#include <atomic>
#include <functional>
#include <memory>
#include <mutex>
#include <string>

#include "Core.hpp"
#include "Host.hpp"
#include "Plater.hpp"
#include "slic3r/GUI/GUI.hpp"
#include "slic3r/GUI/GUI_App.hpp"
#include "slic3r/GUI/NotificationManager.hpp"
#include "slic3r/GUI/OpenGLManager.hpp"
#include "slic3r/GUI/Plater.hpp"
#include "slic3r/GUI/WebDialog.hpp"
#include "slic3r/GUI/Widgets/WebViewHostDialog.hpp"
#include "slic3r/Utils/BBLNetworkPlugin.hpp"
#include "slic3r/plugin/host/PluginPages.hpp"
#include "wx/app.h"
#include "wx/evtloop.h"
#include "wx/filedlg.h"
#include "wx/progdlg.h"

namespace orca {

static constexpr const char *kPluginsDisabledMsg = "Python-Plugins sind in diesem Build deaktiviert.";

Slic3r::PluginPages &plugin_pages()
{
    static Slic3r::PluginPages pages;
    return pages;
}

void plugins_cloud_user(const std::string &) {}
void plugins_cloud_logout() {}
void plugins_cloud_fetch() {}
void plugins_init() {}

static Slic3r::GUI::OpenGLManager::GLInfo g_gl_info;

void plugins_gl_created()
{
    auto str = [](GLenum e) {
        const GLubyte *s = glGetString(e);
        return s ? std::string(reinterpret_cast<const char *>(s)) : std::string();
    };
    g_gl_info.m_vendor   = str(GL_VENDOR);
    g_gl_info.m_renderer = str(GL_RENDERER);
    g_gl_info.m_version  = str(GL_VERSION);
    g_gl_info.m_glsl     = str(GL_SHADING_LANGUAGE_VERSION);
}

// Stellt sicher, dass das Bambu-Netzwerk-Plugin sauber als deaktiviert linkt (ohne Binärdatei).
// (Definiert ausserhalb namespace orca in global/Slic3r unten.)

static json disabled_err(const json &)
{
    throw CommandError(kPluginsDisabledMsg);
}

static Commands reg_disabled({
    {"plugins.status", disabled_err},
    {"plugins.pages", disabled_err},
    {"plugins.page_open", disabled_err},
    {"plugins.page_message", disabled_err},
    {"plugins.page_close", disabled_err},
    {"plugins.refresh", disabled_err},
    {"plugins.open_hub", disabled_err},
    {"plugins.install_local", disabled_err},
    {"plugins.pick", disabled_err},
    {"plugins.window_message", disabled_err},
    {"plugins.window_close", disabled_err},
    {"plugins.dock_message", disabled_err},
    {"plugins.dock_close", disabled_err},
    {"plugins.progress_cancel", disabled_err},
    {"plugins.notification_click", disabled_err},
});

namespace webdlg {

std::unique_ptr<Slic3r::GUI::WebViewHostDialog> make_plugins_dialog() { return nullptr; }
std::unique_ptr<Slic3r::GUI::WebViewHostDialog> make_terminal_dialog() { return nullptr; }
std::unique_ptr<Slic3r::GUI::WebViewHostDialog> make_plugins_config_dialog(const std::string &, const std::string &) { return nullptr; }
std::string plugins_config_result(Slic3r::GUI::WebViewHostDialog *) { return {}; }

} // namespace webdlg

} // namespace orca

namespace Slic3r {

BBLNetworkPlugin &BBLNetworkPlugin::instance()
{
    static BBLNetworkPlugin p;
    return p;
}

void PluginPages::on_cap_register(const PluginCapabilityId &) {}
void PluginPages::on_cap_deregister(const PluginCapabilityId &) {}
void PluginPages::on_plugin_register(const std::string &) {}
void PluginPages::on_plugin_deregister(const std::string &) {}
void PluginPages::set_visible_page_count(int) {}
void PluginPages::select_page(const PluginCapabilityId &) {}

namespace GUI {

void GUI_App::open_terminal_dialog()
{
    orca::Host::event("toast", {{"text", orca::kPluginsDisabledMsg}});
}

void desktop_open_any_folder(const std::string &path)
{
    orca::Host::event("toast", {{"text", path}});
}

Model &Plater::model() { return orca::Plater::get().model(); }

void NotificationManager::push_notification(NotificationType, NotificationLevel level, const std::string &text,
                                            const std::string &hypertext, std::function<bool(wxEvtHandler *)>, int)
{
    const char *lvl = level == NotificationLevel::ImportantNotificationLevel ? "error"
                    : level == NotificationLevel::WarningNotificationLevel   ? "warning"
                    : "info";
    orca::Host::event("plugin_notification", {{"level", lvl}, {"text", text}, {"hypertext", hypertext}});
}

} // namespace GUI
} // namespace Slic3r

// --- wx stand-ins (aus PluginsUi.cpp uebernommen, ohne Python/WebView) ---
wxApp *wxApp::GetInstance() { return &Slic3r::GUI::wxGetApp(); }
wxApp *wxTheApp = wxApp::GetInstance();

void wx_call_after(std::function<void()> fn) { orca::Core::call_after(std::move(fn)); }

int wxEventLoop::Run()
{
    m_running = true;
    while (m_running) orca::Core::pump_call_after(100);
    return 0;
}

static std::atomic<int> g_progress_next{100000};

wxProgressDialog::wxProgressDialog(const wxString &title, const wxString &message, int maximum, wxWindow *, int style)
    : m_id(g_progress_next++), m_title(title), m_message(message), m_maximum(maximum), m_style(style)
{
    orca::Host::event("plugin_progress", {{"id", m_id}, {"open", true}, {"title", m_title}, {"message", m_message}, {"value", 0},
                                          {"maximum", m_maximum}, {"pulsing", true}, {"can_abort", false}});
}

wxProgressDialog::~wxProgressDialog() { orca::Host::event("plugin_progress", {{"id", m_id}, {"open", false}}); }

bool wxProgressDialog::Pulse(const wxString &message, bool *)
{
    if (!message.empty()) m_message = message;
    return true;
}

bool wxProgressDialog::Update(int value, const wxString &message, bool *)
{
    if (!message.empty()) m_message = message;
    orca::Host::event("plugin_progress", {{"id", m_id}, {"open", true}, {"title", m_title}, {"message", m_message}, {"value", value},
                                          {"maximum", m_maximum}, {"pulsing", false}, {"can_abort", false}});
    return true;
}

int wxFileDialog::ShowModal()
{
    const nlohmann::json r = orca::Host::ask({{"kind", "open_file"}, {"title", m_message.ToStdString()}, {"wildcard", m_wildcard.ToStdString()}});
    m_path = r.value("path", std::string());
    return m_path.empty() ? wxID_CANCEL : wxID_OK;
}
