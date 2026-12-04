# litert_dart architecture

## Core idea

Inference is NOT done by Dart: it is done by the native **LiteRT-LM (C++)**
engine. Dart only calls its C API (`engine.h`) over `dart:ffi` and serves the
result. Switching languages (Dart/Rust) does not change generation speed — it
only changes the orchestration layer.

```
your app / API  ──►  LiteRtModel (Dart facade)
                       │
                       ▼
              LiteRtLmFfiClient (dart:ffi)
                       │  C API calls
                       ▼
        liblitert-lm.so / .dylib / litert-lm.dll   (LiteRT-LM engine, C++)
             + liblitert_dart_stream_proxy   (copies streamed chunks for Dart)
```

Both libraries are code assets added by `hook/build.dart`; the `@Native`
bindings resolve them by asset id.

## Layers

| Layer | File | Origin |
|---|---|---|
| Public facade | `lib/src/litert_model.dart` | Ours (JhonaCodes) |
| Build hook | `hook/build.dart`, `lib/src/hook_helpers/` | Ours |
| Stream proxy | `src/litert_dart_stream_proxy.c`, `lib/src/client/stream_proxy_bindings.dart` | Ours |
| Native lib release | `.github/workflows/native-build.yml`, `RELEASING.md` | Ours |
| Deprecated path helpers | `lib/src/native_libs.dart`, `bin/fetch_natives.dart` | Ours |
| C binding (FFI) | `lib/src/client/litert_lm_bindings.dart` | ffigen, from upstream `c/*.h` |
| LiteRT-LM client | `lib/src/client/litert_lm_client.dart` | Derived (patched) |
| Chunk parser | `lib/src/client/sdk_text_extractor.dart` | Derived |
| Shims | `lib/src/client/shims.dart`, `gemma_log.dart` | Ours (Flutter symbol stubs) |

## Key decisions

**No Flutter.** `flutter_gemma` is a plugin: it drags in the Flutter engine and
bundles the libraries in a `.app`. We reuse only its FFI layer and stub the few
Flutter symbols it touched (`debugPrint`, `kDebugMode`, `MethodChannel`,
`SessionMetrics`) in `shims.dart`.

**Native assets.** The build hook downloads `liblitert-lm` and the stream proxy
from this project's releases (SHA-256 pinned in
`lib/src/hook_helpers/hashes.dart`) and bundles them; `local` and `system`
modes take them from the user instead. The bindings are `@Native` functions,
so there is no path resolution and no `DynamicLibrary.open`. Our CMake build
is CPU only and self-contained, so there are no companion libraries to
preload with `RTLD_GLOBAL` any more.

**Stream proxy.** LiteRT-LM calls the streaming callback on its own thread,
with a chunk that is only valid during the call. A `NativeCallable.listener`
runs later on the isolate, so the small C proxy reads the chunk on the native
thread and forwards copies. It doesn't link LiteRT-LM (Dart passes it the
chunk accessors), so it works with any C API 1.x library.

**Do not hijack fds.** The engine writes glog/absl to stderr. We do NOT redirect
it (the native redirect also captured the consumer's stdout). The consumer
decides (`2>/dev/null` or their logger).

**Serialization.** The engine allows one live conversation at a time (upstream
LiteRT-LM #966). `LiteRtModel` serializes calls with a `Mutex` and uses a fresh
conversation per prompt.

## Roadmap

- **GPU (Metal)**: LiteRT-LM looks up the accelerator as a `.framework` under
  `@executable_path/../Frameworks/…` (only exists inside a `.app`). We'd need to
  place/rename the framework on the search path to enable GPU.
- **Trim the client**: it still carries features we don't expose (multimodal,
  tools, embeddings, virtual sessions). Can be trimmed without changing the API.
