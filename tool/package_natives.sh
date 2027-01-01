#!/usr/bin/env bash
# Prepares the native libraries of a release on a Mac, without CI.
#
#   tool/package_natives.sh <LiteRT-LM version> <C API version> <output dir>
#   tool/package_natives.sh 0.21.0 1.2.0 build/natives
#
# Takes LiteRT-LM from Google's own release and builds the stream proxy here.
# Needs gh, Xcode's command line tools and an Android NDK (ANDROID_NDK_ROOT,
# or the newest one installed by Android Studio).
set -euo pipefail

version="$1" api="$2"
mkdir -p "$3"
out="$(cd "$3" && pwd)"
repo="$(cd "$(dirname "$0")/.." && pwd)"
proxy="${repo}/src/litert_dart_stream_proxy.c"
ndk="${ANDROID_NDK_ROOT:-$(ls -d "${HOME}"/Library/Android/sdk/ndk/* | sort -V | tail -1)}"
bin="$(echo "${ndk}"/toolchains/llvm/prebuilt/*/bin)"
flags=(-std=c99 -O2 -Wall -Wextra -Werror -fvisibility=hidden)

tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
gh release download "v${version}" --repo google-ai-edge/LiteRT-LM \
  --pattern "litert_lm_c_api-${api}.zip" --dir "${tmp}"
unzip -qo "${tmp}/litert_lm_c_api-${api}.zip" 'lib/*' -d "${tmp}"

# Google ships the libraries read-only, which breaks the second Gradle build.
copy() { install -m 755 "${tmp}/lib/$1" "${out}/$2"; }
copy macos_arm64/liblitert-lm.dylib liblitert-lm-macos-arm64.dylib
copy android_arm64/liblitert-lm.so liblitert-lm-android-arm64.so
copy android_x86_64/liblitert-lm.so liblitert-lm-android-x64.so

# Dart rewrites the install names, so the header needs room for longer ones.
clang "${flags[@]}" -arch arm64 -dynamiclib -Wl,-headerpad_max_install_names \
  -install_name @rpath/liblitert_dart_stream_proxy.dylib \
  -o "${out}/liblitert_dart_stream_proxy-macos-arm64.dylib" "${proxy}"
for target in arm64:aarch64 x64:x86_64; do
  lib="${out}/liblitert_dart_stream_proxy-android-${target%%:*}.so"
  "${bin}/${target##*:}-linux-android30-clang" "${flags[@]}" -shared -fPIC \
    -Wl,-z,max-page-size=16384 -Wl,-soname,liblitert_dart_stream_proxy.so \
    -o "${lib}" "${proxy}"
  "${bin}/llvm-strip" --strip-unneeded "${lib}"
done

(cd "${out}" && shasum -a 256 liblitert* | tee SHA256SUMS.txt)
