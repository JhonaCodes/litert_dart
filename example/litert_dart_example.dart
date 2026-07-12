// Ejemplo mínimo de litert_dart: cargar un modelo .litertlm y preguntar.
//
// Antes de correr, bajá los binarios nativos una vez:
//   dart run litert_dart:fetch_natives
//
// Uso:
//   dart run example/litert_dart_example.dart /ruta/a/modelo.litertlm "Tu pregunta"
import 'dart:io';

import 'package:litert_dart/litert_dart.dart';

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('Uso: dart run example/litert_dart_example.dart '
        '<modelo.litertlm> ["pregunta"]');
    exit(1);
  }
  final modelPath = args[0];
  final prompt = args.length > 1 ? args[1] : '¿Cuánto es 2 + 2? Responde corto.';

  stdout.writeln('Cargando ${modelPath.split('/').last} (CPU)…');
  final model = await LiteRtModel.load(modelPath);

  stdout.writeln('Pregunta: $prompt');
  stdout.write('Respuesta: ');
  await for (final chunk in model.askStream(prompt)) {
    stdout.write(chunk);
  }
  stdout.writeln();

  await model.close();
}
