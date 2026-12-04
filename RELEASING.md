# Releasing

## Native libraries

The default `fetch` build mode of [`hook/build.dart`](hook/build.dart)
downloads prebuilt libraries from a GitHub release of this repository and
checks them against the SHA-256 hashes in
[`lib/src/hook_helpers/hashes.dart`](lib/src/hook_helpers/hashes.dart). The
hashes are published with the package, so a published version always gets
exactly the libraries it was tested with.

[`.github/workflows/native-build.yml`](.github/workflows/native-build.yml)
makes those releases. It pins a LiteRT-LM version (`LITERT_LM_VERSION`) and the
checksums of everything it downloads, and for each target produces
`liblitert-lm` (the LiteRT-LM C API) and `liblitert_dart_stream_proxy` (built
from [`src/litert_dart_stream_proxy.c`](src/litert_dart_stream_proxy.c)):

| Target | LiteRT-LM from |
|---|---|
| `linux-x64`, `linux-arm64` | upstream source, CMake, on Ubuntu 22.04 (glibc 2.35) |
| `android-arm64`, `android-x64` | upstream source, CMake, NDK r28b, API 34 |
| `macos-arm64`, `windows-x64` | upstream's `litert_lm_c_api-*.zip` release (Bazel build) |

Upstream's CMake build only produces static archives and `litert_lm_main`, so
[`.github/litert_lm/litert_dart_shared.cmake`](.github/litert_lm/litert_dart_shared.cmake)
adds a shared library with the same link recipe and the same exports as
upstream's Bazel `//c:litert-lm` target (only `litert_lm_*`). Upstream's CI
runs the CMake build for Linux x86_64 and Android x86_64 only, which is why
macOS and Windows use upstream's prebuilt library. iOS, macOS x64 and Windows
arm64 are left out: upstream has neither a CMake build nor a prebuilt
library for them.

Every job checks the exported symbols and smoke-tests the libraries where the
runner can run them: it loads both, resolves the C API functions litert_dart
uses, and streams a few tokens from upstream's tiny `test_lm.litertlm` test
model through the stream proxy.

On pull requests that touch the native build, the workflow only builds and
tests. On `main` (pushes that touch the native build, or a manual run of the
workflow on `main`) it also:

1. Publishes the libraries and a `SHA256SUMS.txt` as a release named
   `native-<LiteRT-LM version>-<date>-<commit>`. Releases are never
   overwritten; delete a broken one to build the same commit again.
2. Opens a pull request that pins the new release in `hashes.dart`, with the
   hashes computed from the published assets.

To ship new libraries:

1. Run the "Native libraries" workflow on `main` (Actions tab, "Run
   workflow"), or merge a change to the native build. The Linux and Android
   builds take a few hours on the standard runners.
2. Merge the pin pull request.
3. Publish the package as usual. Do not publish while `hashes.dart` still
   says `unreleased`: `fetch` would fail for everyone.

To pin a release by hand, or to try libraries from a local directory:

```bash
dart run tool/regenerate_hashes.dart --version native-0.20.1-20261204-0123456789ab
dart run tool/regenerate_hashes.dart --version my-test --dir path/to/assets
```

## Updating LiteRT-LM

[`.github/workflows/upstream-update.yml`](.github/workflows/upstream-update.yml)
checks for a new LiteRT-LM release every Monday (or when run by hand, with an
optional version) and opens a pull request that runs
[`.github/scripts/bump_litert_lm.sh`](.github/scripts/bump_litert_lm.sh): new
version and checksums in `native-build.yml`, new C API headers in
`third_party/litert_lm/c/`, and regenerated bindings
(`dart run ffigen --config ffigen.yaml`, which needs libclang). The C API
follows semantic versioning, so a minor version only adds functions; if the
client needs changes, push them to that pull request. After merging it, ship
new libraries as above.

## Optional repository settings

The workflows use the default `GITHUB_TOKEN` and assume no special setup. A
few settings make them nicer:

- "Allow GitHub Actions to create and approve pull requests" (Settings,
  Actions, General). Without it, the pin and update jobs push their branch and
  print a link to open the pull request by hand.
- Pull requests opened with `GITHUB_TOKEN` do not trigger other workflows. To
  get CI on them, either close and reopen them, or change the `gh pr create`
  steps to use a fine-grained personal access token stored as a secret.
- Branch protection on `main` with the CI and "Native libraries" checks
  required, and auto-merge for the pin pull requests.
- A build cache (ccache or sccache with `actions/cache`) would make the Linux
  and Android builds faster; upstream uses sccache with a GCS bucket.
