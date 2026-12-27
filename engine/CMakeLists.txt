cmake_minimum_required(VERSION 3.20)
project(MobileSlicerEngine LANGUAGES C CXX)

if(APPLE)
  enable_language(OBJC OBJCXX)
endif()

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

option(MS_ENABLE_STEP "Enable OCCT (STEP/SVG/TextShape)" ON)
option(MS_BUILD_TESTS "Build ms_engine test executable" ON)

if(DEFINED ENV{MS_ENGINE_ROOT})
  set(MS_ENGINE_ROOT "$ENV{MS_ENGINE_ROOT}")
else()
  set(MS_ENGINE_ROOT "$ENV{HOME}/mobileslicer/engine-build")
endif()
set(ORCA_SRC "${MS_ENGINE_ROOT}/src/orcaslicer-src" CACHE PATH "Path to OrcaSlicer source tree")
set(DEPS_PREFIX "${MS_ENGINE_ROOT}/deps-ios" CACHE PATH "Path to static dependencies prefix")

set(CMAKE_MODULE_PATH "${ORCA_SRC}/cmake/modules" ${CMAKE_MODULE_PATH})
list(PREPEND CMAKE_PREFIX_PATH "${DEPS_PREFIX}")
list(PREPEND CMAKE_FIND_ROOT_PATH "${DEPS_PREFIX}")

# Statische Bibliotheken aus DEPS_PREFIX bevorzugen
set(ZLIB_ROOT "${DEPS_PREFIX}")
set(ZLIB_LIBRARY "${DEPS_PREFIX}/lib/libz.a" CACHE FILEPATH "" FORCE)
set(ZLIB_INCLUDE_DIR "${DEPS_PREFIX}/include" CACHE PATH "" FORCE)
set(EXPAT_LIBRARY "${DEPS_PREFIX}/lib/libexpat.a" CACHE FILEPATH "" FORCE)
set(EXPAT_INCLUDE_DIR "${DEPS_PREFIX}/include" CACHE PATH "" FORCE)
set(PNG_LIBRARY "${DEPS_PREFIX}/lib/libpng16.a" CACHE FILEPATH "" FORCE)
set(PNG_PNG_INCLUDE_DIR "${DEPS_PREFIX}/include" CACHE PATH "" FORCE)
set(JPEG_LIBRARY "${DEPS_PREFIX}/lib/libjpeg.a" CACHE FILEPATH "" FORCE)
set(JPEG_INCLUDE_DIR "${DEPS_PREFIX}/include" CACHE PATH "" FORCE)
set(OPENSSL_ROOT_DIR "${DEPS_PREFIX}")
set(OPENSSL_CRYPTO_LIBRARY "${DEPS_PREFIX}/lib/libcrypto.a" CACHE FILEPATH "" FORCE)
set(OPENSSL_SSL_LIBRARY "${DEPS_PREFIX}/lib/libssl.a" CACHE FILEPATH "" FORCE)
set(OPENSSL_INCLUDE_DIR "${DEPS_PREFIX}/include" CACHE PATH "" FORCE)
set(OPENSSL_USE_STATIC_LIBS TRUE)
set(FREETYPE_LIBRARY "${DEPS_PREFIX}/lib/libfreetype.a" CACHE FILEPATH "" FORCE)
set(FREETYPE_INCLUDE_DIRS "${DEPS_PREFIX}/include/freetype2" CACHE PATH "" FORCE)
set(GMP_LIBRARIES "${DEPS_PREFIX}/lib/libgmp.a" CACHE FILEPATH "" FORCE)
set(GMP_INCLUDE_DIR "${DEPS_PREFIX}/include" CACHE PATH "" FORCE)
set(MPFR_LIBRARIES "${DEPS_PREFIX}/lib/libmpfr.a" CACHE FILEPATH "" FORCE)
set(MPFR_INCLUDE_DIR "${DEPS_PREFIX}/include" CACHE PATH "" FORCE)
set(NLopt_DIR "${DEPS_PREFIX}/lib/cmake/nlopt" CACHE PATH "" FORCE)
set(CGAL_DIR "${DEPS_PREFIX}/lib/cmake/CGAL" CACHE PATH "" FORCE)
set(Eigen3_DIR "${DEPS_PREFIX}/share/eigen3/cmake" CACHE PATH "" FORCE)
set(cereal_DIR "${DEPS_PREFIX}/share/cmake/cereal" CACHE PATH "" FORCE)
set(TBB_DIR "${DEPS_PREFIX}/lib/cmake/TBB" CACHE PATH "" FORCE)
set(OpenCV_DIR "${DEPS_PREFIX}/lib/cmake/opencv4" CACHE PATH "" FORCE)
set(assimp_DIR "${DEPS_PREFIX}/lib/cmake/assimp-5.4" CACHE PATH "" FORCE)
set(Boost_DIR "${DEPS_PREFIX}/lib/cmake/Boost-1.84.0" CACHE PATH "" FORCE)
set(Boost_NO_SYSTEM_PATHS TRUE)
if(MS_ENABLE_STEP)
  set(OpenCASCADE_DIR "${DEPS_PREFIX}/lib/cmake/occt" CACHE PATH "" FORCE)
endif()

# Orca Version Variablen (fuer libslic3r_version.h)
set(SLIC3R_APP_NAME "MobileSlicer")
set(SLIC3R_APP_KEY "MobileSlicer")
set(SLIC3R_VERSION "0.1.0")
set(SoftFever_VERSION "2.3.1")
set(SLIC3R_BUILD_ID "MobileSlicer-iOS-0.1.0")
set(BBL_INTERNAL_TESTING 0)
set(ORCA_CHECK_GCODE_PLACEHOLDERS 0)

set(SLIC3R_GUI OFF CACHE BOOL "" FORCE)
set(SLIC3R_CAD OFF CACHE BOOL "" FORCE)
set(SLIC3R_STATIC ON CACHE BOOL "" FORCE)
set(SLIC3R_PCH OFF CACHE BOOL "" FORCE)
set(SLIC3R_PROFILE OFF CACHE BOOL "" FORCE)
set(SLIC3R_ENC_CHECK OFF CACHE BOOL "" FORCE)
set(BUILD_TESTS OFF CACHE BOOL "" FORCE)

# Dummy encoding_check Makro (ersetzt dev-utils)
macro(encoding_check target)
endmacro()

# Basis-Abhaengigkeiten finden
find_package(Threads REQUIRED)
find_package(ZLIB REQUIRED)
find_package(EXPAT REQUIRED)
find_package(PNG REQUIRED)
find_package(JPEG REQUIRED)
find_package(Freetype REQUIRED)
find_package(Eigen3 REQUIRED)
find_package(cereal REQUIRED)
if(NOT TARGET cereal::cereal)
  add_library(cereal::cereal INTERFACE IMPORTED GLOBAL)
  set_target_properties(cereal::cereal PROPERTIES
    INTERFACE_INCLUDE_DIRECTORIES "${DEPS_PREFIX}/include"
  )
endif()
find_package(TBB REQUIRED)
find_package(NLopt REQUIRED)
find_package(OpenSSL REQUIRED)
find_package(assimp REQUIRED)

# OpenCV statische Targets direkt importieren (vermeidet fehlendes ungenutztes libprotobuf in OpenCVModules.cmake)
set(OPENCV_INC "${DEPS_PREFIX}/include/opencv4")
foreach(_cv core imgproc imgcodecs)
  if(NOT TARGET opencv_${_cv})
    add_library(opencv_${_cv} STATIC IMPORTED GLOBAL)
    set_target_properties(opencv_${_cv} PROPERTIES
      IMPORTED_LOCATION "${DEPS_PREFIX}/lib/libopencv_${_cv}.a"
      INTERFACE_INCLUDE_DIRECTORIES "${OPENCV_INC}"
    )
  endif()
endforeach()
set(OpenCV_FOUND TRUE CACHE BOOL "" FORCE)
set(OpenCV_INCLUDE_DIRS "${OPENCV_INC}" CACHE PATH "" FORCE)
set(OpenCV_LIBS opencv_core opencv_imgproc opencv_imgcodecs CACHE STRING "" FORCE)

# Boost statische Bibliotheken
set(Boost_USE_STATIC_LIBS ON)
find_package(Boost 1.83 REQUIRED COMPONENTS system filesystem thread log log_setup locale regex chrono atomic date_time iostreams program_options nowide)

add_library(boost_headeronly INTERFACE)
target_include_directories(boost_headeronly INTERFACE "${DEPS_PREFIX}/include")

add_library(boost_libs INTERFACE)
target_link_libraries(boost_libs INTERFACE
  Boost::system Boost::filesystem Boost::thread Boost::log Boost::log_setup
  Boost::locale Boost::regex Boost::chrono Boost::atomic Boost::date_time
  Boost::iostreams Boost::program_options Boost::nowide
)
target_include_directories(boost_libs INTERFACE "${DEPS_PREFIX}/include")
include_directories(SYSTEM "${DEPS_PREFIX}/include" "${DEPS_PREFIX}/include/eigen3")
include_directories("${ORCA_SRC}/deps_src" "${ORCA_SRC}/src")

# Alias: opencv_world -> core + imgproc + imgcodecs
if(NOT TARGET opencv_world)
  add_library(opencv_world INTERFACE)
  target_link_libraries(opencv_world INTERFACE opencv_core opencv_imgproc opencv_imgcodecs)
endif()

# libnoise Alias
if(NOT TARGET noise::noise)
  find_library(NOISE_LIB NAMES libnoise_static noise PATHS "${DEPS_PREFIX}/lib" NO_DEFAULT_PATH)
  add_library(noise::noise STATIC IMPORTED GLOBAL)
  set_target_properties(noise::noise PROPERTIES
    IMPORTED_LOCATION "${NOISE_LIB}"
    INTERFACE_INCLUDE_DIRECTORIES "${DEPS_PREFIX}/include"
  )
endif()

# Draco Alias
if(NOT TARGET draco::draco)
  find_library(DRACO_LIB NAMES draco PATHS "${DEPS_PREFIX}/lib" NO_DEFAULT_PATH)
  add_library(draco::draco STATIC IMPORTED GLOBAL)
  set_target_properties(draco::draco PROPERTIES
    IMPORTED_LOCATION "${DRACO_LIB}"
    INTERFACE_INCLUDE_DIRECTORIES "${DEPS_PREFIX}/include"
  )
endif()

# Qhull Alias
if(NOT TARGET qhull)
  find_library(QHULL_STATIC_R NAMES qhullstatic_r PATHS "${DEPS_PREFIX}/lib" NO_DEFAULT_PATH)
  find_library(QHULL_CPP NAMES qhullcpp PATHS "${DEPS_PREFIX}/lib" NO_DEFAULT_PATH)
  add_library(qhull INTERFACE)
  target_link_libraries(qhull INTERFACE "${QHULL_CPP}" "${QHULL_STATIC_R}")
  target_include_directories(qhull INTERFACE "${DEPS_PREFIX}/include")
endif()

# OpenVDB (optional, falls in deps-ios vorhanden)
if(EXISTS "${DEPS_PREFIX}/lib/libopenvdb.a" AND NOT TARGET OpenVDB::openvdb)
  find_library(BLOSC_LIB NAMES blosc PATHS "${DEPS_PREFIX}/lib" NO_DEFAULT_PATH)
  find_library(HALF_LIB NAMES Half-2_5 Half PATHS "${DEPS_PREFIX}/lib" NO_DEFAULT_PATH)
  find_library(IEX_LIB NAMES Iex-2_5 Iex PATHS "${DEPS_PREFIX}/lib" NO_DEFAULT_PATH)
  find_library(IMATH_LIB NAMES Imath-2_5 Imath PATHS "${DEPS_PREFIX}/lib" NO_DEFAULT_PATH)
  add_library(OpenVDB::openvdb STATIC IMPORTED GLOBAL)
  set_target_properties(OpenVDB::openvdb PROPERTIES
    IMPORTED_LOCATION "${DEPS_PREFIX}/lib/libopenvdb.a"
    INTERFACE_INCLUDE_DIRECTORIES "${DEPS_PREFIX}/include"
    INTERFACE_LINK_LIBRARIES "TBB::tbb;Boost::iostreams;ZLIB::ZLIB;${BLOSC_LIB};${HALF_LIB};${IEX_LIB};${IMATH_LIB}"
  )
  message(STATUS "OpenVDB aktiviert: ${DEPS_PREFIX}/lib/libopenvdb.a")
endif()

# Gebuendelte deps_src Targets (ohne GUI/Python/hidapi/mdns/imgui)
add_subdirectory("${ORCA_SRC}/deps_src/agg" "${CMAKE_BINARY_DIR}/deps_src/agg")
add_subdirectory("${ORCA_SRC}/deps_src/ankerl" "${CMAKE_BINARY_DIR}/deps_src/ankerl")
add_subdirectory("${ORCA_SRC}/deps_src/earcut" "${CMAKE_BINARY_DIR}/deps_src/earcut")
add_subdirectory("${ORCA_SRC}/deps_src/fast_float" "${CMAKE_BINARY_DIR}/deps_src/fast_float")
add_subdirectory("${ORCA_SRC}/deps_src/nanosvg" "${CMAKE_BINARY_DIR}/deps_src/nanosvg")
add_subdirectory("${ORCA_SRC}/deps_src/nlohmann" "${CMAKE_BINARY_DIR}/deps_src/nlohmann")
add_subdirectory("${ORCA_SRC}/deps_src/stb_dxt" "${CMAKE_BINARY_DIR}/deps_src/stb_dxt")
add_subdirectory("${ORCA_SRC}/deps_src/admesh" "${CMAKE_BINARY_DIR}/deps_src/admesh")
add_subdirectory("${ORCA_SRC}/deps_src/clipper2" "${CMAKE_BINARY_DIR}/deps_src/clipper2")
add_subdirectory("${ORCA_SRC}/deps_src/glu-libtess" "${CMAKE_BINARY_DIR}/deps_src/glu-libtess")
add_subdirectory("${ORCA_SRC}/deps_src/libigl" "${CMAKE_BINARY_DIR}/deps_src/libigl")
add_subdirectory("${ORCA_SRC}/deps_src/libnest2d" "${CMAKE_BINARY_DIR}/deps_src/libnest2d")
add_subdirectory("${ORCA_SRC}/deps_src/mcut" "${CMAKE_BINARY_DIR}/deps_src/mcut")
add_subdirectory("${ORCA_SRC}/deps_src/miniz" "${CMAKE_BINARY_DIR}/deps_src/miniz")
add_subdirectory("${ORCA_SRC}/deps_src/minilzo" "${CMAKE_BINARY_DIR}/deps_src/minilzo")
add_subdirectory("${ORCA_SRC}/deps_src/qoi" "${CMAKE_BINARY_DIR}/deps_src/qoi")
add_subdirectory("${ORCA_SRC}/deps_src/semver" "${CMAKE_BINARY_DIR}/deps_src/semver")
add_subdirectory("${ORCA_SRC}/deps_src/hints" "${CMAKE_BINARY_DIR}/deps_src/hints")

# libslic3r Quellen aus OrcaSlicer einbinden
if(NOT MS_ENABLE_STEP)
  add_compile_definitions(MS_DISABLE_OCCT=1)
endif()

add_subdirectory("${ORCA_SRC}/src/libslic3r" "${CMAKE_BINARY_DIR}/libslic3r")
target_include_directories(libslic3r PUBLIC "${ORCA_SRC}/src")
target_sources(libslic3r PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/src/nanosvg_impl.c")

if(NOT MS_ENABLE_STEP)
  target_sources(libslic3r PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/src/occt_stubs.cpp")
endif()

# MobileSlicer C-Schnittstelle
add_library(ms_engine STATIC src/ms_engine.cpp)
target_include_directories(ms_engine PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_compile_definitions(ms_engine PRIVATE MS_ENGINE_USE_LIBSLIC3R=1)
target_link_libraries(ms_engine PUBLIC libslic3r)
if(APPLE)
  target_link_libraries(ms_engine PUBLIC iconv)
  if(MS_ENABLE_STEP)
    target_link_libraries(ms_engine PUBLIC "-framework UIKit")
  endif()
endif()

if(MS_BUILD_TESTS)
  add_executable(ms_engine_test tests/engine_link_test.c)
  target_link_libraries(ms_engine_test PRIVATE ms_engine)
  set_target_properties(ms_engine_test PROPERTIES LINKER_LANGUAGE CXX)
endif()
