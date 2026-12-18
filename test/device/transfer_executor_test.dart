import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ensemble_client/models/device_protocol.dart';
import 'package:ensemble_client/services/device/composite_executor.dart';
import 'package:ensemble_client/services/device/device_executor.dart';
import 'package:ensemble_client/services/device/shell_fs_executor.dart';
import 'package:ensemble_client/services/device/tar_stream.dart';
import 'package:ensemble_client/services/device/transfer_executor.dart';
import 'package:flutter_test/flutter_test.dart';

ExecutionContext _ctx(
  String workDir, {
  Uri? serverOrigin,
  String? sessionCookie,
  CancellationToken? cancel,
}) {
  return ExecutionContext(
    onOutput: (_, _) {},
    cancel: cancel ?? CancellationToken(),
    workingDirectory: workDir,
    serverOrigin: serverOrigin ?? Uri.parse('https://ensemble.example.com'),
    sessionCookie: sessionCookie,
  );
}

DeviceToolCall _call(String tool, Map<String, dynamic> args) {
  return DeviceToolCall(
    requestId: 'req_transfer_1',
    deviceId: 'dev_1',
    conversationId: 'c_1',
    tool: tool,
    args: args,
  );
}

/// Builds a raw POSIX ustar tar archive from explicit entry descriptors so
/// tests can craft arbitrary headers (including malicious paths, symlinks,
/// FIFOs, PAX headers, GNU long names, and corrupted checksums).
Uint8List _buildRawTar(
  List<({
    String name,
    int typeFlag,
    List<int> data,
    String? prefix,
    bool corruptChecksum,
    int? sizeOverride,
    bool gnuMagic,
  })> entries, {
  bool omitEof = false,
}) {
  final out = BytesBuilder(copy: false);
  for (final e in entries) {
    final header = Uint8List(512);
    final nameBytes = utf8.encode(e.name);
    header.setRange(0, nameBytes.length.clamp(0, 100), nameBytes);
    _writeOctal(header, 100, 8, e.typeFlag == 0x35 ? 0x1ED : 0x1A4);
    _writeOctal(header, 108, 8, 0);
    _writeOctal(header, 116, 8, 0);
    final size = e.sizeOverride ?? e.data.length;
    _writeOctal(header, 124, 12, size);
    _writeOctal(header, 136, 12, 1700000000);
    for (var i = 148; i < 156; i++) {
      header[i] = 0x20;
    }
    header[156] = e.typeFlag;
    header[257] = 0x75; // u
    header[258] = 0x73; // s
    header[259] = 0x74; // t
    header[260] = 0x61; // a
    header[261] = 0x72; // r
    header[262] = e.gnuMagic ? 0x20 : 0x00;
    header[263] = e.gnuMagic ? 0x20 : 0x30;
    header[264] = e.gnuMagic ? 0x00 : 0x30;
    if (e.prefix != null) {
      final pBytes = utf8.encode(e.prefix!);
      header.setRange(345, 345 + pBytes.length.clamp(0, 155), pBytes);
    }
    var sum = 0;
    for (var i = 0; i < 512; i++) {
      sum += header[i];
    }
    if (e.corruptChecksum) sum += 1;
    final chk = sum.toRadixString(8).padLeft(6, '0');
    for (var i = 0; i < 6; i++) {
      header[148 + i] = chk.codeUnitAt(i);
    }
    header[154] = 0x00;
    header[155] = 0x20;

    out.add(header);
    if (e.data.isNotEmpty) {
      out.add(e.data);
      final rem = e.data.length % 512;
      if (rem != 0) {
        out.add(Uint8List(512 - rem));
      }
    }
  }
  if (!omitEof) {
    out.add(Uint8List(1024));
  }
  return out.takeBytes();
}

void _writeOctal(Uint8List dst, int offset, int length, int value) {
  final digits = length - 1;
  final s = value.toRadixString(8).padLeft(digits, '0');
  for (var i = 0; i < digits; i++) {
    dst[offset + i] = s.codeUnitAt(i);
  }
  dst[offset + digits] = 0;
}

List<int> _paxRecord(String key, String value) {
  final body = utf8.encode(' $key=$value\n');
  var len = body.length + 1;
  while (true) {
    final prefix = ascii.encode('$len');
    if (prefix.length + body.length == len) {
      return <int>[...prefix, ...body];
    }
    len = prefix.length + body.length;
  }
}

void main() {
  late Directory tempDir;
  late TransferExecutor executor;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('transfer_executor_test_');
    executor = TransferExecutor();
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('resolveTransferUrl', () {
    test('resolves relative transfer URLs against base URL and preserves base path', () {
      expect(
        resolveTransferUrl(
          '/api/device-transfers/abc_123',
          Uri.parse('https://ensemble.example.com'),
        ).toString(),
        'https://ensemble.example.com/api/device-transfers/abc_123',
      );
      expect(
        resolveTransferUrl(
          '/api/device-transfers/tok?v=1',
          Uri.parse('https://ensemble.example.com/app/'),
        ).toString(),
        'https://ensemble.example.com/app/api/device-transfers/tok?v=1',
      );
      expect(
        resolveTransferUrl(
          '/api/device-transfers/tok',
          Uri.parse('http://127.0.0.1:8080/sub'),
        ).toString(),
        'http://127.0.0.1:8080/sub/api/device-transfers/tok',
      );
    });

    test('accepts same-origin absolute URLs and handles default ports', () {
      expect(
        resolveTransferUrl(
          'https://ensemble.example.com:443/api/device-transfers/tok',
          Uri.parse('https://ensemble.example.com'),
        ).toString(),
        'https://ensemble.example.com/api/device-transfers/tok',
      );
    });

    test('rejects unsafe, cross-origin, and malformed URLs without leaking token', () {
      const token = 'SECRET_TOKEN_XYZ';
      final origin = Uri.parse('https://ensemble.example.com');
      final badUrls = [
        '',
        '   ',
        'api/device-transfers/$token',
        '//evil.example.com/api/device-transfers/$token',
        'https://evil.example.com/api/device-transfers/$token',
        'http://ensemble.example.com/api/device-transfers/$token',
        'file:///etc/passwd',
        'https://user:pass@ensemble.example.com/api/device-transfers/$token',
        '/api/device-transfers/../$token',
        '/api/device-transfers/%2e%2e/$token',
        '/api/device-transfers/..%2f..%2fadmin',
        '/api/device-transfers/%2e%2e%2fsecret',
        '/api/device-transfers/$token%2fsub',
        '/api/device-transfers/$token%2Fsub',
        '/api/device-transfers/$token%5csub',
        '/api/device-transfers/$token/extra',
        '/api/device-transfers/',
        '/api/device-transfers/$token.dot',
        '/api/other/$token',
        'https://ensemble.example.com/api/device-transfers/%2e%2e%2f$token',
        'https://ensemble.example.com/api/device-transfers/..%2f$token',
        'https://ensemble.example.com/api/other/$token',
        r'/api\device-transfers/' + token,
      ];

      for (final bad in badUrls) {
        expect(
          () => resolveTransferUrl(bad, origin),
          throwsA(
            isA<TransferUrlException>().having(
              (e) => e.message,
              'message',
              isNot(contains(token)),
            ),
          ),
          reason: 'Expected rejection for: $bad',
        );
      }

      expect(
        () => resolveTransferUrl('/api/device-transfers/$token', Uri()),
        throwsA(isA<TransferUrlException>()),
      );
    });
  });

  group('validateTarEntryPath', () {
    test('normalizes safe relative paths', () {
      expect(validateTarEntryPath(''), isEmpty);
      expect(validateTarEntryPath('.'), isEmpty);
      expect(validateTarEntryPath('./'), isEmpty);
      expect(validateTarEntryPath('./a/b/file.txt'), ['a', 'b', 'file.txt']);
      expect(validateTarEntryPath('dir/sub/'), ['dir', 'sub']);
    });

    test('rejects absolute paths, .. segments, drive prefixes, backslashes, and NUL', () {
      const bad = [
        '/etc/passwd',
        '//etc/passwd',
        '../escape',
        'a/../../escape',
        'a/../b',
        '..',
        r'a\b\c',
        r'\windows\system32',
        'C:foo',
        'C:/foo',
        'good/bad\x00name',
      ];
      for (final p in bad) {
        expect(
          () => validateTarEntryPath(p),
          throwsA(isA<TarPathException>()),
          reason: 'Expected rejection for path: $p',
        );
      }
    });
  });

  group('fs_transfer_download (file)', () {
    test('streams file, sends cookie, writes atomically, and returns JSON result', () async {
      String? seenCookie;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) async {
        seenCookie = req.headers.value(HttpHeaders.cookieHeader);
        expect(req.method, 'GET');
        expect(req.uri.path, '/api/device-transfers/dl_tok_1');
        req.response
          ..statusCode = 200
          ..headers.set(HttpHeaders.contentTypeHeader, 'application/octet-stream')
          ..headers.set(kTransferKindHeader, 'file')
          ..contentLength = 12
          ..add(utf8.encode('hello world!'));
        await req.response.close();
      });

      final origin = Uri.parse('http://127.0.0.1:${server.port}');
      final res = await executor.execute(
        _call('fs_transfer_download', {
          'url': '/api/device-transfers/dl_tok_1',
          'path': 'nested/out.txt',
          'kind': 'file',
          'overwrite': false,
          'maxBytes': 100,
        }),
        _ctx(tempDir.path, serverOrigin: origin, sessionCookie: 'sid=abc'),
      );

      expect(res.ok, isTrue, reason: res.error?.message);
      expect(seenCookie, 'sid=abc');
      final body = jsonDecode(res.content.single.text!) as Map<String, dynamic>;
      expect(body['bytes'], 12);
      expect(body['files'], 1);
      expect(body['path'], '${tempDir.path}/nested/out.txt');
      expect(await File('${tempDir.path}/nested/out.txt').readAsString(), 'hello world!');
      // No leftover temp files.
      final leftover = await Directory('${tempDir.path}/nested')
          .list()
          .where((e) => e.path.contains('.ensemble-dl-'))
          .toList();
      expect(leftover, isEmpty);
    });

    test('returns already_exists before hitting server when overwrite is false', () async {
      var requests = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) async {
        requests++;
        req.response.statusCode = 200;
        await req.response.close();
      });

      final existing = File('${tempDir.path}/exists.txt');
      await existing.writeAsString('original');

      final origin = Uri.parse('http://127.0.0.1:${server.port}');
      final res = await executor.execute(
        _call('fs_transfer_download', {
          'url': '/api/device-transfers/dl_tok_2',
          'path': 'exists.txt',
          'kind': 'file',
          'overwrite': false,
          'maxBytes': 100,
        }),
        _ctx(tempDir.path, serverOrigin: origin),
      );

      expect(res.ok, isFalse);
      expect(res.error?.code, DeviceErrorCode.alreadyExists);
      expect(requests, 0);
      expect(await existing.readAsString(), 'original');
    });

    test('replaces existing file when overwrite is true', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) async {
        req.response
          ..statusCode = 200
          ..headers.set(kTransferKindHeader, 'file')
          ..add(utf8.encode('replaced'));
        await req.response.close();
      });

      final target = File('${tempDir.path}/exists.txt');
      await target.writeAsString('old');

      final origin = Uri.parse('http://127.0.0.1:${server.port}');
      final res = await executor.execute(
        _call('fs_transfer_download', {
          'url': '/api/device-transfers/dl_tok_ow',
          'path': 'exists.txt',
          'kind': 'file',
          'overwrite': true,
          'maxBytes': 100,
        }),
        _ctx(tempDir.path, serverOrigin: origin),
      );

      expect(res.ok, isTrue);
      expect(await target.readAsString(), 'replaced');
    });

    test('enforces maxBytes from Content-Length and streaming body without leaving temp files', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) async {
        if (req.uri.path.endsWith('/cl')) {
          req.response
            ..statusCode = 200
            ..contentLength = 20
            ..add(Uint8List(20));
          await req.response.close();
        } else {
          // Chunked (no Content-Length) exceeding limit mid-stream.
          req.response
            ..statusCode = 200
            ..bufferOutput = false;
          req.response.add(Uint8List(6));
          await req.response.flush();
          req.response.add(Uint8List(6));
          await req.response.flush();
          await req.response.close();
        }
      });

      final origin = Uri.parse('http://127.0.0.1:${server.port}');

      final clRes = await executor.execute(
        _call('fs_transfer_download', {
          'url': '/api/device-transfers/cl',
          'path': 'big_cl.bin',
          'kind': 'file',
          'overwrite': false,
          'maxBytes': 10,
        }),
        _ctx(tempDir.path, serverOrigin: origin),
      );
      expect(clRes.ok, isFalse);
      expect(clRes.error?.code, DeviceErrorCode.executionFailed);
      expect(await File('${tempDir.path}/big_cl.bin').exists(), isFalse);

      final streamRes = await executor.execute(
        _call('fs_transfer_download', {
          'url': '/api/device-transfers/stream',
          'path': 'big_stream.bin',
          'kind': 'file',
          'overwrite': false,
          'maxBytes': 10,
        }),
        _ctx(tempDir.path, serverOrigin: origin),
      );
      expect(streamRes.ok, isFalse);
      expect(streamRes.error?.code, DeviceErrorCode.executionFailed);
      expect(await File('${tempDir.path}/big_stream.bin').exists(), isFalse);

      final leftovers = await tempDir.list().toList();
      expect(leftovers, isEmpty);
    });

    test('never leaks transfer token on HTTP errors or cross-origin redirects', () async {
      const secretTok = 'SUPER_SECRET_TRANSFER_TOKEN_9876';
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) async {
        if (req.uri.path.contains('/redirect')) {
          req.response
            ..statusCode = 302
            ..headers.set(HttpHeaders.locationHeader, 'http://evil.example.com/x');
          await req.response.close();
          return;
        }
        req.response.statusCode = 403;
        await req.response.close();
      });

      final origin = Uri.parse('http://127.0.0.1:${server.port}');
      final errRes = await executor.execute(
        _call('fs_transfer_download', {
          'url': '/api/device-transfers/$secretTok',
          'path': 'x.bin',
          'kind': 'file',
          'overwrite': false,
          'maxBytes': 100,
        }),
        _ctx(tempDir.path, serverOrigin: origin),
      );
      expect(errRes.ok, isFalse);
      expect(errRes.error?.message, isNot(contains(secretTok)));

      final redirRes = await executor.execute(
        _call('fs_transfer_download', {
          'url': '/api/device-transfers/redirect_$secretTok',
          'path': 'x.bin',
          'kind': 'file',
          'overwrite': false,
          'maxBytes': 100,
        }),
        _ctx(tempDir.path, serverOrigin: origin),
      );
      expect(redirRes.ok, isFalse);
      expect(redirRes.error?.message, isNot(contains(secretTok)));
    });
  });

  group('fs_transfer_download (tar) safety & limits', () {
    test('extracts regular files, directories, ustar prefix, PAX path, GNU longname, and skips non-regular entries', () async {
      final paxData = _paxRecord('path', 'pax-dir/héllo-world.txt');
      final longNameBytes = utf8.encode('gnu-dir/long-name-file.txt\x00');
      final tarBytes = _buildRawTar([
        (
          name: 'sub/',
          typeFlag: 0x35,
          data: const [],
          prefix: null,
          corruptChecksum: false,
          sizeOverride: null,
          gnuMagic: false,
        ),
        (
          name: 'a.txt',
          typeFlag: 0x30,
          data: utf8.encode('alpha'),
          prefix: 'sub',
          corruptChecksum: false,
          sizeOverride: null,
          gnuMagic: false,
        ),
        (
          name: 'link_to_etc',
          typeFlag: 0x32, // symlink
          data: const [],
          prefix: null,
          corruptChecksum: false,
          sizeOverride: null,
          gnuMagic: false,
        ),
        (
          name: 'my_fifo',
          typeFlag: 0x36, // FIFO
          data: const [],
          prefix: null,
          corruptChecksum: false,
          sizeOverride: null,
          gnuMagic: false,
        ),
        (
          name: 'PaxHeader/entry',
          typeFlag: 0x78, // 'x'
          data: paxData,
          prefix: null,
          corruptChecksum: false,
          sizeOverride: null,
          gnuMagic: false,
        ),
        (
          name: 'fallback.txt',
          typeFlag: 0x30,
          data: utf8.encode('pax-content'),
          prefix: null,
          corruptChecksum: false,
          sizeOverride: null,
          gnuMagic: false,
        ),
        (
          name: '././@LongLink',
          typeFlag: 0x4C, // 'L'
          data: longNameBytes,
          prefix: null,
          corruptChecksum: false,
          sizeOverride: null,
          gnuMagic: true,
        ),
        (
          name: 'truncated',
          typeFlag: 0x30,
          data: utf8.encode('gnu-content'),
          prefix: null,
          corruptChecksum: false,
          sizeOverride: null,
          gnuMagic: true,
        ),
      ]);

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) async {
        req.response
          ..statusCode = 200
          ..headers.set(kTransferKindHeader, 'tar')
          ..add(tarBytes);
        await req.response.close();
      });

      final origin = Uri.parse('http://127.0.0.1:${server.port}');
      final res = await executor.execute(
        _call('fs_transfer_download', {
          'url': '/api/device-transfers/tar_ok',
          'path': 'extracted',
          'kind': 'tar',
          'overwrite': false,
          'maxBytes': tarBytes.length + 1024,
        }),
        _ctx(tempDir.path, serverOrigin: origin),
      );

      expect(res.ok, isTrue, reason: res.error?.message);
      final body = jsonDecode(res.content.single.text!) as Map<String, dynamic>;
      expect(body['files'], 3);
      expect(body['skipped'], 2);
      expect(
        body['bytes'],
        'alpha'.length + 'pax-content'.length + 'gnu-content'.length,
      );
      expect(await File('${tempDir.path}/extracted/sub/a.txt').readAsString(), 'alpha');
      expect(
        await File('${tempDir.path}/extracted/pax-dir/héllo-world.txt').readAsString(),
        'pax-content',
      );
      expect(
        await File('${tempDir.path}/extracted/gnu-dir/long-name-file.txt').readAsString(),
        'gnu-content',
      );
      expect(
        FileSystemEntity.typeSync('${tempDir.path}/extracted/link_to_etc', followLinks: false),
        FileSystemEntityType.notFound,
      );
    });

    test('rejects malicious paths and leaves destination untouched', () async {
      final badTar = _buildRawTar([
        (
          name: 'ok.txt',
          typeFlag: 0x30,
          data: utf8.encode('good'),
          prefix: null,
          corruptChecksum: false,
          sizeOverride: null,
          gnuMagic: false,
        ),
        (
          name: '../evil.txt',
          typeFlag: 0x30,
          data: utf8.encode('pwn'),
          prefix: null,
          corruptChecksum: false,
          sizeOverride: null,
          gnuMagic: false,
        ),
      ]);

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) async {
        req.response
          ..statusCode = 200
          ..headers.set(kTransferKindHeader, 'tar')
          ..add(badTar);
        await req.response.close();
      });

      final origin = Uri.parse('http://127.0.0.1:${server.port}');
      final res = await executor.execute(
        _call('fs_transfer_download', {
          'url': '/api/device-transfers/bad_tar',
          'path': 'safe_dest',
          'kind': 'tar',
          'overwrite': false,
          'maxBytes': 64 * 1024,
        }),
        _ctx(tempDir.path, serverOrigin: origin),
      );

      expect(res.ok, isFalse);
      expect(res.error?.code, DeviceErrorCode.executionFailed);
      expect(await Directory('${tempDir.path}/safe_dest').exists(), isFalse);
      expect(await File('${tempDir.path}/evil.txt').exists(), isFalse);
      expect(await tempDir.list().toList(), isEmpty);
    });

    test('rejects symlink directory escape when merging with overwrite: true', () async {
      final outside = await Directory('${tempDir.path}/outside').create();
      final dest = await Directory('${tempDir.path}/dest').create();
      await Link('${dest.path}/escape').create(outside.path);

      final tarBytes = _buildRawTar([
        (
          name: 'escape/pwn.txt',
          typeFlag: 0x30,
          data: utf8.encode('nope'),
          prefix: null,
          corruptChecksum: false,
          sizeOverride: null,
          gnuMagic: false,
        ),
      ]);

      await expectLater(
        () => extractTarStream(
          Stream.value(tarBytes),
          dest.path,
          overwrite: true,
          maxBytes: 64 * 1024,
        ),
        throwsA(isA<TarPathException>()),
      );
      expect(await File('${outside.path}/pwn.txt').exists(), isFalse);
    });

    test('overwrite merge preflights all entries before committing (#78)', () async {
      // Case 1: earlier valid file + later symlink parent escape.
      final outside = await Directory('${tempDir.path}/outside_78').create();
      final dest1 = await Directory('${tempDir.path}/dest_78_link').create();
      await File('${dest1.path}/existing.txt').writeAsString('keep');
      await Link('${dest1.path}/z_escape').create(outside.path);

      final linkTar = _buildRawTar([
        (
          name: 'a_ok.txt',
          typeFlag: 0x30,
          data: utf8.encode('should-not-commit'),
          prefix: null,
          corruptChecksum: false,
          sizeOverride: null,
          gnuMagic: false,
        ),
        (
          name: 'z_escape/pwn.txt',
          typeFlag: 0x30,
          data: utf8.encode('nope'),
          prefix: null,
          corruptChecksum: false,
          sizeOverride: null,
          gnuMagic: false,
        ),
      ]);

      await expectLater(
        () => extractTarStream(
          Stream.value(linkTar),
          dest1.path,
          overwrite: true,
          maxBytes: 64 * 1024,
        ),
        throwsA(isA<TarPathException>()),
      );
      expect(await File('${dest1.path}/a_ok.txt').exists(), isFalse);
      expect(await File('${dest1.path}/existing.txt').readAsString(), 'keep');
      expect(await File('${outside.path}/pwn.txt').exists(), isFalse);

      // Case 2: earlier valid file + later file conflicting with existing dir.
      final dest2 = await Directory('${tempDir.path}/dest_78_dir').create();
      await Directory('${dest2.path}/z_dir').create();

      final dirConflictTar = _buildRawTar([
        (
          name: 'a_ok.txt',
          typeFlag: 0x30,
          data: utf8.encode('should-not-commit'),
          prefix: null,
          corruptChecksum: false,
          sizeOverride: null,
          gnuMagic: false,
        ),
        (
          name: 'z_dir',
          typeFlag: 0x30,
          data: utf8.encode('not-a-dir'),
          prefix: null,
          corruptChecksum: false,
          sizeOverride: null,
          gnuMagic: false,
        ),
      ]);

      await expectLater(
        () => extractTarStream(
          Stream.value(dirConflictTar),
          dest2.path,
          overwrite: true,
          maxBytes: 64 * 1024,
        ),
        throwsA(isA<TarFormatException>()),
      );
      expect(await File('${dest2.path}/a_ok.txt').exists(), isFalse);
      expect(await Directory('${dest2.path}/z_dir').exists(), isTrue);

      // Case 3: earlier valid file + later path traversing through existing file.
      final dest3 = await Directory('${tempDir.path}/dest_78_file').create();
      await File('${dest3.path}/z_file').writeAsString('plain-file');

      final fileParentTar = _buildRawTar([
        (
          name: 'a_ok.txt',
          typeFlag: 0x30,
          data: utf8.encode('should-not-commit'),
          prefix: null,
          corruptChecksum: false,
          sizeOverride: null,
          gnuMagic: false,
        ),
        (
          name: 'z_file/child.txt',
          typeFlag: 0x30,
          data: utf8.encode('nope'),
          prefix: null,
          corruptChecksum: false,
          sizeOverride: null,
          gnuMagic: false,
        ),
      ]);

      await expectLater(
        () => extractTarStream(
          Stream.value(fileParentTar),
          dest3.path,
          overwrite: true,
          maxBytes: 64 * 1024,
        ),
        throwsA(isA<TarFormatException>()),
      );
      expect(await File('${dest3.path}/a_ok.txt').exists(), isFalse);
      expect(await File('${dest3.path}/z_file').readAsString(), 'plain-file');
    });

    test('overwrite merge succeeds for valid tar and creates nested dirs (#78)', () async {
      final dest = await Directory('${tempDir.path}/dest_78_ok').create();
      await File('${dest.path}/replace.txt').writeAsString('old');

      final okTar = _buildRawTar([
        (
          name: 'replace.txt',
          typeFlag: 0x30,
          data: utf8.encode('new'),
          prefix: null,
          corruptChecksum: false,
          sizeOverride: null,
          gnuMagic: false,
        ),
        (
          name: 'new_sub/deep/file.txt',
          typeFlag: 0x30,
          data: utf8.encode('nested'),
          prefix: null,
          corruptChecksum: false,
          sizeOverride: null,
          gnuMagic: false,
        ),
      ]);

      final res = await extractTarStream(
        Stream.value(okTar),
        dest.path,
        overwrite: true,
        maxBytes: 64 * 1024,
      );
      expect(res.files, 2);
      expect(await File('${dest.path}/replace.txt').readAsString(), 'new');
      expect(await File('${dest.path}/new_sub/deep/file.txt').readAsString(), 'nested');
    });

    test('extracts multi-chunk tar stream faithfully with backpressure (#80)', () async {
      final payload = Uint8List.fromList(
        List<int>.generate(40 * 1024, (i) => i % 251),
      );
      final tarBytes = _buildRawTar([
        (
          name: 'chunked.bin',
          typeFlag: 0x30,
          data: payload,
          prefix: null,
          corruptChecksum: false,
          sizeOverride: null,
          gnuMagic: false,
        ),
      ]);

      Stream<List<int>> splitChunks(Uint8List data, int chunkSize) async* {
        for (var i = 0; i < data.length; i += chunkSize) {
          final end = (i + chunkSize) > data.length ? data.length : i + chunkSize;
          yield data.sublist(i, end);
        }
      }

      final dest = '${tempDir.path}/chunked_dest';
      final res = await extractTarStream(
        splitChunks(tarBytes, 333),
        dest,
        overwrite: false,
        maxBytes: tarBytes.length + 1024,
      );
      expect(res.files, 1);
      expect(res.unpackedBytes, payload.length);
      expect(await File('$dest/chunked.bin').readAsBytes(), payload);
    });

    test('tarPathBasename handles POSIX, Windows, and mixed separators', () {
      expect(tarPathBasename('a/b/c.txt'), 'c.txt');
      expect(tarPathBasename(r'C:\foo\bar\baz.txt'), 'baz.txt');
      expect(tarPathBasename(r'C:\foo/bar\baz.txt'), 'baz.txt');
      expect(tarPathBasename(r'C:/foo\bar/baz.txt'), 'baz.txt');
      expect(tarPathBasename('plain.txt'), 'plain.txt');
    });

    test('enforces maxBytes on both archive bytes and unpacked size', () async {
      final tarBytes = _buildRawTar([
        (
          name: 'one.bin',
          typeFlag: 0x30,
          data: Uint8List(600),
          prefix: null,
          corruptChecksum: false,
          sizeOverride: null,
          gnuMagic: false,
        ),
      ]);
      // Archive is 512 (hdr) + 1024 (data padded) + 1024 (eof) = 2560 bytes.
      await expectLater(
        () => extractTarStream(
          Stream.value(tarBytes),
          '${tempDir.path}/too_big',
          overwrite: false,
          maxBytes: 1000,
        ),
        throwsA(isA<TarLimitException>()),
      );
      expect(await Directory('${tempDir.path}/too_big').exists(), isFalse);

      // Corrupt checksum fails cleanly.
      final badChk = _buildRawTar([
        (
          name: 'one.bin',
          typeFlag: 0x30,
          data: utf8.encode('abc'),
          prefix: null,
          corruptChecksum: true,
          sizeOverride: null,
          gnuMagic: false,
        ),
      ]);
      await expectLater(
        () => extractTarStream(
          Stream.value(badChk),
          '${tempDir.path}/bad_chk',
          overwrite: false,
          maxBytes: 64 * 1024,
        ),
        throwsA(isA<TarFormatException>()),
      );
    });

    test('overwrite: false fails with already_exists before HTTP when dir exists', () async {
      await Directory('${tempDir.path}/existing_dir').create();
      var requests = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) async {
        requests++;
        req.response.statusCode = 200;
        await req.response.close();
      });

      final origin = Uri.parse('http://127.0.0.1:${server.port}');
      final res = await executor.execute(
        _call('fs_transfer_download', {
          'url': '/api/device-transfers/tar_exists',
          'path': 'existing_dir',
          'kind': 'tar',
          'overwrite': false,
          'maxBytes': 64 * 1024,
        }),
        _ctx(tempDir.path, serverOrigin: origin),
      );
      expect(res.ok, isFalse);
      expect(res.error?.code, DeviceErrorCode.alreadyExists);
      expect(requests, 0);
    });
  });

  group('fs_transfer_upload & round-trip', () {
    test('uploads regular file with headers, cookie, and enforces maxBytes before HTTP', () async {
      String? seenKind;
      String? seenCookie;
      String? seenContentType;
      Uint8List? receivedBody;
      var requestCount = 0;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) async {
        requestCount++;
        seenKind = req.headers.value(kTransferKindHeader);
        seenCookie = req.headers.value(HttpHeaders.cookieHeader);
        seenContentType = req.headers.value(HttpHeaders.contentTypeHeader);
        final builder = BytesBuilder(copy: false);
        await for (final chunk in req) {
          builder.add(chunk);
        }
        receivedBody = builder.takeBytes();
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'bytes': receivedBody!.length}));
        await req.response.close();
      });

      final src = File('${tempDir.path}/upload.bin');
      await src.writeAsString('payload-12345');
      final origin = Uri.parse('http://127.0.0.1:${server.port}');

      // Oversized fails fast BEFORE hitting server.
      final bigRes = await executor.execute(
        _call('fs_transfer_upload', {
          'url': '/api/device-transfers/up_big',
          'path': 'upload.bin',
          'maxBytes': 5,
        }),
        _ctx(tempDir.path, serverOrigin: origin),
      );
      expect(bigRes.ok, isFalse);
      expect(bigRes.error?.code, DeviceErrorCode.executionFailed);
      expect(requestCount, 0);

      // Valid upload succeeds.
      final okRes = await executor.execute(
        _call('fs_transfer_upload', {
          'url': '/api/device-transfers/up_ok',
          'path': 'upload.bin',
          'maxBytes': 1024,
        }),
        _ctx(tempDir.path, serverOrigin: origin, sessionCookie: 'sid=upcookie'),
      );
      expect(okRes.ok, isTrue, reason: okRes.error?.message);
      expect(requestCount, 1);
      expect(seenKind, 'file');
      expect(seenCookie, 'sid=upcookie');
      expect(seenContentType, 'application/octet-stream');
      expect(utf8.decode(receivedBody!), 'payload-12345');
      final body = jsonDecode(okRes.content.single.text!) as Map<String, dynamic>;
      expect(body, {'kind': 'file', 'bytes': 13, 'files': 1});
    });

    test('uploads directory as tar (skipping symlinks, handling UTF-8 & long paths) and round-trips through download', () async {
      final srcDir = await Directory('${tempDir.path}/src_dir').create();
      await File('${srcDir.path}/root.txt').writeAsString('root-data');
      await Directory('${srcDir.path}/nested/café').create(recursive: true);
      await File('${srcDir.path}/nested/café/file.txt').writeAsString('unicode-data');
      final longSeg = 'a' * 120;
      await Directory('${srcDir.path}/$longSeg').create(recursive: true);
      await File('${srcDir.path}/$longSeg/deep.txt').writeAsString('deep-data');
      await Link('${srcDir.path}/sym.txt').create('${srcDir.path}/root.txt');

      Uint8List? capturedTar;
      String? capturedKind;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) async {
        if (req.method == 'PUT') {
          capturedKind = req.headers.value(kTransferKindHeader);
          final b = BytesBuilder(copy: false);
          await for (final chunk in req) {
            b.add(chunk);
          }
          capturedTar = b.takeBytes();
          req.response
            ..statusCode = 200
            ..write(jsonEncode({'bytes': capturedTar!.length}));
          await req.response.close();
        } else {
          req.response
            ..statusCode = 200
            ..headers.set(kTransferKindHeader, 'tar')
            ..contentLength = capturedTar!.length
            ..add(capturedTar!);
          await req.response.close();
        }
      });

      final origin = Uri.parse('http://127.0.0.1:${server.port}');
      final upRes = await executor.execute(
        _call('fs_transfer_upload', {
          'url': '/api/device-transfers/up_dir',
          'path': 'src_dir',
          'maxBytes': 1024 * 1024,
        }),
        _ctx(tempDir.path, serverOrigin: origin),
      );
      expect(upRes.ok, isTrue, reason: upRes.error?.message);
      expect(capturedKind, 'tar');
      final upBody = jsonDecode(upRes.content.single.text!) as Map<String, dynamic>;
      expect(upBody['kind'], 'directory');
      expect(upBody['files'], 3);
      expect(upBody['skipped'], 1);

      final dlRes = await executor.execute(
        _call('fs_transfer_download', {
          'url': '/api/device-transfers/dl_dir',
          'path': 'dst_dir',
          'kind': 'tar',
          'overwrite': false,
          'maxBytes': 1024 * 1024,
        }),
        _ctx(tempDir.path, serverOrigin: origin),
      );
      expect(dlRes.ok, isTrue, reason: dlRes.error?.message);
      expect(await File('${tempDir.path}/dst_dir/root.txt').readAsString(), 'root-data');
      expect(
        await File('${tempDir.path}/dst_dir/nested/café/file.txt').readAsString(),
        'unicode-data',
      );
      expect(
        await File('${tempDir.path}/dst_dir/$longSeg/deep.txt').readAsString(),
        'deep-data',
      );
      expect(
        FileSystemEntity.typeSync('${tempDir.path}/dst_dir/sym.txt', followLinks: false),
        FileSystemEntityType.notFound,
      );
    });

    test('handles HTTP 413 without leaking token', () async {
      const secretTok = 'UPLOAD_SECRET_413';
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) async {
        await req.drain<void>();
        req.response.statusCode = 413;
        await req.response.close();
      });

      final src = File('${tempDir.path}/small.bin');
      await src.writeAsString('hi');
      final origin = Uri.parse('http://127.0.0.1:${server.port}');
      final res = await executor.execute(
        _call('fs_transfer_upload', {
          'url': '/api/device-transfers/$secretTok',
          'path': 'small.bin',
          'maxBytes': 1024,
        }),
        _ctx(tempDir.path, serverOrigin: origin),
      );
      expect(res.ok, isFalse);
      expect(res.error?.code, DeviceErrorCode.executionFailed);
      expect(res.error?.message, contains('413'));
      expect(res.error?.message, isNot(contains(secretTok)));
    });
  });

  group('Validation & ShellFsExecutor / CompositeExecutor wiring', () {
    test('rejects invalid argument types with invalid_args', () async {
      final cases = [
        _call('fs_transfer_download', {
          'url': 123,
          'path': 'a',
          'kind': 'file',
          'overwrite': false,
          'maxBytes': 10,
        }),
        _call('fs_transfer_download', {
          'url': '/api/device-transfers/t',
          'path': 'a',
          'kind': 'zip',
          'overwrite': false,
          'maxBytes': 10,
        }),
        _call('fs_transfer_download', {
          'url': '/api/device-transfers/t',
          'path': 'a',
          'kind': 'file',
          'overwrite': 'yes',
          'maxBytes': 10,
        }),
        _call('fs_transfer_download', {
          'url': '/api/device-transfers/t',
          'path': 'a',
          'kind': 'file',
          'overwrite': false,
          'maxBytes': 0,
        }),
        _call('fs_transfer_upload', {
          'url': '/api/device-transfers/t',
          'path': 'a',
          'maxBytes': 1.5,
        }),
      ];

      for (final c in cases) {
        final res = await executor.execute(c, _ctx(tempDir.path));
        expect(res.ok, isFalse);
        expect(res.error?.code, DeviceErrorCode.invalidArgs);
      }
    });

    test('ShellFsExecutor and CompositeExecutor expose and route transfer tools', () async {
      final shell = ShellFsExecutor();
      final composite = CompositeExecutor([shell]);
      expect(
        composite.supportedTools,
        containsAll(['fs_transfer_download', 'fs_transfer_upload']),
      );
      expect(
        (await composite.capabilityStatus(DeviceCapability.files)).state,
        CapabilityState.granted,
      );

      final res = await composite.execute(
        _call('fs_transfer_upload', {
          'url': '/api/device-transfers/missing',
          'path': 'does_not_exist.txt',
          'maxBytes': 100,
        }),
        _ctx(tempDir.path),
      );
      expect(res.ok, isFalse);
      expect(res.error?.code, DeviceErrorCode.executionFailed);
    });
  });
}
