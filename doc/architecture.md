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
        libLiteRtLm.dylib / .so   (LiteRT-LM engine, C++)
             + libGemmaModelConstraintProvider
             + libStreamProxy   (stderr redirect, RTLD_GLOBAL loading)
             + libLiteRtMetalAccelerator (macOS GPU, optional)
```

## Layers

| Layer | File | Origin |
|---|---|---|
| Public facade | `lib/src/litert_model.dart` | Ours (JhonaCodes) |
| Native lib resolution | `lib/src/native_libs.dart` | Ours |
| Native lib fetcher | `bin/fetch_natives.dart` | Ours |
| C binding (FFI) | `lib/src/client/litert_lm_bindings.dart` | Derived from flutter_gemma (MIT) |
| LiteRT-LM client | `lib/src/client/litert_lm_client.dart` | Derived (patched) |
| Chunk parser | `lib/src/client/sdk_text_extractor.dart` | Derived |
| Shims | `lib/src/client/shims.dart`, `gemma_log.dart` | Ours (Flutter symbol stubs) |

## Key decisions

**No Flutter.** `flutter_gemma` is a plugin: it drags in the Flutter engine and
bundles the libraries in a `.app`. We reuse only its FFI layer and stub the few
Flutter symbols it touched (`debugPrint`, `kDebugMode`, `MethodChannel`,
`SessionMetrics`) in `shims.dart`.

**Dylib loading (macOS).** Outside a `.app`, the dylibs live flat in a directory.
`libLiteRtLm` depends (via `@rpath`) on `libGemmaModelConstraintProvider` and
`dlopen`s the Metal accelerator by basename. We preload them with `RTLD_GLOBAL`
via `stream_proxy_load_global` (from `libStreamProxy`) by absolute path, so dyld
resolves them by install-name. Linux mirrors this with the `.so` set.

**Our own binaries.** We do not depend on any third party for the binaries:
`fetch_natives` downloads the `.tar.gz` from this project's own SHA256-verified
release into `./native/<platform>`. `nativeLibDir()` resolves: env
`LITERTLM_LIB_DIR` → `./native/<platform>` → flutter_gemma cache (dev fallback).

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
- **Linux**: wired and analyzer-clean; run on a real Linux host to confirm.
- **Trim the client**: it still carries features we don't expose (multimodal,
  tools, embeddings, virtual sessions). Can be trimmed without changing the API.
