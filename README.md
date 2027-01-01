# litert_dart

**On-device LLM inference in pure Dart** (`dart:ffi`), **no Flutter**.
Load a LiteRT-LM model (`.litertlm`) — Gemma, Qwen, DeepSeek… — and generate text
100% locally, no cloud.

```dart
import 'package:litert_dart/litert_dart.dart';

final model = await LiteRtModel.load('/path/gemma-4-E2B-it.litertlm');
print(await model.ask('What is 2 + 2? Answer briefly.'));
await model.close();
```

## Why it exists

`flutter_gemma` is a **Flutter plugin**: it requires the Flutter engine (a window)
and bundles the native binaries inside a `.app`. That makes it unusable from a
plain `dart run` (a CLI, an HTTP server, a worker).

`litert_dart` takes the **FFI layer** (bindings + client, derived from
`flutter_gemma_litertlm`, MIT) and runs it **without Flutter**, against the
official LiteRT-LM native binaries. Same engine, no Flutter, no UI.

> The inference is done by the native **LiteRT-LM (C++) engine**. Dart only
> orchestrates over FFI — it does not change generation speed.

## Install

```bash
dart pub add litert_dart
```

That is all. The package's build hook downloads the LiteRT-LM libraries for
your platform from this project's GitHub releases on the first `dart run`,
`dart test` or `dart build`, checks them against the SHA-256 hashes pinned in
the package, and bundles them with your app. See
[Native libraries](#native-libraries) for using your own libraries instead.

## Models

- **Supported:** `.litertlm` files (LiteRT-LM format), e.g.
  `gemma-4-E2B-it.litertlm`, `Qwen2.5-1.5B-...litertlm`, etc.
- **Not supported:** `.gguf` (llama.cpp/ollama), `.task`/`.bin` (MediaPipe).

## API

| Member | Description |
|---|---|
| `LiteRtModel.load(path, {backend, maxTokens, threads, cacheDir, loraRank})` | Load the `.litertlm` into RAM. `backend`: `'cpu'` (default) or `'gpu'`. |
| `model.ask(prompt) → Future<String>` | Full response. |
| `model.askStream(prompt) → Stream<String>` | Token-by-token response. |
| `model.startChat({systemMessage, loraPath, …}) → LiteRtChat` | Conversation that remembers the previous messages: `send`, `stop`, `metrics`, `close`. |
| `model.close() → Future<void>` | Release the engine/RAM. |
| `model.isLoaded` | State. |

Generation is **serialized**: one reply at a time per model. `ask` and
`askStream` start from zero on every call; use `startChat` for a conversation
that keeps its context.

### LoRA adapters

```dart
final model = await LiteRtModel.load(path, loraRank: 16);
final chat = model.startChat(loraPath: '/path/adapter.tflite');
await for (final text in chat.send('Hello')) {
  stdout.write(text);
}
await chat.close();
```

The adapter applies only to that conversation. The `.litertlm` file must have
been exported with LoRA inputs of the same rank; most published files were not.

### On Android

- Needs Android 11 (API 30) or later on arm64.
- The app has to stay in the foreground: some devices freeze it in the
  background and the generation stops until it comes back.
- The first load writes a weight cache about as large as the model. Point
  `cacheDir` to the app's own directory, or pass `':nocache'`.

## Backend: CPU vs GPU

Default is **CPU** (always available). The **GPU (Metal on macOS)** backend does
not load in a pure-Dart process: LiteRT-LM looks up the accelerator as a
`.framework` under `@executable_path/../Frameworks/…`, a path that only exists
inside a Flutter `.app`. Enabling GPU would require placing that framework on the
loader's search path (roadmap).

## Native libraries

litert_dart needs two native libraries: LiteRT-LM's C API (`liblitert-lm`) and
a tiny helper of this package (`liblitert_dart_stream_proxy`, from
[`src/`](src/litert_dart_stream_proxy.c)) that hands streamed tokens from
LiteRT-LM's thread to Dart. The build hook in [`hook/build.dart`](hook/build.dart)
provides both as [code assets](https://dart.dev/tools/hooks), so there are no
paths to set up.

The hook knows `linux-x64`, `linux-arm64`, `macos-arm64`, `windows-x64`,
`android-arm64` and `android-x64`. LiteRT-LM comes from Google's own C API
release; see [RELEASING.md](RELEASING.md). Until a release is pinned in
`lib/src/hook_helpers/hashes.dart`, use the `local` mode below with the files
that `tool/package_natives.sh` prepares. Other targets fail at build time
with a message pointing here.

You can change where the libraries come from in your app's `pubspec.yaml`:

```yaml
hooks:
  user_defines:
    litert_dart:
      buildMode: local    # fetch (default), local or system
      localPath: native   # relative to this pubspec.yaml
```

- `fetch` downloads the pinned prebuilt libraries (the default).
- `local` bundles libraries from `localPath`, a directory with
  `liblitert-lm.so` (`.dylib`, or `litert-lm.dll` on Windows) and optionally
  `liblitert_dart_stream_proxy.so`. The `lib/<platform>/` folders of
  LiteRT-LM's `litert_lm_c_api-*.zip` release work as they are.
  `localLitertLmPath` and `localStreamProxyPath` point at single files instead.
- `system` lets the system loader find LiteRT-LM by name, or by the path in
  `litertLmLibrary`.

In `local` and `system` mode the stream helper is still downloaded unless you
provide it (`liblitert_dart_stream_proxy` in `localPath`, or
`streamProxyLibrary`). LiteRT-LM has to implement C API 1.1 or a later 1.x;
litert_dart checks this when it loads a model.

Before 0.4.0 the libraries were fetched with `dart run litert_dart:fetch_natives`
and found through `LITERTLM_LIB_DIR` or `./native/<platform>`. Neither is
needed anymore. `fetch_natives` only prints a notice now, and
`LITERTLM_LIB_DIR` is ignored with a warning; use `buildMode: local` with
`localPath` set to the same directory instead.

## Logs / noise

The native engine writes diagnostics (absl/glog) to **stderr**. `litert_dart`
does NOT hijack your file descriptors: if the noise bothers you, run with
`2>/dev/null` or route stderr to your logger. Our own logs are off by default;
raise them with `LITERT_DART_VERBOSE=1` (or `2`).

## Compiling to an executable

```bash
dart build cli --target bin/your_server.dart
./build/cli/<platform>/bundle/bin/your_server
```

`dart build cli` puts the native libraries next to the executable in the
bundle, so ship the whole `bundle/` directory. (`dart compile exe` does not
support build hooks.)

## Status and credits

Status: **working** (verified with Gemma-4 E2B on macOS arm64, CPU). The 0.4.0
libraries were verified on Linux x64 (CPU) with a small test model.

The FFI layer is derived from
[`flutter_gemma`](https://github.com/DenisovAV/flutter_gemma) (MIT, © Sasha
Denisov), adapted to run without Flutter. The prebuilt native libraries are
LiteRT-LM (Apache-2.0), published by Google and repackaged on
its releases. See [`LICENSE`](LICENSE) and [`NOTICE`](NOTICE).

Architecture and decisions: [`doc/architecture.md`](doc/architecture.md).
