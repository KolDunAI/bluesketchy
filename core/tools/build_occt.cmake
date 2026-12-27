# Builds OpenCASCADE (only the modeling modules BlueSketch needs) once per
# platform and installs it into core/third_party/occt/<PLATFORM>, where
# core/CMakeLists.txt finds it automatically.
#
#   cmake -DPLATFORM=<platform> [-DANDROID_NDK=<ndk>] [-DOCCT_SRC=<dir>] -P core/tools/build_occt.cmake
#
# PLATFORM: windows-x64 | linux-x64 | android-arm64-v8a | android-armeabi-v7a
#           | android-x86_64 | android-x86
# OCCT_SRC: existing OCCT source tree; otherwise V7_8_1 is downloaded.
# JOBS:     parallel build jobs (default: number of CPUs).
# GENERATOR: CMake generator override, e.g. "Ninja" or "Visual Studio 18 2026".
#           Windows default: Ninja inside a VS Developer Prompt (when ninja is
#           on PATH), otherwise the newest Visual Studio this CMake knows.
cmake_minimum_required(VERSION 3.20)

set(OCCT_TAG V7_8_1)
set(OCCT_URL "https://github.com/Open-Cascade-SAS/OCCT/archive/refs/tags/${OCCT_TAG}.tar.gz")

if(NOT PLATFORM)
  message(FATAL_ERROR "Pass -DPLATFORM=windows-x64|linux-x64|android-<abi>")
endif()
get_filename_component(CORE_DIR "${CMAKE_CURRENT_LIST_DIR}/.." ABSOLUTE)
set(WORK "${CORE_DIR}/third_party/occt-build")
set(PREFIX "${CORE_DIR}/third_party/occt/${PLATFORM}")
if(NOT JOBS)
  cmake_host_system_information(RESULT JOBS QUERY NUMBER_OF_LOGICAL_CORES)
endif()

# ---- source
if(NOT OCCT_SRC)
  set(OCCT_SRC "${WORK}/src-${OCCT_TAG}")
  if(NOT EXISTS "${OCCT_SRC}/CMakeLists.txt")
    set(tgz "${WORK}/occt-${OCCT_TAG}.tar.gz")
    if(NOT EXISTS "${tgz}")
      message(STATUS "Downloading OCCT ${OCCT_TAG} (~50 MB)...")
      file(DOWNLOAD "${OCCT_URL}" "${tgz}" SHOW_PROGRESS STATUS st)
      list(GET st 0 code)
      if(NOT code EQUAL 0)
        file(REMOVE "${tgz}")
        message(FATAL_ERROR "Download failed: ${st}")
      endif()
    endif()
    message(STATUS "Unpacking...")
    file(ARCHIVE_EXTRACT INPUT "${tgz}" DESTINATION "${WORK}/unpack")
    file(GLOB top "${WORK}/unpack/*")
    file(RENAME "${top}" "${OCCT_SRC}")
    file(REMOVE_RECURSE "${WORK}/unpack")
  endif()
endif()

# ---- BlueSketch fixes to the OCCT source (see occt_patches.cmake)
include("${CMAKE_CURRENT_LIST_DIR}/occt_patches.cmake")

# ---- configure
set(args
  -DCMAKE_BUILD_TYPE=Release
  -DBUILD_LIBRARY_TYPE=Shared
  "-DINSTALL_DIR=${PREFIX}"
  -DINSTALL_DIR_LAYOUT=Unix
  -DBUILD_MODULE_FoundationClasses=ON
  -DBUILD_MODULE_ModelingData=ON
  -DBUILD_MODULE_ModelingAlgorithms=ON
  -DBUILD_MODULE_Visualization=OFF
  -DBUILD_MODULE_ApplicationFramework=OFF
  -DBUILD_MODULE_DataExchange=OFF
  -DBUILD_MODULE_DETools=OFF
  -DBUILD_MODULE_Draw=OFF
  -DBUILD_DOC_Overview=OFF
  -DBUILD_SAMPLES_QT=OFF
  -DUSE_TK=OFF -DUSE_FREETYPE=OFF -DUSE_FREEIMAGE=OFF -DUSE_OPENGL=OFF -DUSE_GLES2=OFF
  -DUSE_XLIB=OFF -DUSE_D3D=OFF -DUSE_VTK=OFF -DUSE_TBB=OFF -DUSE_RAPIDJSON=OFF -DUSE_DRACO=OFF
  # Android/Windows: OCCT itself builds plain libTKxxx.so / TKxxx.dll names (APK needs that)
  -DBUILD_RELEASE_DISABLE_EXCEPTIONS=OFF
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5)  # CMake 4.x: OCCT still declares cmake_minimum_required < 3.5  # keep Standard_Failure in Release: the core relies on it

if(PLATFORM STREQUAL "windows-x64")
  # Find a Visual Studio that actually has the C++ x64 toolset.
  set(pf86 "ProgramFiles(x86)")
  set(vswhere "$ENV{${pf86}}/Microsoft Visual Studio/Installer/vswhere.exe")
  if(NOT EXISTS "${vswhere}")
    set(vswhere "C:/Program Files (x86)/Microsoft Visual Studio/Installer/vswhere.exe")
  endif()
  set(vs_path "")
  set(vs_ver "")
  if(EXISTS "${vswhere}")
    execute_process(COMMAND "${vswhere}" -latest -products * -prerelease
                            -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64
                            -property installationPath
                    OUTPUT_VARIABLE vs_path OUTPUT_STRIP_TRAILING_WHITESPACE)
    execute_process(COMMAND "${vswhere}" -latest -products * -prerelease
                            -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64
                            -property installationVersion
                    OUTPUT_VARIABLE vs_ver OUTPUT_STRIP_TRAILING_WHITESPACE)
  endif()
  if(NOT GENERATOR)
    find_program(NINJA_EXE ninja)
    find_program(CL_EXE cl)
    if(NINJA_EXE AND CL_EXE AND "$ENV{VSCMD_ARG_TGT_ARCH}" STREQUAL "x64")
      set(GENERATOR "Ninja")  # inside "x64 Native Tools Command Prompt"
    elseif(vs_path)
      string(REGEX MATCH "^[0-9]+" vs_major "${vs_ver}")
      if(vs_major STREQUAL "18")
        set(GENERATOR "Visual Studio 18 2026")
      elseif(vs_major STREQUAL "17")
        set(GENERATOR "Visual Studio 17 2022")
      elseif(vs_major STREQUAL "16")
        set(GENERATOR "Visual Studio 16 2019")
      else()
        message(FATAL_ERROR "Unsupported Visual Studio ${vs_ver} at ${vs_path}")
      endif()
    else()
      message(FATAL_ERROR
        "No Visual Studio with C++ tools found.\n"
        "Open Visual Studio Installer -> Modify -> tick the workload "
        "\"Desktop development with C++\" (it also needs \"MSVC ... x64/x86 build tools\" and a Windows SDK), "
        "install, then run this command again. `flutter doctor` checks the same thing.")
    endif()
  endif()
  if(GENERATOR STREQUAL "")
    message(FATAL_ERROR "GENERATOR is empty")
  endif()
  list(APPEND args -G "${GENERATOR}")
  if(GENERATOR MATCHES "^Visual Studio")
    list(APPEND args -A x64)
    if(vs_path)
      list(APPEND args "-DCMAKE_GENERATOR_INSTANCE=${vs_path}")
    endif()
  endif()
  message(STATUS "Generator: ${GENERATOR} ${vs_path}")
elseif(PLATFORM MATCHES "^android-(.+)$")
  set(abi "${CMAKE_MATCH_1}")
  if(NOT ANDROID_NDK)
    set(ANDROID_NDK "$ENV{ANDROID_NDK_HOME}")
  endif()
  if(NOT ANDROID_NDK)
    set(ANDROID_NDK "$ENV{ANDROID_NDK_ROOT}")
  endif()
  if(NOT EXISTS "${ANDROID_NDK}/build/cmake/android.toolchain.cmake")
    message(FATAL_ERROR "Pass -DANDROID_NDK=<path to NDK> (or set ANDROID_NDK_HOME)")
  endif()
  list(APPEND args -G Ninja
    "-DCMAKE_TOOLCHAIN_FILE=${ANDROID_NDK}/build/cmake/android.toolchain.cmake"
    -DANDROID_ABI=${abi} -DANDROID_PLATFORM=android-24 -DANDROID_STL=c++_shared)
elseif(PLATFORM STREQUAL "linux-x64")
  list(APPEND args "-DCMAKE_INSTALL_RPATH=\$ORIGIN")
else()
  message(FATAL_ERROR "Unknown PLATFORM ${PLATFORM}")
endif()

set(bdir "${WORK}/build-${PLATFORM}")
# A previous configure with another generator (or a failed one) poisons the cache.
if(EXISTS "${bdir}/CMakeCache.txt")
  file(STRINGS "${bdir}/CMakeCache.txt" oldgen REGEX "^CMAKE_GENERATOR:INTERNAL=")
  string(REPLACE "CMAKE_GENERATOR:INTERNAL=" "" oldgen "${oldgen}")
  if(GENERATOR AND NOT oldgen STREQUAL GENERATOR)
    message(STATUS "Generator changed (${oldgen} -> ${GENERATOR}): clearing ${bdir}")
    file(REMOVE_RECURSE "${bdir}")
  endif()
endif()
message(STATUS "Configuring OCCT for ${PLATFORM} -> ${PREFIX}")
execute_process(COMMAND "${CMAKE_COMMAND}" -S "${OCCT_SRC}" -B "${bdir}" ${args} RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
  message(FATAL_ERROR "OCCT configure failed")
endif()
message(STATUS "Building OCCT with ${JOBS} jobs (20-60 min the first time)...")
execute_process(COMMAND "${CMAKE_COMMAND}" --build "${bdir}" --config Release --parallel ${JOBS} RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
  message(FATAL_ERROR "OCCT build failed")
endif()
execute_process(COMMAND "${CMAKE_COMMAND}" --install "${bdir}" --config Release RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
  message(FATAL_ERROR "OCCT install failed")
endif()
bs_write_occt_patch_marker("${PREFIX}")
if(abi)
  # Gradle packs everything under jniLibs/<abi>/ into the APK.
  file(GLOB sos "${PREFIX}/lib/libTK*.so")
  file(COPY ${sos} DESTINATION "${CORE_DIR}/third_party/occt/jniLibs/${abi}")
endif()
message(STATUS "OCCT installed to ${PREFIX}. You can delete ${WORK} to free space.")
