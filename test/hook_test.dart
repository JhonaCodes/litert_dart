import 'dart:convert';
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:crypto/crypto.dart';
import 'package:hooks/hooks.dart';
import 'package:litert_dart/src/hook_helpers/build_options.dart';
import 'package:litert_dart/src/hook_helpers/fetcher.dart';
import 'package:litert_dart/src/hook_helpers/hashes.dart';
import 'package:litert_dart/src/hook_helpers/target.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../hook/build.dart' as build_hook;

PackageUserDefines _userDefines(Map<String, Object?> defines, {Uri? basePath}) {
  return PackageUserDefines(
    workspacePubspec: PackageUserDefinesSource(
      defines: defines,
      basePath: basePath ?? Directory.current.uri,
    ),
  );
}

CodeAsset _asset(BuildOutput output, String name) =>
    output.assets.code.singleWhere((a) => a.id == 'package:litert_dart/$name');

/// Serves fake release assets under `/<version>/<asset>` and records the
/// requested paths.
class _FakeRelease {
  _FakeRelease._(this._server, this.version, this.payloads);

  static Future<_FakeRelease> start({String version = 'native-test'}) async {
    final payloads = <String, List<int>>{
      for (final artifact in allReleaseArtifacts)
        artifact: utf8.encode('fake library $artifact'),
    };
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final release = _FakeRelease._(server, version, payloads);
    server.listen(release._handle);
    addTearDown(() => server.close(force: true));
    return release;
  }

  final HttpServer _server;
  final String version;
  final Map<String, List<int>> payloads;
  final List<String> requests = [];

  /// Status codes to answer with before serving a path normally.
  final Map<String, List<int>> failures = {};

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  Map<String, String> get digests => {
    for (final e in payloads.entries) e.key: sha256.convert(e.value).toString(),
  };

  Future<void> _handle(HttpRequest request) async {
    final path = request.uri.path;
    requests.add(path);
    final pending = failures[path];
    if (pending != null && pending.isNotEmpty) {
      request.response.statusCode = pending.removeAt(0);
      await request.response.close();
      return;
    }
    final prefix = '/$version/';
    final body = path.startsWith(prefix)
        ? payloads[path.substring(prefix.length)]
        : null;
    if (body == null) {
      request.response.statusCode = HttpStatus.notFound;
    } else {
      request.response.add(body);
    }
    await request.response.close();
  }

  /// The hook's main with this release pinned instead of hashes.dart.
  Future<void> Function(List<String>) hook({Map<String, String>? hashes}) =>
      (args) => build_hook.runBuild(
        args,
        fileHashesOverride: hashes ?? digests,
        versionOverride: version,
        retryDelayOverride: const Duration(milliseconds: 1),
      );
}

void main() {
  group('targets and pinned hashes', () {
    test('six targets with two libraries each', () {
      expect(supportedTargets.map((t) => t.key), [
        'linux-x64',
        'linux-arm64',
        'macos-arm64',
        'windows-x64',
        'android-arm64',
        'android-x64',
      ]);
      expect(allReleaseArtifacts, hasLength(12));
      expect(allReleaseArtifacts, List<String>.of(allReleaseArtifacts)..sort());
      expect(allReleaseArtifacts, containsAll(['liblitert-lm-linux-x64.so']));
    });

    test('release asset and bundled file names', () {
      final names = {
        for (final t in supportedTargets)
          t.key: [
            for (final l in t.libraries)
              '${l.assetName}:${l.artifactName}:${l.fileName}',
          ],
      };
      expect(names['linux-arm64'], [
        'litert_lm:liblitert-lm-linux-arm64.so:liblitert-lm.so',
        'stream_proxy:liblitert_dart_stream_proxy-linux-arm64.so:'
            'liblitert_dart_stream_proxy.so',
      ]);
      expect(names['macos-arm64'], [
        'litert_lm:liblitert-lm-macos-arm64.dylib:liblitert-lm.dylib',
        'stream_proxy:liblitert_dart_stream_proxy-macos-arm64.dylib:'
            'liblitert_dart_stream_proxy.dylib',
      ]);
      expect(names['windows-x64'], [
        'litert_lm:litert-lm-windows-x64.dll:litert-lm.dll',
        'stream_proxy:litert_dart_stream_proxy-windows-x64.dll:'
            'litert_dart_stream_proxy.dll',
      ]);
    });

    test('hashes.dart pins all assets of one release, or nothing yet', () {
      if (version == 'unreleased') {
        expect(fileHashes, isEmpty);
        return;
      }
      expect(LiteRtBuildOptions.validateReleaseVersion(version), version);
      expect(fileHashes.keys.toList(), allReleaseArtifacts);
      for (final digest in fileHashes.values) {
        expect(digest, matches(RegExp(r'^[0-9a-f]{64}$')));
      }
    });

    test('release URLs', () {
      final fetcher = LiteRtFetcher(releaseVersion: 'native-x');
      expect(
        fetcher.artifactUri('liblitert-lm-linux-x64.so').toString(),
        'https://github.com/JhonaCodes/litert_dart/releases/download/'
        'native-x/liblitert-lm-linux-x64.so',
      );
    });
  });

  group('hook guards and options', () {
    test('adds nothing when code assets are not built', () async {
      await testBuildHook(
        mainMethod: build_hook.main,
        extensions: const <ProtocolExtension>[],
        check: (_, output) => expect(output.assets.code, isEmpty),
      );
    });

    test('rejects static linking', () async {
      await expectLater(
        testCodeBuildHook(
          mainMethod: build_hook.main,
          targetOS: OS.linux,
          targetArchitecture: Architecture.x64,
          linkModePreference: LinkModePreference.static,
          userDefines: _userDefines({'buildMode': 'system'}),
          check: (_, _) {},
        ),
        throwsA(isA<UnsupportedError>()),
      );
    });

    test('rejects unknown build modes and bad URLs', () async {
      for (final defines in <Map<String, Object?>>[
        {'buildMode': 'download'},
        {'buildMode': 3},
        {'releaseBaseUrl': 'ftp://example.com'},
        {'releaseBaseUrl': 'https://example.com/x?y=1'},
        {'buildMode': 'system', 'litertLmLibrary': ''},
        {'buildMode': 'system', 'litertLmLibrary': '/usr/lib/'},
        {'buildMode': 'system', 'litertLmLibrary': 'http://x/lib.so'},
      ]) {
        await expectLater(
          testCodeBuildHook(
            mainMethod: build_hook.main,
            targetOS: OS.linux,
            targetArchitecture: Architecture.x64,
            userDefines: _userDefines(defines),
            check: (_, _) {},
          ),
          throwsA(isA<ArgumentError>()),
          reason: '$defines',
        );
      }
    });

    test('fetch fails closed on targets without prebuilt libraries', () async {
      final release = await _FakeRelease.start();
      for (final (os, arch) in [
        (OS.linux, Architecture.arm),
        (OS.linux, Architecture.riscv64),
        (OS.macOS, Architecture.x64),
        (OS.windows, Architecture.arm64),
        (OS.android, Architecture.arm),
        (OS.iOS, Architecture.arm64),
      ]) {
        await expectLater(
          testCodeBuildHook(
            mainMethod: release.hook(),
            targetOS: os,
            targetArchitecture: arch,
            userDefines: _userDefines({'releaseBaseUrl': release.baseUrl}),
            check: (_, _) {},
          ),
          throwsA(
            isA<UnsupportedError>().having(
              (e) => e.message,
              'message',
              allOf(contains('$os-$arch'), contains('buildMode')),
            ),
          ),
        );
      }
      expect(release.requests, isEmpty);
    });

    test('fetch explains when no release is pinned', () async {
      await expectLater(
        testCodeBuildHook(
          mainMethod: (args) =>
              build_hook.runBuild(args, fileHashesOverride: const {}),
          targetOS: OS.linux,
          targetArchitecture: Architecture.x64,
          check: (_, _) {},
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('pins no prebuilt library liblitert-lm-linux-x64.so'),
          ),
        ),
      );
    });
  });

  group('buildMode fetch', () {
    test('downloads and verifies both libraries for every target', () async {
      final release = await _FakeRelease.start();
      for (final target in supportedTargets) {
        release.requests.clear();
        await testCodeBuildHook(
          mainMethod: release.hook(),
          targetOS: target.os,
          targetArchitecture: target.architecture,
          // No buildMode: fetch is the default.
          userDefines: _userDefines({'releaseBaseUrl': release.baseUrl}),
          check: (input, output) {
            expect(release.requests, [
              for (final l in target.libraries)
                '/${release.version}/${l.artifactName}',
            ]);
            expect(output.assets.code, hasLength(2));
            for (final library in target.libraries) {
              final asset = _asset(output, library.assetName);
              expect(asset.linkMode, DynamicLoadingBundled());
              final file = File.fromUri(asset.file!);
              expect(p.basename(file.path), library.fileName);
              expect(
                file.readAsBytesSync(),
                release.payloads[library.artifactName],
              );
              expect(
                p.canonicalize(file.parent.path),
                p.canonicalize(
                  input.outputDirectoryShared
                      .resolve('litert_dart-${release.version}/${target.key}/')
                      .toFilePath(),
                ),
              );
            }
          },
        );
      }
    });

    test('rejects a library with the wrong SHA-256', () async {
      final release = await _FakeRelease.start();
      final hashes = release.digests..['liblitert-lm-linux-x64.so'] = '0' * 64;
      await expectLater(
        testCodeBuildHook(
          mainMethod: release.hook(hashes: hashes),
          targetOS: OS.linux,
          targetArchitecture: Architecture.x64,
          userDefines: _userDefines({'releaseBaseUrl': release.baseUrl}),
          check: (_, _) {},
        ),
        throwsA(
          isA<LiteRtFetchException>().having(
            (e) => e.message,
            'message',
            contains('SHA-256 checksum mismatch'),
          ),
        ),
      );
    });

    test('retries transient errors but not 404', () async {
      final release = await _FakeRelease.start();
      final path = '/${release.version}/liblitert-lm-linux-x64.so';
      release.failures[path] = [503, 429];
      await testCodeBuildHook(
        mainMethod: release.hook(),
        targetOS: OS.linux,
        targetArchitecture: Architecture.x64,
        userDefines: _userDefines({'releaseBaseUrl': release.baseUrl}),
        check: (_, output) => expect(output.assets.code, hasLength(2)),
      );
      expect(release.requests.where((r) => r == path), hasLength(3));

      release.requests.clear();
      final missing = Map.of(release.digests)
        ..['liblitert-lm-linux-arm64.so'] = '1' * 64;
      release.payloads.remove('liblitert-lm-linux-arm64.so');
      await expectLater(
        testCodeBuildHook(
          mainMethod: release.hook(hashes: missing),
          targetOS: OS.linux,
          targetArchitecture: Architecture.arm64,
          userDefines: _userDefines({'releaseBaseUrl': release.baseUrl}),
          check: (_, _) {},
        ),
        throwsA(
          isA<LiteRtFetchException>().having((e) => e.statusCode, 'code', 404),
        ),
      );
      expect(release.requests, hasLength(1));
    });

    test('reuses the verified cache and replaces a corrupted one', () async {
      final release = await _FakeRelease.start();
      final cache = await Directory.systemTemp.createTemp('litert_cache_');
      addTearDown(() => cache.delete(recursive: true));
      final fetcher = LiteRtFetcher(
        releaseBaseUrl: release.baseUrl,
        releaseVersion: release.version,
      );
      const artifact = 'liblitert-lm-linux-x64.so';
      Future<Uri> fetch() => fetcher.fetchVerified(
        cacheDirectory: cache,
        canonicalFileName: 'liblitert-lm.so',
        artifactName: artifact,
        expectedSha256: release.digests[artifact]!,
      );

      final first = await fetch();
      final second = await fetch();
      expect(second, first);
      expect(release.requests, hasLength(1));

      File.fromUri(first).writeAsStringSync('corrupted');
      await fetch();
      expect(release.requests, hasLength(2));
      expect(File.fromUri(first).readAsBytesSync(), release.payloads[artifact]);
    });
  });

  group('buildMode system', () {
    test('uses the default library names, fetching the proxy', () async {
      final release = await _FakeRelease.start();
      for (final (os, arch, name) in [
        (OS.linux, Architecture.x64, 'liblitert-lm.so'),
        (OS.macOS, Architecture.arm64, 'liblitert-lm.dylib'),
        (OS.windows, Architecture.x64, 'litert-lm.dll'),
        (OS.android, Architecture.arm64, 'liblitert-lm.so'),
      ]) {
        await testCodeBuildHook(
          mainMethod: release.hook(),
          targetOS: os,
          targetArchitecture: arch,
          userDefines: _userDefines({
            'buildMode': 'system',
            'releaseBaseUrl': release.baseUrl,
          }),
          check: (_, output) {
            expect(
              _asset(output, litertLmAssetName).linkMode,
              DynamicLoadingSystem(Uri.file(name)),
            );
            expect(
              _asset(output, streamProxyAssetName).linkMode,
              DynamicLoadingBundled(),
            );
          },
        );
      }
    });

    test('uses the configured libraries', () async {
      await testCodeBuildHook(
        mainMethod: build_hook.main,
        targetOS: OS.linux,
        targetArchitecture: Architecture.x64,
        userDefines: _userDefines({
          'buildMode': 'system',
          'litertLmLibrary': '/opt/litert/liblitert-lm.so',
          'streamProxyLibrary': 'liblitert_dart_stream_proxy.so',
        }),
        check: (_, output) {
          expect(
            _asset(output, litertLmAssetName).linkMode,
            DynamicLoadingSystem(Uri.file('/opt/litert/liblitert-lm.so')),
          );
          expect(
            _asset(output, streamProxyAssetName).linkMode,
            DynamicLoadingSystem(Uri.file('liblitert_dart_stream_proxy.so')),
          );
        },
      );
    });
  });

  group('buildMode local', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('litert_local_');
      addTearDown(() => dir.delete(recursive: true));
    });

    test('bundles both libraries from localPath', () async {
      File(p.join(dir.path, 'liblitert-lm.so')).writeAsStringSync('lm');
      File(p.join(dir.path, 'liblitert_dart_stream_proxy-linux-x64.so'))
          .writeAsStringSync('proxy');
      await testCodeBuildHook(
        mainMethod: build_hook.main,
        targetOS: OS.linux,
        targetArchitecture: Architecture.x64,
        userDefines: _userDefines({
          'buildMode': 'local',
          'localPath': dir.path,
        }),
        check: (input, output) {
          final lm = File.fromUri(_asset(output, litertLmAssetName).file!);
          final proxy = File.fromUri(
            _asset(output, streamProxyAssetName).file!,
          );
          expect(p.basename(lm.path), 'liblitert-lm.so');
          // Renamed from the release asset name to the bundled name.
          expect(p.basename(proxy.path), 'liblitert_dart_stream_proxy.so');
          expect(lm.readAsStringSync(), 'lm');
          expect(proxy.readAsStringSync(), 'proxy');
          expect(
            output.dependencies,
            contains(Uri.file(p.join(dir.path, 'liblitert-lm.so'))),
          );
        },
      );
    });

    test('resolves localPath relative to the pubspec', () async {
      final libs = Directory(p.join(dir.path, 'libs'))..createSync();
      File(p.join(libs.path, 'liblitert-lm.dylib')).writeAsStringSync('lm');
      File(p.join(libs.path, 'liblitert_dart_stream_proxy.dylib'))
          .writeAsStringSync('proxy');
      await testCodeBuildHook(
        mainMethod: build_hook.main,
        targetOS: OS.macOS,
        targetArchitecture: Architecture.arm64,
        userDefines: _userDefines({
          'buildMode': 'local',
          'localPath': 'libs',
        }, basePath: Uri.directory(dir.path)),
        check: (_, output) {
          expect(
            File.fromUri(_asset(output, litertLmAssetName).file!)
                .readAsStringSync(),
            'lm',
          );
        },
      );
    });

    test('takes explicit files and fetches a missing proxy', () async {
      final release = await _FakeRelease.start();
      final lm = File(p.join(dir.path, 'custom.so'))..writeAsStringSync('lm');
      await testCodeBuildHook(
        mainMethod: release.hook(),
        targetOS: OS.linux,
        targetArchitecture: Architecture.arm64,
        userDefines: _userDefines({
          'buildMode': 'local',
          'localLitertLmPath': lm.path,
          'releaseBaseUrl': release.baseUrl,
        }),
        check: (_, output) {
          expect(
            p.basename(_asset(output, litertLmAssetName).file!.path),
            'liblitert-lm.so',
          );
          expect(release.requests, [
            '/${release.version}/liblitert_dart_stream_proxy-linux-arm64.so',
          ]);
        },
      );
    });

    test('fails clearly without LiteRT-LM', () async {
      for (final defines in <Map<String, Object?>>[
        {'buildMode': 'local'},
        {'buildMode': 'local', 'localPath': dir.path},
        {'buildMode': 'local', 'localPath': p.join(dir.path, 'nope')},
        {'buildMode': 'local', 'localLitertLmPath': p.join(dir.path, 'x.so')},
      ]) {
        await expectLater(
          testCodeBuildHook(
            mainMethod: build_hook.main,
            targetOS: OS.linux,
            targetArchitecture: Architecture.x64,
            userDefines: _userDefines(defines),
            check: (_, _) {},
          ),
          throwsA(anyOf(isA<ArgumentError>(), isA<FileSystemException>())),
          reason: '$defines',
        );
      }
    });
  });

  group('tool/regenerate_hashes.dart', () {
    Future<ProcessResult> run(List<String> args) => Process.run(
      Platform.resolvedExecutable,
      ['run', 'tool/regenerate_hashes.dart', ...args],
    );

    test('pins a local directory and a release', () async {
      final release = await _FakeRelease.start(version: 'native-0.20.1-x');
      final dir = await Directory.systemTemp.createTemp('litert_hashes_');
      addTearDown(() => dir.delete(recursive: true));
      for (final e in release.payloads.entries) {
        File(p.join(dir.path, e.key)).writeAsBytesSync(e.value);
      }

      final fromDir = p.join(dir.path, 'from_dir.dart');
      var result = await run([
        '--version',
        release.version,
        '--dir',
        dir.path,
        '--output',
        fromDir,
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');

      final fromRelease = p.join(dir.path, 'from_release.dart');
      result = await run([
        '--version=${release.version}',
        '--base-url=${release.baseUrl}',
        '--output=$fromRelease',
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');

      final source = File(fromDir).readAsStringSync();
      expect(source, File(fromRelease).readAsStringSync());
      expect(source, contains("const String version = '${release.version}';"));
      for (final e in release.digests.entries) {
        expect(source, contains("  '${e.key}':\n      '${e.value}',"));
      }
    });

    test('fails on missing assets and bad arguments', () async {
      final dir = await Directory.systemTemp.createTemp('litert_hashes_');
      addTearDown(() => dir.delete(recursive: true));
      var result = await run(['--version', 'native-1', '--dir', dir.path]);
      expect(result.exitCode, 1);
      expect(result.stderr, contains('liblitert-lm-linux-x64.so'));

      result = await run(['--version', '../x']);
      expect(result.exitCode, 64);
      result = await run(['--bogus']);
      expect(result.exitCode, 64);
    });
  });
}
