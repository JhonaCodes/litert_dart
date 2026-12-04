import 'package:code_assets/code_assets.dart';

/// Code asset name of the LiteRT-LM C API library
/// (`package:litert_dart/litert_lm`), used by `litert_lm_bindings.dart`.
const String litertLmAssetName = 'litert_lm';

/// Code asset name of the stream proxy library
/// (`package:litert_dart/stream_proxy`), used by `stream_proxy_bindings.dart`.
const String streamProxyAssetName = 'stream_proxy';

/// Base name of the LiteRT-LM library, as in upstream's C API releases
/// (`liblitert-lm.so`, `liblitert-lm.dylib`, `litert-lm.dll`).
const String litertLmLibraryName = 'litert-lm';

/// Base name of the stream proxy library built from
/// `src/litert_dart_stream_proxy.c`.
const String streamProxyLibraryName = 'litert_dart_stream_proxy';

/// One native library of a [LiteRtTarget]: which code asset it backs, what it
/// is called in the GitHub release, and what it is called once bundled.
final class NativeLibrary {
  /// Creates a [NativeLibrary].
  const NativeLibrary({
    required this.assetName,
    required this.libraryName,
    required this.artifactName,
    required this.fileName,
  });

  /// Code asset name (for example [litertLmAssetName]).
  final String assetName;

  /// Base library name (for example [litertLmLibraryName]).
  final String libraryName;

  /// Release asset file name, for example `liblitert-lm-linux-x64.so`.
  final String artifactName;

  /// File name the library is bundled under, for example `liblitert-lm.so`.
  /// LiteRT-LM looks up some companion libraries by this name.
  final String fileName;
}

/// A target with prebuilt libraries in the GitHub releases of litert_dart.
final class LiteRtTarget {
  /// Creates a [LiteRtTarget].
  const LiteRtTarget({
    required this.key,
    required this.os,
    required this.architecture,
  });

  /// Target identifier used in release asset names and cache paths, for
  /// example `linux-x64`.
  final String key;

  /// Target operating system.
  final OS os;

  /// Target CPU architecture.
  final Architecture architecture;

  /// The libraries to bundle for this target. Every library LiteRT-LM needs
  /// at run time has to be listed here so that it ends up next to the main
  /// library.
  List<NativeLibrary> get libraries => <NativeLibrary>[
    _library(litertLmAssetName, litertLmLibraryName),
    _library(streamProxyAssetName, streamProxyLibraryName),
  ];

  /// The library backing the code asset [assetName].
  NativeLibrary library(String assetName) =>
      libraries.firstWhere((l) => l.assetName == assetName);

  NativeLibrary _library(String assetName, String libraryName) {
    final fileName = os.dylibFileName(libraryName);
    final dot = fileName.lastIndexOf('.');
    return NativeLibrary(
      assetName: assetName,
      libraryName: libraryName,
      artifactName:
          '${fileName.substring(0, dot)}-$key${fileName.substring(dot)}',
      fileName: fileName,
    );
  }

  /// Resolves [code] to a supported [LiteRtTarget], or returns `null`.
  static LiteRtTarget? tryFromCodeConfig(CodeConfig code) {
    for (final target in supportedTargets) {
      if (target.os == code.targetOS &&
          target.architecture == code.targetArchitecture) {
        return target;
      }
    }
    return null;
  }

  /// Resolves [code] to a supported [LiteRtTarget], throwing an
  /// [UnsupportedError] that lists the alternatives otherwise.
  static LiteRtTarget fromCodeConfig(CodeConfig code) {
    final target = tryFromCodeConfig(code);
    if (target != null) {
      return target;
    }
    final supportedKeys = supportedTargets.map((t) => t.key).join(', ');
    throw UnsupportedError(
      'litert_dart has no prebuilt LiteRT-LM libraries for '
      '${code.targetOS}-${code.targetArchitecture}. Prebuilt targets: '
      '$supportedKeys. To use LiteRT-LM libraries you built yourself, set '
      'hooks.user_defines.litert_dart.buildMode to local or system (see '
      '"Native libraries" in the README).',
    );
  }
}

/// The targets the release workflow builds (see
/// .github/workflows/native-build.yml).
const List<LiteRtTarget> supportedTargets = <LiteRtTarget>[
  LiteRtTarget(key: 'linux-x64', os: OS.linux, architecture: Architecture.x64),
  LiteRtTarget(
    key: 'linux-arm64',
    os: OS.linux,
    architecture: Architecture.arm64,
  ),
  LiteRtTarget(
    key: 'macos-arm64',
    os: OS.macOS,
    architecture: Architecture.arm64,
  ),
  LiteRtTarget(
    key: 'windows-x64',
    os: OS.windows,
    architecture: Architecture.x64,
  ),
  LiteRtTarget(
    key: 'android-arm64',
    os: OS.android,
    architecture: Architecture.arm64,
  ),
  LiteRtTarget(
    key: 'android-x64',
    os: OS.android,
    architecture: Architecture.x64,
  ),
];

/// Sorted names of all release assets the hook can download.
final List<String> allReleaseArtifacts = List<String>.unmodifiable(
  <String>[
    for (final target in supportedTargets)
      for (final library in target.libraries) library.artifactName,
  ]..sort(),
);
