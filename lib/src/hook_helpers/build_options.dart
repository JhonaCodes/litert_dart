import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:path/path.dart' as p;

import 'target.dart';

/// Default GitHub Releases base URL for the prebuilt libraries.
const String defaultReleaseBaseUrl =
    'https://github.com/JhonaCodes/litert_dart/releases/download';

/// How the build hook provides the native libraries, configured under
/// `hooks.user_defines.litert_dart.buildMode`.
enum LiteRtBuildMode {
  /// Download the prebuilt libraries from the pinned GitHub release and
  /// verify their SHA-256 digests (the default).
  fetch,

  /// Let the system loader find LiteRT-LM by name or path
  /// (`DynamicLoadingSystem`).
  system,

  /// Bundle libraries from a local directory or local files
  /// (`DynamicLoadingBundled`).
  local,
}

/// Validated options from `hooks.user_defines.litert_dart`.
final class LiteRtBuildOptions {
  /// Creates a [LiteRtBuildOptions].
  const LiteRtBuildOptions({
    required this.buildMode,
    this.litertLmLibrary,
    this.streamProxyLibrary,
    this.localPath,
    this.localLitertLmPath,
    this.localStreamProxyPath,
    this.releaseBaseUrl = defaultReleaseBaseUrl,
  });

  /// Parses and validates [defines].
  factory LiteRtBuildOptions.fromDefines(HookInputUserDefines defines) {
    return LiteRtBuildOptions(
      buildMode: _parseBuildMode(defines['buildMode']),
      litertLmLibrary: _parseOptionalLibrary(defines, 'litertLmLibrary'),
      streamProxyLibrary: _parseOptionalLibrary(defines, 'streamProxyLibrary'),
      localPath: _parseOptionalPath(defines, 'localPath'),
      localLitertLmPath: _parseOptionalPath(defines, 'localLitertLmPath'),
      localStreamProxyPath: _parseOptionalPath(defines, 'localStreamProxyPath'),
      releaseBaseUrl: _parseReleaseBaseUrl(defines['releaseBaseUrl']),
    );
  }

  /// The active mode (defaults to [LiteRtBuildMode.fetch]).
  final LiteRtBuildMode buildMode;

  /// `system` mode: name or path of the LiteRT-LM library, passed to the
  /// system loader as is.
  final String? litertLmLibrary;

  /// `system` mode: name or path of the stream proxy library. When unset, the
  /// stream proxy is downloaded like in `fetch` mode.
  final String? streamProxyLibrary;

  /// `local` mode: directory with the libraries, under their bundled names
  /// (`liblitert-lm.so`) or their release asset names
  /// (`liblitert-lm-linux-x64.so`).
  final Uri? localPath;

  /// `local` mode: the LiteRT-LM library file, overriding [localPath].
  final Uri? localLitertLmPath;

  /// `local` mode: the stream proxy library file, overriding [localPath].
  final Uri? localStreamProxyPath;

  /// Base URL for `fetch` downloads, without trailing slash.
  final String releaseBaseUrl;

  /// `system` mode: the URI handed to `DynamicLoadingSystem` for LiteRT-LM.
  Uri resolveSystemLitertLm(OS targetOS) {
    final library = litertLmLibrary;
    if (library != null) {
      return _libraryStringToUri(library);
    }
    return Uri.file(targetOS.dylibFileName(litertLmLibraryName));
  }

  /// `local` mode: the local file for the library [libraryName], or `null` if
  /// it is the stream proxy and there is none (then the hook downloads it).
  File? resolveLocalLibrary(CodeConfig codeConfig, String libraryName) {
    final isLitertLm = libraryName == litertLmLibraryName;
    final explicit = isLitertLm ? localLitertLmPath : localStreamProxyPath;
    if (explicit != null) {
      final file = File.fromUri(explicit);
      if (!file.existsSync()) {
        throw FileSystemException(
          'Local $libraryName library does not exist.',
          file.path,
        );
      }
      return file;
    }

    final dir = localPath;
    if (dir == null) {
      if (isLitertLm) {
        throw ArgumentError(
          'buildMode local needs localPath or localLitertLmPath in '
          'hooks.user_defines.litert_dart.',
        );
      }
      return null;
    }
    final dirPath = dir.toFilePath();
    if (!Directory(dirPath).existsSync()) {
      throw FileSystemException(
        'Local library directory does not exist.',
        dirPath,
      );
    }

    final fileName = codeConfig.targetOS.dylibFileName(libraryName);
    final candidates = <String>[
      fileName,
      if (LiteRtTarget.tryFromCodeConfig(codeConfig) case final target?)
        for (final l in target.libraries)
          if (l.libraryName == libraryName) l.artifactName,
    ];
    for (final name in candidates) {
      final file = File(p.join(dirPath, name));
      if (file.existsSync()) {
        return file;
      }
    }
    if (!isLitertLm) {
      return null;
    }
    throw FileSystemException(
      'Local LiteRT-LM library not found in directory (looked for '
      '${candidates.join(' or ')}).',
      dirPath,
    );
  }

  static LiteRtBuildMode _parseBuildMode(Object? raw) {
    if (raw == null) {
      return LiteRtBuildMode.fetch;
    }
    return switch (raw) {
      'fetch' => LiteRtBuildMode.fetch,
      'system' => LiteRtBuildMode.system,
      'local' => LiteRtBuildMode.local,
      _ => throw ArgumentError.value(
        raw,
        'buildMode',
        'Expected one of: fetch, system, local.',
      ),
    };
  }

  static String? _parseOptionalLibrary(
    HookInputUserDefines defines,
    String key,
  ) {
    final raw = defines[key];
    if (raw == null) {
      return null;
    }
    if (raw is! String || raw.trim().isEmpty) {
      throw ArgumentError.value(raw, key, 'Expected a non-empty string.');
    }
    final trimmed = raw.trim();
    if (trimmed.contains('://')) {
      final parsed = Uri.tryParse(trimmed);
      if (parsed == null || parsed.scheme != 'file') {
        throw ArgumentError.value(
          raw,
          key,
          'Expected a library name, a path, or a file:// URI.',
        );
      }
    }
    if (trimmed.endsWith('/') || trimmed.endsWith(r'\')) {
      throw ArgumentError.value(
        raw,
        key,
        'Expected a library name or file path, not a directory.',
      );
    }
    return trimmed;
  }

  static Uri? _parseOptionalPath(HookInputUserDefines defines, String key) {
    final raw = defines[key];
    if (raw == null) {
      return null;
    }
    if (raw is! String || raw.trim().isEmpty) {
      throw ArgumentError.value(raw, key, 'Expected a non-empty path string.');
    }
    // Relative paths are relative to the pubspec.yaml that sets them.
    final resolved = defines.path(key);
    if (resolved == null) {
      throw ArgumentError.value(raw, key, 'Could not resolve local path.');
    }
    return resolved;
  }

  static String _parseReleaseBaseUrl(Object? raw) {
    if (raw == null) {
      return defaultReleaseBaseUrl;
    }
    final parsed = raw is String ? Uri.tryParse(raw.trim()) : null;
    if (parsed == null ||
        (parsed.scheme != 'http' && parsed.scheme != 'https') ||
        parsed.host.isEmpty ||
        parsed.hasQuery ||
        parsed.hasFragment) {
      throw ArgumentError.value(
        raw,
        'releaseBaseUrl',
        'Expected an http or https URL without query or fragment.',
      );
    }
    return (raw as String).trim().replaceAll(RegExp(r'/+$'), '');
  }

  static final RegExp _releaseTagPattern = RegExp(
    r'^[A-Za-z0-9][A-Za-z0-9._+-]*$',
  );

  /// Validates and trims a release tag.
  static String validateReleaseVersion(String rawVersion) {
    final trimmed = rawVersion.trim();
    if (trimmed.isEmpty ||
        trimmed.contains('..') ||
        !_releaseTagPattern.hasMatch(trimmed)) {
      throw ArgumentError.value(
        rawVersion,
        'version',
        'Expected a release tag using [A-Za-z0-9._+-] without "..".',
      );
    }
    return trimmed;
  }

  static Uri _libraryStringToUri(String value) {
    if (value.contains('://')) {
      return Uri.parse(value);
    }
    return Uri.file(value);
  }
}
