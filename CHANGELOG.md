# Changelog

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
