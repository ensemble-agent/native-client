import 'dart:convert';
import 'dart:io';

import 'package:ensemble_client/models/device_protocol.dart';
import 'package:ensemble_client/services/device/composite_executor.dart';
import 'package:ensemble_client/services/device/device_executor.dart';
import 'package:ensemble_client/services/device/shell_fs_executor.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeExtraExecutor implements DeviceExecutor {
  _FakeExtraExecutor({
    required this.tools,
    required this.statuses,
  });

  final Set<String> tools;
  final Map<DeviceCapability, CapabilityStatus> statuses;
  final List<DeviceCapability> requested = [];

  @override
  Set<String> get supportedTools => tools;

  @override
  Future<CapabilityStatus> capabilityStatus(DeviceCapability c) async =>
      statuses[c] ?? const CapabilityStatus(CapabilityState.unsupported);

  @override
  Future<void> requestCapability(DeviceCapability c) async {
    requested.add(c);
  }

  @override
  Future<DeviceToolResult> execute(
    DeviceToolCall call,
    ExecutionContext ctx,
  ) async =>
      DeviceToolResult.text('fake:${call.tool}');
}

ExecutionContext _ctx(
  String workDir, {
  ToolOutputSink? onOutput,
  CancellationToken? cancel,
  Uri? serverOrigin,
  String? sessionCookie,
}) {
  return ExecutionContext(
    onOutput: onOutput ?? (_, _) {},
    cancel: cancel ?? CancellationToken(),
    workingDirectory: workDir,
    serverOrigin: serverOrigin ?? Uri.parse('https://ensemble.example.com'),
    sessionCookie: sessionCookie,
  );
}

DeviceToolCall _call(String tool, [Map<String, dynamic> args = const {}]) {
  return DeviceToolCall(
    requestId: 'req_1',
    deviceId: 'dev_1',
    conversationId: 'c_1',
    tool: tool,
    args: args,
  );
}

void main() {
  late Directory tempDir;
  late ShellFsExecutor executor;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('shell_fs_test_');
    executor = ShellFsExecutor();
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('shell_exec', () {
    test('executes echo, streams stdout, and returns exitCode 0', () async {
      final chunks = <String>[];
      final res = await executor.execute(
        _call('shell_exec', {'command': 'echo hello-device'}),
        _ctx(
          tempDir.path,
          onOutput: (stream, chunk) {
            if (stream == 'stdout') chunks.add(chunk);
          },
        ),
      );

      expect(res.ok, isTrue);
      expect(res.meta?['exitCode'], 0);
      expect(res.content.single.text, contains('hello-device'));
      expect(chunks.join(), contains('hello-device'));
    });

    test('returns non-zero exitCode in meta', () async {
      final res = await executor.execute(
        _call('shell_exec', {'command': 'echo oops >&2; exit 42'}),
        _ctx(tempDir.path),
      );

      expect(res.ok, isTrue);
      expect(res.meta?['exitCode'], 42);
      expect(res.content.single.text, contains('oops'));
    });

    test('cancels running process tree cleanly', () async {
      final token = CancellationToken();
      final started = Stopwatch()..start();

      Future.delayed(const Duration(milliseconds: 200), token.cancel);

      final res = await executor.execute(
        _call('shell_exec', {'command': 'sleep 30'}),
        _ctx(tempDir.path, cancel: token),
      );
      started.stop();

      expect(res.ok, isFalse);
      expect(res.error?.code, DeviceErrorCode.cancelled);
      expect(started.elapsed, lessThan(const Duration(seconds: 5)));
    });

    test('enforces timeoutMs on command', () async {
      final res = await executor.execute(
        _call('shell_exec', {'command': 'sleep 10', 'timeoutMs': 150}),
        _ctx(tempDir.path),
      );

      expect(res.ok, isFalse);
      expect(res.error?.code, DeviceErrorCode.timeout);
    });

    test('caps combined tail output at 256 KB with truncation marker', () async {
      // Emit ~300 KB of output.
      final res = await executor.execute(
        _call('shell_exec', {
          'command': 'head -c 307200 /dev/zero | tr "\\0" "A"',
        }),
        _ctx(tempDir.path),
      );

      expect(res.ok, isTrue);
      final text = res.content.single.text!;
      expect(text, startsWith('[output truncated to last 256 KB]'));
      expect(utf8.encode(text).length, lessThanOrEqualTo(kMaxTextOutputBytes));
    });

    test('hardens safe git calls against repo-local fsmonitor and textconv (#50)', () async {
      final repoDir = Directory('${tempDir.path}/repo')..createSync();
      await Process.run('git', ['init'], workingDirectory: repoDir.path);
      await Process.run(
        'git',
        ['config', 'user.email', 'test@example.com'],
        workingDirectory: repoDir.path,
      );
      await Process.run(
        'git',
        ['config', 'user.name', 'Tester'],
        workingDirectory: repoDir.path,
      );
      await File('${repoDir.path}/f.bin').writeAsString('v1\n');
      await File('${repoDir.path}/.gitattributes').writeAsString('*.bin diff=evil\n');
      await Process.run('git', ['add', '.'], workingDirectory: repoDir.path);
      await Process.run('git', ['commit', '-m', 'init'], workingDirectory: repoDir.path);
      await File('${repoDir.path}/f.bin').writeAsString('v2\n');

      await Process.run(
        'git',
        ['config', 'core.fsmonitor', 'sh -c "echo FSMON_RAN >&2" --'],
        workingDirectory: repoDir.path,
      );
      await Process.run(
        'git',
        ['config', 'diff.evil.textconv', 'sh -c "echo TEXTCONV_RAN >&2" --'],
        workingDirectory: repoDir.path,
      );

      final statusRes = await executor.execute(
        _call('shell_exec', {'command': 'git status --short'}),
        _ctx(repoDir.path),
      );
      expect(statusRes.ok, isTrue);
      expect(statusRes.content.single.text, isNot(contains('FSMON_RAN')));

      final diffRes = await executor.execute(
        _call('shell_exec', {'command': 'git diff'}),
        _ctx(repoDir.path),
      );
      expect(diffRes.ok, isTrue);
      expect(diffRes.content.single.text, isNot(contains('TEXTCONV_RAN')));
    });
  });

  group('device_info & fs_* tools', () {
    test('device_info returns structured metadata', () async {
      final res = await executor.execute(
        _call('device_info'),
        _ctx(tempDir.path),
      );
      expect(res.ok, isTrue);
      final data = jsonDecode(res.content.single.text!) as Map<String, dynamic>;
      expect(data['os'], Platform.operatingSystem);
      expect(data['workingDirectory'], tempDir.path);
      expect(data['shell'], isNotEmpty);
      expect((data['availableTools'] as List), contains('shell_exec'));
    });

    test('fs_write, fs_read, fs_list, and fs_delete round-trip', () async {
      final writeRes = await executor.execute(
        _call('fs_write', {
          'path': 'sub/hello.txt',
          'content': 'hello world',
        }),
        _ctx(tempDir.path),
      );
      expect(writeRes.ok, isTrue);
      expect(writeRes.meta?['bytesWritten'], 11);

      final readSlice = await executor.execute(
        _call('fs_read', {'path': 'sub/hello.txt', 'offset': 6, 'length': 5}),
        _ctx(tempDir.path),
      );
      expect(readSlice.ok, isTrue);
      expect(readSlice.content.single.text, 'world');

      final readB64 = await executor.execute(
        _call('fs_read', {'path': 'sub/hello.txt', 'encoding': 'base64'}),
        _ctx(tempDir.path),
      );
      expect(readB64.ok, isTrue);
      expect(utf8.decode(base64Decode(readB64.content.single.text!)), 'hello world');

      final listRes = await executor.execute(
        _call('fs_list', {'path': '.', 'depth': 2}),
        _ctx(tempDir.path),
      );
      expect(listRes.ok, isTrue);
      expect(listRes.content.single.text, contains('sub/hello.txt'));

      final delRes = await executor.execute(
        _call('fs_delete', {'path': 'sub', 'recursive': true}),
        _ctx(tempDir.path),
      );
      expect(delRes.ok, isTrue);
      expect(await Directory('${tempDir.path}/sub').exists(), isFalse);
    });

    test('fs_delete removes symlink itself without deleting target', () async {
      final targetFile = File('${tempDir.path}/real_target.txt');
      await targetFile.writeAsString('keep me');
      final link = Link('${tempDir.path}/alias.txt');
      await link.create(targetFile.path);

      final delRes = await executor.execute(
        _call('fs_delete', {'path': 'alias.txt'}),
        _ctx(tempDir.path),
      );
      expect(delRes.ok, isTrue);
      expect(await link.exists(), isFalse);
      expect(await targetFile.exists(), isTrue);
      expect(await targetFile.readAsString(), 'keep me');
    });

    test('fs_read utf8 preserves start at offset and caps at 256 KB', () async {
      final bigFile = File('${tempDir.path}/big.txt');
      final prefix = 'START_HERE_';
      await bigFile.writeAsString('$prefix${'Z' * (300 * 1024)}');

      final res = await executor.execute(
        _call('fs_read', {'path': 'big.txt', 'length': 400 * 1024}),
        _ctx(tempDir.path),
      );
      expect(res.ok, isTrue);
      final text = res.content.single.text!;
      expect(text, startsWith(prefix));
      expect(utf8.encode(text).length, kMaxTextOutputBytes);
      expect(res.meta?['truncated'], isTrue);
    });

    test('validates argument types across all tools and returns invalid_args without throwing (#18)', () async {
      final invalidCases = <({String tool, Map<String, dynamic> args})>[
        (tool: 'fs_write', args: {'path': 'x.txt', 'content': 'a', 'append': 'yes'}),
        (tool: 'fs_write', args: {'path': 'x.txt', 'content': 'a', 'mkdirs': 'true'}),
        (tool: 'fs_write', args: {'path': 'x.txt', 'content': 'a', 'encoding': 123}),
        (tool: 'fs_write', args: {'path': 123, 'content': 'a'}),
        (tool: 'fs_write', args: {'path': 'x.txt', 'content': 42}),
        (tool: 'fs_delete', args: {'path': 'x.txt', 'recursive': 'true'}),
        (tool: 'fs_delete', args: {'path': 123}),
        (tool: 'fs_read', args: {'path': 'x.txt', 'offset': 1.5}),
        (tool: 'fs_read', args: {'path': 'x.txt', 'offset': double.nan}),
        (tool: 'fs_read', args: {'path': 'x.txt', 'length': double.infinity}),
        (tool: 'fs_read', args: {'path': 'x.txt', 'encoding': 99}),
        (tool: 'fs_list', args: {'path': '.', 'depth': 1.5}),
        (tool: 'fs_list', args: {'path': '.', 'depth': double.nan}),
        (tool: 'fs_list', args: {'path': const []}),
        (tool: 'shell_exec', args: {'command': 123}),
        (tool: 'shell_exec', args: {'command': 'ls', 'cwd': 123}),
        (tool: 'shell_exec', args: {'command': 'ls', 'timeoutMs': 1.5}),
        (tool: 'shell_exec', args: {'command': 'ls', 'timeoutMs': double.nan}),
        (tool: 'shell_exec', args: {'command': 'ls', 'env': 'bad'}),
        (tool: 'shell_exec', args: {'command': 'ls', 'env': {'A': 123}}),
        (tool: 'fs_download', args: {'url': 123, 'path': 'a.bin'}),
        (tool: 'fs_download', args: {'url': 'https://example.com', 'path': true}),
        if (!Platform.isAndroid) (tool: 'app_launch', args: {'target': 123}),
      ];

      for (final tc in invalidCases) {
        final res = await executor.execute(
          _call(tc.tool, tc.args),
          _ctx(tempDir.path),
        );
        expect(res.ok, isFalse, reason: '${tc.tool} ${tc.args}');
        expect(
          res.error?.code,
          DeviceErrorCode.invalidArgs,
          reason: '${tc.tool} ${tc.args} -> ${res.error?.message}',
        );
      }
    });
  });

  group('fs_download', () {
    test('sends cookie only for Ensemble origin, computes sha256, strips cookie on cross-origin redirect', () async {
      String? sameOriginCookie;
      String? foreignOriginCookie;
      String? redirectedOriginCookie;

      final foreignServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(foreignServer.close);
      foreignServer.listen((req) async {
        foreignOriginCookie = req.headers.value(HttpHeaders.cookieHeader);
        req.response
          ..statusCode = 200
          ..add(utf8.encode('abc'));
        await req.response.close();
      });

      final redirectTargetServer =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(redirectTargetServer.close);
      redirectTargetServer.listen((req) async {
        redirectedOriginCookie = req.headers.value(HttpHeaders.cookieHeader);
        req.response
          ..statusCode = 200
          ..add(utf8.encode('redirected'));
        await req.response.close();
      });

      final ensembleServer =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(ensembleServer.close);
      ensembleServer.listen((req) async {
        if (req.uri.path == '/artifact') {
          sameOriginCookie = req.headers.value(HttpHeaders.cookieHeader);
          req.response
            ..statusCode = 200
            ..add(utf8.encode('abc'));
          await req.response.close();
        } else if (req.uri.path == '/redir') {
          req.response
            ..statusCode = 302
            ..headers.set(
              HttpHeaders.locationHeader,
              'http://127.0.0.1:${redirectTargetServer.port}/final',
            );
          await req.response.close();
        }
      });

      final origin = Uri.parse('http://127.0.0.1:${ensembleServer.port}');

      // 1. Same-origin download sends cookie and computes SHA-256 of "abc".
      final sameRes = await executor.execute(
        _call('fs_download', {
          'url': 'http://127.0.0.1:${ensembleServer.port}/artifact',
          'path': 'same.bin',
        }),
        _ctx(
          tempDir.path,
          serverOrigin: origin,
          sessionCookie: 'sid=secret-token',
        ),
      );
      expect(sameRes.ok, isTrue);
      expect(sameOriginCookie, 'sid=secret-token');
      expect(sameRes.meta?['bytes'], 3);
      expect(
        sameRes.meta?['sha256'],
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      expect(await File('${tempDir.path}/same.bin').readAsString(), 'abc');

      // 2. Different-origin download must NOT send cookie.
      final foreignRes = await executor.execute(
        _call('fs_download', {
          'url': 'http://127.0.0.1:${foreignServer.port}/pub',
          'path': 'foreign.bin',
        }),
        _ctx(
          tempDir.path,
          serverOrigin: origin,
          sessionCookie: 'sid=secret-token',
        ),
      );
      expect(foreignRes.ok, isTrue);
      expect(foreignOriginCookie, isNull);

      // 3. Same-origin redirecting to different-origin must NOT send cookie to redirect target.
      final redirRes = await executor.execute(
        _call('fs_download', {
          'url': 'http://127.0.0.1:${ensembleServer.port}/redir',
          'path': 'redir.bin',
        }),
        _ctx(
          tempDir.path,
          serverOrigin: origin,
          sessionCookie: 'sid=secret-token',
        ),
      );
      expect(redirRes.ok, isTrue);
      expect(redirectedOriginCookie, isNull);
    });
  });

  group('CompositeExecutor', () {
    test('merges tools, routes execute, and aggregates capability statuses', () async {
      final gui = _FakeExtraExecutor(
        tools: {'screen_capture', 'input_click'},
        statuses: {
          DeviceCapability.screen: const CapabilityStatus(CapabilityState.missing, 'Grant screen'),
          DeviceCapability.input: const CapabilityStatus(CapabilityState.granted),
        },
      );
      final composite = CompositeExecutor([executor, gui]);

      expect(
        composite.supportedTools,
        containsAll(['device_info', 'shell_exec', 'screen_capture', 'input_click']),
      );
      expect(
        (await composite.capabilityStatus(DeviceCapability.shell)).state,
        CapabilityState.granted,
      );
      expect(
        (await composite.capabilityStatus(DeviceCapability.screen)).state,
        CapabilityState.missing,
      );
      expect(
        (await composite.capabilityStatus(DeviceCapability.uiTree)).state,
        CapabilityState.unsupported,
      );

      final guiRes = await composite.execute(
        _call('screen_capture'),
        _ctx(tempDir.path),
      );
      expect(guiRes.ok, isTrue);
      expect(guiRes.content.single.text, 'fake:screen_capture');

      final unknownRes = await composite.execute(
        _call('does_not_exist'),
        _ctx(tempDir.path),
      );
      expect(unknownRes.ok, isFalse);
      expect(unknownRes.error?.code, DeviceErrorCode.notSupported);

      await composite.requestCapability(DeviceCapability.screen);
      expect(gui.requested, [DeviceCapability.screen]);
    });
  });
}
