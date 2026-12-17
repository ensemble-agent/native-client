/// No-op on non-Android; Android implementation talks to method channel
/// `dev.ensemble.ensemble_client/device`.
class AndroidDeviceHost {
  static final instance = AndroidDeviceHost();

  Future<void> startForeground({required String status}) async {}

  Future<void> updateForeground({
    required String status,
    int pendingApprovals = 0,
  }) async {}

  Future<void> stopForeground() async {}

  Stream<String> get notificationActions => const Stream.empty(); // 'stop' | 'open'
}
