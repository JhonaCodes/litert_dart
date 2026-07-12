import 'dart:io';

import 'shims.dart' show kDebugMode;

/// Verbosity for the vendored LiteRT-LM client's internal logs.
enum GemmaLogLevel { none, info, verbose }

/// Nivel de log de litert_dart. Por defecto `none` (silencio): la librería no
/// escupe nada a la consola. Subilo con la env `LITERT_DART_VERBOSE`
/// (`1`/`info` → info, `2`/`verbose` → verbose) para diagnosticar.
GemmaLogLevel gemmaLogLevel = _initialLevel();

GemmaLogLevel _initialLevel() {
  const v = String.fromEnvironment('LITERT_DART_VERBOSE');
  final env = v.isNotEmpty ? v : _envVar('LITERT_DART_VERBOSE');
  switch (env) {
    case '2':
    case 'verbose':
      return GemmaLogLevel.verbose;
    case '1':
    case 'info':
      return GemmaLogLevel.info;
    default:
      return GemmaLogLevel.none;
  }
}

String _envVar(String name) {
  try {
    return Platform.environment[name] ?? '';
  } catch (_) {
    return '';
  }
}

/// Internal log entry point used across the vendored client.
void gemmaLog(String message, {GemmaLogLevel level = GemmaLogLevel.info}) {
  if (!kDebugMode) return;
  if (gemmaLogLevel == GemmaLogLevel.none) return;
  if (level.index > gemmaLogLevel.index) return;
  print(message);
}
