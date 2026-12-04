import 'dart:ffi' show Abi;
import 'dart:io';

/// Binary subdirectory for the current platform/ABI, using the same names as
/// the official LiteRT-LM release archives.
@Deprecated(
  'The build hook bundles the native libraries now; no directory is needed. '
  'Will be removed in the next release.',
)
String platformDir() {
  if (Platform.isMacOS) return 'macos_arm64';
  if (Platform.isLinux) {
    return Abi.current() == Abi.linuxArm64 ? 'linux_arm64' : 'linux_x86_64';
  }
  throw UnsupportedError(
    'litert_dart: unsupported platform (${Platform.operatingSystem}).',
  );
}

/// Absolute directory holding the LiteRT-LM `.dylib`/`.so` files.
///
/// Resolution order (all synchronous, so FFI loading does not depend on async
/// calls):
///   1. `LITERTLM_LIB_DIR` environment variable (always wins).
///   2. `<cwd>/native/<platform>` — what `dart run litert_dart:fetch_natives`
///      populates.
///   3. The flutter_gemma cache (convenience on dev machines that already have
///      it populated).
///
/// Throws [StateError] if no existing directory is found, with a hint to run
/// the fetcher.
///
/// Since 0.4.0 litert_dart does not use this directory: the build hook bundles
/// the native libraries (see "Native libraries" in the README).
@Deprecated(
  'The build hook bundles the native libraries now; no directory is needed. '
  'Will be removed in the next release.',
)
String nativeLibDir() {
  final override = Platform.environment['LITERTLM_LIB_DIR'];
  if (override != null && override.isNotEmpty) return override;

  // ignore: deprecated_member_use_from_same_package
  final platform = platformDir();

  final local = '${Directory.current.path}/native/$platform';
  if (Directory(local).existsSync()) return local;

  final home = Platform.environment['HOME'] ?? '';
  final cache = '$home/Library/Caches/flutter_gemma/native/$platform';
  if (Platform.isMacOS && Directory(cache).existsSync()) return cache;
  final linuxCache = '$home/.cache/flutter_gemma/native/$platform';
  if (Platform.isLinux && Directory(linuxCache).existsSync()) return linuxCache;

  throw StateError(
    'litert_dart: cannot find native binaries for "$platform".\n'
    'Run:  dart run litert_dart:fetch_natives\n'
    'or set LITERTLM_LIB_DIR to the directory with the .dylib/.so files.',
  );
}
