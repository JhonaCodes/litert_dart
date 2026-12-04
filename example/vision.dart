// Vision test: load a multimodal model and describe an image.
// Usage: dart run example/vision.dart <model.litertlm> <image> ["prompt"]
import 'dart:io';

import 'package:litert_dart/litert_dart.dart';

Future<void> main(List<String> args) async {
  final model = await LiteRtModel.load(
    args[0],
    backend: 'cpu',
    maxTokens: 4096,
    enableVision: true,
    maxImages: 1,
  );
  final bytes = File(args[1]).readAsBytesSync();
  final prompt = args.length > 2
      ? args[2]
      : 'Describe this image in one sentence.';
  stdout.writeln('Prompt: $prompt (image: ${bytes.length} bytes)');
  final sw = Stopwatch()..start();
  final answer = await model.ask(prompt, images: [bytes]);
  sw.stop();
  stdout.writeln('ANSWER (${sw.elapsedMilliseconds}ms): $answer');
  await model.close();
}
