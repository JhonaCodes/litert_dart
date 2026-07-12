// Descarga los binarios nativos de LiteRT-LM (los .dylib/.so que necesita el
// FFI) desde el release público de GitHub y los deja en ./native/<plataforma>/.
//
// Uso (desde el proyecto que consume litert_dart):
//   dart run litert_dart:fetch_natives
//
// Los binarios provienen de github.com/DenisovAV/flutter_gemma (release
// native-v0.13.1-a), verificados por SHA256. litert_dart no los versiona: cada
// proyecto los baja una vez a su propio ./native/.
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:crypto/crypto.dart';

const _tag = 'native-v0.13.1-a';
const _base =
    'https://github.com/DenisovAV/flutter_gemma/releases/download/$_tag';

/// dirName → sha256 del tar.gz correspondiente.
const _checksums = <String, String>{
  'macos_arm64':
      '59d7f73d1cb4077ad82fefb0a8d2a506d8c89d61487a7981816dbffe8a3cbe2d',
  'linux_x86_64':
      '2c84bdacd4f367a631270a6b3f8ff87e2d11aa019d8e898a2361f40591667024',
  'linux_arm64':
      '79ec60b99076e53bd51e1be4bedeb45abb8d724d1bb45c8acc5c171cc4cde7bd',
};

String _platformDir() {
  if (Platform.isMacOS) return 'macos_arm64';
  if (Platform.isLinux) {
    return Abi.current() == Abi.linuxArm64 ? 'linux_arm64' : 'linux_x86_64';
  }
  stderr.writeln('Plataforma no soportada: ${Platform.operatingSystem}');
  exit(1);
}

Future<void> main() async {
  final dir = _platformDir();
  final sha = _checksums[dir]!;
  final archive = 'litertlm-$dir.tar.gz';
  final url = '$_base/$archive';
  final dest = Directory('${Directory.current.path}/native/$dir');

  final tmp = await Directory.systemTemp.createTemp('litert_dart_');
  final tarPath = '${tmp.path}/$archive';
  try {
    stdout.writeln('Descargando $archive ($_tag)…');
    await _download(url, tarPath);

    stdout.writeln('Verificando SHA256…');
    final got = sha256.convert(await File(tarPath).readAsBytes()).toString();
    if (got != sha) {
      stderr.writeln('SHA256 no coincide:\n  esperado: $sha\n  obtenido: $got');
      exit(1);
    }

    stdout.writeln('Extrayendo a ${dest.path}…');
    await dest.create(recursive: true);
    // tar viene en macOS y Linux por defecto.
    final res = await Process.run('tar', ['-xzf', tarPath, '-C', tmp.path]);
    if (res.exitCode != 0) {
      stderr.writeln('tar falló: ${res.stderr}');
      exit(1);
    }
    // Layout plano o anidado: copiamos todas las libs a native/<dir>/.
    var copied = 0;
    await for (final e in tmp.list(recursive: true)) {
      if (e is! File) continue;
      final name = e.uri.pathSegments.last;
      final isLib = name.endsWith('.dylib') ||
          name.endsWith('.so') ||
          name.contains('.so.');
      if (!isLib) continue;
      await e.copy('${dest.path}/$name');
      copied++;
    }
    if (copied == 0) {
      stderr.writeln('No se encontraron librerías dentro de $archive.');
      exit(1);
    }
    stdout.writeln('Listo: $copied librerías en ${dest.path}');
  } finally {
    await tmp.delete(recursive: true);
  }
}

Future<void> _download(String url, String toPath) async {
  final client = HttpClient();
  try {
    var uri = Uri.parse(url);
    // Seguir redirects (GitHub releases → objects.githubusercontent.com).
    for (var i = 0; i < 6; i++) {
      final req = await client.getUrl(uri);
      req.followRedirects = false;
      final resp = await req.close();
      if (resp.statusCode == 200) {
        await resp.pipe(File(toPath).openWrite());
        return;
      }
      if (resp.statusCode >= 300 && resp.statusCode < 400) {
        final loc = resp.headers.value(HttpHeaders.locationHeader);
        await resp.drain<void>();
        if (loc == null) break;
        uri = Uri.parse(loc);
        continue;
      }
      stderr.writeln('Descarga falló: HTTP ${resp.statusCode} en $uri');
      exit(1);
    }
    stderr.writeln('Demasiados redirects descargando $url');
    exit(1);
  } finally {
    client.close();
  }
}
