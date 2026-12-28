cmake_minimum_required(VERSION 3.20)
project(bluesketch_core VERSION 0.1.0 LANGUAGES C CXX)

if(CMAKE_SOURCE_DIR STREQUAL CMAKE_CURRENT_SOURCE_DIR)
  set(BS_TOP_LEVEL ON)
else()
  set(BS_TOP_LEVEL OFF)  # included via add_subdirectory (Flutter windows/ or Android externalNativeBuild)
endif()
option(BS_WITH_OCCT "Build the OpenCASCADE 3D module (libbs_occt) if OpenCASCADE is found" ON)
option(BS_BUILD_TESTS "Build unit tests" ${BS_TOP_LEVEL})
option(BS_FETCH_EIGEN "Download Eigen 3.4.0 if it is not installed" ON)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_VISIBILITY_INLINES_HIDDEN ON)

find_package(Eigen3 3.3 QUIET NO_MODULE)
if(NOT TARGET Eigen3::Eigen)
  if(NOT BS_FETCH_EIGEN)
    message(FATAL_ERROR "Eigen3 not found: install it or set -DBS_FETCH_EIGEN=ON")
  endif()
  include(FetchContent)
  # SOURCE_SUBDIR points nowhere: download headers only, Eigen's own CMake is not run.
  # DOWNLOAD_EXTRACT_TIMESTAMP exists only since CMake 3.24; the Android SDK ships 3.22.1.
  set(BS_EIGEN_EXTRA_ARGS)
  if(CMAKE_VERSION VERSION_GREATER_EQUAL 3.24)
    set(BS_EIGEN_EXTRA_ARGS DOWNLOAD_EXTRACT_TIMESTAMP TRUE)
  endif()
  FetchContent_Declare(bs_eigen
    URL https://gitlab.com/libeigen/eigen/-/archive/3.4.0/eigen-3.4.0.tar.gz
    URL_HASH SHA256=8586084f71f9bde545ee7fa6d00288b264a2b7ac3607b974e54d13e7162c1c72
    ${BS_EIGEN_EXTRA_ARGS}
    SOURCE_SUBDIR bs_no_cmake)
  FetchContent_MakeAvailable(bs_eigen)
  add_library(bs_eigen_headers INTERFACE)
  target_include_directories(bs_eigen_headers SYSTEM INTERFACE ${bs_eigen_SOURCE_DIR})
  add_library(Eigen3::Eigen ALIAS bs_eigen_headers)
  message(STATUS "BlueSketch: using downloaded Eigen 3.4.0")
endif()

# ---------------------------------------------------------------- PlaneGCS (LGPL, shared)
set(PGCS ${CMAKE_CURRENT_SOURCE_DIR}/third_party/planegcs)
add_library(planegcs SHARED
  ${PGCS}/Sketcher/App/planegcs/GCS.cpp
  ${PGCS}/Sketcher/App/planegcs/Constraints.cpp
  ${PGCS}/Sketcher/App/planegcs/Geo.cpp
  ${PGCS}/Sketcher/App/planegcs/SubSystem.cpp
  ${PGCS}/Sketcher/App/planegcs/qp_eq.cpp)
set_target_properties(planegcs PROPERTIES CXX_STANDARD 23 CXX_VISIBILITY_PRESET default WINDOWS_EXPORT_ALL_SYMBOLS ON
  VISIBILITY_INLINES_HIDDEN OFF)
target_compile_definitions(planegcs PRIVATE PLANEGCS_BUILDING EIGEN_NO_DEBUG)
target_compile_options(planegcs PRIVATE
  $<$<CXX_COMPILER_ID:MSVC>:/FI${PGCS}/shim/planegcs_prelude.h>
  $<$<NOT:$<CXX_COMPILER_ID:MSVC>>:-include ${PGCS}/shim/planegcs_prelude.h -w>)
target_include_directories(planegcs PUBLIC ${PGCS}/shim ${PGCS}/Sketcher/App)
target_link_libraries(planegcs PUBLIC Eigen3::Eigen)

# ---------------------------------------------------------------- bs_sketch (no OCCT)
add_library(bs_sketch STATIC
  src/expr/expr.cpp
  src/params/params.cpp
  src/params/array_fn.cpp
  src/sketch/sketch.cpp
  src/sketch/patterns.cpp
  src/sketch/primitives.cpp
  src/sketch/solver.cpp src/sketch/follow.cpp src/sketch/edit.cpp src/sketch/curves.cpp
  src/sketch/profiles.cpp
  src/sketch/snap.cpp src/sketch/externals.cpp src/sketch/pictures.cpp
  src/image/raster.cpp src/image/portrait.cpp src/image/svg.cpp src/image/fit.cpp src/image/trace.cpp
  third_party/clipper/clipper.cpp)
target_include_directories(bs_sketch PUBLIC src include third_party)
target_compile_definitions(bs_sketch PUBLIC EIGEN_NO_DEBUG)
target_link_libraries(bs_sketch PUBLIC planegcs)

# ---------------------------------------------------------------- bluesketch (C API)
add_library(bs_miniz STATIC third_party/miniz/miniz.c)
target_include_directories(bs_miniz PUBLIC third_party/miniz)

# The Flutter Windows runner executable is also called "bluesketch": in that
# case the library target is bs_core, the file is still bluesketch.dll.
if(TARGET bluesketch)
  set(BS_CORE_TARGET bs_core)
else()
  set(BS_CORE_TARGET bluesketch)
endif()
add_library(${BS_CORE_TARGET} SHARED
  src/doc/document.cpp
  src/doc/recompute.cpp
  src/doc/refs.cpp
  src/doc/paint.cpp
  src/io/threemf.cpp
  src/io/bsk.cpp
  src/capi/capi.cpp
  src/occt/occt_loader.cpp
  src/gpu/gpu_render.cpp
  src/light/light.cpp
  src/light/shadow.cpp
  src/light/tracer.cpp)
target_compile_definitions(${BS_CORE_TARGET} PRIVATE BS_BUILDING_DLL)
set_target_properties(${BS_CORE_TARGET} PROPERTIES OUTPUT_NAME bluesketch PDB_NAME bluesketch_core)
target_link_libraries(${BS_CORE_TARGET} PRIVATE bs_sketch bs_miniz ${CMAKE_DL_LIBS})
find_package(Threads REQUIRED)
target_link_libraries(${BS_CORE_TARGET} PRIVATE Threads::Threads)
if(WIN32)
  # GPU viewport (src/gpu): hidden window + pixel format; opengl32 is loaded at run time
  target_link_libraries(${BS_CORE_TARGET} PRIVATE user32 gdi32)
endif()

# ---------------------------------------------------------------- bs_occt (optional, dlopen'ed)
set(BLUESKETCH_RUNTIME_TARGETS ${BS_CORE_TARGET} planegcs)
if(BS_WITH_OCCT)
  # Prebuilt by tools/build_occt.cmake into third_party/occt/<platform>, else the system one.
  if(ANDROID)
    set(BS_OCCT_PLATFORM "android-${ANDROID_ABI}")
  elseif(WIN32)
    set(BS_OCCT_PLATFORM "windows-x64")
  else()
    set(BS_OCCT_PLATFORM "linux-x64")
  endif()
  set(BS_OCCT_PREFIX "${CMAKE_CURRENT_SOURCE_DIR}/third_party/occt/${BS_OCCT_PLATFORM}" CACHE PATH
      "OpenCASCADE install prefix for this platform")
  if(EXISTS "${BS_OCCT_PREFIX}/lib/cmake/opencascade/OpenCASCADEConfig.cmake")
    find_package(OpenCASCADE CONFIG QUIET PATHS "${BS_OCCT_PREFIX}/lib/cmake/opencascade"
                 NO_DEFAULT_PATH NO_CMAKE_FIND_ROOT_PATH)
  else()
    find_package(OpenCASCADE QUIET)
  endif()
  if(OpenCASCADE_FOUND)
    add_library(bs_occt SHARED src/occt/kernel_occt.cpp)
    target_include_directories(bs_occt PRIVATE src include third_party)
    target_include_directories(bs_occt SYSTEM PRIVATE ${OpenCASCADE_INCLUDE_DIR})
    set(BS_OCCT_LIBS TKernel TKMath TKG2d TKG3d TKGeomBase TKBRep TKGeomAlgo TKTopAlgo
      TKPrim TKBO TKBool TKFillet TKOffset TKShHealing TKMesh TKHLR)
    target_link_libraries(bs_occt PRIVATE ${BS_OCCT_LIBS})
    # OCCT built by tools/build_occt.cmake carries BlueSketch fixes; the
    # loop guard in UnifySameDomain lets the kernel merge periodic faces too.
    set(BS_OCCT_USD_GUARD 0)
    if(EXISTS "${BS_OCCT_PREFIX}/bluesketch-occt-patches.txt")
      file(STRINGS "${BS_OCCT_PREFIX}/bluesketch-occt-patches.txt" bs_patches)
      if("usd-wire-guard" IN_LIST bs_patches)
        set(BS_OCCT_USD_GUARD 1)
      endif()
    endif()
    target_compile_definitions(bs_occt PRIVATE BS_OCCT_USD_GUARD=${BS_OCCT_USD_GUARD})
    # Imported targets are directory-scoped: make them visible to the app's
    # install loop over BLUESKETCH_RUNTIME_TARGETS.
    if(NOT BS_TOP_LEVEL)
      foreach(lib ${BS_OCCT_LIBS})
        get_target_property(is_global ${lib} IMPORTED_GLOBAL)
        if(NOT is_global)
          set_target_properties(${lib} PROPERTIES IMPORTED_GLOBAL TRUE)
        endif()
      endforeach()
    endif()
    if(NOT ANDROID)
      set_target_properties(bs_occt PROPERTIES INSTALL_RPATH "$ORIGIN")
    endif()
    # OCCT shared libs ship next to bs_occt (Android: via third_party/occt/jniLibs).
    list(APPEND BLUESKETCH_RUNTIME_TARGETS bs_occt)
    if(NOT ANDROID)
      list(APPEND BLUESKETCH_RUNTIME_TARGETS ${BS_OCCT_LIBS})
    endif()
    message(STATUS "BlueSketch: 3D module bs_occt ON (OpenCASCADE ${OpenCASCADE_VERSION})")
  else()
    message(STATUS "BlueSketch: OpenCASCADE not found, building without 3D (bs_has_3d() == false)")
  endif()
endif()
# Libraries an app must ship next to the executable / in jniLibs.
if(NOT BS_TOP_LEVEL)
  set(BLUESKETCH_RUNTIME_TARGETS ${BLUESKETCH_RUNTIME_TARGETS} PARENT_SCOPE)
endif()

# ---------------------------------------------------------------- tests
if(BS_BUILD_TESTS)
  enable_testing()
  add_executable(bs_tests tests/main.cpp tests/test_expr.cpp tests/test_params.cpp
    tests/test_sketch.cpp tests/test_doc.cpp tests/test_3d.cpp tests/test_paint.cpp tests/test_light.cpp tests/test_shadow_cut.cpp
    tests/test_picture.cpp)
  target_link_libraries(bs_tests PRIVATE bs_sketch ${BS_CORE_TARGET} bs_miniz)
  if(MSVC)
    target_compile_definitions(bs_tests PRIVATE _USE_MATH_DEFINES)  # M_PI
  endif()
  if(DEFINED BS_OCCT_USD_GUARD)
    target_compile_definitions(bs_tests PRIVATE BS_OCCT_USD_GUARD=${BS_OCCT_USD_GUARD})
  endif()
  add_test(NAME bs_tests COMMAND bs_tests)
endif()
