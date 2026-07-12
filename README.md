# litert_dart

Inferencia **on-device de LLMs en Dart puro** (`dart:ffi`), **sin Flutter**.
Cargá un modelo LiteRT-LM (`.litertlm`) — Gemma, Qwen, DeepSeek… — y generá
texto 100% local, sin nube.

```dart
import 'package:litert_dart/litert_dart.dart';

final model = await LiteRtModel.load('/ruta/gemma-4-E2B-it.litertlm');
print(await model.ask('¿Cuánto es 2 + 2? Responde corto.'));
await model.close();
```

## Por qué existe

`flutter_gemma` es un **plugin de Flutter**: obliga a arrancar el engine de
Flutter (una ventana) y a empaquetar los binarios dentro de un `.app`. No sirve
para un `dart run` puro (un CLI, un servidor HTTP, un worker).

`litert_dart` toma la **capa FFI** (bindings + cliente, derivados de
`flutter_gemma_litertlm`, MIT) y la corre **sin Flutter**, contra los binarios
nativos oficiales de LiteRT-LM. Mismo motor, cero Flutter, cero UI.

> La inferencia la hace el motor nativo **LiteRT-LM (C++)**. Dart solo orquesta
> por FFI: no cambia la velocidad de generación.

## Instalación

En el `pubspec.yaml` del proyecto que la consume:

```yaml
dependencies:
  litert_dart:
    git:
      url: https://github.com/JhonaCodes/litert_dart.git
```

Luego, **una vez**, bajá los binarios nativos a tu proyecto:

```bash
dart pub get
dart run litert_dart:fetch_natives   # → ./native/<plataforma>/
```

`fetch_natives` descarga el `.tar.gz` de la plataforma desde el release oficial
(`DenisovAV/flutter_gemma`, `native-v0.13.1-a`), **verifica SHA256** y extrae las
libs a `./native/<plataforma>/`. No se versionan (van en `.gitignore`).

## Modelos

- **Válidos:** archivos `.litertlm` (formato LiteRT-LM). P. ej.
  `gemma-4-E2B-it.litertlm`, `Qwen2.5-1.5B-...litertlm`, etc.
- **NO válidos:** `.gguf` (de llama.cpp/ollama), `.task`/`.bin` (MediaPipe).

## API

| Miembro | Qué hace |
|---|---|
| `LiteRtModel.load(path, {backend, maxTokens})` | Carga el `.litertlm` en RAM. `backend`: `'cpu'` (default) o `'gpu'`. |
| `model.ask(prompt) → Future<String>` | Respuesta completa. |
| `model.askStream(prompt) → Stream<String>` | Respuesta token a token. |
| `model.close() → Future<void>` | Libera el engine/RAM. |
| `model.isLoaded` | Estado. |

Las llamadas se **serializan** (el motor permite una conversación viva a la
vez). Cada llamada usa conversación fresca (sin arrastrar contexto); para
memoria conversacional, armá el historial en el prompt.

## Backend: CPU vs GPU

Por defecto **CPU** (siempre disponible). El **GPU (Metal en macOS)** no carga
en un proceso Dart puro: LiteRT-LM busca el accelerator como `.framework` en
`@executable_path/../Frameworks/…`, ruta que solo existe dentro de un `.app` de
Flutter. Para GPU habría que colocar ese framework en la ruta de búsqueda del
loader (roadmap).

## Resolución de binarios nativos

`nativeLibDir()` (síncrono) busca en este orden:

1. Env `LITERTLM_LIB_DIR` (gana siempre).
2. `./native/<plataforma>` — lo que deja `fetch_natives`.
3. Caché de flutter_gemma (`~/Library/Caches/flutter_gemma/native/…`), si existe.

Plataformas: `macos_arm64`, `linux_x86_64`, `linux_arm64`.

## Logs / ruido

El motor nativo escribe diagnósticos (absl/glog) en **stderr**. `litert_dart`
NO secuestra tus fd: si molesta, corré con `2>/dev/null` o enrutá stderr a tu
logger. Nuestros propios logs están apagados por defecto; subilos con
`LITERT_DART_VERBOSE=1` (o `2`).

## Compilar a ejecutable

```bash
dart compile exe bin/tu_server.dart -o build/tu_server
LITERTLM_LIB_DIR=/ruta/native/<plataforma> ./build/tu_server
```

En AOT no hay resolución por paquete: pasá `LITERTLM_LIB_DIR` apuntando al
directorio con las libs (o dejá `./native/<plataforma>` junto al binario).

## Estado y créditos

Estado: **funcional** (verificado con Gemma-4 E2B en macOS arm64, CPU).
La capa FFI deriva de [`flutter_gemma`](https://github.com/DenisovAV/flutter_gemma)
(MIT, © Sasha Denisov), adaptada para correr sin Flutter. Ver `LICENSE`.

Arquitectura y decisiones: [`doc/architecture.md`](doc/architecture.md).
