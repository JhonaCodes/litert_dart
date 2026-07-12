/// Pure-Dart stand-ins for the handful of Flutter symbols the vendored
/// LiteRT-LM client used. Keeps the vendored code edits minimal.
library;

export 'dart:typed_data' show Uint8List;

/// `false`: NO redirigimos los fd del proceso. El motor nativo LiteRT-LM
/// escribe sus diagnósticos (absl/glog) en el **stderr** del consumidor —
/// idiomático: una librería no secuestra stdout/stderr. Si el ruido molesta,
/// el consumidor corre con `2>/dev/null` o lo enruta a su logger. Nuestros
/// propios logs se apagan aparte con `gemmaLogLevel = none`.
///
/// (El redirect del cliente vendorizado a un archivo temporal se activaría con
/// `true`, pero además captura el stdout del proceso — inservible para una lib
/// que devuelve datos por stdout.)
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
