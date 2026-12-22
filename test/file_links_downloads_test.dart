import 'dart:io';
import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/services/ensemble_api_client.dart';
import 'package:ensemble_client/services/file_download_service.dart';
import 'package:ensemble_client/services/workspace_links.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/markdown_renderer.dart';
import 'package:ensemble_client/widgets/workspace_panel.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeApi extends EnsembleApiClient {
  _FakeApi() : super(baseUrl: 'http://localhost:3001');

  final listed = <String>[];
  final saved = <String>[];
  WorkspaceFileContent Function(String path)? content;

  @override
  Future<({String path, List<WorkspaceFileEntry> entries})> fetchWorkspaceFiles(
    String conversationId, {
    String path = '',
  }) async {
    listed.add(path);
    if (path == 'missing') throw EnsembleApiException('No such folder', 400);
    return (path: path, entries: <WorkspaceFileEntry>[]);
  }

  @override
  Future<WorkspaceFileContent> fetchWorkspaceFileContent(
    String conversationId,
    String filePath,
  ) async =>
      content!(filePath);

  @override
  Future<WorkspaceFileEntry> saveWorkspaceFileContent(
    String conversationId,
    String filePath,
    String content,
  ) async {
    saved.add(filePath);
    return WorkspaceFileEntry.fromJson({'path': filePath, 'name': filePath});
  }
}

class _FakeDownloads extends FileDownloadService {
  final names = <String>[];

  @override
  Future<bool> save({
    required String filename,
    required FileWriter write,
  }) async {
    names.add(filename);
    return true;
  }
}

WorkspaceFileContent _file(String path, {bool binary = false}) =>
    WorkspaceFileContent(
      path: path,
      name: path.split('/').last,
      size: 3,
      modifiedAt: 0,
      mimeType: binary ? 'application/zip' : 'text/plain',
      isBinary: binary,
      tooLarge: false,
      content: binary ? '' : 'abc',
    );

void main() {
  test('workspace link parsing', () {
    void check(String href, String? path, [int? line]) {
      final result = parseWorkspaceFileHref(href);
      expect(result?.path, path, reason: href);
      expect(result?.line, line, reason: href);
    }

    check('src/main.dart', 'src/main.dart');
    check('main.dart:12', 'main.dart', 12);
    check('/workspace/a/b.py:12:4', 'a/b.py', 12);
    check('a.py#L10-L20', 'a.py', 10);
    check('file:///workspace/a.txt', 'a.txt');
    check('file://localhost/workspace/a.txt#L3', 'a.txt', 3);
    check('sandbox:/workspace/out/report.pdf', 'out/report.pdf');
    check('<my notes/Übersicht 1.md>', 'my notes/Übersicht 1.md');
    check('my%20notes/%C3%9C.md', 'my notes/Ü.md');
    check('100%.txt', '100%.txt');
    check('50%25%zz%FF.txt', '50%%zz%FF.txt');
    check('C#.md', 'C#.md');
    check('./x.txt', 'x.txt');
    check('/workspace', '');
    check('/api/conversations/c/files/download?path=a%20b.zip', 'a b.zip');
    for (final href in [
      '',
      'http://example.com/a.txt',
      'HTTPS://example.com',
      'mailto:a@b.c',
      'tel:123',
      'data:text/plain,hi',
      'javascript:alert(1)',
      'vscode://file/a',
      '#section',
      '/p/abc/index.html',
      '/share/token',
      '/api/conversations/c/files/content?path=a',
      '//example.com/a',
      '../etc/passwd',
    ]) {
      expect(parseWorkspaceFileHref(href), isNull, reason: href);
    }
  });

  testWidgets('markdown angle-bracket links open the file', (tester) async {
    String? opened;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: MarkdownRenderer(
            content: '[report](<my files/Ü report.md:7>)',
            onOpenWorkspaceFile: (path, {line}) => opened = '$path@$line',
          ),
        ),
      ),
    );
    final text = tester.widget<RichText>(find.byType(RichText).first).text;
    text.visitChildren((span) {
      if (span is TextSpan && span.recognizer is TapGestureRecognizer) {
        (span.recognizer! as TapGestureRecognizer).onTap!();
      }
      return true;
    });
    expect(opened, 'my files/Ü report.md@7');
  });

  Future<void> pumpPanel(WidgetTester tester, _FakeApi api, String path) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: WorkspacePanel(
            conversationId: 'c1',
            apiClient: api,
            onClose: () {},
            requestedFile: WorkspaceFileRequest(path: path, nonce: 1),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  // The panel's hidden terminal tab arms a connect timeout.
  Future<void> drain(WidgetTester tester) =>
      tester.pump(const Duration(seconds: 13));

  testWidgets('panel follows the path the server resolved', (tester) async {
    final api = _FakeApi()..content = (_) => _file('deep/dir/notes.txt');
    await pumpPanel(tester, api, 'notes.txt');

    expect(find.text('deep/dir/notes.txt'), findsOneWidget);
    expect(api.listed, ['deep/dir']);

    await tester.enterText(find.byType(TextField), 'changed');
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(api.saved, ['deep/dir/notes.txt']);
    await drain(tester);
  });

  testWidgets('a missing parent folder does not hide the file', (tester) async {
    final api = _FakeApi()..content = (_) => _file('missing/a.txt');
    await pumpPanel(tester, api, 'missing/a.txt');

    expect(find.text('missing/a.txt'), findsOneWidget);
    expect(find.text('No such folder'), findsNothing);
    await drain(tester);
  });

  testWidgets('binary files can be downloaded', (tester) async {
    final downloads = _FakeDownloads();
    final previous = FileDownloadService.instance;
    FileDownloadService.instance = downloads;
    addTearDown(() => FileDownloadService.instance = previous);
    final api = _FakeApi()
      ..content = (_) => _file('out/build.zip', binary: true);
    await pumpPanel(tester, api, 'build.zip');

    await tester.tap(find.text('Download'));
    await tester.pump();
    expect(downloads.names, ['build.zip']);
    expect(find.text('Saved build.zip'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    expect(find.text('Saved build.zip'), findsNothing);
    await drain(tester);
  });

  test('download streams to disk and keeps the cookie on our origin', () async {
    final overrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = overrides);
    final cookies = <String?>[];
    Future<HttpServer> serve() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        cookies.add(req.headers.value(HttpHeaders.cookieHeader));
        req.response.statusCode = req.uri.path == '/missing' ? 404 : 200;
        req.response.write('payload');
        await req.response.close();
      });
      return server;
    }

    final own = await serve();
    final other = await serve();
    final api = EnsembleApiClient(
      baseUrl: 'http://127.0.0.1:${own.port}',
      sessionCookie: 'ensemble_session=s',
    );
    final dir = await Directory.systemTemp.createTemp('dl');
    addTearDown(() => dir.delete(recursive: true));
    final target = File('${dir.path}/f');

    await api.downloadToFile('/file', target);
    expect(await target.readAsString(), 'payload');
    await api.downloadAuthenticatedBytes('http://127.0.0.1:${other.port}/img');
    expect(cookies, ['ensemble_session=s', null]);
    await expectLater(
      api.downloadToFile('/missing', target),
      throwsA(isA<EnsembleApiException>()),
    );
  });

  test('download filenames cannot escape the chosen folder', () {
    expect(FileDownloadService.safeFilename('../../a?.txt'), 'a_.txt');
    expect(FileDownloadService.safeFilename('..'), 'download');
  });
}
