// Python-freier Stub-Header fuer MS_NO_PYTHON=1.
#pragma once
#include <algorithm>
#include <string>
#include <vector>
#include <optional>
#include "slic3r/plugin/PythonPluginInterface.hpp"

namespace Slic3r {

struct CloudPluginState {
    std::string uuid;
    bool installed        = false;
    bool update_available = false;
    bool unauthorized     = false;
    bool is_mine          = false;
    bool orphaned         = false;
};

enum class PluginUpdateStatus {
    Normal,
    UpdateAvailable,
    Unauthorized,
};

struct PluginChangelog {
    std::string changelog_id;
    std::string plugin_uuid;
    std::string version;
    std::string changelog;
    long long created_time = 0;
};

inline void sort_plugin_changelog(std::vector<PluginChangelog> &changelog) {
    std::sort(changelog.begin(), changelog.end(), [](const PluginChangelog &lhs, const PluginChangelog &rhs) {
        if (lhs.created_time != rhs.created_time) return lhs.created_time > rhs.created_time;
        return lhs.version > rhs.version;
    });
}

inline bool is_uuid(const std::string &s) {
    if (s.size() != 36) return false;
    return s[8] == '-' && s[13] == '-' && s[18] == '-' && s[23] == '-';
}

inline std::string sanitize_plugin_name(const std::string &s) { return s; }

struct PluginDescriptor {
    std::string plugin_key;
    std::string name;
    std::string description;
    std::string author;
    std::string version;
    std::string latest_version;
    std::string installed_version;
    std::vector<std::string> display_types;
    std::string plugin_root;
    std::string entry_path;
    std::string entry_package;
    std::vector<std::string> dependencies;
    std::vector<PluginChangelog> changelog;
    std::string error;
    std::optional<CloudPluginState> cloud;
    bool metadata_valid = false;
    bool install_state_valid = false;
    bool enabled = false;
    std::string sharing_token;
    std::string thumbnail_url;

    bool is_cloud_plugin() const { return cloud.has_value(); }
    std::string cloud_uuid() const { return cloud.has_value() ? cloud->uuid : std::string{}; }
    bool has_local_package() const { return false; }
    bool is_metadata_valid() const { return metadata_valid; }
    bool is_invalid_package() const { return false; }
};

} // namespace Slic3r
