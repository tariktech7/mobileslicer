// Python-freier Stub-Header fuer MS_NO_PYTHON=1 (ohne pybind11 / libpython).
#pragma once
#include <string>
#include <vector>

namespace Slic3r {

enum class PluginCapabilityType {
    Unknown = 0,
    Pages,
    PrinterAgent,
    ResourceTexture,
    Script,
    SlicingPipeline
};

enum class PluginResult {
    Ok = 0,
    Skipped,
    Error
};

struct ExecutionResult {
    PluginResult status = PluginResult::Error;
    std::string  message;
};

struct PluginCapabilityId {
    PluginCapabilityType type = PluginCapabilityType::Unknown;
    std::string          name;
    std::string          plugin_key;

    bool operator==(const PluginCapabilityId &o) const {
        return type == o.type && plugin_key == o.plugin_key && name == o.name;
    }
    bool operator<(const PluginCapabilityId &o) const {
        if (type != o.type) return int(type) < int(o.type);
        if (plugin_key != o.plugin_key) return plugin_key < o.plugin_key;
        return name < o.name;
    }
};

struct PluginCapabilityInfo {
    PluginCapabilityId id;
    std::string        label;
    std::string        description;
};

class PluginCapability {
public:
    virtual ~PluginCapability() = default;
    virtual PluginCapabilityType type() const { return PluginCapabilityType::Unknown; }
    virtual std::string audit_plugin_key() const { return {}; }
    virtual std::string name() const { return {}; }
    virtual bool is_enabled() const { return false; }
};

} // namespace Slic3r
