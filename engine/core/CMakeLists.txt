cmake_minimum_required(VERSION 3.20)
project(MobileSlicerCore LANGUAGES C CXX)

if(APPLE)
  enable_language(OBJC OBJCXX)
endif()

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

if(DEFINED ENV{MS_ENGINE_ROOT})
  set(MS_ENGINE_ROOT "$ENV{MS_ENGINE_ROOT}")
else()
  set(MS_ENGINE_ROOT "$ENV{HOME}/mobileslicer/engine-build")
endif()
set(ORCA_SRC "${MS_ENGINE_ROOT}/src/orcaslicer-src" CACHE PATH "OrcaSlicer source tree")
set(ANDROID_REF "${MS_ENGINE_ROOT}/src/orcaslicer-android" CACHE PATH "orcaslicer-android source tree")
set(MOBILE_CORE_DIR "${ANDROID_REF}/mobile/core" CACHE PATH "mobile/core directory")
set(MS_CORE_DIR "${CMAKE_CURRENT_SOURCE_DIR}" CACHE PATH "engine/core directory")
set(MS_PUBLIC_INCLUDE "${MS_ENGINE_ROOT}/stage/public_include" CACHE PATH "orca_core.h directory")
set(DEPS_PREFIX "${MS_ENGINE_ROOT}/deps-linux" CACHE PATH "Static deps prefix")
set(LIBSLIC3R_BUILD_DIR "${MS_ENGINE_ROOT}/build-libslic3r-linux" CACHE PATH "Prebuilt libslic3r build dir")
option(MS_ENABLE_STEP "Enable OCCT (STEP/SVG/TextShape)" ON)
option(MS_BUILD_TESTS "Build core smoke test" ON)

set(CMAKE_MODULE_PATH "${ORCA_SRC}/cmake/modules" ${CMAKE_MODULE_PATH})
list(PREPEND CMAKE_PREFIX_PATH "${DEPS_PREFIX}")
if(APPLE)
  list(PREPEND CMAKE_FIND_ROOT_PATH "${DEPS_PREFIX}")
endif()

# Deps-Hints (wie engine/CMakeLists.txt)
set(ZLIB_ROOT "${DEPS_PREFIX}")
set(ZLIB_LIBRARY "${DEPS_PREFIX}/lib/libz.a" CACHE FILEPATH "" FORCE)
set(ZLIB_INCLUDE_DIR "${DEPS_PREFIX}/include" CACHE PATH "" FORCE)
set(OPENSSL_ROOT_DIR "${DEPS_PREFIX}")
set(OPENSSL_CRYPTO_LIBRARY "${DEPS_PREFIX}/lib/libcrypto.a" CACHE FILEPATH "" FORCE)
set(OPENSSL_SSL_LIBRARY "${DEPS_PREFIX}/lib/libssl.a" CACHE FILEPATH "" FORCE)
set(OPENSSL_INCLUDE_DIR "${DEPS_PREFIX}/include" CACHE PATH "" FORCE)
set(OPENSSL_USE_STATIC_LIBS TRUE)
set(Boost_DIR "${DEPS_PREFIX}/lib/cmake/Boost-1.84.0" CACHE PATH "" FORCE)
set(Boost_NO_SYSTEM_PATHS TRUE)
set(Boost_USE_STATIC_LIBS ON)
set(TBB_DIR "${DEPS_PREFIX}/lib/cmake/TBB" CACHE PATH "" FORCE)
set(Eigen3_DIR "${DEPS_PREFIX}/share/eigen3/cmake" CACHE PATH "" FORCE)
set(cereal_DIR "${DEPS_PREFIX}/share/cmake/cereal" CACHE PATH "" FORCE)
set(NLopt_DIR "${DEPS_PREFIX}/lib/cmake/nlopt" CACHE PATH "" FORCE)
set(CGAL_DIR "${DEPS_PREFIX}/lib/cmake/CGAL" CACHE PATH "" FORCE)
set(PNG_LIBRARY "${DEPS_PREFIX}/lib/libpng16.a" CACHE FILEPATH "" FORCE)
set(PNG_PNG_INCLUDE_DIR "${DEPS_PREFIX}/include" CACHE PATH "" FORCE)
set(JPEG_LIBRARY "${DEPS_PREFIX}/lib/libjpeg.a" CACHE FILEPATH "" FORCE)
set(JPEG_INCLUDE_DIR "${DEPS_PREFIX}/include" CACHE PATH "" FORCE)
set(EXPAT_LIBRARY "${DEPS_PREFIX}/lib/libexpat.a" CACHE FILEPATH "" FORCE)
set(EXPAT_INCLUDE_DIR "${DEPS_PREFIX}/include" CACHE PATH "" FORCE)
set(FREETYPE_LIBRARY "${DEPS_PREFIX}/lib/libfreetype.a" CACHE FILEPATH "" FORCE)
set(FREETYPE_INCLUDE_DIRS "${DEPS_PREFIX}/include/freetype2" CACHE PATH "" FORCE)

find_package(Threads REQUIRED)
find_package(ZLIB REQUIRED)
find_package(OpenSSL REQUIRED)
find_package(TBB REQUIRED)
find_package(Boost 1.83 REQUIRED COMPONENTS system filesystem thread log log_setup locale regex chrono atomic date_time iostreams program_options nowide)
find_package(Python3 COMPONENTS Interpreter REQUIRED)

# Dummy encoding_check + boost_headeronly
macro(encoding_check target)
endmacro()
add_library(boost_headeronly INTERFACE)
target_include_directories(boost_headeronly INTERFACE "${DEPS_PREFIX}/include")

# Zusaetzliche deps_src Targets fuer mobile/core (nicht in libslic3r-standalone enthalten)
add_subdirectory("${ORCA_SRC}/deps_src/imgui" "${CMAKE_BINARY_DIR}/deps_src/imgui")
add_subdirectory("${ORCA_SRC}/deps_src/imguizmo" "${CMAKE_BINARY_DIR}/deps_src/imguizmo")
add_subdirectory("${ORCA_SRC}/deps_src/md4c" "${CMAKE_BINARY_DIR}/deps_src/md4c")
if(NOT TARGET md4c-html)
  add_library(md4c-html INTERFACE)
endif()

# OpenGL ES 3 + GLAD
if(APPLE)
  # iOS: direkt OpenGLES.framework (ES 3) statt glad-gles / EGL
  add_library(glad INTERFACE)
  target_include_directories(glad INTERFACE "${MS_CORE_DIR}/compat_ios")
  target_link_libraries(glad INTERFACE "-framework OpenGLES" "-framework Foundation")
else()
  add_subdirectory("${ORCA_SRC}/src/glad-gles" "${CMAKE_BINARY_DIR}/glad")
endif()

# libvgcode mit engine/patches/ms-vgcode-ios.patch. Der Fragment-Shader der Druckwege nannte zwei Texturen lowp, der
# Vertex-Shader highp. Strenge Treiber (iPhone, Mesa) verbinden das Programm dann nicht und die Vorschau bleibt leer.
# Ausserdem Tempo auf Apple-GPUs, siehe Kommentare im Patch.
set(VGCODE_DIR "${CMAKE_BINARY_DIR}/libvgcode_src")
set(VGCODE_PATCH "${MS_CORE_DIR}/../patches/ms-vgcode-ios.patch")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${VGCODE_PATCH}")
file(MD5 "${VGCODE_PATCH}" VGCODE_PATCH_ID)
set(VGCODE_PATCH_DONE "")
if(EXISTS "${VGCODE_DIR}/patch.id")
  file(READ "${VGCODE_DIR}/patch.id" VGCODE_PATCH_DONE)
endif()
if(NOT VGCODE_PATCH_DONE STREQUAL VGCODE_PATCH_ID)
  file(REMOVE_RECURSE "${VGCODE_DIR}")
  file(COPY "${ORCA_SRC}/src/libvgcode/src" "${ORCA_SRC}/src/libvgcode/include" DESTINATION "${VGCODE_DIR}")
  execute_process(COMMAND patch -p1 --batch --forward -i "${VGCODE_PATCH}" WORKING_DIRECTORY "${VGCODE_DIR}" RESULT_VARIABLE VGCODE_PATCH_RESULT)
  if(NOT VGCODE_PATCH_RESULT EQUAL 0)
    message(FATAL_ERROR "ms-vgcode-ios.patch laesst sich nicht anwenden")
  endif()
  file(WRITE "${VGCODE_DIR}/patch.id" "${VGCODE_PATCH_ID}")
endif()

# libvgcode (direkt ohne eigenes glad/src/gles2.c, nutzt stattdessen unser Target 'glad')
set(SLIC3R_OPENGL_ES ON CACHE BOOL "" FORCE)
add_library(libvgcode STATIC
  "${VGCODE_DIR}/src/Bitset.cpp"
  "${VGCODE_DIR}/src/CogMarker.cpp"
  "${VGCODE_DIR}/src/ColorPrint.cpp"
  "${VGCODE_DIR}/src/ColorRange.cpp"
  "${VGCODE_DIR}/src/ExtrusionRoles.cpp"
  "${VGCODE_DIR}/src/GCodeInputData.cpp"
  "${VGCODE_DIR}/src/Layers.cpp"
  "${VGCODE_DIR}/src/OpenGLUtils.cpp"
  "${VGCODE_DIR}/src/OptionTemplate.cpp"
  "${VGCODE_DIR}/src/PathVertex.cpp"
  "${VGCODE_DIR}/src/Range.cpp"
  "${VGCODE_DIR}/src/SegmentTemplate.cpp"
  "${VGCODE_DIR}/src/Settings.cpp"
  "${VGCODE_DIR}/src/ToolMarker.cpp"
  "${VGCODE_DIR}/src/Types.cpp"
  "${VGCODE_DIR}/src/Utils.cpp"
  "${VGCODE_DIR}/src/Viewer.cpp"
  "${VGCODE_DIR}/src/ViewerImpl.cpp"
  "${VGCODE_DIR}/src/ViewRange.cpp"
)
target_include_directories(libvgcode PUBLIC "${ORCA_SRC}/src/libvgcode/include")
if(APPLE)
  target_include_directories(libvgcode PUBLIC "${MS_CORE_DIR}/compat_ios")
endif()
target_compile_definitions(libvgcode PUBLIC ENABLE_OPENGL_ES)
if(NOT APPLE)
  # Linux-Pruefkern: GL-Funktionen wie auf Android ueber EGL laden. Der eigene Lader von glad findet EGL hier nicht,
  # dann bliebe die Vorschau im Test unbemerkt leer.
  set_source_files_properties("${VGCODE_DIR}/src/OpenGLUtils.cpp" PROPERTIES COMPILE_DEFINITIONS __ANDROID__)
endif()
target_link_libraries(libvgcode PUBLIC glad)

# Vorab gebaute libslic3r + deps_src Import-Targets
function(ms_import_lib target path)
  if(EXISTS "${path}")
    add_library(${target} STATIC IMPORTED GLOBAL)
    set_target_properties(${target} PROPERTIES IMPORTED_LOCATION "${path}")
  endif()
endfunction()

ms_import_lib(ms_libslic3r       "${LIBSLIC3R_BUILD_DIR}/libslic3r/liblibslic3r.a")
ms_import_lib(ms_libslic3r_cgal  "${LIBSLIC3R_BUILD_DIR}/libslic3r/liblibslic3r_cgal.a")
ms_import_lib(ms_libnest2d       "${LIBSLIC3R_BUILD_DIR}/deps_src/libnest2d/liblibnest2d.a")
ms_import_lib(ms_clipper2        "${LIBSLIC3R_BUILD_DIR}/deps_src/clipper2/libClipper2.a")
ms_import_lib(ms_admesh          "${LIBSLIC3R_BUILD_DIR}/deps_src/admesh/libadmesh.a")
ms_import_lib(ms_glutess         "${LIBSLIC3R_BUILD_DIR}/deps_src/glu-libtess/libglu-libtess.a")
ms_import_lib(ms_mcut            "${LIBSLIC3R_BUILD_DIR}/deps_src/mcut/libmcut.a")
ms_import_lib(ms_miniz           "${LIBSLIC3R_BUILD_DIR}/deps_src/miniz/libminiz_static.a")
ms_import_lib(ms_minilzo         "${LIBSLIC3R_BUILD_DIR}/deps_src/minilzo/libminilzo_static.a")
ms_import_lib(ms_qoi             "${LIBSLIC3R_BUILD_DIR}/deps_src/qoi/libqoi.a")
ms_import_lib(ms_semver          "${LIBSLIC3R_BUILD_DIR}/lib/libsemver.a")

# curl
if(APPLE)
  find_library(CURL_LIB NAMES curl PATHS "${DEPS_PREFIX}/lib" NO_DEFAULT_PATH REQUIRED)
  add_library(ms_curl STATIC IMPORTED GLOBAL)
  set_target_properties(ms_curl PROPERTIES
    IMPORTED_LOCATION "${CURL_LIB}"
    INTERFACE_INCLUDE_DIRECTORIES "${DEPS_PREFIX}/include"
  )
else()
  find_package(CURL REQUIRED)
  add_library(ms_curl ALIAS CURL::libcurl)
endif()

# Generierte Einbindung aus unveraenderter mobile/core/CMakeLists.txt
include("${CMAKE_CURRENT_BINARY_DIR}/mobile_core_gen.cmake")

if(APPLE)
  # iOS kennt gethostuuid nicht. Nur die Kopie im Bauordner wird angepasst. Das muss hier stehen: CMake legt sie bei
  # jedem Lauf neu an, auch wenn Ninja es waehrend des Bauens noch einmal startet.
  set(MS_AGENT "${CMAKE_CURRENT_BINARY_DIR}/upstream/slic3r/Utils/OrcaCloudServiceAgent.cpp")
  file(READ "${MS_AGENT}" MS_AGENT_TEXT)
  string(REPLACE "#elif defined(__APPLE__)" "#elif defined(__APPLE__) && !TARGET_OS_IPHONE" MS_AGENT_IOS "${MS_AGENT_TEXT}")
  if(MS_AGENT_IOS STREQUAL MS_AGENT_TEXT)
    message(FATAL_ERROR "Stelle fuer iOS in OrcaCloudServiceAgent.cpp nicht gefunden")
  endif()
  file(WRITE "${MS_AGENT}" "#include <TargetConditionals.h>\n${MS_AGENT_IOS}")
endif()

add_library(orcacore STATIC ${MS_ORCACORE_SOURCES})
add_dependencies(orcacore orcacore_extracted orcacore_git_hash)

target_compile_definitions(orcacore PUBLIC
  ORCA_MOBILE_CORE=1
  MS_NO_PYTHON=1
  SLIC3R_STATIC=1
  SLIC3R_OPENGL_ES=1
  ENABLE_OPENGL_ES=1
)
if(NOT MS_ENABLE_STEP)
  target_compile_definitions(orcacore PUBLIC MS_DISABLE_OCCT=1)
endif()

# Include-Reihenfolge: erst unsere Stubs/Compat-Header, dann generierte Shims, dann mobile/core/src, dann Orca
target_include_directories(orcacore BEFORE PRIVATE
  "${MS_CORE_DIR}/compat_no_python"
  "${MS_CORE_DIR}/compat"
)
if(APPLE)
  target_include_directories(orcacore BEFORE PRIVATE "${MS_CORE_DIR}/compat_ios")
endif()
target_include_directories(orcacore PRIVATE
  "${MS_CORE_DIR}"
  "${MS_PUBLIC_INCLUDE}"
  "${MS_ORCACORE_GENERATED_DIR}"
  "${MS_ORCACORE_STAGED_SRC_DIR}"
  "${ORCA_SRC}/src"
  "${ORCA_SRC}/src/libslic3r"
  "${ORCA_SRC}/deps_src"
  "${ORCA_SRC}/deps_src/miniz"
  "${ORCA_SRC}/deps_src/minilzo"
  "${ORCA_SRC}/deps_src/md4c/src"
  "${ORCA_SRC}/deps_src/imgui"
  "${ORCA_SRC}/deps_src/imguizmo"
  "${ORCA_SRC}/deps_src/nlohmann/include"
  "${ORCA_SRC}/deps_src/ankerl/include"
  "${ORCA_SRC}/deps_src/earcut/include"
  "${ORCA_SRC}/deps_src/fast_float/include"
  "${ORCA_SRC}/deps_src/clipper2/include"
  "${ORCA_SRC}/deps_src/libigl"
  "${ORCA_SRC}/deps_src/semver/include"
  "${MS_ORCACORE_UTILS_DIR}"
  "${LIBSLIC3R_BUILD_DIR}/libslic3r"
  "${LIBSLIC3R_BUILD_DIR}/deps_src/miniz"
  "${DEPS_PREFIX}/include"
  "${DEPS_PREFIX}/include/eigen3"
  "${DEPS_PREFIX}/include/opencv4"
  "${DEPS_PREFIX}/include/freetype2"
)
if(MS_ENABLE_STEP)
  target_include_directories(orcacore PRIVATE "${DEPS_PREFIX}/include/occt")
endif()
target_include_directories(orcacore PUBLIC "${MS_PUBLIC_INCLUDE}")

# Alle statischen Abhaengigkeiten (fuer nachgelagerte Executables)
set(MS_OCCT_LIBS "")
if(MS_ENABLE_STEP)
  # Reihenfolge wie in libslic3r/CMakeLists.txt (Abhaengige vor Abhaengigkeiten, TKernel zuletzt)
  set(MS_OCCT_LIBS
    "${DEPS_PREFIX}/lib/occt/libTKDESTEP.a"
    "${DEPS_PREFIX}/lib/occt/libTKDE.a"
    "${DEPS_PREFIX}/lib/occt/libTKXCAF.a"
    "${DEPS_PREFIX}/lib/occt/libTKXSBase.a"
    "${DEPS_PREFIX}/lib/occt/libTKVCAF.a"
    "${DEPS_PREFIX}/lib/occt/libTKCAF.a"
    "${DEPS_PREFIX}/lib/occt/libTKLCAF.a"
    "${DEPS_PREFIX}/lib/occt/libTKCDF.a"
    "${DEPS_PREFIX}/lib/occt/libTKV3d.a"
    "${DEPS_PREFIX}/lib/occt/libTKService.a"
    "${DEPS_PREFIX}/lib/occt/libTKMesh.a"
    "${DEPS_PREFIX}/lib/occt/libTKBO.a"
    "${DEPS_PREFIX}/lib/occt/libTKPrim.a"
    "${DEPS_PREFIX}/lib/occt/libTKHLR.a"
    "${DEPS_PREFIX}/lib/occt/libTKShHealing.a"
    "${DEPS_PREFIX}/lib/occt/libTKTopAlgo.a"
    "${DEPS_PREFIX}/lib/occt/libTKGeomAlgo.a"
    "${DEPS_PREFIX}/lib/occt/libTKBRep.a"
    "${DEPS_PREFIX}/lib/occt/libTKGeomBase.a"
    "${DEPS_PREFIX}/lib/occt/libTKG3d.a"
    "${DEPS_PREFIX}/lib/occt/libTKG2d.a"
    "${DEPS_PREFIX}/lib/occt/libTKMath.a"
    "${DEPS_PREFIX}/lib/occt/libTKernel.a"
  )
endif()

set(MS_DEP_LIBS
  ms_libslic3r
  ms_libslic3r_cgal
  ${MS_OCCT_LIBS}
  ms_libnest2d
  ms_clipper2
  ms_admesh
  ms_glutess
  ms_mcut
  ms_miniz
  ms_minilzo
  ms_qoi
  ms_semver
  libvgcode
  imguizmo
  imgui
  md4c-html
  glad
  ms_curl
  "${DEPS_PREFIX}/lib/libopencv_core.a"
  "${DEPS_PREFIX}/lib/libopencv_imgproc.a"
  "${DEPS_PREFIX}/lib/libopencv_imgcodecs.a"
  "${DEPS_PREFIX}/lib/libassimp.a"
  "${DEPS_PREFIX}/lib/libdraco.a"
  "${DEPS_PREFIX}/lib/libexpat.a"
  "${DEPS_PREFIX}/lib/libfreetype.a"
  "${DEPS_PREFIX}/lib/libjpeg.a"
  "${DEPS_PREFIX}/lib/liblibnoise_static.a"
  "${DEPS_PREFIX}/lib/libnlopt.a"
  "${DEPS_PREFIX}/lib/libpng16.a"
  "${DEPS_PREFIX}/lib/libqhullcpp.a"
  "${DEPS_PREFIX}/lib/libqhullstatic_r.a"
  "${DEPS_PREFIX}/lib/libssl.a"
  "${DEPS_PREFIX}/lib/libcrypto.a"
  "${DEPS_PREFIX}/lib/libopenvdb.a"
  "${DEPS_PREFIX}/lib/libblosc.a"
  "${DEPS_PREFIX}/lib/libHalf-2_5.a"
  "${DEPS_PREFIX}/lib/libIex-2_5.a"
  "${DEPS_PREFIX}/lib/libImath-2_5.a"
  "${DEPS_PREFIX}/lib/libgmp.a"
  "${DEPS_PREFIX}/lib/libgmpxx.a"
  "${DEPS_PREFIX}/lib/libmpfr.a"
  "${DEPS_PREFIX}/lib/libtbb.a"
  "${DEPS_PREFIX}/lib/libtbbmalloc.a"
  "${DEPS_PREFIX}/lib/libz.a"
  Boost::system Boost::filesystem Boost::thread Boost::log Boost::log_setup
  Boost::locale Boost::regex Boost::chrono Boost::atomic Boost::date_time
  Boost::iostreams Boost::program_options Boost::nowide
  Threads::Threads
)

if(APPLE)
  set(MS_APPLE_FRAMEWORKS "-framework OpenGLES" "-framework Foundation" "-framework CoreFoundation" "-framework ModelIO" "-framework Security" "-framework SystemConfiguration")
  if(MS_ENABLE_STEP)
    list(APPEND MS_APPLE_FRAMEWORKS "-framework UIKit")
  endif()
  target_link_libraries(orcacore PUBLIC ${MS_DEP_LIBS} iconv ${MS_APPLE_FRAMEWORKS})
else()
  target_link_libraries(orcacore PUBLIC ${MS_DEP_LIBS} GLESv2 EGL fontconfig icudata icui18n icuuc dl rt m)
endif()

if(MS_BUILD_TESTS)
  add_executable(core_smoke_test "${MS_CORE_DIR}/tests/core_smoke_test.c")
  target_include_directories(core_smoke_test PRIVATE "${MS_PUBLIC_INCLUDE}")
  set_target_properties(core_smoke_test PROPERTIES LINKER_LANGUAGE CXX)
  if(APPLE)
    target_link_libraries(core_smoke_test PRIVATE orcacore)
  else()
    target_link_libraries(core_smoke_test PRIVATE
      -Wl,--start-group orcacore ${MS_DEP_LIBS} -Wl,--end-group
      GLESv2 EGL fontconfig icudata icui18n icuuc dl rt m
    )
  endif()
endif()
