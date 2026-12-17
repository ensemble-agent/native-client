import 'dart:async';

import '../../models/device_protocol.dart';

typedef ToolOutputSink = void Function(String stream, String chunk); // stdout|stderr|log

class CancellationToken {
  final Completer<void> _completer = Completer<void>();

  bool get isCancelled => _completer.isCompleted;
  Future<void> get whenCancelled => _completer.future;

  void cancel() {
    if (!_completer.isCompleted) {
      _completer.complete();
    }
  }
}

enum CapabilityState { granted, missing, unsupported }

class CapabilityStatus {
  const CapabilityStatus(this.state, [this.hint]);

  final CapabilityState state;
  final String? hint;
}

class ExecutionContext {
  const ExecutionContext({
    required this.onOutput,
    required this.cancel,
    this.workingDirectory,
    required this.serverOrigin,
    this.sessionCookie,
  });

  final ToolOutputSink onOutput;
  final CancellationToken cancel;
  final String? workingDirectory;
  final Uri serverOrigin;
  final String? sessionCookie;
}

abstract class DeviceExecutor {
  /// Canonical tool names this executor handles on this platform.
  Set<String> get supportedTools;

  Future<CapabilityStatus> capabilityStatus(DeviceCapability c);

  Future<void> requestCapability(DeviceCapability c) async {}

  Future<DeviceToolResult> execute(DeviceToolCall call, ExecutionContext ctx);
}
