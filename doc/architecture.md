# Arquitectura de litert_dart

## Idea central

La inferencia NO la hace Dart: la hace el motor nativo **LiteRT-LM (C++)**. Dart
solo llama a su API C (`engine.h`) por `dart:ffi` y sirve el resultado. Cambiar
de lenguaje (Dart/Rust) no cambia la velocidad de generación — solo cambia la
capa de orquestación.

```
tu app / API  ──►  LiteRtModel (fachada Dart)
                      │
                      ▼
             LiteRtLmFfiClient (dart:ffi)
                      │  llamadas a la C API
                      ▼
        libLiteRtLm.dylib / .so   (motor LiteRT-LM, C++)
             + libGemmaModelConstraintProvider
             + libStreamProxy   (redirección stderr, carga RTLD_GLOBAL)
             + libLiteRtMetalAccelerator (GPU macOS, opcional)
```

## Capas

| Capa | Archivo | Origen |
|---|---|---|
| Fachada pública | `lib/src/litert_model.dart` | Propio (JhonaCodes) |
| Resolución de binarios | `lib/src/native_libs.dart` | Propio |
| Fetcher de binarios | `bin/fetch_natives.dart` | Propio |
| Binding C (FFI) | `lib/src/client/litert_lm_bindings.dart` | Derivado de flutter_gemma (MIT) |
| Cliente LiteRT-LM | `lib/src/client/litert_lm_client.dart` | Derivado (con parches) |
| Parser de chunks | `lib/src/client/sdk_text_extractor.dart` | Derivado |
| Shims | `lib/src/client/shims.dart`, `gemma_log.dart` | Propio (stubs de símbolos Flutter) |

## Decisiones clave

**Sin Flutter.** `flutter_gemma` es un plugin: arrastra el engine de Flutter y
empaqueta las libs en un `.app`. Reusamos solo su capa FFI y stubeamos los pocos
símbolos de Flutter que tocaba (`debugPrint`, `kDebugMode`, `MethodChannel`,
`SessionMetrics`) en `shims.dart`.

**Carga de dylibs (macOS).** Fuera de un `.app`, los dylibs viven planos en un
directorio. `libLiteRtLm` depende (por `@rpath`) de
`libGemmaModelConstraintProvider` y hace `dlopen` por basename del Metal
accelerator. Los precargamos con `RTLD_GLOBAL` vía `stream_proxy_load_global`
(de `libStreamProxy`) por ruta absoluta, para que dyld resuelva por install-name.

**Binarios propios.** No dependemos de la caché de flutter_gemma:
`fetch_natives` baja el `.tar.gz` del release oficial (SHA256-verificado) a
`./native/<plataforma>`. `nativeLibDir()` resuelve: env `LITERTLM_LIB_DIR` →
`./native/<plataforma>` → caché flutter_gemma (fallback dev).

**No secuestrar fd.** El motor escribe glog/absl a stderr. NO lo redirigimos (el
redirect nativo capturaba también el stdout del consumidor). El consumidor
decide (`2>/dev/null` o su logger).

**Serialización.** El engine permite una conversación viva a la vez (upstream
LiteRT-LM #966). `LiteRtModel` serializa las llamadas con un `Mutex` y usa
conversación fresca por pregunta.

## Pendiente / roadmap

- **GPU (Metal)**: LiteRT-LM busca el accelerator como `.framework` en
  `@executable_path/../Frameworks/…` (solo existe en un `.app`). Habría que
  colocar/renombrar el framework en la ruta de búsqueda para habilitar GPU.
- **Linux**: verificado el diseño; falta correr en server real (setear
  `LITERTLM_LIB_DIR` o poblar `./native/linux_x86_64`).
- **Adelgazar el cliente**: hoy trae features que no exponemos (multimodal,
  tools, embeddings, virtual-sessions). Se puede recortar sin cambiar la API.
