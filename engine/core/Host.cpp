#include "Host.hpp"

#include <cstdio>
#include <cstdlib>
#include <mutex>

#include "slic3r/GUI/I18N.hpp"
#include "slic3r/GUI/MsgDialog.hpp"

namespace orca {

static std::mutex g_host_mutex;
static orca_host  g_host{nullptr, nullptr, nullptr, nullptr};

void Host::attach(const orca_host *host)
{
    std::lock_guard<std::mutex> lock(g_host_mutex);
    if (host) {
        g_host = *host;
    } else {
        g_host = orca_host{nullptr, nullptr, nullptr, nullptr};
    }
}

void Host::event(const std::string &kind, const json &data)
{
    orca_host h;
    {
        std::lock_guard<std::mutex> lock(g_host_mutex);
        h = g_host;
    }
    if (!h.event) return;
    const std::string payload = data.dump(-1, ' ', false, json::error_handler_t::replace);
    h.event(h.context, kind.c_str(), payload.c_str());
}

json Host::ask(const json &request)
{
    orca_host h;
    {
        std::lock_guard<std::mutex> lock(g_host_mutex);
        h = g_host;
    }
    if (!h.ask) return json::object();
    const std::string req = request.dump(-1, ' ', false, json::error_handler_t::replace);
    char *ans_raw = h.ask(h.context, req.c_str());
    if (!ans_raw) return json::object();
    json out = json::parse(ans_raw, nullptr, false);
    std::free(ans_raw);
    return out.is_discarded() ? json::object() : out;
}

void Host::log(const std::string &msg)
{
    orca_host h;
    {
        std::lock_guard<std::mutex> lock(g_host_mutex);
        h = g_host;
    }
    if (h.log) {
        h.log(h.context, msg.c_str());
    } else {
        std::fprintf(stderr, "[orcacore] %s\n", msg.c_str());
    }
}

} // namespace orca

namespace Slic3r { namespace GUI {

int host_message_dialog(const std::string &message, const std::string &caption, long style, const std::string &yes_label,
                        const std::string &no_label, const std::string &ok_label, bool dsa_button, bool *dsa_checked,
                        const std::string &dsa_label)
{
    orca::json buttons = orca::json::array();
    if (style & wxYES) buttons.push_back({{"id", wxID_YES}, {"label", yes_label.empty() ? I18N::translate_utf8("Yes") : yes_label}});
    if (style & wxNO) buttons.push_back({{"id", wxID_NO}, {"label", no_label.empty() ? I18N::translate_utf8("No") : no_label}});
    if (style & wxOK) buttons.push_back({{"id", wxID_OK}, {"label", ok_label.empty() ? I18N::translate_utf8("OK") : ok_label}});
    if (style & wxCANCEL) buttons.push_back({{"id", wxID_CANCEL}, {"label", I18N::translate_utf8("Cancel")}});
    const char *icon = (style & wxICON_ERROR) ? "error" : (style & wxICON_WARNING) ? "warning" : (style & wxICON_QUESTION) ? "question" : "info";
    orca::json ans = orca::Host::ask({{"kind", "message"}, {"message", message}, {"caption", caption}, {"icon", icon},
                                      {"buttons", buttons}, {"dsa", dsa_button}, {"dsa_label", dsa_label}});
    if (dsa_checked)
        *dsa_checked = ans.value("dsa", false);
    int def = (style & wxNO) ? wxID_NO : (style & wxCANCEL) ? wxID_CANCEL : wxID_OK;
    return ans.value("id", def);
}

}} // namespace Slic3r::GUI
