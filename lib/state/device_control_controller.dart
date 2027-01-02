import 'package:flutter/foundation.dart';

import '../models/device_protocol.dart';
import '../services/device/device_executor.dart';

const List<String> kDefaultCommandAllowlist = <String>[
  'ls',
  'cat',
  'pwd',
  'echo',
  'git',
  'flutter',
  'dart',
  'npm',
  'node',
  'python',
  'python3',
  'pip',
  'cargo',
  'go',
  'gradle',
  './gradlew',
  'adb',
  'make',
  'cmake',
  'dotnet',
];

const Object _unset = Object();

class ShizukuStatus {
  const ShizukuStatus({
    this.installed = false,
    this.running = false,
    this.granted = false,
    this.uid,
    this.hint,
  });

  final bool installed;
  final bool running;
  final bool granted;
  final int? uid;
  final String? hint;

  Map<String, dynamic> toJson() => {
        'installed': installed,
        'running': running,
        'granted': granted,
        if (uid != null) 'uid': uid,
        if (hint != null) 'hint': hint,
      };
}

class DeviceControlSettings {
  const DeviceControlSettings({
    this.enabled = false,
    required this.deviceName,
    required this.capabilityEnabled,
    this.approvalMode = ApprovalMode.confirmRisky,
    this.workingDirectory,
    required this.commandAllowlist,
    this.useShizukuForShell = true,
    this.showAgentCursor = true,
    this.showWorkingBorder = true,
  });

  final bool enabled;
  final String deviceName;
  final Map<DeviceCapability, bool> capabilityEnabled;
  final ApprovalMode approvalMode;
  final String? workingDirectory;
  final List<String> commandAllowlist;
  final bool useShizukuForShell;
  final bool showAgentCursor;
  final bool showWorkingBorder;

  static DeviceControlSettings defaults(String deviceName) {
    return DeviceControlSettings(
      enabled: false,
      deviceName: deviceName,
      capabilityEnabled: <DeviceCapability, bool>{
        for (final c in DeviceCapability.values) c: true,
      },
      approvalMode: ApprovalMode.confirmRisky,
      workingDirectory: null,
      commandAllowlist: List<String>.from(kDefaultCommandAllowlist),
      useShizukuForShell: true,
      showAgentCursor: true,
      showWorkingBorder: true,
    );
  }

  DeviceControlSettings copyWith({
    bool? enabled,
    String? deviceName,
    Map<DeviceCapability, bool>? capabilityEnabled,
    ApprovalMode? approvalMode,
    Object? workingDirectory = _unset,
    bool clearWorkingDirectory = false,
    List<String>? commandAllowlist,
    bool? useShizukuForShell,
    bool? showAgentCursor,
    bool? showWorkingBorder,
  }) {
    final String? nextWorkingDirectory;
    if (clearWorkingDirectory) {
      nextWorkingDirectory = null;
    } else if (identical(workingDirectory, _unset)) {
      nextWorkingDirectory = this.workingDirectory;
    } else {
      nextWorkingDirectory = workingDirectory as String?;
    }

    return DeviceControlSettings(
      enabled: enabled ?? this.enabled,
      deviceName: deviceName ?? this.deviceName,
      capabilityEnabled: capabilityEnabled ??
          Map<DeviceCapability, bool>.from(this.capabilityEnabled),
      approvalMode: approvalMode ?? this.approvalMode,
      workingDirectory: nextWorkingDirectory,
      commandAllowlist:
          commandAllowlist ?? List<String>.from(this.commandAllowlist),
      useShizukuForShell: useShizukuForShell ?? this.useShizukuForShell,
      showAgentCursor: showAgentCursor ?? this.showAgentCursor,
      showWorkingBorder: showWorkingBorder ?? this.showWorkingBorder,
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'deviceName': deviceName,
        'capabilityEnabled': {
          for (final entry in capabilityEnabled.entries)
            entry.key.wire: entry.value,
        },
        'approvalMode': approvalMode.wire,
        if (workingDirectory != null) 'workingDirectory': workingDirectory,
        'commandAllowlist': commandAllowlist,
        'useShizukuForShell': useShizukuForShell,
        'showAgentCursor': showAgentCursor,
        'showWorkingBorder': showWorkingBorder,
      };

  factory DeviceControlSettings.fromJson(
    Map<String, dynamic> json, {
    String fallbackDeviceName = 'Device',
  }) {
    final rawName = json['deviceName']?.toString();
    final deviceName = (rawName != null && rawName.trim().isNotEmpty)
        ? rawName
        : fallbackDeviceName;
    final defaults = DeviceControlSettings.defaults(deviceName);

    final rawCaps = json['capabilityEnabled'];
    final caps = Map<DeviceCapability, bool>.from(defaults.capabilityEnabled);
    if (rawCaps is Map) {
      for (final entry in rawCaps.entries) {
        final cap = DeviceCapability.parse(entry.key);
        if (cap != null && entry.value is bool) {
          caps[cap] = entry.value as bool;
        }
      }
    }

    final rawAllowlist = json['commandAllowlist'];
    final allowlist = rawAllowlist is List
        ? rawAllowlist.map((e) => e.toString()).toList()
        : defaults.commandAllowlist;

    return DeviceControlSettings(
      enabled: json['enabled'] as bool? ?? defaults.enabled,
      deviceName: deviceName,
      capabilityEnabled: caps,
      approvalMode:
          ApprovalMode.parse(json['approvalMode']) ?? defaults.approvalMode,
      workingDirectory: json['workingDirectory']?.toString(),
      commandAllowlist: allowlist,
      useShizukuForShell:
          json['useShizukuForShell'] as bool? ?? defaults.useShizukuForShell,
      showAgentCursor:
          json['showAgentCursor'] as bool? ?? defaults.showAgentCursor,
      showWorkingBorder:
          json['showWorkingBorder'] as bool? ?? defaults.showWorkingBorder,
    );
  }
}

enum ApprovalDecision { allowOnce, allowForChat, deny }

class PendingDeviceApproval {
  const PendingDeviceApproval({
    required this.id,
    required this.conversationId,
    this.conversationTitle,
    required this.tool,
    this.args = const {},
    required this.summary,
    this.cwd,
    required this.expiresAt,
  });

  final String id;
  final String conversationId;
  final String? conversationTitle;
  final String tool;
  final Map<String, dynamic> args;
  final String summary;
  final String? cwd;
  final DateTime? expiresAt;
}

enum DeviceActivityStatus {
  pending('pending'),
  running('running'),
  succeeded('succeeded'),
  failed('failed'),
  denied('denied'),
  cancelled('cancelled');

  const DeviceActivityStatus(this.wire);
  final String wire;

  static DeviceActivityStatus? parse(Object? raw) {
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return null;
  }
}

class DeviceActivityEntry {
  const DeviceActivityEntry({
    required this.id,
    required this.conversationId,
    required this.tool,
    required this.summary,
    required this.at,
    required this.status,
    this.duration,
    this.error,
  });

  final String id;
  final String conversationId;
  final String tool;
  final String summary;
  final DateTime at;
  final DeviceActivityStatus status;
  final Duration? duration;
  final String? error;

  DeviceActivityEntry copyWith({
    String? id,
    String? conversationId,
    String? tool,
    String? summary,
    DateTime? at,
    DeviceActivityStatus? status,
    Duration? duration,
    String? error,
  }) {
    return DeviceActivityEntry(
      id: id ?? this.id,
      conversationId: conversationId ?? this.conversationId,
      tool: tool ?? this.tool,
      summary: summary ?? this.summary,
      at: at ?? this.at,
      status: status ?? this.status,
      duration: duration ?? this.duration,
      error: error ?? this.error,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'conversationId': conversationId,
        'tool': tool,
        'summary': summary,
        'at': at.toIso8601String(),
        'status': status.wire,
        if (duration != null) 'durationMs': duration!.inMilliseconds,
        if (error != null) 'error': error,
      };

  factory DeviceActivityEntry.fromJson(Map<String, dynamic> json) {
    final rawAt = json['at'];
    DateTime at;
    if (rawAt is int) {
      at = DateTime.fromMillisecondsSinceEpoch(rawAt);
    } else if (rawAt is String) {
      at = DateTime.tryParse(rawAt) ?? DateTime.fromMillisecondsSinceEpoch(0);
    } else {
      at = DateTime.fromMillisecondsSinceEpoch(0);
    }

    final durationMs = (json['durationMs'] as num?)?.toInt();

    return DeviceActivityEntry(
      id: json['id']?.toString() ?? '',
      conversationId: json['conversationId']?.toString() ?? '',
      tool: json['tool']?.toString() ?? '',
      summary: json['summary']?.toString() ?? '',
      at: at,
      status: DeviceActivityStatus.parse(json['status']) ??
          DeviceActivityStatus.failed,
      duration: durationMs != null ? Duration(milliseconds: durationMs) : null,
      error: json['error']?.toString(),
    );
  }
}

abstract class DeviceControlController extends ChangeNotifier {
  bool get supported;
  DevicePlatform get platform;
  String get deviceId;
  DeviceControlSettings get settings;
  Future<void> updateSettings(DeviceControlSettings s);
  bool get registered;
  String? get registrationError;
  Set<String> get attachedConversationIds;
  bool isAttached(String conversationId);
  Future<void> setAttached(String conversationId, bool attached);
  DeviceActivityEntry? get currentActivity;
  List<DeviceActivityEntry> get activityLog;
  void clearActivityLog();
  List<PendingDeviceApproval> get pendingApprovals;
  void resolveApproval(String id, ApprovalDecision decision);
  Map<DeviceCapability, CapabilityStatus> get capabilityStatus;
  ShizukuStatus get shizukuStatus => const ShizukuStatus();
  Future<void> requestShizukuPermission() async {}
  Future<void> openShizukuApp() async {}
  Future<void> refreshCapabilities();
  Future<void> requestCapability(DeviceCapability c);
  Future<void> stopAll();
}

class NoopDeviceControlController extends DeviceControlController {
  NoopDeviceControlController({
    this.supported = false,
    this.platform = DevicePlatform.linux,
    this.deviceId = '',
    DeviceControlSettings? settings,
    this.registered = false,
    this.registrationError,
    Set<String>? attachedConversationIds,
    this.currentActivity,
    List<DeviceActivityEntry>? activityLog,
    List<PendingDeviceApproval>? pendingApprovals,
    Map<DeviceCapability, CapabilityStatus>? capabilityStatus,
  })  : settings = settings ?? DeviceControlSettings.defaults('Device'),
        attachedConversationIds = attachedConversationIds ?? <String>{},
        activityLog = activityLog ?? <DeviceActivityEntry>[],
        pendingApprovals = pendingApprovals ?? <PendingDeviceApproval>[],
        capabilityStatus =
            capabilityStatus ?? <DeviceCapability, CapabilityStatus>{};

  @override
  bool supported;

  @override
  DevicePlatform platform;

  @override
  String deviceId;

  @override
  DeviceControlSettings settings;

  @override
  bool registered;

  @override
  String? registrationError;

  @override
  Set<String> attachedConversationIds;

  @override
  DeviceActivityEntry? currentActivity;

  @override
  List<DeviceActivityEntry> activityLog;

  @override
  List<PendingDeviceApproval> pendingApprovals;

  @override
  Map<DeviceCapability, CapabilityStatus> capabilityStatus;

  @override
  bool isAttached(String conversationId) =>
      attachedConversationIds.contains(conversationId);

  @override
  Future<void> updateSettings(DeviceControlSettings s) async {
    settings = s;
    notifyListeners();
  }

  @override
  Future<void> setAttached(String conversationId, bool attached) async {
    if (attached) {
      attachedConversationIds.add(conversationId);
    } else {
      attachedConversationIds.remove(conversationId);
    }
    notifyListeners();
  }

  @override
  void clearActivityLog() {
    activityLog = <DeviceActivityEntry>[];
    notifyListeners();
  }

  @override
  void resolveApproval(String id, ApprovalDecision decision) {
    pendingApprovals = pendingApprovals.where((a) => a.id != id).toList();
    notifyListeners();
  }

  @override
  Future<void> refreshCapabilities() async {}

  @override
  Future<void> requestCapability(DeviceCapability c) async {}

  @override
  Future<void> stopAll() async {
    attachedConversationIds.clear();
    currentActivity = null;
    pendingApprovals = <PendingDeviceApproval>[];
    notifyListeners();
  }

  void notify() => notifyListeners();
}
