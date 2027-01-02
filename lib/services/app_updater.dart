import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import 'app_logger.dart';
import 'storage_service.dart';

/// Parsed semantic version supporting optional leading `v`, prerelease tags,
/// and `+build` metadata (which is ignored for release precedence per SemVer).
class AppSemVer implements Comparable<AppSemVer> {
  const AppSemVer({
    required this.major,
    required this.minor,
    required this.patch,
    this.prerelease = '',
  });

  final int major;
  final int minor;
  final int patch;
  final String prerelease;

  static final RegExp _pattern = RegExp(
    r'^v?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.\-]+))?(?:\+[0-9A-Za-z.\-]+)?$',
  );

  static AppSemVer? tryParse(String raw) {
    final trimmed = raw.trim();
    final match = _pattern.firstMatch(trimmed);
    if (match == null) return null;
    final major = int.tryParse(match.group(1)!);
    final minor = int.tryParse(match.group(2)!);
    final patch = int.tryParse(match.group(3)!);
    if (major == null || minor == null || patch == null) return null;
    return AppSemVer(
      major: major,
      minor: minor,
      patch: patch,
      prerelease: match.group(4) ?? '',
    );
  }

  bool get isPrerelease => prerelease.isNotEmpty;

  @override
  int compareTo(AppSemVer other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    if (patch != other.patch) return patch.compareTo(other.patch);
    if (prerelease == other.prerelease) return 0;
    if (prerelease.isEmpty) return 1;
    if (other.prerelease.isEmpty) return -1;

    final aParts = prerelease.split('.');
    final bParts = other.prerelease.split('.');
    final len = aParts.length < bParts.length ? aParts.length : bParts.length;
    for (var i = 0; i < len; i++) {
      final a = aParts[i];
      final b = bParts[i];
      if (a == b) continue;
      final aNum = int.tryParse(a);
      final bNum = int.tryParse(b);
      if (aNum != null && bNum != null) return aNum.compareTo(bNum);
      if (aNum != null) return -1;
      if (bNum != null) return 1;
      return a.compareTo(b);
    }
    return aParts.length.compareTo(bParts.length);
  }

  @override
  String toString() =>
      isPrerelease ? '$major.$minor.$patch-$prerelease' : '$major.$minor.$patch';
}

/// Metadata for a single GitHub Release asset.
class ReleaseAsset {
  const ReleaseAsset({
    required this.name,
    required this.downloadUrl,
    required this.sizeBytes,
  });

  final String name;
  final String downloadUrl;
  final int sizeBytes;

  factory ReleaseAsset.fromJson(Map<String, dynamic> json) {
    return ReleaseAsset(
      name: json['name']?.toString() ?? '',
      downloadUrl: json['browser_download_url']?.toString() ?? '',
      sizeBytes: (json['size'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Subset of the GitHub Releases API payload used by [AppUpdater].
class GitHubRelease {
  const GitHubRelease({
    required this.tagName,
    required this.version,
    required this.htmlUrl,
    required this.body,
    required this.assets,
    this.draft = false,
    this.prerelease = false,
    this.publishedAt,
  });

  final String tagName;
  final AppSemVer version;
  final String htmlUrl;
  final String body;
  final List<ReleaseAsset> assets;
  final bool draft;
  final bool prerelease;
  final DateTime? publishedAt;

  ReleaseAsset? findAsset(String name) {
    for (final a in assets) {
      if (a.name == name) return a;
    }
    return null;
  }

  static GitHubRelease? tryFromJson(Map<String, dynamic> json) {
    final tag = json['tag_name']?.toString() ?? '';
    final version = AppSemVer.tryParse(tag);
    if (version == null) return null;
    final rawAssets = json['assets'];
    final assets = <ReleaseAsset>[];
    if (rawAssets is List) {
      for (final item in rawAssets) {
        if (item is Map) {
          assets.add(
            ReleaseAsset.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }
    final publishedRaw = json['published_at']?.toString();
    return GitHubRelease(
      tagName: tag,
      version: version,
      htmlUrl: json['html_url']?.toString() ??
          'https://github.com/ensemble-agent/native-client/releases/tag/$tag',
      body: json['body']?.toString() ?? '',
      assets: assets,
      draft: json['draft'] == true,
      prerelease: json['prerelease'] == true,
      publishedAt: publishedRaw != null ? DateTime.tryParse(publishedRaw) : null,
    );
  }
}

enum UpdateStage {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  verifying,
  readyToInstall,
  needsPermission,
  installing,
  error,
}

enum UpdateInstallKind {
  androidApk,
  linuxAppImage,
  linuxTarGz,
  macosZip,
  windowsZip,
  unsupported,
}

class UpdatePlatformSpec {
  const UpdatePlatformSpec({
    required this.kind,
    required this.assetName,
    required this.arch,
  });

  final UpdateInstallKind kind;
  final String assetName;
  final String arch;

  static const String checksumAssetName = 'SHA256SUMS.txt';
}

class AppUpdateState {
  const AppUpdateState({
    this.stage = UpdateStage.idle,
    this.currentVersion = '',
    this.autoUpdatesEnabled = true,
    this.testUpdatesEnabled = false,
    this.isRollback = false,
    this.release,
    this.asset,
    this.downloadedFilePath,
    this.progress = 0.0,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.lastCheckedAt,
    this.errorMessage,
    this.dismissed = false,
  });

  final UpdateStage stage;
  final String currentVersion;
  final bool autoUpdatesEnabled;
  final bool testUpdatesEnabled;
  final bool isRollback;
  final GitHubRelease? release;
  final ReleaseAsset? asset;
  final String? downloadedFilePath;
  final double progress;
  final int downloadedBytes;
  final int totalBytes;
  final DateTime? lastCheckedAt;
  final String? errorMessage;
  final bool dismissed;

  bool get isOnPrerelease =>
      AppSemVer.tryParse(currentVersion)?.isPrerelease ?? false;

  bool get hasActionableUpdate =>
      release != null &&
      (stage == UpdateStage.available ||
          stage == UpdateStage.downloading ||
          stage == UpdateStage.verifying ||
          stage == UpdateStage.readyToInstall ||
          stage == UpdateStage.needsPermission ||
          stage == UpdateStage.installing);

  bool get showBanner => hasActionableUpdate && !dismissed;

  AppUpdateState copyWith({
    UpdateStage? stage,
    String? currentVersion,
    bool? autoUpdatesEnabled,
    bool? testUpdatesEnabled,
    bool? isRollback,
    GitHubRelease? release,
    bool clearRelease = false,
    ReleaseAsset? asset,
    bool clearAsset = false,
    String? downloadedFilePath,
    bool clearDownloadedFile = false,
    double? progress,
    int? downloadedBytes,
    int? totalBytes,
    DateTime? lastCheckedAt,
    String? errorMessage,
    bool clearError = false,
    bool? dismissed,
  }) {
    return AppUpdateState(
      stage: stage ?? this.stage,
      currentVersion: currentVersion ?? this.currentVersion,
      autoUpdatesEnabled: autoUpdatesEnabled ?? this.autoUpdatesEnabled,
      testUpdatesEnabled: testUpdatesEnabled ?? this.testUpdatesEnabled,
      isRollback: isRollback ?? this.isRollback,
      release: clearRelease ? null : (release ?? this.release),
      asset: clearAsset ? null : (asset ?? this.asset),
      downloadedFilePath: clearDownloadedFile
          ? null
          : (downloadedFilePath ?? this.downloadedFilePath),
      progress: progress ?? this.progress,
      downloadedBytes: downloadedBytes ?? this.downloadedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      dismissed: dismissed ?? this.dismissed,
    );
  }
}

/// Parses a `SHA256SUMS.txt` file generated by `sha256sum *`.
Map<String, String> parseSha256Sums(String content) {
  final map = <String, String>{};
  final lineRe = RegExp(r'^([0-9a-fA-F]{64})\s+\*?(.+?)\s*$');
  for (final rawLine in const LineSplitter().convert(content)) {
    final line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final match = lineRe.firstMatch(line);
    if (match == null) continue;
    final hash = match.group(1)!.toLowerCase();
    var file = match.group(2)!.trim();
    if (file.startsWith('./')) file = file.substring(2);
    final baseName = file.split(RegExp(r'[/\\]')).last;
    map[baseName] = hash;
  }
  return map;
}

/// Selects the matching GitHub Release artifact for the current platform/arch.
UpdatePlatformSpec resolveUpdatePlatformSpec({
  required String operatingSystem,
  required String arch,
  String? appImagePath,
}) {
  final normOs = operatingSystem.toLowerCase();
  final normArch = normalizeUpdateArch(arch);

  if (normOs == 'android') {
    return const UpdatePlatformSpec(
      kind: UpdateInstallKind.androidApk,
      assetName: 'ensemble-android-arm64.apk',
      arch: 'arm64',
    );
  }
  if (normOs == 'linux') {
    final isAppImage = appImagePath != null && appImagePath.trim().isNotEmpty;
    if (isAppImage) {
      return UpdatePlatformSpec(
        kind: UpdateInstallKind.linuxAppImage,
        assetName: normArch == 'arm64'
            ? 'Ensemble-aarch64.AppImage'
            : 'Ensemble-x86_64.AppImage',
        arch: normArch,
      );
    }
    return UpdatePlatformSpec(
      kind: UpdateInstallKind.linuxTarGz,
      assetName: normArch == 'arm64'
          ? 'ensemble-linux-arm64.tar.gz'
          : 'ensemble-linux-x86_64.tar.gz',
      arch: normArch,
    );
  }
  if (normOs == 'macos') {
    return UpdatePlatformSpec(
      kind: UpdateInstallKind.macosZip,
      assetName: normArch == 'arm64'
          ? 'ensemble-macos-arm64.zip'
          : 'ensemble-macos-x86_64.zip',
      arch: normArch,
    );
  }
  if (normOs == 'windows') {
    return UpdatePlatformSpec(
      kind: UpdateInstallKind.windowsZip,
      assetName: normArch == 'arm64'
          ? 'ensemble-windows-arm64.zip'
          : 'ensemble-windows-x86_64.zip',
      arch: normArch,
    );
  }
  return UpdatePlatformSpec(
    kind: UpdateInstallKind.unsupported,
    assetName: '',
    arch: normArch,
  );
}

String normalizeUpdateArch(String raw) {
  final lower = raw.trim().toLowerCase();
  if (lower == 'arm64' || lower == 'aarch64') return 'arm64';
  return 'x86_64';
}

/// Result of attempting to apply a verified update package.
class UpdateInstallResult {
  const UpdateInstallResult({
    required this.started,
    this.needsPermission = false,
    this.errorMessage,
  });

  final bool started;
  final bool needsPermission;
  final String? errorMessage;
}

typedef UpdateFetchReleaseFn = Future<GitHubRelease?> Function(
  String currentVersion,
);
typedef UpdateDownloadFn = Future<void> Function(
  Uri url,
  File destination, {
  void Function(int received, int total)? onProgress,
});
typedef UpdateFetchTextFn = Future<String> Function(Uri url);
typedef UpdatePlatformSpecFn = Future<UpdatePlatformSpec> Function();
typedef UpdateStagingDirFn = Future<Directory> Function(String version);
typedef UpdateApplyFn = Future<UpdateInstallResult> Function(
  UpdatePlatformSpec spec,
  File file,
);

/// Full OTA updater pulling verified releases from GitHub Releases with an
/// automatic check + background download flow and persistent opt-out setting.
class AppUpdater extends ChangeNotifier {
  AppUpdater({
    required StorageService storage,
    this.repository = defaultRepository,
    Future<String> Function()? currentVersionProvider,
    UpdateFetchReleaseFn? fetchLatestRelease,
    UpdateFetchReleaseFn? fetchLatestStableRelease,
    UpdateDownloadFn? downloadFile,
    UpdateFetchTextFn? fetchText,
    UpdatePlatformSpecFn? platformSpecProvider,
    UpdateStagingDirFn? stagingDirProvider,
    UpdateApplyFn? applyUpdate,
    Future<bool> Function()? openPermissionSettings,
    this.startupDelay = const Duration(seconds: 3),
    this.checkInterval = const Duration(hours: 6),
    this.exitProcess = _defaultExitProcess,
  })  : _storage = storage,
        _currentVersionProvider = currentVersionProvider,
        _fetchLatestRelease = fetchLatestRelease,
        _fetchLatestStableRelease = fetchLatestStableRelease,
        _downloadFile = downloadFile,
        _fetchText = fetchText,
        _platformSpecProvider = platformSpecProvider,
        _stagingDirProvider = stagingDirProvider,
        _applyUpdate = applyUpdate,
        _openPermissionSettings = openPermissionSettings {
    final lastMs = _storage.getLastUpdateCheckMs();
    _state = AppUpdateState(
      autoUpdatesEnabled: _storage.getAutoUpdatesEnabled(),
      testUpdatesEnabled: _storage.getTestUpdatesEnabled(),
      lastCheckedAt: lastMs != null
          ? DateTime.fromMillisecondsSinceEpoch(lastMs)
          : null,
    );
  }

  static const String defaultRepository = 'ensemble-agent/native-client';
  static const MethodChannel androidChannel =
      MethodChannel('dev.ensemble.ensemble_client/updater');
  static const int _maxRedirects = 6;

  final StorageService _storage;
  final String repository;
  final Future<String> Function()? _currentVersionProvider;
  final UpdateFetchReleaseFn? _fetchLatestRelease;
  final UpdateFetchReleaseFn? _fetchLatestStableRelease;
  final UpdateDownloadFn? _downloadFile;
  final UpdateFetchTextFn? _fetchText;
  final UpdatePlatformSpecFn? _platformSpecProvider;
  final UpdateStagingDirFn? _stagingDirProvider;
  final UpdateApplyFn? _applyUpdate;
  final Future<bool> Function()? _openPermissionSettings;
  final Duration startupDelay;
  final Duration checkInterval;
  final void Function(int code) exitProcess;

  late AppUpdateState _state;
  Timer? _startupTimer;
  Timer? _periodicTimer;
  bool _started = false;
  bool _disposed = false;
  Future<void>? _activeCheck;
  Future<void>? _activeDownload;
  UpdatePlatformSpec? _cachedSpec;
  HttpClient? _httpClient;

  AppUpdateState get state => _state;
  bool get autoUpdatesEnabled => _state.autoUpdatesEnabled;
  bool get testUpdatesEnabled => _state.testUpdatesEnabled;

  void _emit(AppUpdateState next) {
    if (_disposed) return;
    _state = next;
    notifyListeners();
  }

  static void _defaultExitProcess(int code) => exit(code);

  Future<String> _resolveCurrentVersion() async {
    if (_currentVersionProvider != null) {
      return _currentVersionProvider();
    }
    try {
      return (await PackageInfo.fromPlatform()).version;
    } catch (_) {
      return '';
    }
  }

  Future<UpdatePlatformSpec> _resolveSpec() async {
    final cached = _cachedSpec;
    if (cached != null) return cached;
    if (_platformSpecProvider != null) {
      final spec = await _platformSpecProvider();
      _cachedSpec = spec;
      return spec;
    }
    final arch = await _detectHostArch();
    final spec = resolveUpdatePlatformSpec(
      operatingSystem: Platform.operatingSystem,
      arch: arch,
      appImagePath: Platform.environment['APPIMAGE'],
    );
    _cachedSpec = spec;
    return spec;
  }

  static Future<String> _detectHostArch() async {
    if (Platform.isAndroid) return 'arm64';
    if (Platform.isWindows) {
      final env = Platform.environment;
      final arch = env['PROCESSOR_ARCHITEW6432'] ?? env['PROCESSOR_ARCHITECTURE'] ?? '';
      return normalizeUpdateArch(arch);
    }
    if (Platform.isMacOS) {
      try {
        final sysctl = await Process.run('sysctl', ['-in', 'hw.optional.arm64']);
        if (sysctl.exitCode == 0 && sysctl.stdout.toString().trim() == '1') {
          return 'arm64';
        }
      } catch (_) {}
    }
    try {
      final res = await Process.run('uname', ['-m']);
      if (res.exitCode == 0) {
        return normalizeUpdateArch(res.stdout.toString());
      }
    } catch (_) {}
    return 'x86_64';
  }

  /// Initializes the updater, cleans stale temp files, and starts automatic
  /// GitHub release checks when [autoUpdatesEnabled] is `true`.
  Future<void> start() async {
    if (_started || _disposed) return;
    _started = true;
    final ver = await _resolveCurrentVersion();
    _emit(_state.copyWith(currentVersion: ver));
    unawaited(_cleanupOldTempDirs(ver));
    if (_state.autoUpdatesEnabled) {
      _scheduleAutomaticChecks();
    }
  }

  void _scheduleAutomaticChecks() {
    _cancelTimers();
    if (!_state.autoUpdatesEnabled || _disposed) return;
    _startupTimer = Timer(startupDelay, () {
      if (_disposed || !_state.autoUpdatesEnabled) return;
      unawaited(checkForUpdates(manual: false));
    });
    _periodicTimer = Timer.periodic(checkInterval, (_) {
      if (_disposed || !_state.autoUpdatesEnabled) return;
      unawaited(checkForUpdates(manual: false));
    });
  }

  void _cancelTimers() {
    _startupTimer?.cancel();
    _startupTimer = null;
    _periodicTimer?.cancel();
    _periodicTimer = null;
  }

  /// Persists the opt-out setting and enables/disables automatic checks.
  Future<void> setAutoUpdatesEnabled(bool enabled) async {
    if (_state.autoUpdatesEnabled == enabled) return;
    await _storage.setAutoUpdatesEnabled(enabled);
    _emit(_state.copyWith(autoUpdatesEnabled: enabled));
    if (enabled) {
      _scheduleAutomaticChecks();
      unawaited(checkForUpdates(manual: false));
    } else {
      _cancelTimers();
    }
  }

  /// Persists whether prerelease test builds should be offered for updates.
  Future<void> setTestUpdatesEnabled(bool enabled) async {
    if (_state.testUpdatesEnabled == enabled) return;
    await _storage.setTestUpdatesEnabled(enabled);
    _emit(_state.copyWith(testUpdatesEnabled: enabled, clearError: true));
    unawaited(checkForUpdates(manual: true));
  }

  /// Fetches the latest non-prerelease stable GitHub Release and stages it
  /// for rollback (even if older than the currently installed test build).
  Future<void> rollbackToStable() async {
    if (_disposed) return;
    if (_state.stage == UpdateStage.downloading ||
        _state.stage == UpdateStage.verifying ||
        _state.stage == UpdateStage.installing) {
      return;
    }

    final currentRaw = _state.currentVersion.isNotEmpty
        ? _state.currentVersion
        : await _resolveCurrentVersion();

    _emit(
      _state.copyWith(
        stage: UpdateStage.checking,
        currentVersion: currentRaw,
        isRollback: true,
        clearError: true,
      ),
    );

    try {
      final stable = await (_fetchLatestStableRelease != null
          ? _fetchLatestStableRelease(currentRaw)
          : _defaultFetchLatestRelease(currentRaw, includePrereleases: false));

      final now = DateTime.now();
      await _storage.setLastUpdateCheckMs(now.millisecondsSinceEpoch);

      if (_disposed) return;
      if (stable == null || stable.draft || stable.prerelease) {
        _emit(
          _state.copyWith(
            stage: UpdateStage.error,
            isRollback: false,
            lastCheckedAt: now,
            errorMessage: 'No stable release found on GitHub Releases.',
          ),
        );
        return;
      }

      final spec = await _resolveSpec();
      final asset = spec.assetName.isNotEmpty
          ? stable.findAsset(spec.assetName)
          : null;

      _emit(
        _state.copyWith(
          stage: UpdateStage.available,
          currentVersion: currentRaw,
          isRollback: true,
          release: stable,
          asset: asset,
          clearAsset: asset == null,
          clearDownloadedFile: true,
          progress: 0.0,
          downloadedBytes: 0,
          totalBytes: asset?.sizeBytes ?? 0,
          lastCheckedAt: now,
          clearError: true,
          dismissed: false,
        ),
      );

      if (asset != null) {
        await downloadUpdate(autoInstallAfter: true);
      }
    } catch (e) {
      AppLogger.instance.warn(
        'Stable rollback failed: ${AppLogger.describeError(e)}',
      );
      if (_disposed) return;
      _emit(
        _state.copyWith(
          stage: UpdateStage.error,
          isRollback: false,
          errorMessage: _friendlyError(e),
        ),
      );
    }
  }

  /// Dismisses the update banner for the current session without disabling updates.
  void dismissBanner() {
    if (_state.dismissed) return;
    _emit(_state.copyWith(dismissed: true));
  }

  /// Skips the currently discovered version for future automatic checks.
  Future<void> skipCurrentUpdate() async {
    final tag = _state.release?.tagName;
    if (tag != null && tag.isNotEmpty) {
      await _storage.setSkippedUpdateVersion(tag);
    }
    _emit(_state.copyWith(dismissed: true));
  }

  /// Checks GitHub Releases for a newer version.
  ///
  /// When [manual] is `false`, respects [autoUpdatesEnabled], honors
  /// `skippedUpdateVersion`, suppresses transient error banners, and
  /// automatically downloads + verifies the release asset so it is ready to install.
  Future<void> checkForUpdates({bool manual = true}) async {
    if (_disposed) return;
    if (!manual && !_state.autoUpdatesEnabled) return;
    if (_activeCheck != null) return _activeCheck;
    if (_state.stage == UpdateStage.downloading ||
        _state.stage == UpdateStage.verifying ||
        _state.stage == UpdateStage.installing) {
      return;
    }

    final future = _runCheck(manual: manual);
    _activeCheck = future;
    try {
      await future;
    } finally {
      if (identical(_activeCheck, future)) {
        _activeCheck = null;
      }
    }
  }

  Future<void> _runCheck({required bool manual}) async {
    final currentRaw = _state.currentVersion.isNotEmpty
        ? _state.currentVersion
        : await _resolveCurrentVersion();
    final currentVer = AppSemVer.tryParse(currentRaw);

    if (manual || _state.stage == UpdateStage.idle || _state.stage == UpdateStage.upToDate) {
      _emit(
        _state.copyWith(
          stage: UpdateStage.checking,
          currentVersion: currentRaw,
          clearError: true,
        ),
      );
    }

    try {
      final release = await (_fetchLatestRelease != null
          ? _fetchLatestRelease(currentRaw)
          : _defaultFetchLatestRelease(
              currentRaw,
              includePrereleases: _state.testUpdatesEnabled,
            ));

      final now = DateTime.now();
      await _storage.setLastUpdateCheckMs(now.millisecondsSinceEpoch);

      if (_disposed) return;
      final allowPrerelease = _state.testUpdatesEnabled;
      if (release == null ||
          release.draft ||
          (release.prerelease && !allowPrerelease)) {
        _emit(
          _state.copyWith(
            stage: UpdateStage.upToDate,
            isRollback: false,
            lastCheckedAt: now,
            clearRelease: true,
            clearAsset: true,
            clearDownloadedFile: true,
            clearError: true,
            dismissed: false,
          ),
        );
        return;
      }

      final isNewer = currentVer == null
          ? release.tagName.replaceFirst(RegExp(r'^v'), '') != currentRaw
          : release.version.compareTo(currentVer) > 0;

      if (!isNewer) {
        _emit(
          _state.copyWith(
            stage: UpdateStage.upToDate,
            isRollback: false,
            lastCheckedAt: now,
            clearRelease: true,
            clearAsset: true,
            clearDownloadedFile: true,
            clearError: true,
            dismissed: false,
          ),
        );
        return;
      }

      final skipped = _storage.getSkippedUpdateVersion();
      if (!manual && skipped == release.tagName) {
        _emit(
          _state.copyWith(
            stage: UpdateStage.upToDate,
            lastCheckedAt: now,
            clearError: true,
          ),
        );
        return;
      }

      final spec = await _resolveSpec();
      final asset = spec.assetName.isNotEmpty
          ? release.findAsset(spec.assetName)
          : null;

      // Preserve already-downloaded & staged file for the same release.
      final alreadyStaged = _state.release?.tagName == release.tagName &&
          _state.stage == UpdateStage.readyToInstall &&
          _state.downloadedFilePath != null &&
          await File(_state.downloadedFilePath!).exists();

      if (alreadyStaged) {
        _emit(
          _state.copyWith(
            lastCheckedAt: now,
            dismissed: manual ? false : _state.dismissed,
            clearError: true,
          ),
        );
        return;
      }

      _emit(
        _state.copyWith(
          stage: UpdateStage.available,
          currentVersion: currentRaw,
          isRollback: false,
          release: release,
          asset: asset,
          clearAsset: asset == null,
          clearDownloadedFile: true,
          progress: 0.0,
          downloadedBytes: 0,
          totalBytes: asset?.sizeBytes ?? 0,
          lastCheckedAt: now,
          clearError: true,
          dismissed: false,
        ),
      );

      // Automatically download & verify in the background when auto-updates are ON
      // so the update is ready for one-click install & restart.
      if (!manual && _state.autoUpdatesEnabled && asset != null) {
        await downloadUpdate();
      }
    } catch (e) {
      AppLogger.instance.warn(
        'Update check failed: ${AppLogger.describeError(e)}',
      );
      if (_disposed) return;
      if (manual) {
        _emit(
          _state.copyWith(
            stage: UpdateStage.error,
            errorMessage: _friendlyError(e),
          ),
        );
      } else if (_state.stage == UpdateStage.checking) {
        _emit(_state.copyWith(stage: UpdateStage.idle));
      }
    }
  }

  /// Downloads and SHA-256 verifies the currently available release asset.
  Future<void> downloadUpdate({bool autoInstallAfter = false}) async {
    if (_disposed) return;
    if (_activeDownload != null) {
      await _activeDownload;
      if (autoInstallAfter && _state.stage == UpdateStage.readyToInstall) {
        await installDownloadedUpdate();
      }
      return;
    }
    final release = _state.release;
    final asset = _state.asset;
    if (release == null || asset == null) {
      _emit(
        _state.copyWith(
          stage: UpdateStage.error,
          errorMessage: 'No compatible update package found for this device.',
        ),
      );
      return;
    }

    final future = _runDownload(release, asset);
    _activeDownload = future;
    try {
      await future;
    } finally {
      if (identical(_activeDownload, future)) {
        _activeDownload = null;
      }
    }

    if (autoInstallAfter && !_disposed && _state.stage == UpdateStage.readyToInstall) {
      await installDownloadedUpdate();
    }
  }

  Future<void> _runDownload(GitHubRelease release, ReleaseAsset asset) async {
    final assetUri = Uri.tryParse(asset.downloadUrl);
    if (assetUri == null || assetUri.scheme.toLowerCase() != 'https') {
      _emit(
        _state.copyWith(
          stage: UpdateStage.error,
          errorMessage: 'Refusing to download update over non-HTTPS URL.',
        ),
      );
      return;
    }

    _emit(
      _state.copyWith(
        stage: UpdateStage.downloading,
        progress: 0.0,
        downloadedBytes: 0,
        totalBytes: asset.sizeBytes,
        clearError: true,
        dismissed: false,
      ),
    );

    Directory? stagingDir;
    File? partFile;
    File? finalFile;

    try {
      stagingDir = await _resolveStagingDir(release.tagName);
      if (!await stagingDir.exists()) {
        await stagingDir.create(recursive: true);
      }

      final safeName = asset.name.split(RegExp(r'[/\\]')).last;
      finalFile = File('${stagingDir.path}${Platform.pathSeparator}$safeName');
      partFile = File('${finalFile.path}.part');
      if (await partFile.exists()) await partFile.delete();

      final checksumAsset = release.findAsset(UpdatePlatformSpec.checksumAssetName);
      String? expectedSha256;
      if (checksumAsset != null) {
        final checksumUri = Uri.tryParse(checksumAsset.downloadUrl);
        if (checksumUri == null || checksumUri.scheme.toLowerCase() != 'https') {
          throw const FormatException(
            'Refusing to fetch checksum manifest over non-HTTPS URL.',
          );
        }
        final text = await (_fetchText != null
            ? _fetchText(checksumUri)
            : _defaultFetchText(checksumUri));
        final sums = parseSha256Sums(text);
        expectedSha256 = sums[safeName];
        if (expectedSha256 == null) {
          throw FormatException(
            'Missing SHA-256 checksum entry for $safeName.',
          );
        }
      }

      var lastEmitMs = 0;
      void handleProgress(int received, int total) {
        if (_disposed) return;
        final effectiveTotal = total > 0 ? total : asset.sizeBytes;
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        if (nowMs - lastEmitMs < 80 && received < effectiveTotal) return;
        lastEmitMs = nowMs;
        final frac = effectiveTotal > 0
            ? (received / effectiveTotal).clamp(0.0, 1.0)
            : 0.0;
        _emit(
          _state.copyWith(
            stage: UpdateStage.downloading,
            progress: frac,
            downloadedBytes: received,
            totalBytes: effectiveTotal,
          ),
        );
      }

      if (_downloadFile != null) {
        await _downloadFile(assetUri, partFile, onProgress: handleProgress);
      } else {
        await _defaultDownloadFile(assetUri, partFile, onProgress: handleProgress);
      }

      if (_disposed) return;

      _emit(
        _state.copyWith(
          stage: UpdateStage.verifying,
          progress: 1.0,
        ),
      );

      if (expectedSha256 != null) {
        final actual = await _computeFileSha256(partFile);
        if (actual != expectedSha256) {
          await partFile.delete();
          throw FormatException(
            'Update verification failed (SHA-256 mismatch for $safeName).',
          );
        }
      }

      if (await finalFile.exists()) {
        await finalFile.delete();
      }
      await partFile.rename(finalFile.path);
      partFile = null;

      await _storage.setSkippedUpdateVersion(null);
      _emit(
        _state.copyWith(
          stage: UpdateStage.readyToInstall,
          downloadedFilePath: finalFile.path,
          progress: 1.0,
          clearError: true,
        ),
      );
      AppLogger.instance.info(
        'Verified update ${release.tagName} (${finalFile.path})',
      );
    } catch (e) {
      if (partFile != null && await partFile.exists()) {
        try {
          await partFile.delete();
        } catch (_) {}
      }
      AppLogger.instance.warn(
        'Update download failed: ${AppLogger.describeError(e)}',
      );
      if (_disposed) return;
      _emit(
        _state.copyWith(
          stage: UpdateStage.error,
          errorMessage: _friendlyError(e),
        ),
      );
    }
  }

  /// Installs the downloaded & verified update package and relaunches the app.
  Future<void> installDownloadedUpdate() async {
    if (_disposed) return;
    final path = _state.downloadedFilePath;
    if (path == null || path.isEmpty) {
      await downloadUpdate(autoInstallAfter: true);
      return;
    }
    final file = File(path);
    if (!await file.exists()) {
      _emit(_state.copyWith(clearDownloadedFile: true, stage: UpdateStage.available));
      await downloadUpdate(autoInstallAfter: true);
      return;
    }

    final spec = await _resolveSpec();
    _emit(_state.copyWith(stage: UpdateStage.installing, clearError: true));

    final result = await (_applyUpdate != null
        ? _applyUpdate(spec, file)
        : _defaultApplyUpdate(spec, file));

    if (_disposed) return;
    if (result.needsPermission) {
      _emit(
        _state.copyWith(
          stage: UpdateStage.needsPermission,
          errorMessage: result.errorMessage ??
              'Allow "Install unknown apps" for Ensemble to install this update.',
        ),
      );
      return;
    }
    if (!result.started) {
      _emit(
        _state.copyWith(
          stage: UpdateStage.error,
          errorMessage: result.errorMessage ?? 'Could not install update.',
        ),
      );
      return;
    }

    // Desktop updaters detach and wait for our PID to exit before replacing files.
    if (spec.kind != UpdateInstallKind.androidApk) {
      await Future<void>.delayed(const Duration(milliseconds: 180));
      exitProcess(0);
    } else {
      // Android PackageInstaller dialog runs in-place; restore ready state if user cancels.
      _emit(_state.copyWith(stage: UpdateStage.readyToInstall));
    }
  }

  /// Opens Android's "Install unknown apps" settings page for Ensemble.
  Future<bool> openInstallPermissionSettings() async {
    if (_openPermissionSettings != null) {
      return _openPermissionSettings();
    }
    if (!Platform.isAndroid) return false;
    try {
      return await androidChannel.invokeMethod<bool>(
            'openInstallPermissionSettings',
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<Directory> _resolveStagingDir(String version) async {
    if (_stagingDirProvider != null) {
      return _stagingDirProvider(version);
    }
    final tmp = await getTemporaryDirectory();
    final safeVer = version.replaceAll(RegExp(r'[^0-9A-Za-z._\-]'), '_');
    return Directory(
      '${tmp.path}${Platform.pathSeparator}ensemble-updates${Platform.pathSeparator}$safeVer',
    );
  }

  Future<void> _cleanupOldTempDirs(String currentVersion) async {
    if (_stagingDirProvider != null) return;
    try {
      final tmp = await getTemporaryDirectory();
      final root = Directory('${tmp.path}${Platform.pathSeparator}ensemble-updates');
      if (!await root.exists()) return;
      final cur = AppSemVer.tryParse(currentVersion);
      await for (final entity in root.list()) {
        if (entity is! Directory) continue;
        final name = entity.path.split(RegExp(r'[/\\]')).last;
        final dirVer = AppSemVer.tryParse(name);
        if (cur != null && dirVer != null && dirVer.compareTo(cur) <= 0) {
          try {
            await entity.delete(recursive: true);
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  Future<String> _computeFileSha256(File file) async {
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString().toLowerCase();
  }

  HttpClient _getClient() {
    return _httpClient ??= HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
  }

  Future<HttpClientResponse> _getHttpsWithRedirects(
    Uri url, {
    Map<String, String> headers = const {},
  }) async {
    var current = url;
    for (var hop = 0; hop <= _maxRedirects; hop++) {
      if (current.scheme.toLowerCase() != 'https') {
        throw FormatException('Refusing non-HTTPS redirect to $current');
      }
      final req = await _getClient().getUrl(current);
      req.followRedirects = false;
      headers.forEach(req.headers.set);
      final res = await req.close();
      if (res.isRedirect ||
          res.statusCode == 301 ||
          res.statusCode == 302 ||
          res.statusCode == 303 ||
          res.statusCode == 307 ||
          res.statusCode == 308) {
        final location = res.headers.value(HttpHeaders.locationHeader);
        await res.drain<void>();
        if (location == null || location.isEmpty) {
          throw HttpException('Redirect missing Location header', uri: current);
        }
        current = current.resolve(location);
        continue;
      }
      return res;
    }
    throw HttpException('Too many redirects while fetching $url', uri: url);
  }

  Future<GitHubRelease?> _defaultFetchLatestRelease(
    String currentVersion, {
    bool includePrereleases = false,
  }) async {
    final headers = {
      HttpHeaders.acceptHeader: 'application/vnd.github+json',
      HttpHeaders.userAgentHeader:
          'Ensemble-Native-Client/${currentVersion.isEmpty ? 'unknown' : currentVersion}',
    };
    if (!includePrereleases) {
      final uri = Uri.https(
        'api.github.com',
        '/repos/$repository/releases/latest',
      );
      final res = await _getHttpsWithRedirects(uri, headers: headers);
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode == 404) return null;
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException(
          'GitHub Releases returned HTTP ${res.statusCode}',
          uri: uri,
        );
      }
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) return null;
      return GitHubRelease.tryFromJson(decoded);
    }

    final uri = Uri.https(
      'api.github.com',
      '/repos/$repository/releases',
      const {'per_page': '15'},
    );
    final res = await _getHttpsWithRedirects(uri, headers: headers);
    final body = await res.transform(utf8.decoder).join();
    if (res.statusCode == 404) return null;
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw HttpException(
        'GitHub Releases returned HTTP ${res.statusCode}',
        uri: uri,
      );
    }
    final decoded = jsonDecode(body);
    if (decoded is! List) return null;
    GitHubRelease? best;
    for (final entry in decoded) {
      if (entry is! Map) continue;
      final parsed = GitHubRelease.tryFromJson(Map<String, dynamic>.from(entry));
      if (parsed == null || parsed.draft) continue;
      if (best == null || parsed.version.compareTo(best.version) > 0) {
        best = parsed;
      }
    }
    return best;
  }

  Future<String> _defaultFetchText(Uri url) async {
    final res = await _getHttpsWithRedirects(
      url,
      headers: {
        HttpHeaders.userAgentHeader: 'Ensemble-Native-Client',
      },
    );
    final body = await res.transform(utf8.decoder).join();
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw HttpException(
        'Download failed with HTTP ${res.statusCode}',
        uri: url,
      );
    }
    return body;
  }

  Future<void> _defaultDownloadFile(
    Uri url,
    File destination, {
    void Function(int received, int total)? onProgress,
  }) async {
    final res = await _getHttpsWithRedirects(
      url,
      headers: {
        HttpHeaders.userAgentHeader: 'Ensemble-Native-Client',
      },
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      await res.drain<void>();
      throw HttpException(
        'Asset download failed with HTTP ${res.statusCode}',
        uri: url,
      );
    }
    final total = res.contentLength;
    var received = 0;
    final sink = destination.openWrite();
    try {
      await for (final chunk in res) {
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
  }

  Future<UpdateInstallResult> _defaultApplyUpdate(
    UpdatePlatformSpec spec,
    File file,
  ) async {
    try {
      switch (spec.kind) {
        case UpdateInstallKind.androidApk:
          return await _applyAndroidApk(file);
        case UpdateInstallKind.linuxAppImage:
          return await _applyLinuxAppImage(file);
        case UpdateInstallKind.linuxTarGz:
          return await _applyLinuxTarGz(file);
        case UpdateInstallKind.macosZip:
          return await _applyMacosZip(file);
        case UpdateInstallKind.windowsZip:
          return await _applyWindowsZip(file);
        case UpdateInstallKind.unsupported:
          return const UpdateInstallResult(
            started: false,
            errorMessage: 'Automatic install is not supported on this platform.',
          );
      }
    } catch (e) {
      return UpdateInstallResult(
        started: false,
        errorMessage: _friendlyError(e),
      );
    }
  }

  Future<UpdateInstallResult> _applyAndroidApk(File apkFile) async {
    final canInstall =
        await androidChannel.invokeMethod<bool>('canInstallPackages') ?? false;
    if (!canInstall) {
      return const UpdateInstallResult(
        started: false,
        needsPermission: true,
        errorMessage:
            'Allow "Install unknown apps" for Ensemble to install updates.',
      );
    }
    try {
      final res = await androidChannel.invokeMethod<bool>(
        'installApk',
        {'path': apkFile.path},
      );
      return UpdateInstallResult(started: res ?? true);
    } on PlatformException catch (e) {
      final msg = (e.message ?? '').toLowerCase();
      if (msg.contains('cancel') || msg.contains('abort')) {
        return const UpdateInstallResult(started: true);
      }
      if (msg.contains('downgrade') || msg.contains('version_downgrade')) {
        return const UpdateInstallResult(
          started: false,
          errorMessage:
              'Android blocks downgrading from a test build in place. Uninstall Ensemble and install the stable APK from GitHub Releases.',
        );
      }
      return UpdateInstallResult(
        started: false,
        errorMessage: e.message ?? 'Failed to install update APK.',
      );
    }
  }

  Future<UpdateInstallResult> _applyLinuxAppImage(File newAppImage) async {
    final targetPath = Platform.environment['APPIMAGE'] ?? '';
    if (targetPath.isEmpty) {
      return const UpdateInstallResult(
        started: false,
        errorMessage: 'APPIMAGE path not found; download manually from GitHub.',
      );
    }
    final targetParent = File(targetPath).parent;
    if (!await _isDirWritable(targetParent)) {
      return UpdateInstallResult(
        started: false,
        errorMessage:
            'Cannot write to ${targetParent.path}. Move the AppImage to a writable folder to enable automatic updates.',
      );
    }

    await Process.run('chmod', ['+x', newAppImage.path]);
    final scriptFile = File('${newAppImage.parent.path}/apply_update.sh');
    final script = '''
#!/bin/sh
set -eu
PID=${_shQuote(pid.toString())}
NEW_FILE=${_shQuote(newAppImage.path)}
TARGET=${_shQuote(targetPath)}
STAGE="\${TARGET}.new.\$\$"

while kill -0 "\$PID" 2>/dev/null; do
  sleep 0.2
done

cp -f "\$NEW_FILE" "\$STAGE"
chmod +x "\$STAGE"
mv -f "\$STAGE" "\$TARGET"
rm -f "\$NEW_FILE" ${_shQuote(scriptFile.path)}
nohup "\$TARGET" >/dev/null 2>&1 &
''';
    await scriptFile.writeAsString(script);
    await Process.run('chmod', ['+x', scriptFile.path]);
    await Process.start(
      '/bin/sh',
      [scriptFile.path],
      mode: ProcessStartMode.detached,
    );
    return const UpdateInstallResult(started: true);
  }

  Future<UpdateInstallResult> _applyLinuxTarGz(File archive) async {
    final exe = File(Platform.resolvedExecutable);
    final installDir = exe.parent;
    if (!await _isDirWritable(installDir)) {
      return UpdateInstallResult(
        started: false,
        errorMessage:
            'Cannot write to ${installDir.path}. Reinstall in a user-writable location or update manually from GitHub.',
      );
    }

    final stagingDir = Directory('${archive.parent.path}/extracted');
    if (await stagingDir.exists()) await stagingDir.delete(recursive: true);
    await stagingDir.create(recursive: true);

    final tar = await Process.run('tar', ['-xzf', archive.path, '-C', stagingDir.path]);
    if (tar.exitCode != 0) {
      return UpdateInstallResult(
        started: false,
        errorMessage: 'Failed to extract update archive: ${tar.stderr}',
      );
    }
    if (!await File('${stagingDir.path}/ensemble_client').exists()) {
      return const UpdateInstallResult(
        started: false,
        errorMessage: 'Update archive is missing ensemble_client executable.',
      );
    }

    final scriptFile = File('${archive.parent.path}/apply_update.sh');
    final script = '''
#!/bin/sh
set -eu
PID=${_shQuote(pid.toString())}
STAGING=${_shQuote(stagingDir.path)}
TARGET=${_shQuote(installDir.path)}
EXE=${_shQuote(exe.path)}
PARENT="\$(dirname "\$TARGET")"
NEW_DIR="\${TARGET}.new.\$\$"
OLD_DIR="\${TARGET}.old.\$\$"

while kill -0 "\$PID" 2>/dev/null; do
  sleep 0.2
done

if [ -w "\$PARENT" ]; then
  rm -rf "\$NEW_DIR" "\$OLD_DIR"
  cp -a "\$STAGING" "\$NEW_DIR"
  chmod +x "\$NEW_DIR/ensemble_client"
  mv "\$TARGET" "\$OLD_DIR"
  if mv "\$NEW_DIR" "\$TARGET"; then
    rm -rf "\$OLD_DIR"
  else
    mv "\$OLD_DIR" "\$TARGET"
    exit 1
  fi
else
  cp -a "\$STAGING"/. "\$TARGET"/
  chmod +x "\$EXE"
fi

rm -rf "\$STAGING" ${_shQuote(archive.path)} ${_shQuote(scriptFile.path)}
nohup "\$EXE" >/dev/null 2>&1 &
''';
    await scriptFile.writeAsString(script);
    await Process.run('chmod', ['+x', scriptFile.path]);
    await Process.start(
      '/bin/sh',
      [scriptFile.path],
      mode: ProcessStartMode.detached,
    );
    return const UpdateInstallResult(started: true);
  }

  Future<UpdateInstallResult> _applyMacosZip(File zipFile) async {
    var current = File(Platform.resolvedExecutable).parent;
    Directory? appBundle;
    while (current.path != current.parent.path) {
      if (current.path.endsWith('.app')) {
        appBundle = current;
        break;
      }
      current = current.parent;
    }
    if (appBundle == null) {
      return const UpdateInstallResult(
        started: false,
        errorMessage: 'Could not locate running .app bundle path.',
      );
    }
    final parentDir = appBundle.parent;
    if (!await _isDirWritable(parentDir)) {
      return UpdateInstallResult(
        started: false,
        errorMessage:
            'Cannot write to ${parentDir.path}. Move Ensemble.app to a writable folder or update manually.',
      );
    }

    final stagingDir = Directory('${zipFile.parent.path}/extracted');
    if (await stagingDir.exists()) await stagingDir.delete(recursive: true);
    await stagingDir.create(recursive: true);

    final ditto = await Process.run('ditto', ['-x', '-k', zipFile.path, stagingDir.path]);
    if (ditto.exitCode != 0) {
      return UpdateInstallResult(
        started: false,
        errorMessage: 'Failed to unpack macOS update: ${ditto.stderr}',
      );
    }

    Directory? extractedApp;
    await for (final entity in stagingDir.list()) {
      if (entity is Directory && entity.path.endsWith('.app')) {
        extractedApp = entity;
        break;
      }
    }
    if (extractedApp == null) {
      return const UpdateInstallResult(
        started: false,
        errorMessage: 'macOS update archive is missing an .app bundle.',
      );
    }

    final scriptFile = File('${zipFile.parent.path}/apply_update.sh');
    final script = '''
#!/bin/sh
set -eu
PID=${_shQuote(pid.toString())}
NEW_APP=${_shQuote(extractedApp.path)}
TARGET_APP=${_shQuote(appBundle.path)}
PARENT="\$(dirname "\$TARGET_APP")"
STAGE_APP="\${PARENT}/.Ensemble.app.new.\$\$"
OLD_APP="\${PARENT}/.Ensemble.app.old.\$\$"

while kill -0 "\$PID" 2>/dev/null; do
  sleep 0.2
done

rm -rf "\$STAGE_APP" "\$OLD_APP"
ditto "\$NEW_APP" "\$STAGE_APP"
mv "\$TARGET_APP" "\$OLD_APP"
if mv "\$STAGE_APP" "\$TARGET_APP"; then
  rm -rf "\$OLD_APP"
else
  mv "\$OLD_APP" "\$TARGET_APP"
  exit 1
fi
xattr -dr com.apple.quarantine "\$TARGET_APP" >/dev/null 2>&1 || true
rm -rf ${_shQuote(stagingDir.path)} ${_shQuote(zipFile.path)} ${_shQuote(scriptFile.path)}
open -n "\$TARGET_APP"
''';
    await scriptFile.writeAsString(script);
    await Process.run('chmod', ['+x', scriptFile.path]);
    await Process.start(
      '/bin/sh',
      [scriptFile.path],
      mode: ProcessStartMode.detached,
    );
    return const UpdateInstallResult(started: true);
  }

  Future<UpdateInstallResult> _applyWindowsZip(File zipFile) async {
    final exe = File(Platform.resolvedExecutable);
    final installDir = exe.parent;
    if (!await _isDirWritable(installDir)) {
      return UpdateInstallResult(
        started: false,
        errorMessage:
            'Cannot write to ${installDir.path}. Reinstall in a writable folder or update manually from GitHub.',
      );
    }

    final stagingDir = Directory('${zipFile.parent.path}\\extracted');
    if (await stagingDir.exists()) await stagingDir.delete(recursive: true);
    await stagingDir.create(recursive: true);

    final expand = await Process.run(
      'powershell',
      [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        'Expand-Archive -LiteralPath ${_psQuote(zipFile.path)} -DestinationPath ${_psQuote(stagingDir.path)} -Force',
      ],
    );
    if (expand.exitCode != 0) {
      return UpdateInstallResult(
        started: false,
        errorMessage: 'Failed to unpack Windows update: ${expand.stderr}',
      );
    }

    final scriptFile = File('${zipFile.parent.path}\\apply_update.ps1');
    final script = '''
\$ErrorActionPreference = 'Stop'
\$pidToWait = $pid
\$staging = ${_psQuote(stagingDir.path)}
\$target = ${_psQuote(installDir.path)}
\$exe = ${_psQuote(exe.path)}
\$zip = ${_psQuote(zipFile.path)}
\$self = ${_psQuote(scriptFile.path)}

try {
  Wait-Process -Id \$pidToWait -ErrorAction SilentlyContinue
} catch {}
Start-Sleep -Milliseconds 300
Copy-Item -Path (Join-Path \$staging '*') -Destination \$target -Recurse -Force
Start-Process -FilePath \$exe
Remove-Item -Path \$staging -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -Path \$zip -Force -ErrorAction SilentlyContinue
Remove-Item -Path \$self -Force -ErrorAction SilentlyContinue
''';
    await scriptFile.writeAsString(script);
    await Process.start(
      'powershell',
      [
        '-NoProfile',
        '-NonInteractive',
        '-WindowStyle',
        'Hidden',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        scriptFile.path,
      ],
      mode: ProcessStartMode.detached,
    );
    return const UpdateInstallResult(started: true);
  }

  static Future<bool> _isDirWritable(Directory dir) async {
    try {
      final probe = File(
        '${dir.path}${Platform.pathSeparator}.ensemble_write_probe_$pid',
      );
      await probe.writeAsString('ok');
      await probe.delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  static String _shQuote(String value) => "'${value.replaceAll("'", "'\\''")}'";

  static String _psQuote(String value) => "'${value.replaceAll("'", "''")}'";

  static String _friendlyError(Object e) {
    if (e is FormatException) return e.message;
    if (e is HttpException) return e.message;
    if (e is SocketException) return 'Could not reach GitHub Releases.';
    if (e is TimeoutException) return 'Update request timed out.';
    final raw = AppLogger.describeError(e);
    return raw.length > 160 ? '${raw.substring(0, 159)}…' : raw;
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelTimers();
    _httpClient?.close(force: true);
    _httpClient = null;
    super.dispose();
  }
}
