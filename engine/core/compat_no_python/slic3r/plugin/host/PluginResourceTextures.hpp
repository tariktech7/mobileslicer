// Python-freier Stub-Header fuer MS_NO_PYTHON=1.
#pragma once
#include <string>
#include <vector>
#include "slic3r/plugin/PythonPluginInterface.hpp"

namespace Slic3r {

struct ResourceTextureEntry {
    PluginCapabilityId id;
    std::string        plugin_key;
    std::string        display_name;
    std::string        texture_dir;
    std::string        plugin_root;
};

class PluginResourceTextures {
public:
    static PluginResourceTextures &instance() {
        static PluginResourceTextures t;
        return t;
    }
    std::vector<ResourceTextureEntry> entries() const { return {}; }
    std::vector<ResourceTextureEntry> snapshot() const { return {}; }
    void on_plugin_register(const std::string &) {}
    void on_plugin_deregister(const std::string &) {}
    void on_cap_register(const PluginCapabilityId &) {}
    void on_cap_deregister(const PluginCapabilityId &) {}
    void initial_sweep() {}
};

} // namespace Slic3r
