# Adds a `litert-lm` shared library target (liblitert-lm.so / .dylib /
# litert-lm.dll) to LiteRT-LM's CMake build.
#
# Upstream's CMake build links the C API only into the static archives and the
# `litert_lm_main` executable. Upstream's Bazel build has a `//c:litert-lm`
# shared library (the one in its `litert_lm_c_api-*.zip` releases). This file
# rebuilds that library from the CMake archives, with the same link recipe as
# `litert_lm_main` (minus the Python library and the shared KissFFT, which the
# C API does not need) and the same symbol exports as the Bazel target: only
# the `litert_lm_*` C API.
#
# .github/scripts/build_litert_lm.sh copies this file into
# cmake/packages/litert_lm/ and includes it at the end of that directory's
# CMakeLists.txt, where the variables used below are defined.

if(NOT TARGET litert_lm_main)
  return()
endif()

set(_litert_dart_stub "${CMAKE_CURRENT_BINARY_DIR}/litert_dart_shared_stub.c")
file(WRITE "${_litert_dart_stub}"
  "/* Generated: the C API objects come from the whole archives. */\n")

# KissFFT is built as a shared library; link its (PIC) objects in instead so
# that liblitert-lm has no dependencies beyond the system libraries.
add_library(litert_dart_shared SHARED "${_litert_dart_stub}"
  $<TARGET_OBJECTS:kissfft>)
set_target_properties(litert_dart_shared PROPERTIES
  OUTPUT_NAME "litert-lm"
  PREFIX "${CMAKE_SHARED_LIBRARY_PREFIX}"
  LINKER_LANGUAGE CXX)
add_dependencies(litert_dart_shared litert_lm_main)
if(TARGET litertlm_anchor)
  add_dependencies(litert_dart_shared litertlm_anchor)
endif()

if(APPLE)
  target_link_options(litert_dart_shared PRIVATE
    "LINKER:-exported_symbol,_litert_lm_*"
    "LINKER:-dead_strip"
    "LINKER:-x"
    "LINKER:-install_name,@rpath/liblitert-lm.dylib")
elseif(MSVC)
  # Not built in CI (see RELEASING.md). Kept so a local MSVC build gets a DLL.
  target_link_options(litert_dart_shared PRIVATE "/FORCE:MULTIPLE")
else()
  target_link_options(litert_dart_shared PRIVATE
    "LINKER:--version-script=${LITERTLM_PROJECT_ROOT}/c/litert_lm_c_api_linux.lds"
    "LINKER:--gc-sections"
    "LINKER:-Bsymbolic"
    "LINKER:-soname,liblitert-lm.so"
    "LINKER:--strip-all"
    "LINKER:--as-needed")
  # Like upstream's prebuilt libraries: link the C++ runtime statically, so
  # there are no libstdc++ version requirements on Linux and no
  # libc++_shared.so to ship on Android.
  target_link_options(litert_dart_shared PRIVATE
    "-static-libstdc++" "-static-libgcc")
  if(ANDROID)
    # 16 KB page alignment for Android 15+ devices.
    target_link_options(litert_dart_shared PRIVATE
      "LINKER:-z,max-page-size=16384"
      "LINKER:-z,common-page-size=16384")
  endif()
endif()

target_link_libraries(litert_dart_shared
  PRIVATE
    ${_LITERTLM_LINK_MULTIDEF}
    ${_LITERTLM_LINK_GROUP_START}
    ${_LITERTLM_LINK_WHOLE_START}
    ${_LITERTLM_ODML_EXPANDED_LIST}
    ${_LITERTLM_CORE_EXPANDED_LIST}
    ${_LITERTLM_LINK_WHOLE_END}
    libpng_lib
    miniaudio_lib
    minizip_lib
    minja_lib
    highway_lib
    zlib_lib
    antlr_lib
    LiteRTLM::nlohmann_json::nlohmann_json
    opencl_headers_lib
    ${_LITERTLM_SYSLIBS}
    ${_LITERTLM_LINK_GROUP_END}
)
