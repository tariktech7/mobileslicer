// Python-freier Stub-Header fuer MS_NO_PYTHON=1.
#pragma once
#include <string>
#include "slic3r/plugin/PythonPluginInterface.hpp"

namespace Slic3r {

class DynamicConfig;
inline bool prune_stale_plugin_overrides(DynamicConfig &, const std::string &) { return false; }

} // namespace Slic3r
