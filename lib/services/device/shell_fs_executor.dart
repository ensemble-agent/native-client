import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../models/device_protocol.dart';
import 'approval_policy.dart';
import 'device_executor.dart';
import 'transfer_executor.dart';

const int kMaxTextOutputBytes = 256 * 1024;
const int kMaxFsReadBytes = 4 * 1024 * 1024;
const String _kTruncatedBanner = '[output truncated to last 256 KB]\n';

class ShellFsExecutor implements DeviceExecutor {
  ShellFsExecutor({
    List<String> Function()? availableToolsProvider,
    HttpClient Function()? httpClientFactory,
    Map<String, dynamic> Function()? shizukuStatusProvider,
    bool Function()? useShizukuProvider,
    Future<Map<String, dynamic>> Function({
      required String requestId,
      required String command,
      String? cwd,
      Map<String, String>? env,
      int timeoutMs,
    })? shizukuExec,
    Future<void> Function(String requestId)? shizukuCancel,
  })  : _availableToolsProvider = availableToolsProvider,
        _httpClientFactory = httpClientFactory,
        _shizukuStatusProvider = shizukuStatusProvider,
        _useShizukuProvider = useShizukuProvider,
        _shizukuExec = shizukuExec,
        _shizukuCancel = shizukuCancel,
        _transferExecutor =
            TransferExecutor(httpClientFactory: httpClientFactory);

  final List<String> Function()? _availableToolsProvider;
  final HttpClient Function()? _httpClientFactory;
  final Map<String, dynamic> Function()? _shizukuStatusProvider;
  final bool Function()? _useShizukuProvider;
  final Future<Map<String, dynamic>> Function({
    required String requestId,
    required String command,
    String? cwd,
    Map<String, String>? env,
    int timeoutMs,
  })? _shizukuExec;
  final Future<void> Function(String requestId)? _shizukuCancel;
  final TransferExecutor _transferExecutor;

  @override
  Set<String> get supportedTools => <String>{
        'device_info',
        'shell_exec',
        'fs_list',
        'fs_read',
        'fs_write',
        'fs_delete',
        'fs_download',
        'fs_transfer_download',
        'fs_transfer_upload',
        if (!Platform.isAndroid) 'app_launch',
      };

  @override
  Future<CapabilityStatus> capabilityStatus(DeviceCapability c) async {
    switch (c) {
      case DeviceCapability.info:
      case DeviceCapability.shell:
      case DeviceCapability.files:
        return const CapabilityStatus(CapabilityState.granted);
      case DeviceCapability.apps:
        return Platform.isAndroid
            ? const CapabilityStatus(CapabilityState.unsupported)
            : const CapabilityStatus(CapabilityState.granted);
      case DeviceCapability.screen:
      case DeviceCapability.input:
      case DeviceCapability.uiTree:
        return const CapabilityStatus(CapabilityState.unsupported);
    }
  }

  @override
  Future<void> requestCapability(DeviceCapability c) async {}

  @override
  Future<DeviceToolResult> execute(
    DeviceToolCall call,
    ExecutionContext ctx,
  ) async {
    switch (call.tool) {
      case 'device_info':
        return _deviceInfo(ctx);
      case 'shell_exec':
        return _shellExec(call, ctx);
      case 'fs_list':
        return _fsList(call, ctx);
      case 'fs_read':
        return _fsRead(call, ctx);
      case 'fs_write':
        return _fsWrite(call, ctx);
      case 'fs_delete':
        return _fsDelete(call, ctx);
      case 'fs_download':
        return _fsDownload(call, ctx);
      case 'fs_transfer_download':
      case 'fs_transfer_upload':
        return _transferExecutor.execute(call, ctx);
      case 'app_launch':
        if (Platform.isAndroid) {
          return DeviceToolResult.error(
            DeviceErrorCode.notSupported,
            'app_launch is handled by the Android executor.',
          );
        }
        return _appLaunch(call, ctx);
      default:
        return DeviceToolResult.error(
          DeviceErrorCode.notSupported,
          '${call.tool} is not supported by ShellFsExecutor.',
        );
    }
  }

  Future<DeviceToolResult> _deviceInfo(ExecutionContext ctx) async {
    final shell = _resolveShell();
    final tools = (_availableToolsProvider?.call() ?? supportedTools.toList())
      ..sort();
    final screens = <Map<String, dynamic>>[];
    try {
      final displays = PlatformDispatcher.instance.displays;
      var index = 0;
      for (final d in displays) {
        screens.add({
          'index': index++,
          'width': d.size.width.round(),
          'height': d.size.height.round(),
          'pixelRatio': d.devicePixelRatio,
        });
      }
    } catch (_) {}

    final shizukuStatus = _shizukuStatusProvider?.call();
    final payload = <String, dynamic>{
      'os': Platform.operatingSystem,
      'osVersion': Platform.operatingSystemVersion,
      'arch': await _detectArch(),
      'hostname': Platform.localHostname,
      'screens': screens,
      'workingDirectory': ctx.workingDirectory ?? Directory.current.path,
      'shell': shell.executable,
      'availableTools': tools,
      if (shizukuStatus != null) 'shizuku': shizukuStatus,
    };

    return DeviceToolResult.text(
      const JsonEncoder.withIndent('  ').convert(payload),
    );
  }

  Future<String> _detectArch() async {
    final envArch = Platform.environment['PROCESSOR_ARCHITECTURE'] ??
        Platform.environment['HOSTTYPE'];
    if (envArch != null && envArch.isNotEmpty) return envArch;
    if (!Platform.isWindows) {
      try {
        final res = await Process.run('uname', const ['-m'])
            .timeout(const Duration(seconds: 2));
        final out = res.stdout.toString().trim();
        if (res.exitCode == 0 && out.isNotEmpty) return out;
      } catch (_) {}
    }
    return Platform.version;
  }

  ({String executable, List<String> Function(String cmd) argsFor})
      _resolveShell() {
    if (Platform.isWindows) {
      return (
        executable: 'powershell',
        argsFor: (cmd) => ['-NoProfile', '-NonInteractive', '-Command', cmd],
      );
    }
    if (Platform.isAndroid) {
      return (
        executable: '/system/bin/sh',
        argsFor: (cmd) => ['-c', cmd],
      );
    }
    final envShell = Platform.environment['SHELL'];
    final shellPath =
        (envShell != null && envShell.isNotEmpty && File(envShell).existsSync())
            ? envShell
            : '/bin/sh';
    return (
      executable: shellPath,
      argsFor: (cmd) => ['-lc', cmd],
    );
  }

  Future<DeviceToolResult> _shellExec(
    DeviceToolCall call,
    ExecutionContext ctx,
  ) async {
    final rawCommand = call.args['command'];
    if (rawCommand is! String || rawCommand.trim().isEmpty) {
      return DeviceToolResult.error(
        DeviceErrorCode.invalidArgs,
        'shell_exec requires a non-empty string "command".',
      );
    }

    final rawCwd = call.args['cwd'];
    if (rawCwd != null && rawCwd is! String) {
      return DeviceToolResult.error(
        DeviceErrorCode.invalidArgs,
        '"cwd" must be a string.',
      );
    }

    final rawTimeout = call.args['timeoutMs'];
    int? localTimeoutMs;
    if (rawTimeout != null) {
      if (rawTimeout is! int || rawTimeout < 1) {
        return DeviceToolResult.error(
          DeviceErrorCode.invalidArgs,
          '"timeoutMs" must be a positive integer.',
        );
      }
      localTimeoutMs = rawTimeout;
    }

    final rawEnv = call.args['env'];
    Map<String, String>? extraEnv;
    if (rawEnv != null) {
      if (rawEnv is! Map) {
        return DeviceToolResult.error(
          DeviceErrorCode.invalidArgs,
          '"env" must be an object mapping strings to strings.',
        );
      }
      extraEnv = <String, String>{};
      for (final entry in rawEnv.entries) {
        if (entry.key is! String || entry.value is! String) {
          return DeviceToolResult.error(
            DeviceErrorCode.invalidArgs,
            '"env" must map string keys to string values.',
          );
        }
        extraEnv[entry.key as String] = entry.value as String;
      }
    }

    if (ctx.cancel.isCancelled) {
      return DeviceToolResult.error(
        DeviceErrorCode.cancelled,
        'Command cancelled before start.',
      );
    }

    final effectiveCwd = _resolveInputPath(
      (rawCwd as String?)?.trim(),
      ctx.workingDirectory ?? Directory.current.path,
    );
    if (!Directory(effectiveCwd).existsSync()) {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'Working directory does not exist: $effectiveCwd',
      );
    }

    final gitHardened = ApprovalPolicy.hardenGitCommand(rawCommand);
    final commandToRun = gitHardened.command;
    final Map<String, String>? envToRun = gitHardened.hardened
        ? <String, String>{
            ...Platform.environment,
            ...?extraEnv,
            if (extraEnv == null || !extraEnv.containsKey('GIT_CONFIG_NOSYSTEM'))
              'GIT_CONFIG_NOSYSTEM': '1',
          }
        : extraEnv;

    if (Platform.isAndroid &&
        (_useShizukuProvider?.call() ?? false) &&
        (_shizukuStatusProvider?.call()['granted'] == true) &&
        _shizukuExec != null) {
      return _execViaShizuku(
        call: call,
        command: commandToRun,
        cwd: effectiveCwd,
        env: envToRun,
        timeoutMs: localTimeoutMs ?? call.timeoutMs,
        ctx: ctx,
      );
    }

    final shell = _resolveShell();
    final Process process;
    try {
      process = await Process.start(
        shell.executable,
        shell.argsFor(commandToRun),
        workingDirectory: effectiveCwd,
        environment: envToRun,
      );
    } catch (e) {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'Failed to start shell process: $e',
      );
    }

    final tailBuffer = _TailByteBuffer(kMaxTextOutputBytes);
    var timedOut = false;
    Timer? localTimer;
    var killTriggered = false;

    Future<void> triggerKill() async {
      if (killTriggered) return;
      killTriggered = true;
      await _killProcessTree(process);
    }

    if (localTimeoutMs != null) {
      localTimer = Timer(Duration(milliseconds: localTimeoutMs), () {
        timedOut = true;
        unawaited(triggerKill());
      });
    }

    unawaited(
      ctx.cancel.whenCancelled.then((_) {
        unawaited(triggerKill());
      }),
    );

    final stdoutDone = Completer<void>();
    final stderrDone = Completer<void>();

    late final StreamSubscription<String> stdoutSub;
    late final StreamSubscription<String> stderrSub;

    stdoutSub = const Utf8Decoder(allowMalformed: true)
        .bind(process.stdout)
        .listen(
      (chunk) {
        tailBuffer.addString(chunk);
        ctx.onOutput('stdout', chunk);
      },
      onError: (_) {},
      onDone: () {
        if (!stdoutDone.isCompleted) stdoutDone.complete();
      },
    );

    stderrSub = const Utf8Decoder(allowMalformed: true)
        .bind(process.stderr)
        .listen(
      (chunk) {
        tailBuffer.addString(chunk);
        ctx.onOutput('stderr', chunk);
      },
      onError: (_) {},
      onDone: () {
        if (!stderrDone.isCompleted) stderrDone.complete();
      },
    );

    try {
      final exitCode = await process.exitCode;
      await Future.wait([
        stdoutDone.future.timeout(
          const Duration(seconds: 2),
          onTimeout: () => stdoutSub.cancel(),
        ),
        stderrDone.future.timeout(
          const Duration(seconds: 2),
          onTimeout: () => stderrSub.cancel(),
        ),
      ]);

      if (timedOut) {
        return DeviceToolResult.error(
          DeviceErrorCode.timeout,
          'Command timed out after ${localTimeoutMs}ms.',
        );
      }
      if (ctx.cancel.isCancelled) {
        return DeviceToolResult.error(
          DeviceErrorCode.cancelled,
          'Command cancelled.',
        );
      }

      return DeviceToolResult.text(
        tailBuffer.buildText(),
        meta: <String, dynamic>{'exitCode': exitCode},
      );
    } finally {
      localTimer?.cancel();
      await stdoutSub.cancel();
      await stderrSub.cancel();
    }
  }

  Future<DeviceToolResult> _execViaShizuku({
    required DeviceToolCall call,
    required String command,
    required String cwd,
    Map<String, String>? env,
    required int timeoutMs,
    required ExecutionContext ctx,
  }) async {
    final execFn = _shizukuExec!;
    final cancelSub = ctx.cancel.whenCancelled.then((_) {
      unawaited(_shizukuCancel?.call(call.requestId));
    });
    unawaited(cancelSub);
    try {
      final res = await execFn(
        requestId: call.requestId,
        command: command,
        cwd: cwd,
        env: env,
        timeoutMs: timeoutMs > 0 ? timeoutMs : 120000,
      );
      if (ctx.cancel.isCancelled) {
        return DeviceToolResult.error(
          DeviceErrorCode.cancelled,
          'Command cancelled.',
        );
      }
      final stdout = res['stdout']?.toString() ?? '';
      final stderr = res['stderr']?.toString() ?? '';
      final exitCode = (res['exitCode'] as num?)?.toInt() ?? 0;
      final uid = (res['uid'] as num?)?.toInt();
      final truncated = res['truncated'] == true;
      if (stdout.isNotEmpty) ctx.onOutput('stdout', stdout);
      if (stderr.isNotEmpty) ctx.onOutput('stderr', stderr);
      final combined = stderr.isEmpty
          ? stdout
          : (stdout.isEmpty ? stderr : '$stdout\n$stderr');
      return DeviceToolResult.text(
        combined,
        meta: <String, dynamic>{
          'exitCode': exitCode,
          'viaShizuku': true,
          if (uid != null) 'uid': uid,
          if (truncated) 'truncated': true,
        },
      );
    } on PlatformException catch (e) {
      final code =
          DeviceErrorCode.parse(e.code) ?? DeviceErrorCode.executionFailed;
      return DeviceToolResult.error(
        code,
        e.message ?? 'Shizuku shell execution failed.',
      );
    } catch (e) {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'Shizuku shell execution failed: $e',
      );
    }
  }

  Future<DeviceToolResult> _fsList(
    DeviceToolCall call,
    ExecutionContext ctx,
  ) async {
    final rawPath = call.args['path'];
    if (rawPath is! String || rawPath.trim().isEmpty) {
      return DeviceToolResult.error(
        DeviceErrorCode.invalidArgs,
        'fs_list requires a non-empty string "path".',
      );
    }

    final rawDepth = call.args['depth'];
    var depth = 1;
    if (rawDepth != null) {
      if (rawDepth is! int || rawDepth < 1) {
        return DeviceToolResult.error(
          DeviceErrorCode.invalidArgs,
          '"depth" must be an integer >= 1.',
        );
      }
      depth = rawDepth;
    }

    final baseDir = ctx.workingDirectory ?? Directory.current.path;
    final targetPath = _resolvePreservingLeafSymlink(rawPath, baseDir);
    final dir = Directory(targetPath);
    if (!await dir.exists()) {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'Directory not found: $targetPath',
      );
    }

    final lines = <String>[];
    final visitedCanonicalDirs = <String>{};
    try {
      visitedCanonicalDirs.add(await dir.resolveSymbolicLinks());
    } catch (_) {}

    Future<void> walk(Directory current, String prefix, int remainingDepth) async {
      if (ctx.cancel.isCancelled || remainingDepth < 1) return;
      final entities = await current.list(followLinks: false).toList();
      entities.sort((a, b) => a.path.compareTo(b.path));
      for (final entity in entities) {
        if (ctx.cancel.isCancelled) return;
        final name = _basename(entity.path);
        final displayName = prefix.isEmpty ? name : '$prefix/$name';
        final stat = await entity.stat();
        final typeLabel = switch (stat.type) {
          FileSystemEntityType.directory => 'dir',
          FileSystemEntityType.file => 'file',
          FileSystemEntityType.link => 'link',
          _ => 'other',
        };
        final mtime = stat.modified.toUtc().toIso8601String();
        lines.add('$displayName\t$typeLabel\t${stat.size}\t$mtime');

        if (remainingDepth > 1 && entity is Directory) {
          try {
            final canon = await entity.resolveSymbolicLinks();
            if (visitedCanonicalDirs.add(canon)) {
              await walk(entity, displayName, remainingDepth - 1);
            }
          } catch (_) {}
        }
      }
    }

    try {
      await walk(dir, '', depth);
    } catch (e) {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'Failed to list $targetPath: $e',
      );
    }

    return DeviceToolResult.text(_capTextOutput(lines.join('\n')));
  }

  Future<DeviceToolResult> _fsRead(
    DeviceToolCall call,
    ExecutionContext ctx,
  ) async {
    final rawPath = call.args['path'];
    if (rawPath is! String || rawPath.trim().isEmpty) {
      return DeviceToolResult.error(
        DeviceErrorCode.invalidArgs,
        'fs_read requires a non-empty string "path".',
      );
    }

    final rawOffset = call.args['offset'];
    var offset = 0;
    if (rawOffset != null) {
      if (rawOffset is! int || rawOffset < 0) {
        return DeviceToolResult.error(
          DeviceErrorCode.invalidArgs,
          '"offset" must be an integer >= 0.',
        );
      }
      offset = rawOffset;
    }

    final rawLength = call.args['length'];
    int? requestedLength;
    if (rawLength != null) {
      if (rawLength is! int || rawLength < 1) {
        return DeviceToolResult.error(
          DeviceErrorCode.invalidArgs,
          '"length" must be an integer >= 1.',
        );
      }
      requestedLength = rawLength;
    }

    final rawEncoding = call.args['encoding'];
    if (rawEncoding != null &&
        (rawEncoding is! String ||
            (rawEncoding != 'utf8' && rawEncoding != 'base64'))) {
      return DeviceToolResult.error(
        DeviceErrorCode.invalidArgs,
        '"encoding" must be "utf8" or "base64".',
      );
    }
    final encoding = (rawEncoding as String?) ?? 'utf8';

    final baseDir = ctx.workingDirectory ?? Directory.current.path;
    final targetPath = _resolvePreservingLeafSymlink(rawPath, baseDir);
    final file = File(targetPath);
    if (!await file.exists()) {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'File not found: $targetPath',
      );
    }

    RandomAccessFile? raf;
    try {
      final totalBytes = await file.length();
      if (offset >= totalBytes) {
        return DeviceToolResult.text(
          '',
          meta: <String, dynamic>{
            'bytesRead': 0,
            'totalBytes': totalBytes,
            'truncated': false,
          },
        );
      }

      final remaining = totalBytes - offset;
      final maxForEncoding =
          encoding == 'utf8' ? kMaxTextOutputBytes : kMaxFsReadBytes;
      final maxAllowed = requestedLength == null
          ? maxForEncoding
          : math.min(requestedLength, maxForEncoding);
      final toRead = math.min(remaining, maxAllowed);

      raf = await file.open(mode: FileMode.read);
      await raf.setPosition(offset);
      final bytes = await raf.read(toRead);
      final truncated = (offset + bytes.length) < totalBytes ||
          (requestedLength != null && requestedLength > maxForEncoding);

      if (encoding == 'base64') {
        return DeviceToolResult.text(
          base64Encode(bytes),
          meta: <String, dynamic>{
            'bytesRead': bytes.length,
            'totalBytes': totalBytes,
            'truncated': truncated,
          },
        );
      }

      final decoded = utf8.decode(bytes, allowMalformed: true);
      final capped = _capTextHead(decoded);
      return DeviceToolResult.text(
        capped,
        meta: <String, dynamic>{
          'bytesRead': bytes.length,
          'totalBytes': totalBytes,
          'truncated': truncated || capped != decoded,
        },
      );
    } catch (e) {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'Failed to read $targetPath: $e',
      );
    } finally {
      await raf?.close();
    }
  }

  Future<DeviceToolResult> _fsWrite(
    DeviceToolCall call,
    ExecutionContext ctx,
  ) async {
    final rawPath = call.args['path'];
    final rawContent = call.args['content'];
    if (rawPath is! String || rawPath.trim().isEmpty || rawContent is! String) {
      return DeviceToolResult.error(
        DeviceErrorCode.invalidArgs,
        'fs_write requires string "path" and "content".',
      );
    }

    final rawEncoding = call.args['encoding'];
    if (rawEncoding != null &&
        (rawEncoding is! String ||
            (rawEncoding != 'utf8' && rawEncoding != 'base64'))) {
      return DeviceToolResult.error(
        DeviceErrorCode.invalidArgs,
        '"encoding" must be "utf8" or "base64".',
      );
    }
    final encoding = (rawEncoding as String?) ?? 'utf8';

    final rawAppend = call.args['append'];
    if (rawAppend != null && rawAppend is! bool) {
      return DeviceToolResult.error(
        DeviceErrorCode.invalidArgs,
        '"append" must be a boolean.',
      );
    }
    final append = (rawAppend as bool?) ?? false;

    final rawMkdirs = call.args['mkdirs'];
    if (rawMkdirs != null && rawMkdirs is! bool) {
      return DeviceToolResult.error(
        DeviceErrorCode.invalidArgs,
        '"mkdirs" must be a boolean.',
      );
    }
    final mkdirs = (rawMkdirs as bool?) ?? true;

    final Uint8List bytes;
    try {
      bytes = encoding == 'base64'
          ? base64Decode(rawContent)
          : Uint8List.fromList(utf8.encode(rawContent));
    } on FormatException catch (e) {
      return DeviceToolResult.error(
        DeviceErrorCode.invalidArgs,
        'Invalid base64 content: $e',
      );
    }

    final baseDir = ctx.workingDirectory ?? Directory.current.path;
    final targetPath = _resolvePreservingLeafSymlink(rawPath, baseDir);
    final file = File(targetPath);

    try {
      if (mkdirs) {
        await file.parent.create(recursive: true);
      }
      await file.writeAsBytes(
        bytes,
        mode: append ? FileMode.append : FileMode.write,
        flush: true,
      );
      return DeviceToolResult.text(
        'Wrote ${bytes.length} bytes to $targetPath',
        meta: <String, dynamic>{'bytesWritten': bytes.length},
      );
    } catch (e) {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'Failed to write $targetPath: $e',
      );
    }
  }

  Future<DeviceToolResult> _fsDelete(
    DeviceToolCall call,
    ExecutionContext ctx,
  ) async {
    final rawPath = call.args['path'];
    if (rawPath is! String || rawPath.trim().isEmpty) {
      return DeviceToolResult.error(
        DeviceErrorCode.invalidArgs,
        'fs_delete requires a non-empty string "path".',
      );
    }
    final rawRecursive = call.args['recursive'];
    if (rawRecursive != null && rawRecursive is! bool) {
      return DeviceToolResult.error(
        DeviceErrorCode.invalidArgs,
        '"recursive" must be a boolean.',
      );
    }
    final recursive = (rawRecursive as bool?) ?? false;

    final baseDir = ctx.workingDirectory ?? Directory.current.path;
    final targetPath = _resolvePreservingLeafSymlink(rawPath, baseDir);

    try {
      final type = FileSystemEntity.typeSync(targetPath, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        return DeviceToolResult.error(
          DeviceErrorCode.executionFailed,
          'Path not found: $targetPath',
        );
      }
      if (type == FileSystemEntityType.link) {
        await Link(targetPath).delete();
      } else if (type == FileSystemEntityType.directory) {
        await Directory(targetPath).delete(recursive: recursive);
      } else {
        await File(targetPath).delete();
      }
      return DeviceToolResult.text('Deleted $targetPath');
    } catch (e) {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'Failed to delete $targetPath: $e',
      );
    }
  }

  Future<DeviceToolResult> _fsDownload(
    DeviceToolCall call,
    ExecutionContext ctx,
  ) async {
    final rawUrl = call.args['url'];
    final rawPath = call.args['path'];
    if (rawUrl is! String ||
        rawUrl.trim().isEmpty ||
        rawPath is! String ||
        rawPath.trim().isEmpty) {
      return DeviceToolResult.error(
        DeviceErrorCode.invalidArgs,
        'fs_download requires non-empty string "url" and "path".',
      );
    }

    final initialUri = Uri.tryParse(rawUrl.trim());
    if (initialUri == null ||
        (initialUri.scheme != 'http' && initialUri.scheme != 'https') ||
        initialUri.host.isEmpty) {
      return DeviceToolResult.error(
        DeviceErrorCode.invalidArgs,
        'Invalid HTTP(S) URL: $rawUrl',
      );
    }

    final baseDir = ctx.workingDirectory ?? Directory.current.path;
    final targetPath = _resolvePreservingLeafSymlink(rawPath, baseDir);
    final targetFile = File(targetPath);

    final client = _httpClientFactory?.call() ??
        (HttpClient()..connectionTimeout = const Duration(seconds: 15));
    var cancelClosed = false;
    unawaited(
      ctx.cancel.whenCancelled.then((_) {
        cancelClosed = true;
        client.close(force: true);
      }),
    );

    try {
      var currentUri = initialUri;
      HttpClientResponse? response;

      for (var redirects = 0; redirects <= 5; redirects++) {
        if (ctx.cancel.isCancelled) {
          return DeviceToolResult.error(
            DeviceErrorCode.cancelled,
            'Download cancelled.',
          );
        }

        final req = await client.getUrl(currentUri);
        req.followRedirects = false;
        if (_isSameOrigin(currentUri, ctx.serverOrigin) &&
            ctx.sessionCookie != null &&
            ctx.sessionCookie!.isNotEmpty) {
          req.headers.set(HttpHeaders.cookieHeader, ctx.sessionCookie!);
        }

        final res = await req.close();
        if (res.isRedirect) {
          final location = res.headers.value(HttpHeaders.locationHeader);
          await res.drain<void>();
          if (redirects >= 5) {
            return DeviceToolResult.error(
              DeviceErrorCode.executionFailed,
              'Too many redirects while downloading $rawUrl.',
            );
          }
          if (location == null || location.isEmpty) {
            return DeviceToolResult.error(
              DeviceErrorCode.executionFailed,
              'Redirect response missing Location header.',
            );
          }
          currentUri = currentUri.resolve(location);
          if ((currentUri.scheme != 'http' && currentUri.scheme != 'https') ||
              currentUri.host.isEmpty) {
            return DeviceToolResult.error(
              DeviceErrorCode.executionFailed,
              'Redirect target is not an HTTP(S) URL: $currentUri',
            );
          }
          continue;
        }
        response = res;
        break;
      }

      if (response == null) {
        return DeviceToolResult.error(
          DeviceErrorCode.executionFailed,
          'Too many redirects while downloading $rawUrl.',
        );
      }

      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.drain<void>();
        return DeviceToolResult.error(
          DeviceErrorCode.executionFailed,
          'HTTP ${response.statusCode} downloading $currentUri',
        );
      }

      await targetFile.parent.create(recursive: true);
      final sink = targetFile.openWrite();
      final sha = _Sha256Sink();
      var totalBytes = 0;

      try {
        await for (final chunk in response) {
          if (ctx.cancel.isCancelled) {
            await sink.close();
            if (await targetFile.exists()) {
              await targetFile.delete();
            }
            return DeviceToolResult.error(
              DeviceErrorCode.cancelled,
              'Download cancelled.',
            );
          }
          sink.add(chunk);
          sha.add(chunk);
          totalBytes += chunk.length;
        }
        await sink.flush();
      } finally {
        await sink.close();
      }

      final digest = sha.finishHex();
      return DeviceToolResult.text(
        'Downloaded $totalBytes bytes to $targetPath',
        meta: <String, dynamic>{
          'bytes': totalBytes,
          'sha256': digest,
        },
      );
    } catch (e) {
      if (cancelClosed || ctx.cancel.isCancelled) {
        return DeviceToolResult.error(
          DeviceErrorCode.cancelled,
          'Download cancelled.',
        );
      }
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'Download failed: $e',
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<DeviceToolResult> _appLaunch(
    DeviceToolCall call,
    ExecutionContext ctx,
  ) async {
    final rawTarget = call.args['target'];
    if (rawTarget is! String || rawTarget.trim().isEmpty) {
      return DeviceToolResult.error(
        DeviceErrorCode.invalidArgs,
        'app_launch requires a non-empty string "target".',
      );
    }

    final target = rawTarget.trim();
    final isUrl = _looksLikeUrl(target);
    final resolvedPath = _resolveInputPath(
      target,
      ctx.workingDirectory ?? Directory.current.path,
    );
    final entityType = FileSystemEntity.typeSync(resolvedPath);
    final openTarget = isUrl ? target : resolvedPath;

    try {
      if (isUrl ||
          entityType == FileSystemEntityType.directory ||
          (entityType == FileSystemEntityType.file && !_isExecutable(resolvedPath))) {
        if (Platform.isLinux) {
          await Process.start(
            'xdg-open',
            [openTarget],
            mode: ProcessStartMode.detached,
          );
        } else if (Platform.isMacOS) {
          await Process.start(
            'open',
            [openTarget],
            mode: ProcessStartMode.detached,
          );
        } else if (Platform.isWindows) {
          await Process.start(
            'cmd',
            ['/c', 'start', '', openTarget],
            mode: ProcessStartMode.detached,
          );
        }
        return DeviceToolResult.text('Launched $openTarget');
      }

      final parts = _splitCommandArgs(target);
      if (parts.isEmpty) {
        return DeviceToolResult.error(
          DeviceErrorCode.invalidArgs,
          'Empty launch target.',
        );
      }
      await Process.start(
        parts.first,
        parts.sublist(1),
        workingDirectory: ctx.workingDirectory,
        mode: ProcessStartMode.detached,
      );
      return DeviceToolResult.text('Started ${parts.first}');
    } catch (e) {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'Failed to launch "$target": $e',
      );
    }
  }

  static bool _isSameOrigin(Uri a, Uri b) {
    if (b.host.isEmpty) return false;
    return a.scheme.toLowerCase() == b.scheme.toLowerCase() &&
        a.host.toLowerCase() == b.host.toLowerCase() &&
        a.port == b.port;
  }

  static bool _looksLikeUrl(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null || !uri.hasScheme) return false;
    // Ignore Windows drive letters like C:\...
    return uri.scheme.length > 1;
  }

  static bool _isExecutable(String path) {
    if (Platform.isWindows) {
      final lower = path.toLowerCase();
      return lower.endsWith('.exe') ||
          lower.endsWith('.bat') ||
          lower.endsWith('.cmd');
    }
    try {
      final mode = File(path).statSync().mode;
      return (mode & 0x49) != 0; // owner/group/other +x
    } catch (_) {
      return false;
    }
  }

  static String _resolveInputPath(String? rawPath, String baseDir) {
    if (rawPath == null || rawPath.isEmpty) return baseDir;
    return PathScope.canonicalizePath(rawPath, baseDirectory: baseDir);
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

  static String _capTextHead(String text) {
    final bytes = utf8.encode(text);
    if (bytes.length <= kMaxTextOutputBytes) return text;
    var end = kMaxTextOutputBytes;
    while (end > 0 && (bytes[end] & 0xC0) == 0x80) {
      end--;
    }
    return utf8.decode(bytes.sublist(0, end), allowMalformed: true);
  }

  static String _basename(String path) {
    final sep = path.contains(r'\') && !path.contains('/') ? r'\' : '/';
    final idx = path.lastIndexOf(sep);
    return idx >= 0 ? path.substring(idx + 1) : path;
  }

  static String _capTextOutput(String text) {
    final bytes = utf8.encode(text);
    if (bytes.length <= kMaxTextOutputBytes) return text;
    final markerBytes = utf8.encode(_kTruncatedBanner);
    final keep = kMaxTextOutputBytes - markerBytes.length;
    final slice = _decodeTrimmedUtf8Tail(bytes, keep);
    return '$_kTruncatedBanner$slice';
  }

  static List<String> _splitCommandArgs(String raw) {
    final out = <String>[];
    final buf = StringBuffer();
    var inSingle = false;
    var inDouble = false;
    var escaped = false;
    var hasToken = false;

    for (var i = 0; i < raw.length; i++) {
      final ch = raw[i];
      if (escaped) {
        buf.write(ch);
        escaped = false;
        hasToken = true;
        continue;
      }
      if (ch == r'\' && !inSingle) {
        escaped = true;
        hasToken = true;
        continue;
      }
      if (ch == "'" && !inDouble) {
        inSingle = !inSingle;
        hasToken = true;
        continue;
      }
      if (ch == '"' && !inSingle) {
        inDouble = !inDouble;
        hasToken = true;
        continue;
      }
      if (!inSingle && !inDouble && (ch == ' ' || ch == '\t')) {
        if (hasToken) {
          out.add(buf.toString());
          buf.clear();
          hasToken = false;
        }
        continue;
      }
      buf.write(ch);
      hasToken = true;
    }
    if (hasToken) out.add(buf.toString());
    return out;
  }

  static Future<void> _killProcessTree(Process process) async {
    final rootPid = process.pid;
    if (Platform.isWindows) {
      try {
        await Process.run('taskkill', ['/F', '/T', '/PID', '$rootPid'])
            .timeout(const Duration(seconds: 3));
      } catch (_) {}
      process.kill(ProcessSignal.sigkill);
      return;
    }

    final descendants = <int>[];
    try {
      if (Platform.isLinux || Platform.isAndroid) {
        descendants.addAll(await _collectDescendantsFromProc(rootPid));
      } else if (Platform.isMacOS) {
        descendants.addAll(await _collectDescendantsFromPs(rootPid));
      }
    } catch (_) {}

    for (final pid in descendants.reversed) {
      try {
        Process.killPid(pid, ProcessSignal.sigkill);
      } catch (_) {}
    }
    try {
      process.kill(ProcessSignal.sigkill);
    } catch (_) {}
  }

  static Future<List<int>> _collectDescendantsFromProc(int rootPid) async {
    final childrenByParent = <int, List<int>>{};
    final procDir = Directory('/proc');
    if (!await procDir.exists()) return const [];

    await for (final entry in procDir.list(followLinks: false)) {
      final pid = int.tryParse(_basename(entry.path));
      if (pid == null) continue;
      try {
        final stat = await File('/proc/$pid/stat').readAsString();
        final rparen = stat.lastIndexOf(')');
        if (rparen < 0) continue;
        final rest = stat.substring(rparen + 2).split(' ');
        if (rest.length < 2) continue;
        final ppid = int.tryParse(rest[1]);
        if (ppid != null) {
          childrenByParent.putIfAbsent(ppid, () => <int>[]).add(pid);
        }
      } catch (_) {}
    }

    return _bfsDescendants(rootPid, childrenByParent);
  }

  static Future<List<int>> _collectDescendantsFromPs(int rootPid) async {
    final childrenByParent = <int, List<int>>{};
    final res = await Process.run('ps', const ['-Ao', 'pid=,ppid='])
        .timeout(const Duration(seconds: 2));
    if (res.exitCode != 0) return const [];
    for (final line in res.stdout.toString().split('\n')) {
      final parts = line.trim().split(RegExp(r'\s+'));
      if (parts.length < 2) continue;
      final pid = int.tryParse(parts[0]);
      final ppid = int.tryParse(parts[1]);
      if (pid != null && ppid != null) {
        childrenByParent.putIfAbsent(ppid, () => <int>[]).add(pid);
      }
    }
    return _bfsDescendants(rootPid, childrenByParent);
  }

  static List<int> _bfsDescendants(
    int rootPid,
    Map<int, List<int>> childrenByParent,
  ) {
    final result = <int>[];
    final queue = <int>[rootPid];
    final seen = <int>{rootPid};
    while (queue.isNotEmpty) {
      final cur = queue.removeAt(0);
      final kids = childrenByParent[cur];
      if (kids == null) continue;
      for (final kid in kids) {
        if (seen.add(kid)) {
          result.add(kid);
          queue.add(kid);
        }
      }
    }
    return result;
  }
}

String _decodeTrimmedUtf8Tail(List<int> bytes, int maxTailBytes) {
  if (bytes.length <= maxTailBytes) {
    return utf8.decode(bytes, allowMalformed: true);
  }
  var start = bytes.length - maxTailBytes;
  // Advance past UTF-8 continuation bytes (10xxxxxx) so we start on a valid scalar boundary.
  while (start < bytes.length && (bytes[start] & 0xC0) == 0x80) {
    start++;
  }
  return utf8.decode(bytes.sublist(start), allowMalformed: true);
}

class _TailByteBuffer {
  _TailByteBuffer(this.maxBytes);

  final int maxBytes;
  final List<int> _bytes = <int>[];
  bool _truncated = false;

  void addString(String text) {
    if (text.isEmpty) return;
    final encoded = utf8.encode(text);
    _bytes.addAll(encoded);
    if (_bytes.length > maxBytes) {
      _truncated = true;
      final drop = _bytes.length - maxBytes;
      _bytes.removeRange(0, drop);
    }
  }

  String buildText() {
    if (!_truncated) {
      return utf8.decode(_bytes, allowMalformed: true);
    }
    final bannerBytes = utf8.encode(_kTruncatedBanner);
    final keep = math.max(0, maxBytes - bannerBytes.length);
    final tail = _decodeTrimmedUtf8Tail(_bytes, keep);
    return '$_kTruncatedBanner$tail';
  }
}

/// Incremental pure-Dart SHA-256 implementation (FIPS 180-4) using constants
/// derived directly from square/cube roots of the first primes.
class _Sha256Sink {
  _Sha256Sink() {
    _state.setAll(0, _initialState);
  }

  static final Uint32List _initialState = _computeInitialState();
  static final Uint32List _roundConstants = _computeRoundConstants();

  final Uint32List _state = Uint32List(8);
  final Uint8List _block = Uint8List(64);
  int _blockLen = 0;
  int _totalBytes = 0;

  static List<int> _firstNPrimes(int count) {
    final primes = <int>[];
    var candidate = 2;
    while (primes.length < count) {
      var isPrime = true;
      for (final p in primes) {
        if (p * p > candidate) break;
        if (candidate % p == 0) {
          isPrime = false;
          break;
        }
      }
      if (isPrime) primes.add(candidate);
      candidate++;
    }
    return primes;
  }

  static Uint32List _computeInitialState() {
    final primes = _firstNPrimes(8);
    final out = Uint32List(8);
    for (var i = 0; i < 8; i++) {
      final root = math.sqrt(primes[i]);
      final frac = root - root.floorToDouble();
      out[i] = (frac * 4294967296.0).floor() & 0xFFFFFFFF;
    }
    return out;
  }

  static Uint32List _computeRoundConstants() {
    final primes = _firstNPrimes(64);
    final out = Uint32List(64);
    for (var i = 0; i < 64; i++) {
      final cubeRoot = math.pow(primes[i], 1.0 / 3.0).toDouble();
      final frac = cubeRoot - cubeRoot.floorToDouble();
      out[i] = (frac * 4294967296.0).floor() & 0xFFFFFFFF;
    }
    return out;
  }

  void add(List<int> data) {
    _totalBytes += data.length;
    var offset = 0;
    if (_blockLen > 0) {
      final take = math.min(64 - _blockLen, data.length);
      _block.setRange(_blockLen, _blockLen + take, data, offset);
      _blockLen += take;
      offset += take;
      if (_blockLen == 64) {
        _compress(_block);
        _blockLen = 0;
      }
    }
    while (offset + 64 <= data.length) {
      _compress(data, offset);
      offset += 64;
    }
    if (offset < data.length) {
      final rem = data.length - offset;
      _block.setRange(0, rem, data, offset);
      _blockLen = rem;
    }
  }

  String finishHex() {
    final totalBits = _totalBytes * 8;
    _block[_blockLen++] = 0x80;
    if (_blockLen > 56) {
      while (_blockLen < 64) {
        _block[_blockLen++] = 0;
      }
      _compress(_block);
      _blockLen = 0;
    }
    while (_blockLen < 56) {
      _block[_blockLen++] = 0;
    }
    final highBits = (totalBits ~/ 0x100000000) & 0xFFFFFFFF;
    final lowBits = totalBits & 0xFFFFFFFF;
    for (var i = 0; i < 4; i++) {
      _block[56 + i] = (highBits >> (24 - i * 8)) & 0xFF;
      _block[60 + i] = (lowBits >> (24 - i * 8)) & 0xFF;
    }
    _compress(_block);

    final out = StringBuffer();
    for (final word in _state) {
      out.write(word.toRadixString(16).padLeft(8, '0'));
    }
    return out.toString();
  }

  static int _rotr(int x, int n) => ((x >>> n) | (x << (32 - n))) & 0xFFFFFFFF;

  void _compress(List<int> src, [int offset = 0]) {
    final w = Uint32List(64);
    for (var i = 0; i < 16; i++) {
      final j = offset + i * 4;
      w[i] = ((src[j] & 0xFF) << 24) |
          ((src[j + 1] & 0xFF) << 16) |
          ((src[j + 2] & 0xFF) << 8) |
          (src[j + 3] & 0xFF);
    }
    for (var i = 16; i < 64; i++) {
      final s0 = _rotr(w[i - 15], 7) ^ _rotr(w[i - 15], 18) ^ (w[i - 15] >>> 3);
      final s1 = _rotr(w[i - 2], 17) ^ _rotr(w[i - 2], 19) ^ (w[i - 2] >>> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xFFFFFFFF;
    }

    var a = _state[0];
    var b = _state[1];
    var c = _state[2];
    var d = _state[3];
    var e = _state[4];
    var f = _state[5];
    var g = _state[6];
    var h = _state[7];

    for (var i = 0; i < 64; i++) {
      final s1 = _rotr(e, 6) ^ _rotr(e, 11) ^ _rotr(e, 25);
      final ch = (e & f) ^ ((~e) & g);
      final temp1 = (h + s1 + ch + _roundConstants[i] + w[i]) & 0xFFFFFFFF;
      final s0 = _rotr(a, 2) ^ _rotr(a, 13) ^ _rotr(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final temp2 = (s0 + maj) & 0xFFFFFFFF;

      h = g;
      g = f;
      f = e;
      e = (d + temp1) & 0xFFFFFFFF;
      d = c;
      c = b;
      b = a;
      a = (temp1 + temp2) & 0xFFFFFFFF;
    }

    _state[0] = (_state[0] + a) & 0xFFFFFFFF;
    _state[1] = (_state[1] + b) & 0xFFFFFFFF;
    _state[2] = (_state[2] + c) & 0xFFFFFFFF;
    _state[3] = (_state[3] + d) & 0xFFFFFFFF;
    _state[4] = (_state[4] + e) & 0xFFFFFFFF;
    _state[5] = (_state[5] + f) & 0xFFFFFFFF;
    _state[6] = (_state[6] + g) & 0xFFFFFFFF;
    _state[7] = (_state[7] + h) & 0xFFFFFFFF;
  }
}
