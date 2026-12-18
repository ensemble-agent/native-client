import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import '../../models/device_protocol.dart';
import 'approval_policy.dart';
import 'device_executor.dart';
import 'tar_stream.dart';

const String kTransferKindHeader = 'x-ensemble-transfer-kind';
const int _kMaxErrorResponseBytes = 4 * 1024;
const int _kMaxSameOriginRedirects = 3;
final RegExp _kTransferPathPattern =
    RegExp(r'^/api/device-transfers/[A-Za-z0-9_-]+$');

class TransferUrlException implements Exception {
  const TransferUrlException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Resolves a transfer [rawUrl] against the configured Ensemble [serverOrigin].
///
/// Only paths strictly matching `/api/device-transfers/<token>` (where token
/// is base64url `[A-Za-z0-9_-]+`) are accepted. Relative paths are joined onto
/// [serverOrigin] preserving any configured base path prefix (e.g.
/// `https://host/ensemble` + `/api/device-transfers/tok` ->
/// `https://host/ensemble/api/device-transfers/tok`).
///
/// Absolute HTTP(S) URLs are accepted only when they match [serverOrigin] and
/// the same strict path shape under [serverOrigin]'s base path prefix.
/// Error messages intentionally omit [rawUrl] so transfer tokens are never logged.
Uri resolveTransferUrl(String rawUrl, Uri serverOrigin) {
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty) {
    throw const TransferUrlException('Transfer URL must be a non-empty string.');
  }
  if (trimmed.contains(r'\') || trimmed.codeUnits.any((c) => c < 0x20 || c == 0x7F)) {
    throw const TransferUrlException('Transfer URL contains invalid characters.');
  }

  final originScheme = serverOrigin.scheme.toLowerCase();
  if ((originScheme != 'http' && originScheme != 'https') ||
      serverOrigin.host.isEmpty) {
    throw const TransferUrlException(
      'Ensemble server base URL is not configured.',
    );
  }

  if (trimmed.startsWith('//')) {
    throw const TransferUrlException(
      'Protocol-relative transfer URLs are not allowed.',
    );
  }

  final parsed = Uri.tryParse(trimmed);
  if (parsed == null) {
    throw const TransferUrlException('Invalid transfer URL.');
  }
  if (parsed.userInfo.isNotEmpty) {
    throw const TransferUrlException(
      'Transfer URL must not include userinfo credentials.',
    );
  }

  final basePath = serverOrigin.path.replaceFirst(RegExp(r'/+$'), '');

  if (!parsed.hasScheme) {
    if (!trimmed.startsWith('/')) {
      throw const TransferUrlException(
        'Relative transfer URL must start with "/".',
      );
    }
    if (parsed.hasAuthority) {
      throw const TransferUrlException(
        'Relative transfer URL must not include an authority.',
      );
    }
    final rawPathOnly = trimmed.split(RegExp(r'[?#]')).first;
    if (!_kTransferPathPattern.hasMatch(rawPathOnly)) {
      throw const TransferUrlException(
        'Transfer URL path must match /api/device-transfers/<token>.',
      );
    }
    final joinedPath = '$basePath$rawPathOnly';
    return Uri(
      scheme: originScheme,
      host: serverOrigin.host,
      port: serverOrigin.hasPort ? serverOrigin.port : null,
      path: joinedPath,
      query: parsed.hasQuery ? parsed.query : null,
    );
  }

  final scheme = parsed.scheme.toLowerCase();
  if ((scheme != 'http' && scheme != 'https') || parsed.host.isEmpty) {
    throw const TransferUrlException(
      'Transfer URL must use http or https.',
    );
  }
  if (!isSameTransferOrigin(parsed, serverOrigin)) {
    throw const TransferUrlException(
      'Transfer URL must match the configured Ensemble server origin.',
    );
  }
  final schemeEnd = trimmed.indexOf('://');
  final pathStart = schemeEnd >= 0 ? trimmed.indexOf('/', schemeEnd + 3) : -1;
  final rawAbsPath = pathStart >= 0
      ? trimmed.substring(pathStart).split(RegExp(r'[?#]')).first
      : '';
  final expectedPrefix =
      RegExp('^${RegExp.escape(basePath)}/api/device-transfers/[A-Za-z0-9_-]+\$');
  if (!expectedPrefix.hasMatch(rawAbsPath)) {
    throw const TransferUrlException(
      'Transfer URL path must match /api/device-transfers/<token>.',
    );
  }
  return parsed.removeFragment();
}

bool isSameTransferOrigin(Uri a, Uri b) {
  if (a.host.isEmpty || b.host.isEmpty) return false;
  final schemeA = a.scheme.toLowerCase();
  final schemeB = b.scheme.toLowerCase();
  if (schemeA != schemeB) return false;
  if (a.host.toLowerCase() != b.host.toLowerCase()) return false;
  return _effectivePort(a) == _effectivePort(b);
}

int _effectivePort(Uri uri) {
  if (uri.hasPort) return uri.port;
  return uri.scheme.toLowerCase() == 'https' ? 443 : 80;
}

/// Device-side executor for `fs_transfer_download` and `fs_transfer_upload`.
///
/// Streams files and POSIX ustar/pax tar archives directly to/from disk with
/// atomic temp-file writes, strict path safety, overwrite checks, and enforced
/// byte limits.
class TransferExecutor implements DeviceExecutor {
  TransferExecutor({
    this._httpClientFactory,
  });

  final HttpClient Function()? _httpClientFactory;

  @override
  Set<String> get supportedTools => const <String>{
        'fs_transfer_download',
        'fs_transfer_upload',
      };

  @override
  Future<CapabilityStatus> capabilityStatus(DeviceCapability c) async {
    if (c == DeviceCapability.files) {
      return const CapabilityStatus(CapabilityState.granted);
    }
    return const CapabilityStatus(CapabilityState.unsupported);
  }

  @override
  Future<void> requestCapability(DeviceCapability c) async {}

  @override
  Future<DeviceToolResult> execute(
    DeviceToolCall call,
    ExecutionContext ctx,
  ) async {
    switch (call.tool) {
      case 'fs_transfer_download':
        return _download(call, ctx);
      case 'fs_transfer_upload':
        return _upload(call, ctx);
      default:
        return DeviceToolResult.error(
          DeviceErrorCode.notSupported,
          '${call.tool} is not supported by TransferExecutor.',
          requestId: call.requestId,
        );
    }
  }

  Future<DeviceToolResult> _download(
    DeviceToolCall call,
    ExecutionContext ctx,
  ) async {
    final rawUrl = call.args['url'];
    final rawPath = call.args['path'];
    final rawKind = call.args['kind'];
    final rawOverwrite = call.args['overwrite'];
    final rawMaxBytes = call.args['maxBytes'];

    if (rawUrl is! String || rawUrl.trim().isEmpty) {
      return _invalidArgs(
        call,
        'fs_transfer_download requires a non-empty string "url".',
      );
    }
    if (rawPath is! String || rawPath.trim().isEmpty) {
      return _invalidArgs(
        call,
        'fs_transfer_download requires a non-empty string "path".',
      );
    }
    if (rawKind is! String || (rawKind != 'file' && rawKind != 'tar')) {
      return _invalidArgs(
        call,
        'fs_transfer_download "kind" must be "file" or "tar".',
      );
    }
    if (rawOverwrite is! bool) {
      return _invalidArgs(
        call,
        'fs_transfer_download "overwrite" must be a boolean.',
      );
    }
    if (rawMaxBytes is! int || rawMaxBytes < 1) {
      return _invalidArgs(
        call,
        'fs_transfer_download "maxBytes" must be a positive integer.',
      );
    }

    if (ctx.cancel.isCancelled) {
      return _cancelled(call, 'Transfer download cancelled.');
    }

    final Uri targetUri;
    try {
      targetUri = resolveTransferUrl(rawUrl, ctx.serverOrigin);
    } on TransferUrlException catch (e) {
      return _invalidArgs(call, e.message);
    }

    final baseDir = ctx.workingDirectory ?? Directory.current.path;
    final targetPath = _resolvePreservingLeafSymlink(rawPath, baseDir);

    // Check overwrite / destination type BEFORE issuing any HTTP request so a
    // single-use transfer token is never consumed unnecessarily.
    final destType = FileSystemEntity.typeSync(targetPath, followLinks: false);
    if (!rawOverwrite && destType != FileSystemEntityType.notFound) {
      return DeviceToolResult.error(
        DeviceErrorCode.alreadyExists,
        'Destination already exists: $targetPath',
        requestId: call.requestId,
      );
    }
    if (rawKind == 'file' && destType == FileSystemEntityType.directory) {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'Cannot overwrite directory with file: $targetPath',
        requestId: call.requestId,
      );
    }
    if (rawKind == 'tar' &&
        destType != FileSystemEntityType.notFound &&
        destType != FileSystemEntityType.directory) {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'Cannot extract tar archive onto non-directory: $targetPath',
        requestId: call.requestId,
      );
    }

    final client = _createHttpClient();
    var cancelClosed = false;
    unawaited(
      ctx.cancel.whenCancelled.then((_) {
        cancelClosed = true;
        client.close(force: true);
      }),
    );

    try {
      var currentUri = targetUri;
      HttpClientResponse? response;

      for (var redirects = 0; redirects <= _kMaxSameOriginRedirects; redirects++) {
        if (ctx.cancel.isCancelled) {
          return _cancelled(call, 'Transfer download cancelled.');
        }

        final req = await client.getUrl(currentUri);
        req.followRedirects = false;
        _attachAuthHeader(req, currentUri, ctx);

        final res = await req.close();
        if (res.isRedirect) {
          final location = res.headers.value(HttpHeaders.locationHeader);
          await _drainBounded(res);
          if (redirects >= _kMaxSameOriginRedirects) {
            return DeviceToolResult.error(
              DeviceErrorCode.executionFailed,
              'Too many redirects during transfer download.',
              requestId: call.requestId,
            );
          }
          if (location == null || location.isEmpty) {
            return DeviceToolResult.error(
              DeviceErrorCode.executionFailed,
              'Redirect response missing Location header.',
              requestId: call.requestId,
            );
          }
          final nextUri = currentUri.resolve(location).removeFragment();
          if (!isSameTransferOrigin(nextUri, ctx.serverOrigin)) {
            return DeviceToolResult.error(
              DeviceErrorCode.executionFailed,
              'Refusing cross-origin redirect during transfer download.',
              requestId: call.requestId,
            );
          }
          currentUri = nextUri;
          continue;
        }
        response = res;
        break;
      }

      if (response == null) {
        return DeviceToolResult.error(
          DeviceErrorCode.executionFailed,
          'Too many redirects during transfer download.',
          requestId: call.requestId,
        );
      }

      if (response.statusCode < 200 || response.statusCode >= 300) {
        await _drainBounded(response);
        return DeviceToolResult.error(
          DeviceErrorCode.executionFailed,
          'HTTP ${response.statusCode} during transfer download.',
          requestId: call.requestId,
        );
      }

      final headerKind = response.headers.value(kTransferKindHeader)?.trim();
      if (headerKind != null &&
          headerKind.isNotEmpty &&
          headerKind != rawKind) {
        await _drainBounded(response);
        return DeviceToolResult.error(
          DeviceErrorCode.executionFailed,
          'Transfer kind mismatch: expected "$rawKind", got "$headerKind".',
          requestId: call.requestId,
        );
      }

      if (response.contentLength >= 0 && response.contentLength > rawMaxBytes) {
        return DeviceToolResult.error(
          DeviceErrorCode.executionFailed,
          'Transfer exceeds maxBytes limit ($rawMaxBytes).',
          requestId: call.requestId,
        );
      }

      if (rawKind == 'file') {
        return await _downloadFile(
          call,
          ctx,
          response,
          targetPath: targetPath,
          overwrite: rawOverwrite,
          maxBytes: rawMaxBytes,
        );
      }

      return await _downloadTar(
        call,
        ctx,
        response,
        targetPath: targetPath,
        overwrite: rawOverwrite,
        maxBytes: rawMaxBytes,
      );
    } on TarAlreadyExistsException catch (e) {
      return DeviceToolResult.error(
        DeviceErrorCode.alreadyExists,
        e.message,
        requestId: call.requestId,
      );
    } on TarCancelledException catch (e) {
      return _cancelled(call, e.message);
    } on TarException catch (e) {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        e.message,
        requestId: call.requestId,
      );
    } catch (e) {
      if (cancelClosed || ctx.cancel.isCancelled) {
        return _cancelled(call, 'Transfer download cancelled.');
      }
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'Transfer download failed: ${_sanitizeError(e, rawUrl)}',
        requestId: call.requestId,
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<DeviceToolResult> _downloadFile(
    DeviceToolCall call,
    ExecutionContext ctx,
    HttpClientResponse response, {
    required String targetPath,
    required bool overwrite,
    required int maxBytes,
  }) async {
    final targetFile = File(targetPath);
    await targetFile.parent.create(recursive: true);

    final tempFile = File(
      '${targetFile.parent.path}${Platform.pathSeparator}.ensemble-dl-${_randomHex(8)}',
    );
    var totalBytes = 0;

    try {
      final sink = tempFile.openWrite();
      try {
        Stream<List<int>> boundedResponse() async* {
          await for (final chunk in response) {
            if (ctx.cancel.isCancelled) {
              throw const TarCancelledException('Transfer download cancelled.');
            }
            totalBytes += chunk.length;
            if (totalBytes > maxBytes) {
              throw TarLimitException(
                'Transfer exceeds maxBytes limit ($maxBytes).',
              );
            }
            yield chunk;
          }
        }

        await sink.addStream(boundedResponse());
        await sink.flush();
      } finally {
        await sink.close();
      }

      if (ctx.cancel.isCancelled) {
        return _cancelled(call, 'Transfer download cancelled.');
      }

      final currentType =
          FileSystemEntity.typeSync(targetPath, followLinks: false);
      if (!overwrite && currentType != FileSystemEntityType.notFound) {
        return DeviceToolResult.error(
          DeviceErrorCode.alreadyExists,
          'Destination already exists: $targetPath',
          requestId: call.requestId,
        );
      }
      if (currentType == FileSystemEntityType.directory) {
        return DeviceToolResult.error(
          DeviceErrorCode.executionFailed,
          'Cannot overwrite directory with file: $targetPath',
          requestId: call.requestId,
        );
      }
      if (currentType == FileSystemEntityType.link) {
        await Link(targetPath).delete();
      }

      await tempFile.rename(targetPath);

      final payload = <String, dynamic>{
        'path': targetPath,
        'bytes': totalBytes,
        'files': 1,
      };
      return DeviceToolResult.text(
        jsonEncode(payload),
        meta: payload,
        requestId: call.requestId,
      );
    } finally {
      if (await tempFile.exists()) {
        try {
          await tempFile.delete();
        } catch (_) {}
      }
    }
  }

  Future<DeviceToolResult> _downloadTar(
    DeviceToolCall call,
    ExecutionContext ctx,
    HttpClientResponse response, {
    required String targetPath,
    required bool overwrite,
    required int maxBytes,
  }) async {
    final result = await extractTarStream(
      response,
      targetPath,
      overwrite: overwrite,
      maxBytes: maxBytes,
      isCancelled: () => ctx.cancel.isCancelled,
    );

    final payload = <String, dynamic>{
      'path': targetPath,
      'bytes': result.unpackedBytes,
      'files': result.files,
      'skipped': result.skipped,
    };
    return DeviceToolResult.text(
      jsonEncode(payload),
      meta: <String, dynamic>{
        ...payload,
        'archiveBytes': result.archiveBytes,
      },
      requestId: call.requestId,
    );
  }

  Future<DeviceToolResult> _upload(
    DeviceToolCall call,
    ExecutionContext ctx,
  ) async {
    final rawUrl = call.args['url'];
    final rawPath = call.args['path'];
    final rawMaxBytes = call.args['maxBytes'];

    if (rawUrl is! String || rawUrl.trim().isEmpty) {
      return _invalidArgs(
        call,
        'fs_transfer_upload requires a non-empty string "url".',
      );
    }
    if (rawPath is! String || rawPath.trim().isEmpty) {
      return _invalidArgs(
        call,
        'fs_transfer_upload requires a non-empty string "path".',
      );
    }
    if (rawMaxBytes is! int || rawMaxBytes < 1) {
      return _invalidArgs(
        call,
        'fs_transfer_upload "maxBytes" must be a positive integer.',
      );
    }

    if (ctx.cancel.isCancelled) {
      return _cancelled(call, 'Transfer upload cancelled.');
    }

    final Uri targetUri;
    try {
      targetUri = resolveTransferUrl(rawUrl, ctx.serverOrigin);
    } on TransferUrlException catch (e) {
      return _invalidArgs(call, e.message);
    }

    final baseDir = ctx.workingDirectory ?? Directory.current.path;
    final targetPath = _resolvePreservingLeafSymlink(rawPath, baseDir);

    final FileStat stat;
    try {
      stat = await FileStat.stat(targetPath);
    } catch (e) {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'Failed to stat $targetPath: $e',
        requestId: call.requestId,
      );
    }

    if (stat.type == FileSystemEntityType.notFound) {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'Path not found: $targetPath',
        requestId: call.requestId,
      );
    }

    if (stat.type == FileSystemEntityType.file) {
      if (stat.size > rawMaxBytes) {
        return DeviceToolResult.error(
          DeviceErrorCode.executionFailed,
          'File exceeds maxBytes limit ($rawMaxBytes).',
          requestId: call.requestId,
        );
      }
      return _uploadFile(
        call,
        ctx,
        targetUri: targetUri,
        rawUrl: rawUrl,
        targetPath: targetPath,
        expectedSize: stat.size,
        maxBytes: rawMaxBytes,
      );
    }

    if (stat.type == FileSystemEntityType.directory) {
      return _uploadDirectory(
        call,
        ctx,
        targetUri: targetUri,
        rawUrl: rawUrl,
        targetPath: targetPath,
        maxBytes: rawMaxBytes,
      );
    }

    return DeviceToolResult.error(
      DeviceErrorCode.executionFailed,
      'Path is not a regular file or directory: $targetPath',
      requestId: call.requestId,
    );
  }

  Future<DeviceToolResult> _uploadFile(
    DeviceToolCall call,
    ExecutionContext ctx, {
    required Uri targetUri,
    required String rawUrl,
    required String targetPath,
    required int expectedSize,
    required int maxBytes,
  }) async {
    final client = _createHttpClient();
    var cancelClosed = false;
    unawaited(
      ctx.cancel.whenCancelled.then((_) {
        cancelClosed = true;
        client.close(force: true);
      }),
    );

    try {
      final req = await client.putUrl(targetUri);
      req.followRedirects = false;
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/octet-stream');
      req.headers.set(kTransferKindHeader, 'file');
      req.contentLength = expectedSize;
      _attachAuthHeader(req, targetUri, ctx);

      var bytesSent = 0;
      Stream<List<int>> fileStream() async* {
        await for (final chunk in File(targetPath).openRead()) {
          if (ctx.cancel.isCancelled) {
            throw const TarCancelledException('Transfer upload cancelled.');
          }
          bytesSent += chunk.length;
          if (bytesSent > maxBytes) {
            throw TarLimitException(
              'File exceeds maxBytes limit ($maxBytes).',
            );
          }
          if (bytesSent > expectedSize) {
            throw const TarFormatException('Source file grew during upload.');
          }
          yield chunk;
        }
        if (bytesSent != expectedSize) {
          throw const TarFormatException(
            'Source file changed size during upload.',
          );
        }
      }

      try {
        await req.addStream(fileStream());
      } catch (e) {
        _abortQuietly(req, e);
        rethrow;
      }

      final res = await req.close();
      await _drainBounded(res);

      if (res.statusCode == 413) {
        return DeviceToolResult.error(
          DeviceErrorCode.executionFailed,
          'Transfer exceeded server size limit (HTTP 413).',
          requestId: call.requestId,
        );
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        return DeviceToolResult.error(
          DeviceErrorCode.executionFailed,
          'HTTP ${res.statusCode} during transfer upload.',
          requestId: call.requestId,
        );
      }

      final payload = <String, dynamic>{
        'kind': 'file',
        'bytes': bytesSent,
        'files': 1,
      };
      return DeviceToolResult.text(
        jsonEncode(payload),
        meta: payload,
        requestId: call.requestId,
      );
    } on TarCancelledException catch (e) {
      return _cancelled(call, e.message);
    } on TarException catch (e) {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        e.message,
        requestId: call.requestId,
      );
    } catch (e) {
      if (cancelClosed || ctx.cancel.isCancelled) {
        return _cancelled(call, 'Transfer upload cancelled.');
      }
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'Transfer upload failed: ${_sanitizeError(e, rawUrl)}',
        requestId: call.requestId,
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<DeviceToolResult> _uploadDirectory(
    DeviceToolCall call,
    ExecutionContext ctx, {
    required Uri targetUri,
    required String rawUrl,
    required String targetPath,
    required int maxBytes,
  }) async {
    final TarDirectoryPlan plan;
    try {
      plan = await scanDirectoryForTar(
        Directory(targetPath),
        maxBytes: maxBytes,
        isCancelled: () => ctx.cancel.isCancelled,
      );
    } on TarCancelledException catch (e) {
      return _cancelled(call, e.message);
    } on TarException catch (e) {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        e.message,
        requestId: call.requestId,
      );
    }

    final client = _createHttpClient();
    var cancelClosed = false;
    unawaited(
      ctx.cancel.whenCancelled.then((_) {
        cancelClosed = true;
        client.close(force: true);
      }),
    );

    try {
      final req = await client.putUrl(targetUri);
      req.followRedirects = false;
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/octet-stream');
      req.headers.set(kTransferKindHeader, 'tar');
      req.contentLength = plan.totalArchiveBytes;
      _attachAuthHeader(req, targetUri, ctx);

      try {
        await req.addStream(
          streamTarFromPlan(
            plan,
            maxBytes: maxBytes,
            isCancelled: () => ctx.cancel.isCancelled,
          ),
        );
      } catch (e) {
        _abortQuietly(req, e);
        rethrow;
      }

      final res = await req.close();
      await _drainBounded(res);

      if (res.statusCode == 413) {
        return DeviceToolResult.error(
          DeviceErrorCode.executionFailed,
          'Transfer exceeded server size limit (HTTP 413).',
          requestId: call.requestId,
        );
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        return DeviceToolResult.error(
          DeviceErrorCode.executionFailed,
          'HTTP ${res.statusCode} during transfer upload.',
          requestId: call.requestId,
        );
      }

      final payload = <String, dynamic>{
        'kind': 'directory',
        'bytes': plan.totalFileBytes,
        'files': plan.fileCount,
        'skipped': plan.skippedCount,
      };
      return DeviceToolResult.text(
        jsonEncode(payload),
        meta: <String, dynamic>{
          ...payload,
          'archiveBytes': plan.totalArchiveBytes,
        },
        requestId: call.requestId,
      );
    } on TarCancelledException catch (e) {
      return _cancelled(call, e.message);
    } on TarException catch (e) {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        e.message,
        requestId: call.requestId,
      );
    } catch (e) {
      if (cancelClosed || ctx.cancel.isCancelled) {
        return _cancelled(call, 'Transfer upload cancelled.');
      }
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'Transfer upload failed: ${_sanitizeError(e, rawUrl)}',
        requestId: call.requestId,
      );
    } finally {
      client.close(force: true);
    }
  }

  HttpClient _createHttpClient() {
    return _httpClientFactory?.call() ??
        (HttpClient()..connectionTimeout = const Duration(seconds: 15));
  }

  void _attachAuthHeader(
    HttpClientRequest req,
    Uri requestUri,
    ExecutionContext ctx,
  ) {
    final cookie = ctx.sessionCookie;
    if (cookie != null &&
        cookie.isNotEmpty &&
        isSameTransferOrigin(requestUri, ctx.serverOrigin)) {
      req.headers.set(HttpHeaders.cookieHeader, cookie);
    }
  }

  static void _abortQuietly(HttpClientRequest req, [Object? exception]) {
    req.abort(exception);
    unawaited(req.done.then<void>((_) {}, onError: (Object _) {}));
  }

  static Future<void> _drainBounded(HttpClientResponse response) async {
    var drained = 0;
    try {
      await for (final chunk in response) {
        drained += chunk.length;
        if (drained >= _kMaxErrorResponseBytes) break;
      }
    } catch (_) {}
  }

  static String _sanitizeError(Object error, String rawUrl) {
    var message = error.toString();
    final trimmedUrl = rawUrl.trim();
    if (trimmedUrl.isNotEmpty) {
      message = message.replaceAll(trimmedUrl, '<transfer-url>');
    }
    message = message.replaceAll(
      RegExp(r'/api/device-transfers/[^\s"\\?]+'),
      '/api/device-transfers/<redacted>',
    );
    return message;
  }

  static String _resolvePreservingLeafSymlink(String rawPath, String baseDir) {
    var trimmed = rawPath.trim();
    if (trimmed.isEmpty) return baseDir;
    while (trimmed.length > 1 &&
        (trimmed.endsWith('/') || trimmed.endsWith(r'\'))) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    final sepIdx = math.max(trimmed.lastIndexOf('/'), trimmed.lastIndexOf(r'\'));
    if (sepIdx < 0) {
      if (trimmed == '.' || trimmed == '..') {
        return PathScope.canonicalizePath(trimmed, baseDirectory: baseDir);
      }
      final canonParent = PathScope.canonicalizePath(baseDir);
      final sep = Platform.isWindows ? r'\' : '/';
      return canonParent.endsWith(sep)
          ? '$canonParent$trimmed'
          : '$canonParent$sep$trimmed';
    }
    final parentPart = sepIdx == 0 ? '/' : trimmed.substring(0, sepIdx);
    final leafPart = trimmed.substring(sepIdx + 1);
    if (leafPart.isEmpty || leafPart == '.' || leafPart == '..') {
      return PathScope.canonicalizePath(trimmed, baseDirectory: baseDir);
    }
    final canonParent =
        PathScope.canonicalizePath(parentPart, baseDirectory: baseDir);
    final sep = Platform.isWindows ? r'\' : '/';
    return canonParent.endsWith(sep)
        ? '$canonParent$leafPart'
        : '$canonParent$sep$leafPart';
  }

  static String _randomHex(int byteCount) {
    final random = math.Random.secure();
    return List<int>.generate(byteCount, (_) => random.nextInt(256))
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  static DeviceToolResult _invalidArgs(DeviceToolCall call, String message) {
    return DeviceToolResult.error(
      DeviceErrorCode.invalidArgs,
      message,
      requestId: call.requestId,
    );
  }

  static DeviceToolResult _cancelled(DeviceToolCall call, String message) {
    return DeviceToolResult.error(
      DeviceErrorCode.cancelled,
      message,
      requestId: call.requestId,
    );
  }
}
