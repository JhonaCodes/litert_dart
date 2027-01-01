import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:mutex/mutex.dart';

import 'shims.dart';
import 'gemma_log.dart';
import 'sdk_text_extractor.dart';
import 'litert_lm_bindings.dart';
import 'stream_proxy_bindings.dart';

/// Throws if [status] is not `kLiteRtLmStatusOk`, with LiteRT-LM's last error
/// message when it has one.
void _check(int status, String what) {
  if (status == LiteRtLmStatusCode.kLiteRtLmStatusOk) return;
  throw Exception('$what failed (status $status)${_lastError()}');
}

String _lastError() {
  final msg = litert_lm_get_last_error_message();
  if (msg == nullptr) return '';
  final text = msg.cast<Utf8>().toDartString();
  return text.isEmpty ? '' : ': $text';
}

/// Per-conversation operations a session needs from the FFI layer.
///
/// [LiteRtLmConversationHandle] is the real implementation backed by a
/// native `LiteRtLmConversation*`. Tests inject a fake implementing this
/// interface so [FfiInferenceModelSession] orchestration (query buffering,
/// raw-response capture, Gemma 4 tool-call extraction) can be exercised on
/// the host VM with no native engine.
abstract class ConversationHandle {
  Stream<String> chat(
    String text, {
    List<Uint8List>? imageBytes,
    Uint8List? audioBytes,
    bool enableThinking,
  });

  Stream<String> chatRaw(
    String text, {
    List<Uint8List>? imageBytes,
    Uint8List? audioBytes,
    bool enableThinking,
  });

  void cancelGeneration();

  SessionMetrics getSessionMetrics();

  void close();
}

/// One conversation owned by a [LiteRtLmFfiClient]. Each call to
/// [LiteRtLmFfiClient.createConversationHandle] returns a fresh handle:
/// the engine pointer is shared across handles, the conversation pointer
/// is private to this handle.
///
/// This is what makes concurrent sessions possible — the LiteRT-LM C API
/// supports multiple `LiteRtLmConversation*` per engine; the handle owns
/// one and routes every per-conversation native call through the client's
/// private `_…On(conv, …)` methods.
///
/// Lifetime contract: the caller must call [close] when done. The owning
/// client closes any remaining handles on [LiteRtLmFfiClient.shutdown].
class LiteRtLmConversationHandle implements ConversationHandle {
  LiteRtLmConversationHandle._(this._client, this._conversation);

  final LiteRtLmFfiClient _client;
  Pointer<LiteRtLmConversation>? _conversation;

  bool get isClosed => _conversation == null;

  void _assertOpen() {
    if (_conversation == null) {
      throw StateError('Conversation handle is closed');
    }
  }

  @override
  Stream<String> chat(
    String text, {
    List<Uint8List>? imageBytes,
    Uint8List? audioBytes,
    bool enableThinking = false,
  }) {
    _assertOpen();
    return _client._chatOn(
      _conversation!,
      text,
      imageBytes: imageBytes,
      audioBytes: audioBytes,
      enableThinking: enableThinking,
    );
  }

  @override
  Stream<String> chatRaw(
    String text, {
    List<Uint8List>? imageBytes,
    Uint8List? audioBytes,
    bool enableThinking = false,
  }) {
    _assertOpen();
    return _client._chatRawOn(
      _conversation!,
      text,
      imageBytes: imageBytes,
      audioBytes: audioBytes,
      enableThinking: enableThinking,
    );
  }

  Future<String> sendMessage(String messageJson, {String? extraContext}) {
    _assertOpen();
    return _client._sendMessageOn(
      _conversation!,
      messageJson,
      extraContext: extraContext,
    );
  }

  Stream<String> sendMessageStreamRaw(
    String messageJson, {
    String? extraContext,
  }) {
    _assertOpen();
    return _client._sendMessageStreamRawOn(
      _conversation!,
      messageJson,
      extraContext: extraContext,
    );
  }

  @override
  void cancelGeneration() {
    if (_conversation == null) return;
    _client._cancelOn(_conversation!);
  }

  @override
  SessionMetrics getSessionMetrics() {
    if (_conversation == null) return SessionMetrics();
    return _client._getMetricsOn(_conversation!);
  }

  @override
  void close() {
    if (_conversation == null) return;
    _client._deleteConversation(_conversation!);
    _conversation = null;
    _client._handles.remove(this);
  }
}

/// High-level Dart wrapper around the LiteRT-LM C API.
///
/// Provides a clean async interface over the native C functions,
/// managing memory and translating C callbacks into Dart Streams.
///
/// Conversation lifetime is owned by [LiteRtLmConversationHandle] —
/// the client holds the engine and tracks live handles for shutdown.
/// Legacy single-session methods ([createConversation], [chat],
/// [sendMessageStreamRaw], etc.) route through an internal
/// [_legacyHandle] for backward compatibility.
class LiteRtLmFfiClient {
  /// Whether [_ensureBindings] checked the native libraries. The bindings are
  /// `@Native` functions resolved from the package's code assets, so there is
  /// nothing to load by hand.
  bool _bindingsReady = false;
  Pointer<LiteRtLmEngine>? _engine;
  bool _isInitialized = false;
  String? _nativeLogPath;
  String? _backend;

  /// All live conversation handles created on this client. Closed in bulk
  /// by [shutdown]. Each handle removes itself on its own [close].
  final Set<LiteRtLmConversationHandle> _handles = {};

  /// Backing handle for the legacy single-conversation API
  /// ([createConversation] / [closeConversation] / [chat] / etc.). Kept so
  /// existing single-session call sites work unchanged while the new
  /// handle-based multi-session path is wired up.
  LiteRtLmConversationHandle? _legacyHandle;

  /// Serializes native send_message / send_message_stream calls across
  /// conversations. The LiteRT-LM C API is not documented as reentrant on
  /// one engine — two conversations generating at once could race inside
  /// liblitert_lm. The mutex makes concurrent sessions safe (each waits
  /// its turn); it is uncontended when only one session is active, so the
  /// single-session fast path pays only an acquire/release on an empty
  /// lock. Cancel does NOT take the lock — it must interrupt an in-flight
  /// streaming call.
  final Mutex _nativeMutex = Mutex();

  /// Reads back the native log file (set by stream_proxy_redirect_stderr) and
  /// pipes its contents through debugPrint in 800-char chunks. Surfaces
  /// absl/glog output (model load timing, accelerator init, sampler dlopen,
  /// KV-cache prefill, etc.) that's redirected to a file by
  /// [stream_proxy_redirect_stderr] and wouldn't otherwise reach the Flutter
  /// console / test harness.
  ///
  /// Called automatically after every successful and failed engine_create
  /// (debug builds only) so timing breakdowns are visible in `flutter run`.
  /// Also exposed publicly via [dumpNativeLog] for callers that want to dump
  /// at arbitrary points (e.g. after prefill, after a slow generate).
  ///
  /// Truncates the log file after reading so subsequent dumps only show new
  /// output — otherwise every dump would re-print everything since app start.
  ///
  /// litert_dart never redirects stderr (see `kDebugMode` in shims.dart), so
  /// [_nativeLogPath] stays null and this is a no-op.
  void dumpNativeLog() => _dumpNativeLog();

  void _dumpNativeLog() {
    final p = _nativeLogPath;
    if (p == null) return;
    try {
      final f = File(p);
      if (!f.existsSync()) {
        gemmaLog('[LiteRtLmFfi/native] log file missing: $p');
        return;
      }
      final content = f.readAsStringSync();
      if (content.isEmpty) {
        gemmaLog('[LiteRtLmFfi/native] (no new native log output)');
        return;
      }
      gemmaLog(
        '[LiteRtLmFfi/native] === BEGIN native log ($p, ${content.length} bytes) ===',
      );
      const chunkSize = 800;
      for (var i = 0; i < content.length; i += chunkSize) {
        final end = (i + chunkSize < content.length)
            ? i + chunkSize
            : content.length;
        gemmaLog(content.substring(i, end), level: GemmaLogLevel.verbose);
      }
      gemmaLog('[LiteRtLmFfi/native] === END native log ===');
      // Truncate so the next dump only shows new output. If truncation fails
      // (read-only fs etc.), next dump just re-prints — non-fatal.
      try {
        f.writeAsStringSync('');
      } catch (_) {}
    } catch (e) {
      gemmaLog('[LiteRtLmFfi/native] failed to read $p: $e');
    }
  }

  bool get isInitialized => _isInitialized;

  /// Path to the redirected native stderr log (LiteRT-LM absl/glog output).
  /// Always null in litert_dart, which leaves stderr alone.
  String? get nativeLogPath => _nativeLogPath;

  /// Checks that the native libraries bundled by the build hook are usable.
  ///
  /// The `@Native` bindings resolve LiteRT-LM and the stream proxy from the
  /// code assets that hook/build.dart adds (see "Native libraries" in the
  /// README), so no paths are involved. This only verifies that the loaded
  /// LiteRT-LM speaks a compatible C API version, which matters in the
  /// `system` and `local` build modes where the library comes from the user.
  void _ensureBindings() {
    if (_bindingsReady) return;

    final loadSw = Stopwatch()..start();
    gemmaLog('[LiteRtLmFfi] Checking native libraries...');
    _warnAboutLegacyLibDir();

    final out = calloc<Int>(3);
    try {
      final status = litert_lm_get_api_version(out, out + 1, out + 2);
      final (major, minor, patch) = (out[0], out[1], out[2]);
      if (status != LiteRtLmStatusCode.kLiteRtLmStatusOk ||
          major != LITERT_LM_C_API_VERSION_MAJOR ||
          minor < LITERT_LM_C_API_VERSION_MINOR) {
        throw UnsupportedError(
          'litert_dart needs LiteRT-LM C API '
          '$LITERT_LM_C_API_VERSION_MAJOR.$LITERT_LM_C_API_VERSION_MINOR or a '
          'later $LITERT_LM_C_API_VERSION_MAJOR.x, but the loaded library '
          'reports $major.$minor.$patch (status $status). Check the '
          'hooks.user_defines.litert_dart settings in your pubspec.yaml.',
        );
      }
      gemmaLog('[LiteRtLmFfi] LiteRT-LM C API $major.$minor.$patch');
    } finally {
      calloc.free(out);
    }

    final proxyVersion = streamProxyVersion();
    if (proxyVersion != streamProxyAbiVersion) {
      throw UnsupportedError(
        'litert_dart needs version $streamProxyAbiVersion of the '
        'litert_dart_stream_proxy library, got $proxyVersion.',
      );
    }

    _bindingsReady = true;
    gemmaLog(
      '[LiteRtLmFfi/perf] _ensureBindings total: ${loadSw.elapsedMilliseconds}ms',
    );
    gemmaLog('[LiteRtLmFfi] Libraries loaded');
  }

  static bool _warnedAboutLegacyLibDir = false;

  /// `LITERTLM_LIB_DIR` used to point at the native libraries at run time.
  /// The build hook bundles them now, so say once that it is ignored.
  static void _warnAboutLegacyLibDir() {
    if (_warnedAboutLegacyLibDir) return;
    _warnedAboutLegacyLibDir = true;
    final dir = Platform.environment['LITERTLM_LIB_DIR'];
    if (dir == null || dir.isEmpty) return;
    stderr.writeln(
      'litert_dart: LITERTLM_LIB_DIR is ignored since litert_dart 0.4.0. The '
      'native libraries are bundled by the build hook. To use your own '
      'libraries, set hooks.user_defines.litert_dart.buildMode to local and '
      'localPath to "$dir" in your pubspec.yaml.',
    );
  }

  /// Initialize the engine with model path and settings.
  Future<void> initialize({
    required String modelPath,
    String backend = 'gpu',
    int maxTokens = 2048,
    String? cacheDir,
    bool enableVision = false,
    int maxNumImages = 0,
    bool enableAudio = false,
    bool? enableSpeculativeDecoding,
    int? loraRank,
    int? numThreads,
  }) async {
    final initSw = Stopwatch()..start();
    _ensureBindings();
    _backend = backend;
    final bindingsMs = initSw.elapsedMilliseconds;
    gemmaLog('[LiteRtLmFfi/perf] _ensureBindings: ${bindingsMs}ms');

    // Create engine settings
    final modelPathPtr = modelPath.toNativeUtf8();
    final backendPtr = backend.toNativeUtf8();
    final visionBackendPtr = enableVision ? backend.toNativeUtf8() : nullptr;
    final audioBackendPtr = enableAudio ? 'cpu'.toNativeUtf8() : nullptr;
    final outSettings = calloc<Pointer<LiteRtLmEngineSettings>>();

    try {
      final settingsCreateStart = initSw.elapsedMilliseconds;
      _check(
        litert_lm_engine_settings_create(
          modelPathPtr.cast(),
          backendPtr.cast(),
          visionBackendPtr == nullptr ? nullptr : visionBackendPtr.cast(),
          audioBackendPtr == nullptr ? nullptr : audioBackendPtr.cast(),
          outSettings,
        ),
        'litert_lm_engine_settings_create',
      );
      final settings = outSettings.value;
      gemmaLog(
        '[LiteRtLmFfi/perf] settings_create: ${initSw.elapsedMilliseconds - settingsCreateStart}ms',
      );

      // Configure settings
      _check(
        litert_lm_engine_settings_set_max_num_tokens(settings, maxTokens),
        'litert_lm_engine_settings_set_max_num_tokens',
      );

      // Enable benchmarking for session metrics (token counts, timing)
      _check(
        litert_lm_engine_settings_enable_benchmark(settings),
        'litert_lm_engine_settings_enable_benchmark',
      );

      if (cacheDir != null) {
        final cacheDirPtr = cacheDir.toNativeUtf8();
        try {
          _check(
            litert_lm_engine_settings_set_cache_dir(
              settings,
              cacheDirPtr.cast(),
            ),
            'litert_lm_engine_settings_set_cache_dir',
          );
        } finally {
          calloc.free(cacheDirPtr);
        }
      }

      if (numThreads != null) {
        _check(
          litert_lm_engine_settings_set_num_threads(settings, numThreads),
          'litert_lm_engine_settings_set_num_threads',
        );
      }

      // The engine only accepts adapters of a rank declared before it is
      // created. The model itself must be exported with LoRA inputs.
      if (loraRank != null) {
        final ranks = calloc<Int>()..value = loraRank;
        try {
          _check(
            litert_lm_engine_settings_set_lora_rank(settings, loraRank),
            'litert_lm_engine_settings_set_lora_rank',
          );
          _check(
            litert_lm_engine_settings_set_supported_lora_ranks(
              settings,
              ranks,
              1,
            ),
            'litert_lm_engine_settings_set_supported_lora_ranks',
          );
        } finally {
          calloc.free(ranks);
        }
      }

      if (maxNumImages > 0) {
        _check(
          litert_lm_engine_settings_set_max_num_images(settings, maxNumImages),
          'litert_lm_engine_settings_set_max_num_images',
        );
      }

      // MTP / speculative decoding (LiteRT-LM v0.11.0+). Skip when null so
      // the SDK uses the model's default; only call when caller explicitly
      // forces on/off.
      if (enableSpeculativeDecoding != null) {
        _check(
          litert_lm_engine_settings_set_enable_speculative_decoding(
            settings,
            enableSpeculativeDecoding,
          ),
          'litert_lm_engine_settings_set_enable_speculative_decoding',
        );
      }

      // Windows NPU: point LiteRT at the directory containing
      // `LiteRtDispatch.dll`. Native Assets bundles the DLLs next to the
      // executable, so resolvedExecutable.parent is the right path. Without
      // `dispatch_lib_dir` LiteRT reads uninitialized env-option memory and
      // engine_create crashes. (The flutter_gemma build also disabled HW
      // masking for Intel preview NPUs through a patched C API; upstream has
      // no such setting.)
      if (Platform.isWindows && backend == 'npu') {
        final exeDir = File(Platform.resolvedExecutable).parent.path;
        final dirPtr = exeDir.toNativeUtf8();
        try {
          _check(
            litert_lm_engine_settings_set_litert_dispatch_lib_dir(
              settings,
              dirPtr.cast(),
            ),
            'litert_lm_engine_settings_set_litert_dispatch_lib_dir',
          );
        } finally {
          calloc.free(dirPtr);
        }
        gemmaLog('[LiteRtLmFfi] NPU Windows: dispatch_lib_dir=$exeDir');
      }

      // Android NPU: point LiteRT at the app's nativeLibraryDir so it can
      // dlopen libLiteRtDispatch_Qualcomm.so from there. On Android, Native
      // Assets unpacks all bundled .so files into nativeLibraryDir at install
      // time; without this setting LiteRT searches system paths and fails.
      if (Platform.isAndroid && backend == 'npu') {
        const bundledChannel = MethodChannel('flutter_gemma_bundled');
        final nativeLibDir = await bundledChannel.invokeMethod<String>(
          'getNativeLibraryDir',
        );
        if (nativeLibDir == null) {
          throw StateError(
            '[LiteRtLmFfi] NPU Android: getNativeLibraryDir returned null — '
            'plugin channel not registered; cannot locate '
            'libLiteRtDispatch_Qualcomm.so.',
          );
        }
        final dirPtr = nativeLibDir.toNativeUtf8();
        try {
          _check(
            litert_lm_engine_settings_set_litert_dispatch_lib_dir(
              settings,
              dirPtr.cast(),
            ),
            'litert_lm_engine_settings_set_litert_dispatch_lib_dir',
          );
        } finally {
          calloc.free(dirPtr);
        }
        gemmaLog('[LiteRtLmFfi] NPU Android: dispatch_lib_dir=$nativeLibDir');
      }

      // Create engine in a background isolate to avoid blocking UI.
      // Pass settings pointer as int address (Pointer can't cross isolates).
      gemmaLog(
        '[LiteRtLmFfi] Creating engine from $modelPath (backend=$backend, maxTokens=$maxTokens) ...',
      );
      gemmaLog(
        '[LiteRtLmFfi/perf] === START litert_lm_engine_create (native — model load + accelerator init + KV cache prefill) ===',
      );
      final settingsAddr = settings.address;
      final sw = Stopwatch()..start();
      // Snapshot the log level so the spawned isolate (a fresh copy of the
      // per-isolate top-level `gemmaLogLevel`, default info) honours the
      // caller's setting instead of leaking perf logs at the default level.
      final isolateLogLevel = gemmaLogLevel;
      final (engineAddr, status, error) = await Isolate.run(() {
        gemmaLogLevel = isolateLogLevel;
        final isolateSw = Stopwatch()..start();
        // The @Native binding resolves the same code asset in every isolate.
        final outEngine = calloc<Pointer<LiteRtLmEngine>>();
        try {
          final status = litert_lm_engine_create(
            Pointer.fromAddress(settingsAddr),
            outEngine,
          );
          gemmaLog(
            '[LiteRtLmFfi/perf]   isolate: native litert_lm_engine_create: ${isolateSw.elapsedMilliseconds}ms',
            level: GemmaLogLevel.verbose,
          );
          // The last error message is thread-local, so read it here.
          return (outEngine.value.address, status, _lastError());
        } finally {
          calloc.free(outEngine);
        }
      });
      _engine = Pointer<LiteRtLmEngine>.fromAddress(engineAddr);
      sw.stop();
      gemmaLog(
        '[LiteRtLmFfi/perf] === END litert_lm_engine_create: ${sw.elapsedMilliseconds}ms (includes isolate spawn ~50-200ms) ===',
      );
      gemmaLog(
        '[LiteRtLmFfi] litert_lm_engine_create took ${sw.elapsedMilliseconds}ms',
      );
      litert_lm_engine_settings_delete(settings);

      if (status != LiteRtLmStatusCode.kLiteRtLmStatusOk ||
          _engine == null ||
          _engine == nullptr) {
        _engine = null;
        _dumpNativeLog();
        throw Exception(
          'Failed to create engine (status $status)$error. '
          'Model may be invalid: $modelPath',
        );
      }

      _isInitialized = true;
      gemmaLog(
        '[LiteRtLmFfi/perf] initialize() total: ${initSw.elapsedMilliseconds}ms',
      );
      gemmaLog('[LiteRtLmFfi] Engine initialized successfully');

      // Auto-dump the SDK's stderr log after successful engine_create so
      // users can see what happens inside the native call (model load time,
      // accelerator init, sampler dlopen attempts, KV cache prefill, etc.).
      // No-op when stderr redirection isn't wired (release / Android /
      // Windows). Safe to call before _isInitialized was true since the
      // dump only reads a file, doesn't touch native state.
      _dumpNativeLog();
    } finally {
      calloc.free(outSettings);
      calloc.free(modelPathPtr);
      calloc.free(backendPtr);
      if (visionBackendPtr != nullptr) calloc.free(visionBackendPtr);
      if (audioBackendPtr != nullptr) calloc.free(audioBackendPtr);
    }
  }

  /// Create a new conversation handle with optional system message and
  /// tools. The engine allows only ONE live conversation at a time
  /// (upstream LiteRT-LM #966), so the caller must delete any prior
  /// conversation before creating a new one — this is how virtual-session
  /// multiplexing rebuilds context. The caller owns the handle and must
  /// call [LiteRtLmConversationHandle.close].
  ///
  /// [messagesJson] optionally seeds the conversation with prior turns
  /// (a JSON array of `{role, content}` objects). Used by the virtual-
  /// session multiplexer to replay a session's history into a fresh
  /// conversation. When null the conversation starts empty (legacy
  /// behaviour).
  LiteRtLmConversationHandle createConversationHandle({
    String? systemMessage,
    String? toolsJson,
    String? messagesJson,
    double temperature = 0.8,
    int topK = 40,
    double? topP,
    int seed = 1,
    int? maxOutputTokens,
    String? loraPath,
  }) {
    final conv = _createRawConversation(
      systemMessage: systemMessage,
      toolsJson: toolsJson,
      messagesJson: messagesJson,
      temperature: temperature,
      topK: topK,
      topP: topP,
      seed: seed,
      maxOutputTokens: maxOutputTokens,
      loraPath: loraPath,
    );
    gemmaLog('[LiteRtLmFfi] Conversation created');
    final handle = LiteRtLmConversationHandle._(this, conv);
    _handles.add(handle);
    return handle;
  }

  /// Create a raw native conversation pointer with the given config.
  ///
  /// Shared by [createConversationHandle] (which wraps it in a tracked
  /// [LiteRtLmConversationHandle]) and the virtual-session multiplexer
  /// ([startVirtualTurn]) which owns the pointer's lifecycle directly and
  /// does not register a handle. Lock-free — callers that need
  /// serialization (the multiplexer) hold [_nativeMutex] around it.
  Pointer<LiteRtLmConversation> _createRawConversation({
    String? systemMessage,
    String? toolsJson,
    String? messagesJson,
    double temperature = 0.8,
    int topK = 40,
    double? topP,
    int seed = 1,
    int? maxOutputTokens,
    String? loraPath,
  }) {
    _assertInitialized();

    // Always build a sessionConfig with the caller's sampler params — even
    // when there's no systemMessage/tools. Otherwise temperature, topK,
    // topP, and seed get silently dropped on the floor and the model
    // falls back to its baked-in defaults (typically greedy), making
    // every call ignore stochastic decoding requests.
    final out = calloc<Pointer<Void>>();
    final systemPtr = systemMessage?.toNativeUtf8();
    final toolsPtr = toolsJson?.toNativeUtf8();
    final messagesPtr = messagesJson?.toNativeUtf8();
    final loraPtr = loraPath?.toNativeUtf8();
    Pointer<LiteRtLmSessionConfig> sessionConfig = nullptr;
    Pointer<LiteRtLmConversationConfig> convConfig = nullptr;
    try {
      _check(
        litert_lm_session_config_create(out.cast()),
        'litert_lm_session_config_create',
      );
      sessionConfig = out.value.cast();

      // NPU executor on LiteRT-LM only supports internal greedy sampling — any
      // sampler params we pass cause engine_create / generation failures
      // upstream. Skip the setter chain in that case; CPU/GPU paths are
      // unaffected.
      if (_backend != 'npu') {
        _check(
          litert_lm_sampler_params_create(
            LiteRtLmSamplerType.kLiteRtLmSamplerTypeTopP,
            out.cast(),
          ),
          'litert_lm_sampler_params_create',
        );
        final samplerParams = out.value.cast<LiteRtLmSamplerParams>();
        try {
          // TopP with top_k as a hint, like the flutter_gemma client did.
          _check(
            litert_lm_sampler_params_set_top_k(samplerParams, topK),
            'litert_lm_sampler_params_set_top_k',
          );
          _check(
            litert_lm_sampler_params_set_top_p(samplerParams, topP ?? 0.95),
            'litert_lm_sampler_params_set_top_p',
          );
          _check(
            litert_lm_sampler_params_set_temperature(
              samplerParams,
              temperature,
            ),
            'litert_lm_sampler_params_set_temperature',
          );
          _check(
            litert_lm_sampler_params_set_seed(samplerParams, seed),
            'litert_lm_sampler_params_set_seed',
          );
          _check(
            litert_lm_session_config_set_sampler_params(
              sessionConfig,
              samplerParams,
            ),
            'litert_lm_session_config_set_sampler_params',
          );
        } finally {
          litert_lm_sampler_params_delete(samplerParams);
        }
      } else {
        gemmaLog(
          '[LiteRtLmFfi] NPU backend — sampler params '
          '(temperature, topK, topP, seed) ignored, engine uses '
          'internal greedy sampling.',
        );
      }

      // Optional per-session cap on how many tokens are *generated* (output),
      // independent of the engine's context window (maxTokens / KV-cache).
      // This is what callers usually want when they say "limit the response
      // length". Skipped on NPU for the same reason as sampler params: the NPU
      // executor only supports internal greedy sampling and rejects extra
      // session config upstream — setting it there risks
      // engine_create/generation failures.
      if (maxOutputTokens != null) {
        if (_backend != 'npu') {
          _check(
            litert_lm_session_config_set_max_output_tokens(
              sessionConfig,
              maxOutputTokens,
            ),
            'litert_lm_session_config_set_max_output_tokens',
          );
        } else {
          gemmaLog(
            '[LiteRtLmFfi] NPU backend — maxOutputTokens ($maxOutputTokens) '
            'ignored (NPU executor uses internal greedy sampling).',
          );
        }
      }

      if (loraPtr != null) {
        _check(
          litert_lm_session_config_set_lora_path(sessionConfig, loraPtr.cast()),
          'litert_lm_session_config_set_lora_path',
        );
      }

      _check(
        litert_lm_conversation_config_create(out.cast()),
        'litert_lm_conversation_config_create',
      );
      convConfig = out.value.cast();
      _check(
        litert_lm_conversation_config_set_session_config(
          convConfig,
          sessionConfig,
        ),
        'litert_lm_conversation_config_set_session_config',
      );
      if (systemPtr != null) {
        _check(
          litert_lm_conversation_config_set_system_message(
            convConfig,
            systemPtr.cast(),
          ),
          'litert_lm_conversation_config_set_system_message',
        );
      }
      if (toolsPtr != null) {
        _check(
          litert_lm_conversation_config_set_tools(convConfig, toolsPtr.cast()),
          'litert_lm_conversation_config_set_tools',
        );
        _check(
          litert_lm_conversation_config_set_enable_constrained_decoding(
            convConfig,
            true,
          ),
          'litert_lm_conversation_config_set_enable_constrained_decoding',
        );
      }
      if (messagesPtr != null) {
        _check(
          litert_lm_conversation_config_set_messages(
            convConfig,
            messagesPtr.cast(),
          ),
          'litert_lm_conversation_config_set_messages',
        );
      }

      final status = litert_lm_conversation_create(
        _engine!,
        convConfig,
        out.cast(),
      );
      if (status != LiteRtLmStatusCode.kLiteRtLmStatusOk ||
          out.value == nullptr) {
        _dumpNativeLog();
        throw Exception(
          'Failed to create conversation (status $status)${_lastError()} '
          '(systemMessage=${systemMessage != null}, '
          'tools=${toolsJson != null}, temperature=$temperature, '
          'topK=$topK, topP=$topP)',
        );
      }
      return out.value.cast();
    } finally {
      if (convConfig != nullptr) {
        litert_lm_conversation_config_delete(convConfig);
      }
      if (sessionConfig != nullptr) {
        litert_lm_session_config_delete(sessionConfig);
      }
      calloc.free(out);
      if (systemPtr != null) calloc.free(systemPtr);
      if (toolsPtr != null) calloc.free(toolsPtr);
      if (messagesPtr != null) calloc.free(messagesPtr);
      if (loraPtr != null) calloc.free(loraPtr);
    }
  }

  /// Legacy single-conversation create. Closes the previous legacy
  /// conversation (if any) and opens a fresh one stored in [_legacyHandle].
  /// Kept for backward compat — new code should use
  /// [createConversationHandle] and own the handle directly.
  void createConversation({
    String? systemMessage,
    String? toolsJson,
    double temperature = 0.8,
    int topK = 40,
    double? topP,
    int seed = 1,
    int? maxOutputTokens,
    String? loraPath,
  }) {
    _legacyHandle?.close();
    _legacyHandle = createConversationHandle(
      systemMessage: systemMessage,
      toolsJson: toolsJson,
      temperature: temperature,
      topK: topK,
      topP: topP,
      seed: seed,
      maxOutputTokens: maxOutputTokens,
      loraPath: loraPath,
    );
  }

  /// Build the JSON message for the Conversation API.
  ///
  /// Format: `{"role": "user", "content": [{"type": "text", "text": "..."}]}`
  /// Supports multiple images via `imagesBytes` list.
  static String buildMessageJson(
    String text, {
    List<Uint8List>? imagesBytes,
    Uint8List? audioBytes,
  }) {
    final content = <Map<String, dynamic>>[];
    if (imagesBytes != null) {
      for (final imageBytes in imagesBytes) {
        content.add({'type': 'image', 'blob': base64Encode(imageBytes)});
      }
    }
    if (audioBytes != null) {
      content.add({'type': 'audio', 'blob': base64Encode(audioBytes)});
    }
    content.add({'type': 'text', 'text': text});
    return jsonEncode({'role': 'user', 'content': content});
  }

  /// Serialize a turn history into the `messages_json` array the
  /// conversation config accepts as a preface. Each turn is
  /// `{role, content: [{type: 'text', text}]}`. Used by the virtual-session
  /// multiplexer to rebuild a session's full context (user + assistant
  /// turns) in one prefill when switching the single live conversation.
  ///
  /// Verified honored by the patched native (a `messages_json` preface with
  /// a prior user+assistant turn lets the model recall it).
  static String buildHistoryJson(List<({String role, String text})> turns) {
    return jsonEncode([
      for (final turn in turns)
        {
          'role': turn.role,
          'content': [
            {'type': 'text', 'text': turn.text},
          ],
        },
    ]);
  }

  /// Extract text from a LiteRT-LM JSON response chunk. Delegates to
  /// [SdkTextExtractor] — single source of truth shared with the web
  /// `@litert-lm/core` path so both engines map identical chunks to text
  /// the same way.
  static String extractTextFromResponse(String jsonStr) =>
      SdkTextExtractor.extractTextFromResponse(jsonStr);

  /// Send a message and get streaming response as plain text chunks on the
  /// given conversation. Supports multiple images via `imageBytes` list.
  Stream<String> _chatOn(
    Pointer<LiteRtLmConversation> conv,
    String text, {
    List<Uint8List>? imageBytes,
    Uint8List? audioBytes,
    bool enableThinking = false,
  }) {
    final messageJson = buildMessageJson(
      text,
      imagesBytes: imageBytes,
      audioBytes: audioBytes,
    );
    // Say it either way: some models (e.g. Qwen3) think unless told not to.
    final extraContext = '{"enable_thinking": $enableThinking}';
    return _sendMessageStreamRawOn(
      conv,
      messageJson,
      extraContext: extraContext,
    ).map(extractTextFromResponse);
  }

  /// Same as [_chatOn] but yields raw SDK JSON chunks without
  /// `extractTextFromResponse` mapping. Required by Gemma 4 path so callers
  /// can read the structured `tool_calls` field via [extractToolCalls].
  Stream<String> _chatRawOn(
    Pointer<LiteRtLmConversation> conv,
    String text, {
    List<Uint8List>? imageBytes,
    Uint8List? audioBytes,
    bool enableThinking = false,
  }) {
    final messageJson = buildMessageJson(
      text,
      imagesBytes: imageBytes,
      audioBytes: audioBytes,
    );
    // Say it either way: some models (e.g. Qwen3) think unless told not to.
    final extraContext = '{"enable_thinking": $enableThinking}';
    return _sendMessageStreamRawOn(
      conv,
      messageJson,
      extraContext: extraContext,
    );
  }

  /// Legacy: streaming chat on the implicit [_legacyHandle] conversation.
  Stream<String> chat(
    String text, {
    List<Uint8List>? imageBytes,
    Uint8List? audioBytes,
    bool enableThinking = false,
  }) {
    _assertConversation();
    return _legacyHandle!.chat(
      text,
      imageBytes: imageBytes,
      audioBytes: audioBytes,
      enableThinking: enableThinking,
    );
  }

  /// Legacy: raw streaming chat on the implicit [_legacyHandle] conversation.
  Stream<String> chatRaw(
    String text, {
    List<Uint8List>? imageBytes,
    Uint8List? audioBytes,
    bool enableThinking = false,
  }) {
    _assertConversation();
    return _legacyHandle!.chatRaw(
      text,
      imageBytes: imageBytes,
      audioBytes: audioBytes,
      enableThinking: enableThinking,
    );
  }

  /// Send a raw JSON message on the given conversation and get a streaming
  /// response. Holds [_nativeMutex] for the whole generation so concurrent
  /// conversations don't race inside liblitert_lm; releases on completion or
  /// error.
  Stream<String> _sendMessageStreamRawOn(
    Pointer<LiteRtLmConversation> conv,
    String messageJson, {
    String? extraContext,
  }) async* {
    await _nativeMutex.acquire();
    try {
      yield* _doSendMessageStreamRawOn(
        conv,
        messageJson,
        extraContext: extraContext,
      );
    } finally {
      _nativeMutex.release();
    }
  }

  /// The single native conversation currently materialized for the
  /// virtual-session multiplexer. The LiteRT-LM engine allows only ONE live
  /// conversation at a time (upstream #966), so virtual sessions take turns:
  /// each turn tears this down and rebuilds it seeded with the active
  /// session's history. null when no virtual turn is in flight.
  Pointer<LiteRtLmConversation>? _virtualConv;

  /// Run one turn for a virtual session, holding [_nativeMutex] for the whole
  /// turn so no other virtual session can swap the live conversation out from
  /// under it.
  ///
  /// The turn is: tear down the previously-active virtual conversation (if
  /// any), create a fresh one seeded with [historyJson] (a `messages_json`
  /// preface that replays this session's prior user+assistant turns — proven
  /// honored by the patched native), then stream the response for
  /// [messageJson]. The conversation is left live after the stream so a
  /// follow-up turn on the SAME session can reuse it without a rebuild; only a
  /// turn on a DIFFERENT session pays the teardown+replay cost.
  ///
  /// [conversationToken] identifies the virtual session. When it equals the
  /// token that built [_virtualConv], the existing live conversation is
  /// reused (cheap same-session follow-up). Otherwise it's rebuilt.
  /// True while a virtual turn holds [_nativeMutex] and is actively streaming.
  /// Lets [releaseVirtualConversation] (a session closing mid-generation) defer
  /// the native teardown instead of deleting the pointer out from under the
  /// live stream (use-after-free).
  bool _virtualTurnInFlight = false;

  /// Token of a session that asked to release the live conversation while a
  /// turn was in flight. The teardown is deferred to the turn's cleanup.
  Object? _pendingReleaseToken;

  Stream<String> startVirtualTurn({
    required Object conversationToken,
    required String messageJson,
    required List<({String role, String text})> history,
    String? systemMessage,
    String? toolsJson,
    double temperature = 0.8,
    int topK = 40,
    double? topP,
    int seed = 1,
    String? extraContext,
    int? maxOutputTokens,
  }) {
    // StreamController (not async*) so the mutex release is tied to the
    // controller lifecycle — it fires on done, error, AND consumer cancel /
    // abandon. An async* generator's finally only runs when the consumer
    // drains the stream, so an abandoned stream would hold the mutex forever
    // and deadlock every other session.
    final controller = StreamController<String>();
    var mutexHeld = false;
    StreamSubscription<String>? inner;

    Future<void> releaseAndCleanup() async {
      _virtualTurnInFlight = false;
      // Honor a teardown that a closing session deferred while we held the lock.
      if (_pendingReleaseToken != null) {
        final pending = _pendingReleaseToken;
        _pendingReleaseToken = null;
        if (_virtualActiveToken == pending) {
          final conv = _virtualConv;
          if (conv != null) {
            _deleteConversation(conv);
            _virtualConv = null;
            _virtualActiveToken = null;
          }
        }
      }
      if (mutexHeld) {
        mutexHeld = false;
        _nativeMutex.release();
      }
    }

    controller.onListen = () async {
      try {
        await _nativeMutex.acquire();
        mutexHeld = true;
        _virtualTurnInFlight = true;
        if (_virtualActiveToken != conversationToken || _virtualConv == null) {
          // Switching sessions (or first turn): drop the old live conversation
          // and rebuild one replaying this session's history as a preface.
          final old = _virtualConv;
          if (old != null) {
            _deleteConversation(old);
            _virtualConv = null;
          }
          final historyJson = history.isEmpty
              ? null
              : buildHistoryJson(history);
          _virtualConv = _createRawConversation(
            systemMessage: systemMessage,
            toolsJson: toolsJson,
            messagesJson: historyJson,
            temperature: temperature,
            topK: topK,
            topP: topP,
            seed: seed,
            maxOutputTokens: maxOutputTokens,
          );
          _virtualActiveToken = conversationToken;
        }
        inner =
            _doSendMessageStreamRawOn(
              _virtualConv!,
              messageJson,
              extraContext: extraContext,
            ).listen(
              controller.add,
              onError: controller.addError,
              onDone: () async {
                await releaseAndCleanup();
                if (!controller.isClosed) await controller.close();
              },
              cancelOnError: false,
            );
      } catch (e, st) {
        controller.addError(e, st);
        await releaseAndCleanup();
        if (!controller.isClosed) await controller.close();
      }
    };

    // Fires when the consumer cancels / abandons the stream — guarantees the
    // mutex is released even if generation never completed.
    controller.onCancel = () async {
      await inner?.cancel();
      await releaseAndCleanup();
    };

    return controller.stream;
  }

  /// Token of the virtual session whose history is currently materialized in
  /// [_virtualConv]. Used to skip the teardown+replay when the next turn is on
  /// the same session.
  Object? _virtualActiveToken;

  /// Cancel an in-flight virtual turn for [conversationToken]. Mirrors
  /// [_cancelOn] but targets the shared live virtual conversation. Does NOT
  /// take the mutex (it must interrupt a generation that already holds it).
  ///
  /// No-op unless [conversationToken] owns the currently-live conversation —
  /// otherwise one session's `stopGeneration()` would cancel another session's
  /// in-flight generation (the single conversation is shared).
  void cancelVirtualTurn(Object conversationToken) {
    if (_virtualActiveToken != conversationToken) return;
    final conv = _virtualConv;
    if (conv != null) _cancelOn(conv);
  }

  /// Tear down the live virtual conversation if it belongs to
  /// [conversationToken]. Called when a virtual session closes so its native
  /// conversation doesn't linger. If a different session is active, this is a
  /// no-op — that session's conversation must stay live.
  ///
  /// If a turn is in flight, the teardown is DEFERRED to the turn's cleanup —
  /// deleting the pointer now would be a use-after-free. We also cancel the
  /// in-flight generation so the turn finishes promptly and the deferred
  /// teardown runs.
  void releaseVirtualConversation(Object conversationToken) {
    if (_virtualActiveToken != conversationToken) return;
    if (_virtualTurnInFlight) {
      _pendingReleaseToken = conversationToken;
      final conv = _virtualConv;
      if (conv != null) _cancelOn(conv);
      return;
    }
    final conv = _virtualConv;
    if (conv != null) {
      _deleteConversation(conv);
      _virtualConv = null;
      _virtualActiveToken = null;
    }
  }

  Stream<String> _doSendMessageStreamRawOn(
    Pointer<LiteRtLmConversation> conv,
    String messageJson, {
    String? extraContext,
  }) {
    _assertInitialized();

    final controller = StreamController<String>();

    final messagePtr = messageJson.toNativeUtf8();
    final extraPtr = extraContext != null
        ? extraContext.toNativeUtf8()
        : nullptr;

    // LiteRT-LM calls the stream callback on its own thread and the chunk is
    // only valid during that call, so a NativeCallable.listener (which runs
    // later, on this isolate) can't read it. The stream proxy library reads
    // the chunk on the native thread and forwards heap copies of the strings
    // to this listener, which frees them.
    late final NativeCallable<StreamProxyChunkCallback> callable;
    var proxy = nullptr.cast<Void>();
    void cleanUp() {
      callable.close();
      if (proxy != nullptr) {
        streamProxyDestroy(proxy);
        proxy = nullptr;
      }
      calloc.free(messagePtr);
      if (extraPtr != nullptr) calloc.free(extraPtr);
    }

    callable = NativeCallable<StreamProxyChunkCallback>.listener((
      Pointer<Void> data,
      Pointer<Char> chunk,
      int isFinal,
      Pointer<Char> errorMsg,
    ) {
      if (errorMsg != nullptr && errorMsg.address != 0) {
        final error = errorMsg.cast<Utf8>().toDartString();
        streamProxyFreeString(errorMsg); // free strdup'd string
        if (chunk != nullptr) streamProxyFreeString(chunk);
        // stopGeneration() (and any other caller-initiated cancel) surfaces
        // here as a CANCELLED error from native. That's not an error from
        // the API consumer's perspective — the stream just stops cleanly
        // at whatever token was last delivered.
        if (error.startsWith('CANCELLED')) {
          controller.close();
        } else {
          controller.addError(Exception('Stream error: $error'));
          controller.close();
        }
        cleanUp();
        return;
      }

      if (chunk != nullptr && chunk.address != 0) {
        final text = chunk.cast<Utf8>().toDartString();
        streamProxyFreeString(chunk); // free strdup'd string
        if (text.isNotEmpty) {
          controller.add(text);
        }
      }

      if (isFinal != 0) {
        controller.close();
        cleanUp();
      }
    });

    proxy = streamProxyCreate(
      callable.nativeFunction,
      getText:
          Native.addressOf<
            NativeFunction<
              UnsignedInt Function(
                Pointer<LiteRtLmStreamChunk>,
                Pointer<Pointer<Char>>,
              )
            >
          >(litert_lm_stream_chunk_get_text),
      isFinal:
          Native.addressOf<
            NativeFunction<
              UnsignedInt Function(Pointer<LiteRtLmStreamChunk>, Pointer<Bool>)
            >
          >(litert_lm_stream_chunk_is_final),
      getError:
          Native.addressOf<
            NativeFunction<
              UnsignedInt Function(
                Pointer<LiteRtLmStreamChunk>,
                Pointer<Pointer<Char>>,
              )
            >
          >(litert_lm_stream_chunk_get_error),
    );
    if (proxy == nullptr) {
      cleanUp();
      throw StateError('litert_dart_stream_proxy_create returned null');
    }

    // send_message_stream takes a LiteRtLmConversationOptionalArgs* that must
    // be a real allocation (passing null sigsegvs inside litert_lm_lib). We
    // allocate an empty one per call and free it after the native call
    // returns.
    final outArgs = calloc<Pointer<LiteRtLmConversationOptionalArgs>>();
    final argsStatus = litert_lm_conversation_optional_args_create(outArgs);
    final optionalArgs = outArgs.value;
    calloc.free(outArgs);
    if (argsStatus != LiteRtLmStatusCode.kLiteRtLmStatusOk) {
      cleanUp();
      throw StateError(
        'litert_lm_conversation_optional_args_create failed '
        '(status $argsStatus)${_lastError()}',
      );
    }

    final result = litert_lm_conversation_send_message_stream(
      conv,
      messagePtr.cast(),
      extraPtr == nullptr ? nullptr : extraPtr.cast(),
      optionalArgs,
      Native.addressOf<
            NativeFunction<Void Function(Pointer<Void>, Pointer<Void>)>
          >(streamProxyCallback)
          .cast(),
      proxy,
    );

    litert_lm_conversation_optional_args_delete(optionalArgs);

    if (result != LiteRtLmStatusCode.kLiteRtLmStatusOk) {
      controller.addError(
        Exception('Failed to start streaming (code: $result)${_lastError()}'),
      );
      controller.close();
      cleanUp();
    }

    // Consumer abandoned the stream (subscription.cancel) without calling
    // stopGeneration(). Tell native to stop sampling so the GPU isn't left
    // generating an orphaned response: otherwise the next close()/inference
    // can stall on a still-busy shared GPU conversation — observed on
    // Windows Intel iGPU as a hang on session.close() that cascades the whole
    // gate (macOS/Linux mask it by finishing the orphaned generation fast).
    // The native cancel surfaces as a CANCELLED error in the callback above,
    // which closes the controller cleanly. Idempotent on an already-finished
    // generation, so it's safe even if the stream completed concurrently.
    controller.onCancel = () => _cancelOn(conv);

    return controller.stream;
  }

  /// Legacy: streaming raw on the implicit [_legacyHandle] conversation.
  Stream<String> sendMessageStreamRaw(
    String messageJson, {
    String? extraContext,
  }) {
    _assertConversation();
    return _legacyHandle!.sendMessageStreamRaw(
      messageJson,
      extraContext: extraContext,
    );
  }

  /// Send a text message on the given conversation and get the full response
  /// (sync C API, non-blocking Dart). Serialized via [_nativeMutex] so it
  /// can't run concurrently with another conversation's generation.
  Future<String> _sendMessageOn(
    Pointer<LiteRtLmConversation> conv,
    String messageJson, {
    String? extraContext,
  }) {
    return _nativeMutex.protect(() async {
      _assertInitialized();

      final messagePtr = messageJson.toNativeUtf8();
      final extraPtr = extraContext != null
          ? extraContext.toNativeUtf8()
          : nullptr;
      final out = calloc<Pointer<Void>>();

      try {
        // send_message requires a non-null LiteRtLmConversationOptionalArgs*.
        _check(
          litert_lm_conversation_optional_args_create(out.cast()),
          'litert_lm_conversation_optional_args_create',
        );
        final optionalArgs = out.value.cast<LiteRtLmConversationOptionalArgs>();
        try {
          _check(
            litert_lm_conversation_send_message(
              conv,
              messagePtr.cast(),
              extraPtr == nullptr ? nullptr : extraPtr.cast(),
              optionalArgs,
              out.cast(),
            ),
            'litert_lm_conversation_send_message',
          );
        } finally {
          litert_lm_conversation_optional_args_delete(optionalArgs);
        }
        final response = out.value.cast<LiteRtLmJsonResponse>();
        try {
          _check(
            litert_lm_json_response_get_string(response, out.cast()),
            'litert_lm_json_response_get_string',
          );
          final strPtr = out.value;
          return strPtr == nullptr ? '' : strPtr.cast<Utf8>().toDartString();
        } finally {
          litert_lm_json_response_delete(response);
        }
      } finally {
        calloc.free(out);
        calloc.free(messagePtr);
        if (extraPtr != nullptr) calloc.free(extraPtr);
      }
    });
  }

  /// Legacy: sync send on the implicit [_legacyHandle] conversation.
  Future<String> sendMessage(String messageJson, {String? extraContext}) {
    _assertConversation();
    return _legacyHandle!.sendMessage(messageJson, extraContext: extraContext);
  }

  /// Cancel ongoing generation on the given conversation.
  void _cancelOn(Pointer<LiteRtLmConversation> conv) {
    if (_bindingsReady) {
      litert_lm_conversation_cancel_process(conv);
      gemmaLog('[LiteRtLmFfi] Generation cancelled');
    }
  }

  /// Legacy: cancel on the implicit [_legacyHandle] conversation.
  void cancelGeneration() {
    _legacyHandle?.cancelGeneration();
  }

  /// Delete a conversation pointer. Called by
  /// [LiteRtLmConversationHandle.close].
  void _deleteConversation(Pointer<LiteRtLmConversation> conv) {
    if (_bindingsReady) {
      litert_lm_conversation_delete(conv);
      gemmaLog('[LiteRtLmFfi] Conversation closed');
    }
  }

  /// Legacy: close the implicit [_legacyHandle] conversation.
  void closeConversation() {
    _legacyHandle?.close();
    _legacyHandle = null;
  }

  /// Shutdown the engine and release all resources. Closes every live
  /// conversation handle first (legacy + any opened directly).
  void shutdown() {
    // Copy because close() mutates _handles.
    for (final h in _handles.toList()) {
      h.close();
    }
    _handles.clear();
    _legacyHandle = null;

    // Tear down the shared virtual-session conversation too.
    final vc = _virtualConv;
    if (vc != null) {
      _deleteConversation(vc);
      _virtualConv = null;
      _virtualActiveToken = null;
    }

    if (_engine != null && _engine != nullptr && _bindingsReady) {
      litert_lm_engine_delete(_engine!);
      _engine = null;
      gemmaLog('[LiteRtLmFfi] Engine deleted');
    }

    _isInitialized = false;
    _backend = null;
  }

  /// Get session metrics from the given conversation including token usage.
  /// Returns empty SessionMetrics if benchmark unavailable.
  SessionMetrics _getMetricsOn(Pointer<LiteRtLmConversation> conv) {
    if (!_bindingsReady) {
      return SessionMetrics();
    }

    final outInfo = calloc<Pointer<LiteRtLmBenchmarkInfo>>();
    final status = litert_lm_conversation_get_benchmark_info(conv, outInfo);
    final benchmarkInfo = outInfo.value;
    calloc.free(outInfo);
    if (status != LiteRtLmStatusCode.kLiteRtLmStatusOk ||
        benchmarkInfo == nullptr) {
      return SessionMetrics();
    }

    final outSize = calloc<Size>();
    final outDouble = calloc<Double>();
    // Returns the value written by [call], or [fallback] if it failed.
    int readSize(int Function(Pointer<Size>) call, {int fallback = 0}) =>
        call(outSize) == LiteRtLmStatusCode.kLiteRtLmStatusOk
        ? outSize.value
        : fallback;
    double readDouble(int Function(Pointer<Double>) call) =>
        call(outDouble) == LiteRtLmStatusCode.kLiteRtLmStatusOk
        ? outDouble.value
        : 0;

    try {
      // Get number of turns
      final numPrefillTurns = readSize(
        (out) =>
            litert_lm_benchmark_info_get_num_prefill_turns(benchmarkInfo, out),
      );
      final numDecodeTurns = readSize(
        (out) =>
            litert_lm_benchmark_info_get_num_decode_turns(benchmarkInfo, out),
      );

      // Sum up tokens from all turns
      var inputTokens = 0;
      var outputTokens = 0;

      for (var i = 0; i < numPrefillTurns; i++) {
        inputTokens += readSize(
          (out) => litert_lm_benchmark_info_get_prefill_token_count_at(
            benchmarkInfo,
            i,
            out,
          ),
        );
      }

      for (var i = 0; i < numDecodeTurns; i++) {
        outputTokens += readSize(
          (out) => litert_lm_benchmark_info_get_decode_token_count_at(
            benchmarkInfo,
            i,
            out,
          ),
        );
      }

      // Get timing info if available
      final timeToFirstToken = readDouble(
        (out) => litert_lm_benchmark_info_get_time_to_first_token(
          benchmarkInfo,
          out,
        ),
      );
      final initTime = readDouble(
        (out) => litert_lm_benchmark_info_get_total_init_time_in_second(
          benchmarkInfo,
          out,
        ),
      );

      // Calculate average tokens per second from last decode turn if available
      double? tokensPerSecond;
      if (numDecodeTurns > 0) {
        tokensPerSecond = readDouble(
          (out) => litert_lm_benchmark_info_get_decode_tokens_per_sec_at(
            benchmarkInfo,
            numDecodeTurns - 1,
            out,
          ),
        );
        if (tokensPerSecond <= 0) tokensPerSecond = null;
      }

      return SessionMetrics(
        inputTokens: inputTokens,
        outputTokens: outputTokens,
        totalTokens: inputTokens + outputTokens,
        timeToFirstTokenMs: timeToFirstToken > 0
            ? timeToFirstToken * 1000
            : null,
        tokensPerSecond: tokensPerSecond,
        initTimeMs: initTime > 0 ? initTime * 1000 : null,
      );
    } catch (e) {
      gemmaLog('[LiteRtLmFfiClient] Error getting metrics: $e');
      return SessionMetrics();
    } finally {
      calloc.free(outSize);
      calloc.free(outDouble);
      // Cleanup benchmark info
      litert_lm_benchmark_info_delete(benchmarkInfo);
    }
  }

  /// Legacy: metrics for the implicit [_legacyHandle] conversation.
  SessionMetrics getSessionMetrics() {
    final h = _legacyHandle;
    if (h == null) return SessionMetrics();
    return h.getSessionMetrics();
  }

  void _assertInitialized() {
    if (!_isInitialized || _engine == null || _engine == nullptr) {
      throw StateError('Engine not initialized. Call initialize() first.');
    }
  }

  void _assertConversation() {
    if (_legacyHandle == null || _legacyHandle!.isClosed) {
      throw StateError('No conversation. Call createConversation() first.');
    }
  }
}
