/// Inferencia on-device de modelos LiteRT-LM (`.litertlm`) en Dart puro, por
/// `dart:ffi`, sin Flutter.
///
/// Punto de entrada: [LiteRtModel].
///
/// ```dart
/// import 'package:litert_dart/litert_dart.dart';
///
/// final model = await LiteRtModel.load('/ruta/modelo.litertlm');
/// print(await model.ask('Hola, ¿cómo estás?'));
/// await model.close();
/// ```
library;

export 'src/litert_model.dart' show LiteRtModel;
export 'src/native_libs.dart' show nativeLibDir, platformDir;
