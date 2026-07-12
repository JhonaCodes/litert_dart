import 'dart:ffi' show Abi;
import 'dart:io';

/// Subdirectorio de binarios para la plataforma/ABI actual, con el mismo
/// nombre que usan los archivos del release oficial de LiteRT-LM.
String platformDir() {
  if (Platform.isMacOS) return 'macos_arm64';
  if (Platform.isLinux) {
    return Abi.current() == Abi.linuxArm64 ? 'linux_arm64' : 'linux_x86_64';
  }
  throw UnsupportedError(
    'litert_dart: plataforma no soportada (${Platform.operatingSystem}).',
  );
}

/// Directorio absoluto donde están los `.dylib`/`.so` de LiteRT-LM.
///
/// Orden de resolución (todo síncrono, para que la carga FFI no dependa de
/// llamadas async):
///   1. Variable de entorno `LITERTLM_LIB_DIR` (gana siempre).
///   2. `<cwd>/native/<plataforma>` — lo que deja `dart run litert_dart:fetch_natives`.
///   3. Caché de flutter_gemma (conveniencia en máquinas de desarrollo que ya
///      la tienen poblada).
///
/// Lanza [StateError] si no encuentra ningún directorio existente, con una
/// pista para correr el fetch.
String nativeLibDir() {
  final override = Platform.environment['LITERTLM_LIB_DIR'];
  if (override != null && override.isNotEmpty) return override;

  final platform = platformDir();

  final local = '${Directory.current.path}/native/$platform';
  if (Directory(local).existsSync()) return local;

  final home = Platform.environment['HOME'] ?? '';
  final cache = '$home/Library/Caches/flutter_gemma/native/$platform';
  if (Platform.isMacOS && Directory(cache).existsSync()) return cache;
  final linuxCache = '$home/.cache/flutter_gemma/native/$platform';
  if (Platform.isLinux && Directory(linuxCache).existsSync()) return linuxCache;

  throw StateError(
    'litert_dart: no encuentro los binarios nativos para "$platform".\n'
    'Corré:  dart run litert_dart:fetch_natives\n'
    'o seteá LITERTLM_LIB_DIR al directorio con los .dylib/.so.',
  );
}
