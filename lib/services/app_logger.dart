import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

enum LogLevel { info, warn, error }

class LogEntry {
  const LogEntry({
    required this.level,
    required this.message,
    required this.ts,
    this.context,
  });

  final LogLevel level;
  final String message;
  final String? context;
  final int ts;
}

/// Size-capped rotating file logger. Callers must never pass prompts, message
/// contents or credentials; [redact] is only a safety net for URLs and headers.
class AppLogger {
  AppLogger({this.maxBytes = 512 * 1024, this.maxFiles = 3});

  static final AppLogger instance = AppLogger();

  static const fileName = 'ensemble.log';
  static const _repeatWindow = Duration(minutes: 1);

  final int maxBytes;
  final int maxFiles;

  Directory? _dir;
  int _size = 0;
  final List<String> _buffered = [];
  String? _lastKey;
  DateTime? _lastAt;
  int _repeats = 0;

  void Function(LogEntry entry)? remoteSink;

  String? get directoryPath => _dir?.path;
  File? get file =>
      _dir == null ? null : File('${_dir!.path}${Platform.pathSeparator}$fileName');

  Future<void> init([Directory? directory]) async {
    try {
      final dir = directory ??
          Directory(
            '${(await getApplicationSupportDirectory()).path}'
            '${Platform.pathSeparator}logs',
          );
      await dir.create(recursive: true);
      _dir = dir;
      final current = file!;
      _size = current.existsSync() ? current.lengthSync() : 0;
      final pending = List<String>.of(_buffered);
      _buffered.clear();
      pending.forEach(_write);
    } catch (e) {
      debugPrint('Log file unavailable: ${e.runtimeType}');
    }
  }

  void installErrorHandlers() {
    final previous = FlutterError.onError;
    FlutterError.onError = (details) {
      error(
        'Uncaught Flutter error: ${describeError(details.exception)}',
        context: details.stack?.toString(),
      );
      previous?.call(details);
    };
    final previousPlatform = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (e, stack) {
      error('Uncaught error: ${describeError(e)}', context: stack.toString());
      return previousPlatform?.call(e, stack) ?? false;
    };
  }

  void info(String message, {String? context}) =>
      log(LogLevel.info, message, context: context);

  void warn(String message, {String? context}) =>
      log(LogLevel.warn, message, context: context);

  void error(String message, {String? context}) =>
      log(LogLevel.error, message, context: context);

  void log(LogLevel level, String message, {String? context}) {
    final now = DateTime.now();
    final safeMessage = _truncate(redact(message), 2000);
    final safeContext =
        context == null ? null : _truncate(redact(context), 4000);

    // Retry loops (reconnects) would otherwise flush everything else out.
    final key = '${level.name}|$safeMessage|$safeContext';
    if (key == _lastKey && now.difference(_lastAt!) < _repeatWindow) {
      _repeats++;
      return;
    }
    if (_repeats > 0) {
      _write('${now.toUtc().toIso8601String()} INFO previous entry repeated $_repeats more times');
      _repeats = 0;
    }
    _lastKey = key;
    _lastAt = now;

    final line = StringBuffer(
      '${now.toUtc().toIso8601String()} ${level.name.toUpperCase()} $safeMessage',
    );
    if (safeContext != null && safeContext.isNotEmpty) {
      line.write('\n  ${safeContext.trimRight().replaceAll('\n', '\n  ')}');
    }
    _write(line.toString());

    if (level != LogLevel.info) {
      remoteSink?.call(
        LogEntry(
          level: level,
          message: safeMessage,
          context: safeContext,
          ts: now.millisecondsSinceEpoch,
        ),
      );
    }
  }

  /// All retained log files, oldest first.
  Future<String> readAll() async {
    final dir = _dir;
    if (dir == null) return _buffered.join('\n');
    final out = StringBuffer();
    for (var i = maxFiles - 1; i >= 0; i--) {
      final f = _fileAt(dir, i);
      if (await f.exists()) {
        out.write(utf8.decode(await f.readAsBytes(), allowMalformed: true));
      }
    }
    return out.toString();
  }

  File _fileAt(Directory dir, int index) => File(
        '${dir.path}${Platform.pathSeparator}'
        '${index == 0 ? fileName : 'ensemble.$index.log'}',
      );

  void _write(String line) {
    final dir = _dir;
    if (dir == null) {
      if (_buffered.length >= 200) _buffered.removeAt(0);
      _buffered.add(line);
      return;
    }
    try {
      final bytes = utf8.encode('$line\n');
      if (_size > 0 && _size + bytes.length > maxBytes) _rotate(dir);
      file!.writeAsBytesSync(bytes, mode: FileMode.append);
      _size += bytes.length;
    } catch (e) {
      debugPrint('Log write failed: ${e.runtimeType}');
    }
  }

  void _rotate(Directory dir) {
    final oldest = _fileAt(dir, maxFiles - 1);
    if (oldest.existsSync()) oldest.deleteSync();
    for (var i = maxFiles - 2; i >= 0; i--) {
      final f = _fileAt(dir, i);
      if (f.existsSync()) f.renameSync(_fileAt(dir, i + 1).path);
    }
    _size = 0;
  }

  static String _truncate(String value, int max) =>
      value.length <= max ? value : value.substring(0, max);

  static final _authorization = RegExp(
    r'''(authorization|cookie|set-cookie)(["']?\s*[:=]\s*)[^\r\n,}]+''',
    caseSensitive: false,
  );
  static final _bearer = RegExp(r'Bearer\s+[A-Za-z0-9._~+/=-]+');
  static final _secretValue = RegExp(
    r'''((?:token|password|passwd|secret|api[_-]?key|ensemble_session)["']?\s*[=:]\s*)["']?[^\s&"',;}]+''',
    caseSensitive: false,
  );
  static final _urlQuery =
      RegExp(r'''((?:https?|wss?)://[^\s?#"']*|/api/[^\s?#"']*)[?#][^\s"']*''');
  static final _urlUserInfo = RegExp(r'((?:https?|wss?)://)[^/\s@]+@');
  static final _shareToken = RegExp(r'''(/(?:api/shared|share)/)[^/\s?#"']+''');

  static String redact(String input) => input
      .replaceAllMapped(_urlUserInfo, (m) => m[1]!)
      .replaceAllMapped(_urlQuery, (m) => m[1]!)
      .replaceAllMapped(_shareToken, (m) => '${m[1]}[redacted]')
      .replaceAllMapped(_authorization, (m) => '${m[1]}${m[2]}[redacted]')
      .replaceAll(_bearer, 'Bearer [redacted]')
      .replaceAllMapped(_secretValue, (m) => '${m[1]}[redacted]');

  /// Error description without the payload some errors echo back.
  static String describeError(Object e) {
    if (e is FormatException) return 'FormatException: ${e.message}';
    if (e is ArgumentError) {
      return '${e.runtimeType}: ${e.name ?? ''} ${e.message ?? ''}'.trim();
    }
    if (e is TimeoutException) return 'TimeoutException';
    return _truncate(redact('${e.runtimeType}: $e'), 500);
  }
}
