#!/usr/bin/env bash
# Downloads the LiteRT-LM source archive of LITERT_LM_VERSION, checks it
# against LITERT_LM_SOURCE_SHA256 and extracts it to ./litert-lm-src.
#
# The archive is GitHub's tag archive. GitHub keeps these stable for existing
# tags, but if it ever changes how it generates them the checksum will no
# longer match and this fails closed; re-verify the tag and update the
# checksum in .github/workflows/native-build.yml.
set -euo pipefail

: "${LITERT_LM_VERSION:?}"
: "${LITERT_LM_SOURCE_SHA256:?}"

archive="LiteRT-LM-v${LITERT_LM_VERSION}.tar.gz"
url="https://github.com/google-ai-edge/LiteRT-LM/archive/refs/tags/v${LITERT_LM_VERSION}.tar.gz"

curl -fsSL --retry 5 --retry-all-errors -o "${archive}" "${url}"
if command -v sha256sum >/dev/null; then
  echo "${LITERT_LM_SOURCE_SHA256}  ${archive}" | sha256sum -c -
else
  echo "${LITERT_LM_SOURCE_SHA256}  ${archive}" | shasum -a 256 -c -
fi

rm -rf litert-lm-src
mkdir litert-lm-src
tar -xzf "${archive}" -C litert-lm-src --strip-components=1
rm "${archive}"
