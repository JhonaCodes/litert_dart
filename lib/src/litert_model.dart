import 'dart:typed_data';

import 'package:mutex/mutex.dart';

import 'client/litert_lm_client.dart';
import 'litert_chat.dart';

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
  LiteRtModel._(
    this._client,
    this.modelPath,
    this.backend,
    this.maxTokens,
    this.loraRank,
  );

  final LiteRtLmFfiClient _client;

  /// Absolute path of the loaded `.litertlm` file.
  final String modelPath;

  /// Compute backend: `'cpu'` (default, always available) or `'gpu'`.
  final String backend;

  /// Context window (tokens) the engine was created with.
  final int maxTokens;

  /// Rank of the LoRA adapters this model accepts, or null if it was loaded
  /// without LoRA support.
  final int? loraRank;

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
  /// - [loraRank]: rank of the LoRA adapters that [startChat] will attach. The
  ///   `.litertlm` file must have been exported with LoRA inputs of that rank.
  /// - [cacheDir]: where the engine keeps its prepared copy of the weights,
  ///   about as large as the model, that makes later loads faster. By default
  ///   it goes next to the model; `':nocache'` turns it off.
  /// - [threads]: CPU threads to use. Null = the engine's default.
  ///
  /// The native libraries are bundled by the package's build hook (see
  /// "Native libraries" in the README). Throws if the engine cannot be
  /// created (invalid model, incompatible library, unavailable backend).
  static Future<LiteRtModel> load(
    String modelPath, {
    String backend = 'cpu',
    int maxTokens = 2048,
    bool enableVision = false,
    int maxImages = 1,
    int? loraRank,
    String? cacheDir,
    int? threads,
  }) async {
    final client = LiteRtLmFfiClient();
    await client.initialize(
      modelPath: modelPath,
      backend: backend,
      maxTokens: maxTokens,
      enableVision: enableVision,
      maxNumImages: enableVision ? maxImages : 0,
      loraRank: loraRank,
      cacheDir: cacheDir,
      numThreads: threads,
    );
    return LiteRtModel._(client, modelPath, backend, maxTokens, loraRank);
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

  /// Opens a conversation that remembers the previous messages.
  ///
  /// - [systemMessage]: instructions that apply to the whole conversation.
  /// - [loraPath]: LoRA adapter (`.tflite`) used only by this conversation.
  ///   Requires [load] with `loraRank`.
  /// - [temperature], [topK], [topP], [seed]: sampling. Use `topK: 1` for the
  ///   same answer every time.
  /// - [maxOutputTokens]: cap for each reply.
  ///
  /// Close it with [LiteRtChat.close] when done.
  LiteRtChat startChat({
    String? systemMessage,
    String? loraPath,
    double temperature = 0.8,
    int topK = 40,
    double? topP,
    int seed = 1,
    int? maxOutputTokens,
  }) {
    if (_closed) {
      throw StateError('LiteRtModel has already been closed.');
    }
    if (loraPath != null && loraRank == null) {
      throw StateError(
        'A LoRA adapter needs the model loaded with LiteRtModel.load(..., '
        'loraRank: <rank of the adapter>).',
      );
    }
    return LiteRtChat.internal(
      _client.createConversationHandle(
        systemMessage: systemMessage,
        loraPath: loraPath,
        temperature: temperature,
        topK: topK,
        topP: topP,
        seed: seed,
        maxOutputTokens: maxOutputTokens,
      ),
      _lock,
    );
  }

  /// Releases the engine and the model's memory. After this the object is unusable.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _client.shutdown();
  }
}
