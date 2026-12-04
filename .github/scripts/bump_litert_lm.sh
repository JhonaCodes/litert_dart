#!/usr/bin/env bash
# Updates the LiteRT-LM release that native-build.yml builds from:
# the version and checksums in .github/workflows/native-build.yml, the
# vendored C API headers in third_party/litert_lm/c/, and the generated
# bindings.
#
#   bump_litert_lm.sh [version]   # default: upstream's latest release
#
# Writes `changed`, `version` and `previous` to $GITHUB_OUTPUT when set.
# Needs curl, jq, sha256sum, unzip, the Dart SDK and libclang (for ffigen).
set -euo pipefail

workflow=.github/workflows/native-build.yml
api=https://api.github.com/repos/google-ai-edge/LiteRT-LM/releases
auth=()
if [[ -n "${GH_TOKEN:-}" ]]; then
  auth=(-H "Authorization: Bearer ${GH_TOKEN}")
fi

previous="$(sed -n "s/^  LITERT_LM_VERSION: '\(.*\)'$/\1/p" "${workflow}")"
version="${1:-}"
if [[ -z "${version}" ]]; then
  version="$(curl -fsSL "${auth[@]}" "${api}/latest" | jq -r .tag_name)"
fi
version="${version#v}"
if ! [[ "${version}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "unexpected LiteRT-LM version '${version}'" >&2
  exit 1
fi

output() {
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then echo "$1" >>"${GITHUB_OUTPUT}"; fi
}
output "previous=${previous}"
output "version=${version}"
if [[ "${version}" == "${previous}" ]]; then
  echo "Already on LiteRT-LM ${version}."
  output "changed=false"
  exit 0
fi

tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT

curl -fsSL --retry 5 -o "${tmp}/src.tar.gz" \
  "https://github.com/google-ai-edge/LiteRT-LM/archive/refs/tags/v${version}.tar.gz"
source_sha="$(sha256sum "${tmp}/src.tar.gz" | cut -d' ' -f1)"
mkdir "${tmp}/src"
tar -xzf "${tmp}/src.tar.gz" -C "${tmp}/src" --strip-components=1 \
  --wildcards '*/c/*.h' '*/runtime/testdata/test_lm.litertlm'
model_sha="$(sha256sum "${tmp}/src/runtime/testdata/test_lm.litertlm" | cut -d' ' -f1)"

zip="$(curl -fsSL "${auth[@]}" "${api}/tags/v${version}" |
  jq -r '.assets[].name | select(test("^litert_lm_c_api-[0-9.]+\\.zip$"))' | head -n 1)"
if [[ -z "${zip}" ]]; then
  echo "LiteRT-LM v${version} has no litert_lm_c_api-*.zip release asset;" \
    "macOS and Windows need it (see native-build.yml)." >&2
  exit 1
fi
curl -fsSL --retry 5 -o "${tmp}/capi.zip" \
  "https://github.com/google-ai-edge/LiteRT-LM/releases/download/v${version}/${zip}"
zip_sha="$(sha256sum "${tmp}/capi.zip" | cut -d' ' -f1)"

sed -i \
  -e "s/^  LITERT_LM_VERSION: '.*'$/  LITERT_LM_VERSION: '${version}'/" \
  -e "s|^  # sha256 of https://github.com/google-ai-edge/LiteRT-LM/archive/refs/tags/v.*|  # sha256 of https://github.com/google-ai-edge/LiteRT-LM/archive/refs/tags/v${version}.tar.gz|" \
  -e "s/^  LITERT_LM_SOURCE_SHA256: '.*'$/  LITERT_LM_SOURCE_SHA256: '${source_sha}'/" \
  -e "s/^  LITERT_LM_C_API_ZIP: '.*'$/  LITERT_LM_C_API_ZIP: '${zip}'/" \
  -e "s/^  LITERT_LM_C_API_ZIP_SHA256: '.*'$/  LITERT_LM_C_API_ZIP_SHA256: '${zip_sha}'/" \
  -e "s/^  SMOKE_MODEL_SHA256: '.*'$/  SMOKE_MODEL_SHA256: '${model_sha}'/" \
  "${workflow}"

for header in engine.h conversation.h error_reporter.h api_export.h; do
  cp "${tmp}/src/c/${header}" third_party/litert_lm/c/
done
dart pub get
dart run ffigen --config ffigen.yaml
dart format lib/src/client/litert_lm_bindings.dart

output "changed=true"
echo "Updated LiteRT-LM from ${previous} to ${version}."
