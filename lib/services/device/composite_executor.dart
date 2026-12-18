import '../../models/device_protocol.dart';
import 'device_executor.dart';

/// Combines multiple platform/domain [DeviceExecutor]s into one unified executor.
class CompositeExecutor implements DeviceExecutor {
  CompositeExecutor(List<DeviceExecutor> executors)
      : _executors = List<DeviceExecutor>.unmodifiable(executors);

  final List<DeviceExecutor> _executors;

  @override
  Set<String> get supportedTools {
    final tools = <String>{};
    for (final executor in _executors) {
      tools.addAll(executor.supportedTools);
    }
    return Set<String>.unmodifiable(tools);
  }

  @override
  Future<CapabilityStatus> capabilityStatus(DeviceCapability c) async {
    CapabilityStatus? granted;
    CapabilityStatus? missing;
    CapabilityStatus? unsupported;

    for (final executor in _executors) {
      final status = await executor.capabilityStatus(c);
      switch (status.state) {
        case CapabilityState.missing:
          missing ??= status;
        case CapabilityState.granted:
          granted ??= status;
        case CapabilityState.unsupported:
          unsupported ??= status;
      }
    }

    return missing ??
        granted ??
        unsupported ??
        const CapabilityStatus(CapabilityState.unsupported);
  }

  @override
  Future<void> requestCapability(DeviceCapability c) async {
    for (final executor in _executors) {
      final status = await executor.capabilityStatus(c);
      if (status.state != CapabilityState.unsupported) {
        await executor.requestCapability(c);
      }
    }
  }

  @override
  Future<DeviceToolResult> execute(
    DeviceToolCall call,
    ExecutionContext ctx,
  ) async {
    for (final executor in _executors) {
      if (executor.supportedTools.contains(call.tool)) {
        return executor.execute(call, ctx);
      }
    }
    return DeviceToolResult.error(
      DeviceErrorCode.notSupported,
      '${call.tool} is not supported on this platform.',
    );
  }
}
