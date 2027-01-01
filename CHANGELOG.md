# Changelog

## 0.4.0

- The native libraries come with the package now: a build hook
  (`hook/build.dart`) downloads them on the first `dart run`, `dart test` or
  `dart build`, checks their SHA-256 and bundles them as code assets. No more
  `fetch_natives` step, `./native/` directory or `LITERTLM_LIB_DIR`.
- New `local` and `system` build modes under
  `hooks.user_defines.litert_dart` for using your own LiteRT-LM libraries
  (see "Native libraries" in the README). `LITERTLM_LIB_DIR` is ignored with a
  warning; `buildMode: local` with `localPath` replaces it.
- The libraries are LiteRT-LM 0.20.1 (C API 1.1), built by the new
  `.github/workflows/native-build.yml` for Linux x64/arm64, Android
  arm64/x64, macOS arm64 and Windows x64. The bindings are regenerated with
  ffigen as `@Native` functions against the upstream C API, which no longer
  needs the flutter_gemma patches.
- `LiteRtModel.startChat` opens a `LiteRtChat`: a conversation that keeps its
  context between messages, with a system message, sampling options, `stop()`
  and `metrics` (token counts and speed measured by the engine).
- LoRA adapters: `load(..., loraRank:)` and `startChat(loraPath:)`. The
  `.litertlm` file must have been exported with LoRA inputs of that rank.
- `load` accepts `cacheDir` (`':nocache'` turns the weight cache off) and
  `threads`.
- `dart run litert_dart:fetch_natives` only prints a deprecation notice, and
  `nativeLibDir()` / `platformDir()` are deprecated. Both will be removed in
  the next release.
- To compile an executable, use `dart build cli` (it bundles the libraries)
  instead of `dart compile exe`.

## 0.3.0

- `ask`/`askStream` accept an optional `maxOutputTokens` to cap the answer
  length per call (stops a single prompt from consuming the whole context).
  Plumbed through the legacy conversation into the native session config.
- `LICENSE` is the plain MIT text again (both copyright holders kept), so
  pub.dev recognizes it; the note on the vendored `flutter_gemma` FFI layer and
  the prebuilt LiteRT-LM binaries moved to `NOTICE`.
- Requires Dart `^3.14.0`. `lints ^6.1.0`, `test ^1.33.0`; code formatted with
  the current `dart format` style.

## 0.2.0

- Vision support: `load(..., enableVision: true)` + `ask(prompt, images: [...])`
  for multimodal models (e.g. Gemma-4). Image analysis works on CPU (slow).

## 0.1.1

- `ask`/`askStream` accept a `think` flag to enable the model's thinking mode
  (reasoning emitted before the answer, wrapped in channel markers).

## 0.1.0

- First working release.
- `LiteRtModel.load / ask / askStream / close`: on-device inference of
  `.litertlm` models in pure Dart (no Flutter), over `dart:ffi` to the native
  LiteRT-LM engine.
- `dart run litert_dart:fetch_natives`: downloads the native libraries from this
  project's own SHA256-verified GitHub release into `./native/<platform>`.
- CPU backend (default). Platforms: macOS arm64, Linux x86_64/arm64.
- FFI layer derived from `flutter_gemma_litertlm` (MIT, © Sasha Denisov); native
  libraries built from LiteRT-LM (Apache-2.0).
