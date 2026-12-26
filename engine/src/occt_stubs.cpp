#include "libslic3r/Format/STEP.hpp"
#include "libslic3r/Format/svg.hpp"
#include "libslic3r/Shape/TextShape.hpp"

#ifdef MS_DISABLE_OCCT

namespace Slic3r {

// --- Format/STEP.hpp Stubs (wenn OCCT / MS_ENABLE_STEP=OFF) ---
bool load_step(const char*, Model*, bool&, double, double, bool,
               ImportStepProgressFn, StepIsUtf8Fn, long&) {
    return false;
}

bool StepPreProcessor::preprocess(const char* path, std::string& output_path) {
    if (path) output_path = path;
    return false;
}

bool StepPreProcessor::isUtf8File(const char*) { return true; }
bool StepPreProcessor::isUtf8(const std::string) { return true; }
bool StepPreProcessor::isGBK(const std::string) { return false; }
int StepPreProcessor::preNum(const unsigned char) { return 0; }

Step::Step(boost::filesystem::path path, ImportStepProgressFn stepFn, StepIsUtf8Fn isUtf8Fn)
    : m_path(path.string()), m_stepFn(std::move(stepFn)), m_utf8Fn(std::move(isUtf8Fn)) {}

Step::Step(std::string path, ImportStepProgressFn stepFn, StepIsUtf8Fn isUtf8Fn)
    : m_path(std::move(path)), m_stepFn(std::move(stepFn)), m_utf8Fn(std::move(isUtf8Fn)) {}

Step::~Step() = default;

Step::Step_Status Step::load() { return Step_Status::LOAD_ERROR; }
unsigned int Step::get_triangle_num(double, double) { return 0; }
unsigned int Step::get_triangle_num_tbb(double, double) { return 0; }
void Step::clean_mesh_data() {}
Step::Step_Status Step::mesh(Model*, bool&, bool, double, double) { return Step_Status::MESH_ERROR; }
void Step::update_process(int, int, int, bool&) {}

// --- Format/svg.hpp Stub ---
bool load_svg(const char*, Model*, std::string& message) {
    message = "SVG-Import benoetigt OCCT (in diesem Build deaktiviert).";
    return false;
}

// --- Shape/TextShape.hpp Stubs ---
std::vector<std::string> init_occt_fonts() { return {}; }
std::map<std::string, std::string> get_occt_fonts_maps() { return {}; }
void load_text_shape(const char*, const char*, const float, const float, bool, bool, TextResult& text_result) {
    text_result.text_mesh.clear();
    text_result.text_width = 0.0;
}

} // namespace Slic3r

#endif // MS_DISABLE_OCCT
