# Changelog

## 0.1.0

- Primera versión funcional.
- `LiteRtModel.load / ask / askStream / close`: inferencia on-device de modelos
  `.litertlm` en Dart puro (sin Flutter), por `dart:ffi` al motor nativo LiteRT-LM.
- `dart run litert_dart:fetch_natives`: descarga los binarios nativos del release
  oficial (SHA256-verificado) a `./native/<plataforma>`.
- Backend CPU (default). Plataformas: macOS arm64, Linux x86_64/arm64.
- Capa FFI derivada de `flutter_gemma_litertlm` (MIT, © Sasha Denisov).
