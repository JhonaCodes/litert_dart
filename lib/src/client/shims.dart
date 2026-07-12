/// Pure-Dart stand-ins for the handful of Flutter symbols the vendored
/// LiteRT-LM client used. Keeps the vendored code edits minimal.
library;

export 'dart:typed_data' show Uint8List;

/// `false`: we do NOT redirect the process's file descriptors. The native
/// LiteRT-LM engine writes its diagnostics (absl/glog) to the consumer's
/// **stderr** — idiomatic: a library must not hijack stdout/stderr. If the noise
/// bothers you, run with `2>/dev/null` or route stderr to your logger. Our own
/// logs are silenced separately via `gemmaLogLevel = none`.
///
/// (The vendored client's redirect to a temp file would activate with `true`,
/// but it also captures the process's stdout — unusable for a library that
/// returns data over stdout.)
const bool kDebugMode = false;

/// Flutter's `debugPrint` → plain stdout here.
void debugPrint(String? message, {int? wrapWidth}) => print(message);

/// Minimal MethodChannel stub. Its only caller is the Android-NPU branch,
/// which never runs on macOS/Linux desktop.
class MethodChannel {
  const MethodChannel(this.name);

  final String name;

  Future<T?> invokeMethod<T>(String method, [Object? arguments]) async {
    throw UnsupportedError(
      'MethodChannel($name).$method is not available in pure-Dart api-ai',
    );
  }
}

/// Per-conversation generation metrics (lifted from flutter_gemma_interface).
class SessionMetrics {
  SessionMetrics({
    this.inputTokens = 0,
    this.outputTokens = 0,
    this.totalTokens = 0,
    this.timeToFirstTokenMs,
    this.tokensPerSecond,
    this.initTimeMs,
  });

  final int inputTokens;
  final int outputTokens;
  final int totalTokens;
  final double? timeToFirstTokenMs;
  final double? tokensPerSecond;
  final double? initTimeMs;

  @override
  String toString() =>
      'SessionMetrics(inputTokens: $inputTokens, outputTokens: $outputTokens, '
      'totalTokens: $totalTokens, ttft: ${timeToFirstTokenMs?.toStringAsFixed(2)}ms, '
      'tps: ${tokensPerSecond?.toStringAsFixed(2)})';
}
