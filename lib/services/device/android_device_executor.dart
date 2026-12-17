import '../../models/device_protocol.dart';
import 'device_executor.dart';

class AndroidDeviceExecutor implements DeviceExecutor {
  @override
  Set<String> get supportedTools => const {};

  @override
  Future<CapabilityStatus> capabilityStatus(DeviceCapability c) async =>
      const CapabilityStatus(CapabilityState.unsupported);

  @override
  Future<void> requestCapability(DeviceCapability c) async {}

  @override
  Future<DeviceToolResult> execute(
    DeviceToolCall call,
    ExecutionContext ctx,
  ) async =>
      DeviceToolResult.error(
        DeviceErrorCode.notSupported,
        '${call.tool} is not supported on this platform yet.',
      );
}
