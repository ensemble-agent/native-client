import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ensemble_client/services/app_updater.dart';
import 'package:ensemble_client/services/storage_service.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/update_banner.dart';

void main() {
  Future<StorageService> makeStorage({Map<String, Object> initial = const {}}) async {
    SharedPreferences.setMockInitialValues(initial);
    FlutterSecureStorage.setMockInitialValues({});
    return StorageService.create();
  }

  GitHubRelease makeRelease({
    String tag = 'v1.3.16',
    String assetName = 'Ensemble-x86_64.AppImage',
    String assetUrl = 'https://github.com/ensemble-agent/native-client/releases/download/v1.3.16/Ensemble-x86_64.AppImage',
    String? checksumUrl = 'https://github.com/ensemble-agent/native-client/releases/download/v1.3.16/SHA256SUMS.txt',
    int sizeBytes = 12,
  }) {
    return GitHubRelease(
      tagName: tag,
      version: AppSemVer.tryParse(tag)!,
      htmlUrl: 'https://github.com/ensemble-agent/native-client/releases/tag/$tag',
      body: 'Release notes',
      assets: [
        ReleaseAsset(name: assetName, downloadUrl: assetUrl, sizeBytes: sizeBytes),
        if (checksumUrl != null)
          ReleaseAsset(name: 'SHA256SUMS.txt', downloadUrl: checksumUrl, sizeBytes: 128),
      ],
    );
  }

  group('AppSemVer', () {
    test('parses and compares release and prerelease versions', () {
      expect(AppSemVer.tryParse('v1.3.15')!.compareTo(AppSemVer.tryParse('1.3.14')!), greaterThan(0));
      expect(AppSemVer.tryParse('1.3.15+22')!.compareTo(AppSemVer.tryParse('v1.3.15')!), 0);
      expect(AppSemVer.tryParse('2.0.0')!.compareTo(AppSemVer.tryParse('1.99.99')!), greaterThan(0));
      expect(AppSemVer.tryParse('1.4.0-beta.1')!.compareTo(AppSemVer.tryParse('1.4.0')!), lessThan(0));
      expect(AppSemVer.tryParse('not-a-version'), isNull);
    });
  });

  group('parseSha256Sums', () {
    test('parses standard sha256sum output and binary marker lines', () {
      const h1 = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
      const h2 = 'fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210';
      final parsed = parseSha256Sums('$h1  Ensemble-x86_64.AppImage\n$h2 *./ensemble-android-arm64.apk\n');
      expect(parsed['Ensemble-x86_64.AppImage'], h1);
      expect(parsed['ensemble-android-arm64.apk'], h2);
    });
  });

  group('resolveUpdatePlatformSpec', () {
    test('maps every supported platform and architecture to exact release asset names', () {
      expect(
        resolveUpdatePlatformSpec(operatingSystem: 'linux', arch: 'x86_64', appImagePath: '/home/u/Ensemble.AppImage').assetName,
        'Ensemble-x86_64.AppImage',
      );
      expect(
        resolveUpdatePlatformSpec(operatingSystem: 'linux', arch: 'aarch64', appImagePath: '/home/u/Ensemble.AppImage').assetName,
        'Ensemble-aarch64.AppImage',
      );
      expect(
        resolveUpdatePlatformSpec(operatingSystem: 'linux', arch: 'x86_64').assetName,
        'ensemble-linux-x86_64.tar.gz',
      );
      expect(
        resolveUpdatePlatformSpec(operatingSystem: 'linux', arch: 'arm64').assetName,
        'ensemble-linux-arm64.tar.gz',
      );
      expect(
        resolveUpdatePlatformSpec(operatingSystem: 'windows', arch: 'x86_64').assetName,
        'ensemble-windows-x86_64.zip',
      );
      expect(
        resolveUpdatePlatformSpec(operatingSystem: 'windows', arch: 'arm64').assetName,
        'ensemble-windows-arm64.zip',
      );
      expect(
        resolveUpdatePlatformSpec(operatingSystem: 'macos', arch: 'arm64').assetName,
        'ensemble-macos-arm64.zip',
      );
      expect(
        resolveUpdatePlatformSpec(operatingSystem: 'macos', arch: 'x86_64').assetName,
        'ensemble-macos-x86_64.zip',
      );
      expect(
        resolveUpdatePlatformSpec(operatingSystem: 'android', arch: 'arm64').assetName,
        'ensemble-android-arm64.apk',
      );
    });
  });

  group('StorageService update preferences', () {
    test('autoUpdatesEnabled defaults to true and persists opt-out', () async {
      final storage = await makeStorage();
      expect(storage.getAutoUpdatesEnabled(), isTrue);
      await storage.setAutoUpdatesEnabled(false);
      expect(storage.getAutoUpdatesEnabled(), isFalse);
      await storage.setSkippedUpdateVersion('v1.3.16');
      expect(storage.getSkippedUpdateVersion(), 'v1.3.16');
      await storage.setLastUpdateCheckMs(123456);
      expect(storage.getLastUpdateCheckMs(), 123456);
    });
  });

  group('AppUpdater', () {
    late Directory tmpRoot;

    setUp(() async {
      tmpRoot = await Directory.systemTemp.createTemp('ensemble_updater_test_');
    });

    tearDown(() async {
      if (await tmpRoot.exists()) {
        await tmpRoot.delete(recursive: true);
      }
    });

    test('auto-checks, downloads, and SHA-256 verifies newer release', () async {
      final storage = await makeStorage();
      final payload = utf8.encode('fake-appimage-bytes');
      final expectedHash = sha256.convert(payload).toString();
      final release = makeRelease(sizeBytes: payload.length);

      final updater = AppUpdater(
        storage: storage,
        currentVersionProvider: () async => '1.3.15',
        platformSpecProvider: () async => const UpdatePlatformSpec(
          kind: UpdateInstallKind.linuxAppImage,
          assetName: 'Ensemble-x86_64.AppImage',
          arch: 'x86_64',
        ),
        stagingDirProvider: (v) async => Directory('${tmpRoot.path}/$v'),
        fetchLatestRelease: (_) async => release,
        fetchText: (_) async => '$expectedHash  Ensemble-x86_64.AppImage\n',
        downloadFile: (url, dest, {onProgress}) async {
          await dest.writeAsBytes(payload);
          onProgress?.call(payload.length, payload.length);
        },
        applyUpdate: (_, _) async => const UpdateInstallResult(started: true),
        exitProcess: (_) {},
      );
      addTearDown(updater.dispose);

      await updater.checkForUpdates(manual: false);

      expect(updater.state.stage, UpdateStage.readyToInstall);
      expect(updater.state.release?.tagName, 'v1.3.16');
      expect(updater.state.downloadedFilePath, isNotNull);
      expect(await File(updater.state.downloadedFilePath!).exists(), isTrue);
      expect(updater.state.showBanner, isTrue);
    });

    test('respects opt-out setting and skips automatic checks', () async {
      final storage = await makeStorage();
      await storage.setAutoUpdatesEnabled(false);
      var fetchCalls = 0;

      final updater = AppUpdater(
        storage: storage,
        currentVersionProvider: () async => '1.3.15',
        fetchLatestRelease: (_) async {
          fetchCalls++;
          return makeRelease();
        },
        startupDelay: Duration.zero,
        exitProcess: (_) {},
      );
      addTearDown(updater.dispose);

      await updater.start();
      await updater.checkForUpdates(manual: false);
      expect(fetchCalls, 0);
      expect(updater.autoUpdatesEnabled, isFalse);

      // Manual check still works when opted out.
      await updater.checkForUpdates(manual: true);
      expect(fetchCalls, 1);
      expect(updater.state.stage, UpdateStage.available);
    });

    test('rejects corrupted download on SHA-256 mismatch and deletes temp file', () async {
      final storage = await makeStorage();
      final release = makeRelease();
      final wrongHash = 'a' * 64;
      File? writtenPart;

      final updater = AppUpdater(
        storage: storage,
        currentVersionProvider: () async => '1.3.15',
        platformSpecProvider: () async => const UpdatePlatformSpec(
          kind: UpdateInstallKind.linuxAppImage,
          assetName: 'Ensemble-x86_64.AppImage',
          arch: 'x86_64',
        ),
        stagingDirProvider: (v) async => Directory('${tmpRoot.path}/$v'),
        fetchLatestRelease: (_) async => release,
        fetchText: (_) async => '$wrongHash  Ensemble-x86_64.AppImage\n',
        downloadFile: (url, dest, {onProgress}) async {
          writtenPart = dest;
          await dest.writeAsString('corrupted');
        },
        exitProcess: (_) {},
      );
      addTearDown(updater.dispose);

      await updater.checkForUpdates(manual: false);

      expect(updater.state.stage, UpdateStage.error);
      expect(updater.state.errorMessage, contains('SHA-256 mismatch'));
      expect(writtenPart, isNotNull);
      expect(await writtenPart!.exists(), isFalse);
    });

    test('reports upToDate when latest release matches current version', () async {
      final storage = await makeStorage();
      final updater = AppUpdater(
        storage: storage,
        currentVersionProvider: () async => '1.3.16',
        fetchLatestRelease: (_) async => makeRelease(tag: 'v1.3.16'),
        exitProcess: (_) {},
      );
      addTearDown(updater.dispose);

      await updater.checkForUpdates(manual: true);

      expect(updater.state.stage, UpdateStage.upToDate);
      expect(updater.state.showBanner, isFalse);
    });

    test('refuses non-HTTPS download URLs', () async {
      final storage = await makeStorage();
      final insecure = makeRelease(
        assetUrl: 'http://example.com/Ensemble-x86_64.AppImage',
      );
      final updater = AppUpdater(
        storage: storage,
        currentVersionProvider: () async => '1.3.15',
        platformSpecProvider: () async => const UpdatePlatformSpec(
          kind: UpdateInstallKind.linuxAppImage,
          assetName: 'Ensemble-x86_64.AppImage',
          arch: 'x86_64',
        ),
        fetchLatestRelease: (_) async => insecure,
        exitProcess: (_) {},
      );
      addTearDown(updater.dispose);

      await updater.checkForUpdates(manual: false);

      expect(updater.state.stage, UpdateStage.error);
      expect(updater.state.errorMessage, contains('non-HTTPS'));
    });

    test('installs verified update and invokes exitProcess on desktop', () async {
      final storage = await makeStorage();
      final payload = utf8.encode('good-binary');
      final hash = sha256.convert(payload).toString();
      var applied = false;
      var exitedCode = -1;

      final updater = AppUpdater(
        storage: storage,
        currentVersionProvider: () async => '1.3.15',
        platformSpecProvider: () async => const UpdatePlatformSpec(
          kind: UpdateInstallKind.linuxAppImage,
          assetName: 'Ensemble-x86_64.AppImage',
          arch: 'x86_64',
        ),
        stagingDirProvider: (v) async => Directory('${tmpRoot.path}/$v'),
        fetchLatestRelease: (_) async => makeRelease(sizeBytes: payload.length),
        fetchText: (_) async => '$hash  Ensemble-x86_64.AppImage\n',
        downloadFile: (url, dest, {onProgress}) async {
          await dest.writeAsBytes(payload);
        },
        applyUpdate: (spec, file) async {
          applied = true;
          return const UpdateInstallResult(started: true);
        },
        exitProcess: (code) => exitedCode = code,
      );
      addTearDown(updater.dispose);

      await updater.checkForUpdates(manual: false);
      expect(updater.state.stage, UpdateStage.readyToInstall);

      await updater.installDownloadedUpdate();
      expect(applied, isTrue);
      expect(exitedCode, 0);
    });

    test('transitions to needsPermission when Android lacks install permission', () async {
      final storage = await makeStorage();
      final payload = utf8.encode('apk-bytes');
      final hash = sha256.convert(payload).toString();
      final release = makeRelease(
        assetName: 'ensemble-android-arm64.apk',
        assetUrl: 'https://github.com/ensemble-agent/native-client/releases/download/v1.3.16/ensemble-android-arm64.apk',
        sizeBytes: payload.length,
      );

      final updater = AppUpdater(
        storage: storage,
        currentVersionProvider: () async => '1.3.15',
        platformSpecProvider: () async => const UpdatePlatformSpec(
          kind: UpdateInstallKind.androidApk,
          assetName: 'ensemble-android-arm64.apk',
          arch: 'arm64',
        ),
        stagingDirProvider: (v) async => Directory('${tmpRoot.path}/$v'),
        fetchLatestRelease: (_) async => release,
        fetchText: (_) async => '$hash  ensemble-android-arm64.apk\n',
        downloadFile: (url, dest, {onProgress}) async {
          await dest.writeAsBytes(payload);
        },
        applyUpdate: (_, _) async => const UpdateInstallResult(
          started: false,
          needsPermission: true,
        ),
        exitProcess: (_) {},
      );
      addTearDown(updater.dispose);

      await updater.checkForUpdates(manual: false);
      await updater.installDownloadedUpdate();
      expect(updater.state.stage, UpdateStage.needsPermission);
    });
  });

  testWidgets('UpdateBanner shows ready state and invokes install and dismiss callbacks', (tester) async {
    var installed = 0;
    var dismissed = 0;
    final state = AppUpdateState(
      stage: UpdateStage.readyToInstall,
      currentVersion: '1.3.15',
      release: makeRelease(tag: 'v1.3.16'),
      asset: const ReleaseAsset(
        name: 'Ensemble-x86_64.AppImage',
        downloadUrl: 'https://github.com/ensemble-agent/native-client/releases/download/v1.3.16/Ensemble-x86_64.AppImage',
        sizeBytes: 1024,
      ),
      downloadedFilePath: '/tmp/Ensemble-x86_64.AppImage',
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: UpdateBanner(
            state: state,
            onDownload: () {},
            onInstall: () => installed++,
            onOpenPermissionSettings: () {},
            onDismiss: () => dismissed++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Update v1.3.16 ready'), findsOneWidget);
    expect(find.text('Install & Restart'), findsOneWidget);

    await tester.tap(find.text('Install & Restart'));
    expect(installed, 1);

    await tester.tap(find.byTooltip('Later'));
    expect(dismissed, 1);
  });

  group('test releases and rollback', () {
    test('discovers prerelease test builds only when testUpdatesEnabled is true', () async {
      final storage = await makeStorage();
      final testRel = GitHubRelease(
        tagName: 'v1.3.28-test.1',
        version: AppSemVer.tryParse('v1.3.28-test.1')!,
        htmlUrl: 'https://github.com/ensemble-agent/native-client/releases/tag/v1.3.28-test.1',
        body: 'Test build',
        prerelease: true,
        assets: [
          const ReleaseAsset(
            name: 'Ensemble-x86_64.AppImage',
            downloadUrl: 'https://github.com/ensemble-agent/native-client/releases/download/v1.3.28-test.1/Ensemble-x86_64.AppImage',
            sizeBytes: 12,
          ),
        ],
      );

      final updater = AppUpdater(
        storage: storage,
        currentVersionProvider: () async => '1.3.27',
        fetchLatestRelease: (_) async => testRel,
        platformSpecProvider: () async => const UpdatePlatformSpec(
          kind: UpdateInstallKind.linuxAppImage,
          assetName: 'Ensemble-x86_64.AppImage',
          arch: 'x86_64',
        ),
        exitProcess: (_) {},
      );
      addTearDown(updater.dispose);

      await updater.checkForUpdates(manual: true);
      expect(updater.state.stage, UpdateStage.upToDate);

      await updater.setTestUpdatesEnabled(true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(storage.getTestUpdatesEnabled(), isTrue);
      expect(updater.state.stage, UpdateStage.available);
      expect(updater.state.release?.tagName, 'v1.3.28-test.1');
    });

    test('rollbackToStable downloads older stable release and marks isRollback', () async {
      final storage = await makeStorage();
      final tempDir = await Directory.systemTemp.createTemp('ensemble_rollback_');
      addTearDown(() => tempDir.delete(recursive: true));

      final payload = utf8.encode('stable-bytes');
      final hash = sha256.convert(payload).toString();
      final stableRel = makeRelease(tag: 'v1.3.27', sizeBytes: payload.length);
      var applied = false;

      final updater = AppUpdater(
        storage: storage,
        currentVersionProvider: () async => '1.3.28-test.2',
        fetchLatestStableRelease: (_) async => stableRel,
        platformSpecProvider: () async => const UpdatePlatformSpec(
          kind: UpdateInstallKind.linuxAppImage,
          assetName: 'Ensemble-x86_64.AppImage',
          arch: 'x86_64',
        ),
        stagingDirProvider: (_) async => tempDir,
        downloadFile: (url, dest, {onProgress}) async {
          await dest.writeAsBytes(payload);
        },
        fetchText: (_) async => '$hash  Ensemble-x86_64.AppImage\n',
        applyUpdate: (spec, file) async {
          applied = true;
          return const UpdateInstallResult(started: true);
        },
        exitProcess: (_) {},
      );
      addTearDown(updater.dispose);

      await updater.start();
      expect(updater.state.isOnPrerelease, isTrue);

      await updater.rollbackToStable();
      expect(applied, isTrue);
      expect(updater.state.isRollback, isTrue);
      expect(updater.state.release?.tagName, 'v1.3.27');
    });

    testWidgets('UpdateBanner renders rollback copy when isRollback is true', (tester) async {
      final state = AppUpdateState(
        stage: UpdateStage.readyToInstall,
        currentVersion: '1.3.28-test.1',
        isRollback: true,
        release: makeRelease(tag: 'v1.3.27'),
        asset: const ReleaseAsset(
          name: 'Ensemble-x86_64.AppImage',
          downloadUrl: 'https://github.com/ensemble-agent/native-client/releases/download/v1.3.27/Ensemble-x86_64.AppImage',
          sizeBytes: 1024,
        ),
        downloadedFilePath: '/tmp/Ensemble-x86_64.AppImage',
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          home: Scaffold(
            body: UpdateBanner(
              state: state,
              onDownload: () {},
              onInstall: () {},
              onOpenPermissionSettings: () {},
              onDismiss: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Rollback v1.3.27 ready'), findsOneWidget);
      expect(find.text('Stable release verified. Restart to roll back.'), findsOneWidget);
    });
  });
}
