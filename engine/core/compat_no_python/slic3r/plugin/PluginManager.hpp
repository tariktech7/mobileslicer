// Python-freier Stub-Header fuer MS_NO_PYTHON=1.
#pragma once
#include <functional>
#include <memory>
#include <string>
#include <vector>
#include "slic3r/plugin/PluginDescriptor.hpp"
#include "slic3r/plugin/PythonPluginInterface.hpp"

namespace Slic3r {

class PluginManager {
public:
    static PluginManager &instance() {
        static PluginManager m;
        return m;
    }
    bool is_initialized() const { return false; }
    bool is_plugin_loaded(const std::string &) const { return false; }
    std::vector<std::string> get_enabled_plugin_keys() const { return {}; }
    std::vector<PluginDescriptor> get_plugins() const { return {}; }
    std::vector<PluginDescriptor> get_plugin_descriptors() const { return {}; }
    std::vector<PluginDescriptor> get_discovered_plugins() const { return {}; }
    bool try_get_plugin_descriptor(const std::string &, PluginDescriptor &) const { return false; }
    std::shared_ptr<PluginCapability> get_plugin_capability(const PluginCapabilityId &, bool = true) const { return nullptr; }
    std::vector<std::shared_ptr<PluginCapability>> get_plugin_capabilities(const std::string &, PluginCapabilityType, bool = true) const { return {}; }
    ExecutionResult run_script_capability(const std::string &, const std::string &, std::string &error) {
        error = "Python-Plugins sind in diesem Build deaktiviert.";
        return {PluginResult::Error, error};
    }
    void subscribe_on_load_callback(std::function<void(const std::string &)>) {}
    void subscribe_on_unload_callback(std::function<void(const std::string &)>) {}
    void subscribe_on_capability_load_callback(std::function<void(const PluginCapabilityId &)>) {}
    void subscribe_on_capability_unload_callback(std::function<void(const PluginCapabilityId &)>) {}
    void initialize() {}
    void discover_plugins(bool = false, bool = false) {}
    void set_cloud_user(const std::string &) {}
    void unload_cloud_plugins() {}
    void clear_cloud_plugin_metadata() {}
    void fetch_plugins_from_cloud(std::vector<std::string> * = nullptr, std::vector<std::string> * = nullptr) {}
};

} // namespace Slic3r
