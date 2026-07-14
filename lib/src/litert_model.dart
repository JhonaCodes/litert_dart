import 'dart:typed_data';

import 'package:mutex/mutex.dart';

import 'client/litert_lm_client.dart';

/// A LiteRT-LM (`.litertlm`) model loaded in memory for on-device inference,
/// 100% local and without Flutter.
///
/// Example:
/// ```dart
/// final model = await LiteRtModel.load('/path/gemma-4-E2B-it.litertlm');
/// final answer = await model.ask('What is 2 + 2?');
/// print(answer);
/// await model.close();
/// ```
///
/// Inference is done by the native LiteRT-LM (C++) engine, called over
/// `dart:ffi`. This object is the facade: it does not do the math, it only
/// orchestrates.
///
/// **Concurrency:** the engine allows a single live conversation at a time, so
/// calls to [ask]/[askStream] are serialized with an internal mutex. Each call
/// uses a fresh conversation (no context carried over between prompts). For
/// conversational memory, build the history into the prompt yourself.
class LiteRtModel {
  LiteRtModel._(this._client, this.modelPath, this.backend, this.maxTokens);

  final LiteRtLmFfiClient _client;

  /// Absolute path of the loaded `.litertlm` file.
  final String modelPath;

  /// Compute backend: `'cpu'` (default, always available) or `'gpu'`.
  final String backend;

  /// Context window (tokens) the engine was created with.
  final int maxTokens;

  final Mutex _lock = Mutex();
  bool _closed = false;

  /// Whether the model is still loaded and usable.
  bool get isLoaded => !_closed;

  /// Loads a `.litertlm` model into memory and returns the ready instance.
  ///
  /// - [modelPath]: absolute path to the `.litertlm` file.
  /// - [backend]: `'cpu'` (default) or `'gpu'`. In pure-Dart processes the GPU
  ///   backend (Metal on macOS) usually fails to load because LiteRT-LM looks
  ///   up the accelerator as a `.framework`; use `'cpu'` unless you have that
  ///   framework on the loader's search path.
  /// - [maxTokens]: context window size (KV cache).
  /// - [enableVision]: create the engine with image support (only for
  ///   multimodal models like Gemma-4). Required to pass images to [ask]. Adds
  ///   overhead; on CPU, image analysis is slow.
  /// - [maxImages]: max images per request when [enableVision] is true.
  ///
  /// Native binaries are resolved via `LITERTLM_LIB_DIR`, `./native/<platform>`
  /// or the flutter_gemma cache (see README). Throws if the engine cannot be
  /// created (invalid model, missing binaries, unavailable backend).
  static Future<LiteRtModel> load(
    String modelPath, {
    String backend = 'cpu',
    int maxTokens = 2048,
    bool enableVision = false,
    int maxImages = 1,
  }) async {
    final client = LiteRtLmFfiClient();
    await client.initialize(
      modelPath: modelPath,
      backend: backend,
      maxTokens: maxTokens,
      enableVision: enableVision,
      maxNumImages: enableVision ? maxImages : 0,
    );
    return LiteRtModel._(client, modelPath, backend, maxTokens);
  }

  /// Answers [prompt] and returns the full text (concatenates the stream).
  ///
  /// When [think] is true, the model reasons before answering; the reasoning is
  /// emitted wrapped in `<|channel>thought\n…<channel|>` markers before the
  /// answer (models that support a thinking mode, e.g. Gemma-4).
  /// [maxOutputTokens] caps how many tokens the answer may use (the reply is
  /// cut once reached). Null = no per-call cap (bounded only by the context
  /// window the model was loaded with). Useful to stop a single prompt from
  /// consuming the whole context.
  Future<String> ask(
    String prompt, {
    bool think = false,
    List<Uint8List>? images,
    int? maxOutputTokens,
  }) async {
    final buffer = StringBuffer();
    await for (final chunk in askStream(
      prompt,
      think: think,
      images: images,
      maxOutputTokens: maxOutputTokens,
    )) {
      buffer.write(chunk);
    }
    return buffer.toString().trim();
  }

  /// Answers [prompt] emitting the text token by token, as it is generated.
  /// Serialized with the other calls (one live conversation at a time).
  ///
  /// When [think] is true, thinking chunks are emitted wrapped in
  /// `<|channel>thought\n…<channel|>` markers before the answer.
  Stream<String> askStream(
    String prompt, {
    bool think = false,
    List<Uint8List>? images,
    int? maxOutputTokens,
  }) async* {
    if (_closed) {
      throw StateError('LiteRtModel has already been closed.');
    }
    await _lock.acquire();
    try {
      _client.createConversation(maxOutputTokens: maxOutputTokens);
      yield* _client.chat(prompt, enableThinking: think, imageBytes: images);
    } finally {
      _lock.release();
    }
  }

  /// Releases the engine and the model's memory. After this the object is unusable.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _client.shutdown();
  }
}
