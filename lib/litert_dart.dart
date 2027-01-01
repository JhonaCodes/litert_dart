/// On-device inference of LiteRT-LM (`.litertlm`) models in pure Dart, over
/// `dart:ffi`, without Flutter.
///
/// Entry point: [LiteRtModel].
///
/// ```dart
/// import 'package:litert_dart/litert_dart.dart';
///
/// final model = await LiteRtModel.load('/path/model.litertlm');
/// print(await model.ask('Hello, how are you?'));
/// await model.close();
/// ```
library;

export 'src/client/shims.dart' show SessionMetrics;
export 'src/litert_chat.dart' show LiteRtChat;
export 'src/litert_model.dart' show LiteRtModel;
export 'src/native_libs.dart' show nativeLibDir, platformDir;
