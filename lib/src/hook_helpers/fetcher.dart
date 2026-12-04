import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'build_options.dart';
import 'hashes.dart';

/// Exception thrown when downloading or verifying a prebuilt LiteRT-LM artifact
/// fails.
class LiteRtFetchException implements Exception {
  /// Creates a [LiteRtFetchException].
  const LiteRtFetchException(
    this.message, {
    this.uri,
    this.statusCode,
    this.cause,
  });

  /// Human-readable error description.
  final String message;

  /// Artifact download URI associated with the failure, if applicable.
  final Uri? uri;

  /// HTTP response status code, if an HTTP error response was received.
  final int? statusCode;

  /// Underlying error cause, if any.
  final Object? cause;

  @override
  String toString() {
    final buffer = StringBuffer('LiteRtFetchException: $message');
    if (uri != null) {
      buffer.write(' (uri: $uri)');
    }
    if (statusCode != null) {
      buffer.write(' (statusCode: $statusCode)');
    }
    if (cause != null) {
      buffer.write(' (cause: $cause)');
    }
    return buffer.toString();
  }
}

/// Downloads and SHA-256-verifies prebuilt LiteRT-LM shared libraries with atomic
/// caching and transient-error retry.
class LiteRtFetcher {
  /// Creates a [LiteRtFetcher].
  LiteRtFetcher({
    String releaseBaseUrl = defaultReleaseBaseUrl,
    String releaseVersion = version,
    this.maxAttempts = 3,
    this.initialRetryDelay = const Duration(milliseconds: 500),
    // The LiteRT-LM library is tens of MB, so give slow links some time.
    this.requestTimeout = const Duration(minutes: 10),
    this.connectionTimeout = const Duration(seconds: 15),
    this.httpClientFactory,
  }) : releaseBaseUrl = releaseBaseUrl.replaceAll(RegExp(r'/+$'), ''),
       releaseVersion = LiteRtBuildOptions.validateReleaseVersion(
         releaseVersion,
       ) {
    if (maxAttempts < 1) {
      throw ArgumentError.value(
        maxAttempts,
        'maxAttempts',
        'Must be at least 1.',
      );
    }
  }

  static int _tempSeq = 0;
  static final RegExp _sha256Pattern = RegExp(r'^[0-9a-fA-F]{64}$');

  /// Base URL for release downloads (without trailing slash).
  final String releaseBaseUrl;

  /// Release tag (for example `v0.1.0`).
  final String releaseVersion;

  /// Maximum attempts for transient transport/server errors (minimum 1).
  final int maxAttempts;

  /// Base backoff duration before the first retry.
  final Duration initialRetryDelay;

  /// Timeout applied to individual HTTP requests and response downloads.
  final Duration requestTimeout;

  /// TCP connection timeout applied to [HttpClient].
  final Duration connectionTimeout;

  /// Creates the [HttpClient] used for downloads (for tests).
  final HttpClient Function()? httpClientFactory;

  /// Computes the release download [Uri] for [artifactName].
  Uri artifactUri(String artifactName) =>
      Uri.parse('$releaseBaseUrl/$releaseVersion/$artifactName');

  /// Returns a verified cached file [Uri] for [artifactName], downloading and
  /// verifying its SHA-256 digest if absent or corrupted on disk.
  Future<Uri> fetchVerified({
    required Directory cacheDirectory,
    required String canonicalFileName,
    required String artifactName,
    required String expectedSha256,
  }) async {
    if (!_sha256Pattern.hasMatch(expectedSha256)) {
      throw ArgumentError.value(
        expectedSha256,
        'expectedSha256',
        'Expected a 64-character hexadecimal SHA-256 digest.',
      );
    }
    final normalizedExpected = expectedSha256.toLowerCase();
    final cachedFile = File(p.join(cacheDirectory.path, canonicalFileName));

    try {
      if (await cachedFile.exists()) {
        final cachedBytes = await cachedFile.readAsBytes();
        final cachedDigest = sha256.convert(cachedBytes).toString();
        if (cachedDigest == normalizedExpected) {
          return cachedFile.uri;
        }
        // Delete corrupted cached binary immediately so a failed re-fetch never
        // leaves a poisoned artifact on disk.
        await cachedFile.delete();
      }
    } on PathNotFoundException {
      // Another concurrent process removed or replaced the file; treat as miss.
    }

    final uri = artifactUri(artifactName);
    final bytes = await _downloadWithRetry(uri);
    final actualDigest = sha256.convert(bytes).toString();
    if (actualDigest != normalizedExpected) {
      throw LiteRtFetchException(
        'SHA-256 checksum mismatch for $artifactName: '
        'expected $normalizedExpected, got $actualDigest.',
        uri: uri,
      );
    }

    await cachedFile.parent.create(recursive: true);
    final tempFile = File(
      p.join(
        cachedFile.parent.path,
        '$canonicalFileName.tmp.$pid.'
        '${DateTime.now().microsecondsSinceEpoch}.${_tempSeq++}',
      ),
    );
    try {
      await tempFile.writeAsBytes(bytes, flush: true);
      await tempFile.rename(cachedFile.path);
    } catch (_) {
      if (await tempFile.exists()) {
        try {
          await tempFile.delete();
        } catch (_) {}
      }
      rethrow;
    }

    return cachedFile.uri;
  }

  Future<Uint8List> _downloadWithRetry(Uri uri) async {
    final client = httpClientFactory?.call() ?? HttpClient();
    client.connectionTimeout = connectionTimeout;

    try {
      for (var attempt = 1; attempt <= maxAttempts; attempt++) {
        try {
          final request = await client.getUrl(uri).timeout(requestTimeout);
          request.followRedirects = true;
          request.maxRedirects = 5;
          final response = await request.close().timeout(requestTimeout);

          if (response.statusCode == HttpStatus.ok) {
            return await _readResponseBytes(response).timeout(requestTimeout);
          }

          final statusCode = response.statusCode;
          try {
            await response.drain<void>().timeout(requestTimeout);
          } catch (_) {
            // Do not hang if an error response body stalls; handle status below.
          }

          if (_isTransientStatusCode(statusCode) && attempt < maxAttempts) {
            await Future<void>.delayed(
              initialRetryDelay * (1 << (attempt - 1)),
            );
            continue;
          }

          throw LiteRtFetchException(
            'Failed to download litert_dart release artifact: HTTP $statusCode.',
            uri: uri,
            statusCode: statusCode,
          );
        } on LiteRtFetchException {
          rethrow;
        } on SocketException catch (e) {
          if (attempt < maxAttempts) {
            await Future<void>.delayed(
              initialRetryDelay * (1 << (attempt - 1)),
            );
            continue;
          }
          throw LiteRtFetchException(
            'Network error downloading litert_dart artifact after $attempt '
            'attempt(s).',
            uri: uri,
            cause: e,
          );
        } on HttpException catch (e) {
          if (attempt < maxAttempts) {
            await Future<void>.delayed(
              initialRetryDelay * (1 << (attempt - 1)),
            );
            continue;
          }
          throw LiteRtFetchException(
            'HTTP error downloading litert_dart artifact after $attempt attempt(s).',
            uri: uri,
            cause: e,
          );
        } on TimeoutException catch (e) {
          if (attempt < maxAttempts) {
            await Future<void>.delayed(
              initialRetryDelay * (1 << (attempt - 1)),
            );
            continue;
          }
          throw LiteRtFetchException(
            'Timed out downloading litert_dart artifact after $attempt attempt(s).',
            uri: uri,
            cause: e,
          );
        } on HandshakeException catch (e) {
          if (attempt < maxAttempts) {
            await Future<void>.delayed(
              initialRetryDelay * (1 << (attempt - 1)),
            );
            continue;
          }
          throw LiteRtFetchException(
            'TLS handshake error downloading litert_dart artifact after $attempt '
            'attempt(s).',
            uri: uri,
            cause: e,
          );
        }
      }

      throw StateError('Unreachable retry loop termination for $uri.');
    } finally {
      client.close(force: true);
    }
  }

  static Future<Uint8List> _readResponseBytes(
    HttpClientResponse response,
  ) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  static bool _isTransientStatusCode(int statusCode) =>
      statusCode >= 500 ||
      statusCode == HttpStatus.tooManyRequests ||
      statusCode == HttpStatus.requestTimeout;
}
