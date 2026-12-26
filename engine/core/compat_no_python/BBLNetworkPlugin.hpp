// Disabled-Stub fuer BBLNetworkPlugin (Auftrag 10, Punkt 3: Bambu-Netzwerk-Plugin weglassen).
// Kein Bambu-Binary, keine dynamische Ladung.
#pragma once
#include <string>
#include <vector>
#include "bambu_networking.hpp"

namespace Slic3r {

class BBLNetworkPlugin {
public:
    static BBLNetworkPlugin &instance();
    static std::string get_libpath_in_current_directory(const std::string &) { return {}; }
    static std::string get_versioned_library_path(const std::string &) { return {}; }
    static bool versioned_library_exists(const std::string &) { return false; }
    static bool legacy_library_exists() { return false; }
    static void remove_legacy_library() {}
    static std::vector<std::string> scan_plugin_versions() { return {}; }

    int initialize(bool = false, const std::string & = "") {
        m_error.message = "Bambu-Netzwerk-Plugin ist in diesem Build deaktiviert.";
        return -1;
    }
    int unload() { return 0; }
    bool is_loaded() const { return false; }
    void *get_bambu_source_entry() const { return nullptr; }
    std::string get_version() const { return {}; }
    void *get_network_function(const char *) const { return nullptr; }
    void *get_get_my_token() const { return nullptr; }
    NetworkLibraryLoadError get_load_error() const { return m_error; }
    void clear_load_error() { m_error = {}; }
    void set_load_error(const std::string &msg, const std::string &tech = "", const std::string &path = "") {
        m_error.message = msg;
        m_error.technical_details = tech;
        m_error.attempted_path = path;
    }
    void *get_agent() const { return nullptr; }

private:
    NetworkLibraryLoadError m_error;
};

} // namespace Slic3r
