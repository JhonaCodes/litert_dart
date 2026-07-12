import 'package:mutex/mutex.dart';

import 'client/litert_lm_client.dart';

/// Un modelo LiteRT-LM (`.litertlm`) cargado en memoria para inferencia
/// on-device, 100% local y sin Flutter.
///
/// Ejemplo:
/// ```dart
/// final model = await LiteRtModel.load('/ruta/gemma-4-E2B-it.litertlm');
/// final answer = await model.ask('¿Cuánto es 2 + 2?');
/// print(answer);
/// await model.close();
/// ```
///
/// La inferencia la ejecuta el motor nativo LiteRT-LM (C++) al que se llama por
/// `dart:ffi`. Este objeto es la fachada: no hace la matemática, solo orquesta.
///
/// **Concurrencia:** el motor permite una sola conversación viva a la vez, así
/// que las llamadas a [ask]/[askStream] se serializan con un mutex interno.
/// Cada llamada usa una conversación fresca (sin arrastrar contexto entre
/// preguntas). Para memoria conversacional, gestioná el historial vos mismo en
/// el prompt.
class LiteRtModel {
  LiteRtModel._(this._client, this.modelPath, this.backend, this.maxTokens);

  final LiteRtLmFfiClient _client;

  /// Ruta absoluta del `.litertlm` cargado.
  final String modelPath;

  /// Backend de cómputo: `'cpu'` (por defecto, siempre disponible) o `'gpu'`.
  final String backend;

  /// Ventana de contexto (tokens) con la que se creó el engine.
  final int maxTokens;

  final Mutex _lock = Mutex();
  bool _closed = false;

  /// true si el modelo sigue cargado y utilizable.
  bool get isLoaded => !_closed;

  /// Carga un modelo `.litertlm` en memoria y devuelve la instancia lista.
  ///
  /// - [modelPath]: ruta absoluta al archivo `.litertlm`.
  /// - [backend]: `'cpu'` (default) o `'gpu'`. En procesos Dart puros el GPU
  ///   (Metal en macOS) suele no cargar porque LiteRT-LM busca el accelerator
  ///   como `.framework`; usá `'cpu'` salvo que tengas el framework en la ruta
  ///   de búsqueda del loader.
  /// - [maxTokens]: tamaño de la ventana de contexto (KV-cache).
  ///
  /// Los binarios nativos se resuelven vía `LITERTLM_LIB_DIR`, `./native/<plataforma>`
  /// o la caché de flutter_gemma (ver README). Lanza si el engine no se puede
  /// crear (modelo inválido, binarios ausentes, backend no disponible).
  static Future<LiteRtModel> load(
    String modelPath, {
    String backend = 'cpu',
    int maxTokens = 2048,
  }) async {
    final client = LiteRtLmFfiClient();
    await client.initialize(
      modelPath: modelPath,
      backend: backend,
      maxTokens: maxTokens,
    );
    return LiteRtModel._(client, modelPath, backend, maxTokens);
  }

  /// Responde [prompt] y devuelve el texto completo (concatena el stream).
  Future<String> ask(String prompt) async {
    final buffer = StringBuffer();
    await for (final chunk in askStream(prompt)) {
      buffer.write(chunk);
    }
    return buffer.toString().trim();
  }

  /// Responde [prompt] emitiendo el texto token a token, a medida que se genera.
  /// Serializado con las demás llamadas (una conversación viva a la vez).
  Stream<String> askStream(String prompt) async* {
    if (_closed) {
      throw StateError('LiteRtModel ya fue cerrado.');
    }
    await _lock.acquire();
    try {
      _client.createConversation();
      yield* _client.chat(prompt);
    } finally {
      _lock.release();
    }
  }

  /// Libera el engine y la memoria del modelo. Tras esto el objeto no se usa más.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _client.shutdown();
  }
}
