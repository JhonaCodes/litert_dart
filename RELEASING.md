# Releasing

Everything runs on a Mac; this repository does not use GitHub Actions.

1. Prepare the native libraries. LiteRT-LM comes from Google's own release and
   the stream proxy is built locally, for macOS arm64 and Android arm64/x64:

   ```bash
   tool/package_natives.sh 0.21.0 1.2.0 build/natives
   ```

2. Upload the files in `build/natives` to a GitHub release of this repository
   named after the engine, like `native-v0.21.0`. Never replace the files of a
   published release: apps pin their SHA-256.
   The release also needs Linux arm64/x64 and Windows x64, which the script does
   not cover: take `liblitert-lm` from the same zip and build
   `src/litert_dart_stream_proxy.c` on those systems.
3. Pin them with `dart run tool/regenerate_hashes.dart --version <release>`.
   Until then `buildMode: fetch` fails with a message that says so, and apps
   have to use `local` or `system`.
4. Run `dart format`, `dart analyze` and `dart test`, load a real model on a
   Mac and on an Android device, and publish the package.

To move to a new C API, copy its headers to `third_party/litert_lm/c/` and run
`dart run ffigen --config ffigen.yaml`.
