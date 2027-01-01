import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:litert_dart/src/hook_helpers/build_options.dart';
import 'package:litert_dart/src/hook_helpers/fetcher.dart';
import 'package:litert_dart/src/hook_helpers/hashes.dart';
import 'package:litert_dart/src/hook_helpers/target.dart';
import 'package:path/path.dart' as p;

/// Adds the LiteRT-LM library and the stream proxy library as code assets.
///
/// Configured under `hooks.user_defines.litert_dart` in the app's
/// pubspec.yaml; see "Native libraries" in the README.
Future<void> main(List<String> args) => runBuild(args);

/// Runs the hook. The optional overrides let tests point `fetch` at a local
/// server without touching the pinned hashes.
Future<void> runBuild(
  List<String> args, {
  Map<String, String>? fileHashesOverride,
  String? versionOverride,
  Duration? retryDelayOverride,
  int? maxAttemptsOverride,
}) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) {
      return;
    }
    final codeConfig = input.config.code;
    if (codeConfig.linkModePreference == LinkModePreference.static) {
      throw UnsupportedError(
        'litert_dart provides dynamic libraries only; '
        'LinkModePreference.static is not supported.',
      );
    }

    final options = LiteRtBuildOptions.fromDefines(input.userDefines);
    final outDir = Directory.fromUri(input.outputDirectory);

    void addBundled(String assetName, Uri file) {
      output.assets.code.add(
        CodeAsset(
          package: input.packageName,
          name: assetName,
          linkMode: DynamicLoadingBundled(),
          file: file,
        ),
      );
    }

    // Downloads (or reuses from the shared cache) the release asset of the
    // given library for the current target.
    Future<Uri> fetch(String assetName) async {
      final target = LiteRtTarget.fromCodeConfig(codeConfig);
      final library = target.library(assetName);
      final activeVersion = LiteRtBuildOptions.validateReleaseVersion(
        versionOverride ?? version,
      );
      final hash = (fileHashesOverride ?? fileHashes)[library.artifactName];
      if (hash == null) {
        throw StateError(
          'This version of litert_dart pins no prebuilt library '
          '${library.artifactName} (release "$activeVersion"). Run '
          'tool/regenerate_hashes.dart (see RELEASING.md), or use '
          'buildMode local or system.',
        );
      }
      final cacheDir = Directory.fromUri(
        input.outputDirectoryShared.resolve(
          'litert_dart-$activeVersion/${target.key}/',
        ),
      );
      final fetcher = LiteRtFetcher(
        releaseBaseUrl: options.releaseBaseUrl,
        releaseVersion: activeVersion,
        initialRetryDelay:
            retryDelayOverride ?? const Duration(milliseconds: 500),
        maxAttempts: maxAttemptsOverride ?? 3,
      );
      return fetcher.fetchVerified(
        cacheDirectory: cacheDir,
        canonicalFileName: library.fileName,
        artifactName: library.artifactName,
        expectedSha256: hash,
      );
    }

    switch (options.buildMode) {
      case LiteRtBuildMode.fetch:
        addBundled(litertLmAssetName, await fetch(litertLmAssetName));
        addBundled(streamProxyAssetName, await fetch(streamProxyAssetName));

      case LiteRtBuildMode.system:
        output.assets.code.add(
          CodeAsset(
            package: input.packageName,
            name: litertLmAssetName,
            linkMode: DynamicLoadingSystem(
              options.resolveSystemLitertLm(codeConfig.targetOS),
            ),
          ),
        );
        final proxy = options.streamProxyLibrary;
        if (proxy != null) {
          output.assets.code.add(
            CodeAsset(
              package: input.packageName,
              name: streamProxyAssetName,
              linkMode: DynamicLoadingSystem(
                proxy.contains('://') ? Uri.parse(proxy) : Uri.file(proxy),
              ),
            ),
          );
        } else {
          addBundled(streamProxyAssetName, await fetch(streamProxyAssetName));
        }

      case LiteRtBuildMode.local:
        await outDir.create(recursive: true);
        for (final (assetName, libraryName) in const [
          (litertLmAssetName, litertLmLibraryName),
          (streamProxyAssetName, streamProxyLibraryName),
        ]) {
          final source = options.resolveLocalLibrary(codeConfig, libraryName);
          if (source == null) {
            // No local stream proxy: use the prebuilt one.
            addBundled(assetName, await fetch(assetName));
            continue;
          }
          // Bundle under the canonical name, which LiteRT-LM and the loader
          // expect, even if the local file uses the release asset name.
          final dest = File(
            p.join(outDir.path, codeConfig.targetOS.dylibFileName(libraryName)),
          );
          await _copyIfDifferent(source, dest);
          addBundled(assetName, dest.uri);
          output.dependencies.add(source.uri);
        }
    }

    output.dependencies.add(input.packageRoot.resolve('pubspec.yaml'));
  });
}

Future<void> _copyIfDifferent(File source, File destination) async {
  final resolvedSource = await source.resolveSymbolicLinks();
  if (await destination.exists()) {
    final resolvedDest = await destination.resolveSymbolicLinks();
    if (resolvedSource == resolvedDest) {
      return;
    }
  }
  final tempDest = File(
    '${destination.path}.tmp.$pid.${DateTime.now().microsecondsSinceEpoch}',
  );
  var renamed = false;
  try {
    await File(resolvedSource).copy(tempDest.path);
    await tempDest.rename(destination.path);
    renamed = true;
  } finally {
    if (!renamed && await tempDest.exists()) {
      try {
        await tempDest.delete();
      } catch (_) {}
    }
  }
}
