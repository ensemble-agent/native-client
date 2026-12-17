import 'package:flutter/services.dart';

import '../device_executor.dart';

/// Thrown when an in-flight desktop operation or spawned helper process is
/// aborted due to cancellation.
class DesktopCancelledException implements Exception {
  const DesktopCancelledException([this.message = 'Tool call was cancelled.']);

  final String message;

  @override
  String toString() => message;
}

/// Abstraction over the native desktop runner method channel
/// (`dev.ensemble.ensemble_client/desktop_device`) so unit tests can inject
/// a fake implementation.
abstract class DesktopChannelClient {
  Future<T?> invokeMethod<T>(String method, [Object? arguments]);
}

class MethodChannelDesktopClient implements DesktopChannelClient {
  MethodChannelDesktopClient([MethodChannel? channel])
      : _channel = channel ??
            const MethodChannel('dev.ensemble.ensemble_client/desktop_device');

  final MethodChannel _channel;

  @override
  Future<T?> invokeMethod<T>(String method, [Object? arguments]) {
    return _channel.invokeMethod<T>(method, arguments);
  }
}

class ProcessRunResult {
  const ProcessRunResult({
    required this.exitCode,
    required this.stdoutBytes,
    required this.stderr,
  });

  final int exitCode;
  final Uint8List stdoutBytes;
  final String stderr;
}

typedef EnvironmentLookup = Map<String, String> Function();
typedef ExecutableLookup = Future<String?> Function(String executable);
typedef ProcessRunner = Future<ProcessRunResult> Function(
  String executable,
  List<String> arguments, {
  List<int>? stdinBytes,
  Duration? timeout,
  CancellationToken? cancel,
});

/// Desktop host OS variants handled by `DesktopGuiExecutor`.
enum DesktopHostPlatform {
  linux,
  windows,
  macos,
  unsupported,
}
