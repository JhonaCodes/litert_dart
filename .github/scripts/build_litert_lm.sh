#!/usr/bin/env bash
# Builds LiteRT-LM's C API as a shared library with upstream's CMake build,
# plus the litert_dart stream proxy, and copies both into <output dir> under
# their release asset names.
#
#   build_litert_lm.sh <target> <LiteRT-LM source dir> <output dir>
#
# <target> is linux-x64, linux-arm64, android-arm64 or android-x64. Android
# needs ANDROID_NDK_ROOT (NDK r28b, the version upstream's presets use).
set -euo pipefail

target="$1"
src="$(cd "$2" && pwd)"
mkdir -p "$3"
out="$(cd "$3" && pwd)"
repo="$(cd "$(dirname "$0")/../.." && pwd)"

# Upstream's CMake build has no shared C API library; add one with the same
# exports as upstream's Bazel `//c:litert-lm` target.
pkg="${src}/cmake/packages/litert_lm"
cp "${repo}/.github/litert_lm/litert_dart_shared.cmake" "${pkg}/"
if ! grep -q litert_dart_shared.cmake "${pkg}/CMakeLists.txt"; then
  printf '\ninclude("${CMAKE_CURRENT_LIST_DIR}/litert_dart_shared.cmake")\n' \
    >>"${pkg}/CMakeLists.txt"
fi

# Everything ends up in a shared library, so every dependency has to be
# position independent. Most of upstream's packages set
# CMAKE_POSITION_INDEPENDENT_CODE, but not all (re2, for one), and CMake picks
# these up for the projects that don't set their own flags.
export CFLAGS="${CFLAGS:-} -fPIC"
export CXXFLAGS="${CXXFLAGS:-} -fPIC"

cd "${src}"
case "${target}" in
  linux-x64 | linux-arm64)
    preset=default
    cmake --preset default
    cc=(clang)
    strip=(strip)
    ;;
  android-arm64 | android-x64)
    : "${ANDROID_NDK_ROOT:?set ANDROID_NDK_ROOT to an NDK r28b}"
    if [[ "${target}" == android-arm64 ]]; then
      abi=arm64-v8a triple=aarch64-linux-android
    else
      abi=x86_64 triple=x86_64-linux-android
    fi
    rustup target add "${triple}"
    tc="${ANDROID_NDK_ROOT}/toolchains/llvm/prebuilt/linux-x86_64/bin"
    # Upstream only has an x86_64 preset; its toolchain file handles both
    # ABIs, so override the ABI and compilers.
    preset=android-x86_64
    cmake --preset android-x86_64 \
      -DANDROID_NDK_ROOT="${ANDROID_NDK_ROOT}" \
      -DCMAKE_ANDROID_NDK="${ANDROID_NDK_ROOT}" \
      -DANDROID_ABI="${abi}" \
      -DCMAKE_ANDROID_ARCH_ABI="${abi}" \
      -DLITERTLM_CC_NDK="${tc}/${triple}34-clang" \
      -DLITERTLM_CXX_NDK="${tc}/${triple}34-clang++"
    cc=("${tc}/${triple}34-clang" -Wl,-z,max-page-size=16384)
    strip=("${tc}/llvm-strip")
    ;;
  *)
    echo "unknown target ${target}" >&2
    exit 64
    ;;
esac

cmake --build "cmake/build/${preset}"

lib="$(find "cmake/build/${preset}" -name liblitert-lm.so -type f | head -n 1)"
if [[ -z "${lib}" ]]; then
  echo "liblitert-lm.so was not built" >&2
  exit 1
fi
cp "${lib}" "${out}/liblitert-lm-${target}.so"

"${cc[@]}" -std=c99 -O2 -Wall -Wextra -Werror -shared -fPIC \
  -fvisibility=hidden -Wl,-soname,liblitert_dart_stream_proxy.so \
  -o "${out}/liblitert_dart_stream_proxy-${target}.so" \
  "${repo}/src/litert_dart_stream_proxy.c"
"${strip[@]}" --strip-unneeded "${out}/liblitert_dart_stream_proxy-${target}.so"

ls -l "${out}"
