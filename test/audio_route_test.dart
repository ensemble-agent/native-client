import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/services/audio_route_service.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/live_call_banner.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AudioRoute & AudioRouteState', () {
    test('fromWire parses known routes and defaults unknown to speaker', () {
      expect(AudioRoute.fromWire('speaker'), AudioRoute.speaker);
      expect(AudioRoute.fromWire('earpiece'), AudioRoute.earpiece);
      expect(AudioRoute.fromWire('headset'), AudioRoute.headset);
      expect(AudioRoute.fromWire('BLUETOOTH'), AudioRoute.bluetooth);
      expect(AudioRoute.fromWire('unknown'), AudioRoute.speaker);
      expect(AudioRoute.fromWire(null), AudioRoute.speaker);
    });

    test('fromMap parses fields, deduplicates routes, and computes flags', () {
      final state = AudioRouteState.fromMap({
        'supported': true,
        'activeRoute': 'bluetooth',
        'availableRoutes': ['speaker', 'earpiece', 'bluetooth', 'speaker'],
        'speakerphoneOn': false,
        'headsetConnected': true,
      });

      expect(state.supported, isTrue);
      expect(state.activeRoute, AudioRoute.bluetooth);
      expect(
        state.availableRoutes,
        const [AudioRoute.speaker, AudioRoute.earpiece, AudioRoute.bluetooth],
      );
      expect(state.speakerphoneOn, isFalse);
      expect(state.headsetConnected, isTrue);
      expect(state.isHeadset, isTrue);
      expect(state.isSpeaker, isFalse);
      expect(state.canSwitchRoute, isTrue);
    });

    test('unsupported state cannot switch routes', () {
      expect(AudioRouteState.unsupported.supported, isFalse);
      expect(AudioRouteState.unsupported.canSwitchRoute, isFalse);
      expect(AudioRouteState.unsupported.availableRoutes, isEmpty);
    });

    test('single available route cannot switch routes', () {
      final tablet = AudioRouteState.fromMap({
        'supported': true,
        'activeRoute': 'speaker',
        'availableRoutes': ['speaker'],
        'speakerphoneOn': true,
        'headsetConnected': false,
      });
      expect(tablet.canSwitchRoute, isFalse);
    });
  });

  group('AudioRouteService', () {
    test('non-Android platform is a safe no-op', () async {
      const channel = MethodChannel('test.ensemble.audio/non_android');
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final service = AudioRouteService(channel: channel, isAndroid: false);
      service.attach();
      expect(await service.refresh(), AudioRouteState.unsupported);
      expect(await service.setRoute(AudioRoute.earpiece),
          AudioRouteState.unsupported);
      expect(await service.toggleSpeaker(), AudioRouteState.unsupported);
      service.detach();
      expect(calls, isEmpty);
    });

    test('Android refresh, setRoute, toggleSpeaker, and native change events',
        () async {
      const channel = MethodChannel('test.ensemble.audio/android');
      final log = <MethodCall>[];
      var available = <String>['speaker', 'earpiece'];
      var active = 'speaker';

      Map<String, Object> snapshot() => {
            'supported': true,
            'activeRoute': active,
            'availableRoutes': available,
            'speakerphoneOn': active == 'speaker',
            'headsetConnected':
                available.contains('bluetooth') || available.contains('headset'),
          };

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        log.add(call);
        switch (call.method) {
          case 'getAudioRouteState':
            return snapshot();
          case 'setAudioRoute':
            final args = call.arguments as Map;
            active = args['route'] as String;
            return snapshot();
          default:
            return null;
        }
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final service = AudioRouteService(channel: channel, isAndroid: true);
      service.attach();

      final initial = await service.refresh();
      expect(initial.activeRoute, AudioRoute.speaker);
      expect(initial.canSwitchRoute, isTrue);

      // Toggle speaker -> earpiece
      final afterToggle1 = await service.toggleSpeaker();
      expect(afterToggle1.activeRoute, AudioRoute.earpiece);
      expect(afterToggle1.speakerphoneOn, isFalse);

      // Toggle earpiece -> speaker
      final afterToggle2 = await service.toggleSpeaker();
      expect(afterToggle2.activeRoute, AudioRoute.speaker);
      expect(afterToggle2.speakerphoneOn, isTrue);

      // Simulate native audioRouteChanged when Bluetooth headset connects
      available = ['speaker', 'earpiece', 'bluetooth'];
      active = 'bluetooth';
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('audioRouteChanged', snapshot()),
        ),
        (_) {},
      );
      expect(service.state.activeRoute, AudioRoute.bluetooth);
      expect(service.state.headsetConnected, isTrue);

      // Toggle from bluetooth -> speaker, then back prefers bluetooth
      await service.toggleSpeaker();
      expect(service.state.activeRoute, AudioRoute.speaker);
      await service.toggleSpeaker();
      expect(service.state.activeRoute, AudioRoute.bluetooth);

      // Apply raw state from initLivePlayback response
      service.applyRawState({
        'supported': true,
        'activeRoute': 'headset',
        'availableRoutes': ['speaker', 'headset'],
        'speakerphoneOn': false,
        'headsetConnected': true,
      });
      expect(service.state.activeRoute, AudioRoute.headset);

      // Detach ignores further native events
      service.detach();
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('audioRouteChanged', {
            'supported': true,
            'activeRoute': 'earpiece',
            'availableRoutes': ['speaker', 'earpiece'],
            'speakerphoneOn': false,
            'headsetConnected': false,
          }),
        ),
        (_) {},
      );
      expect(service.state.activeRoute, AudioRoute.headset);

      service.reset();
      expect(service.state, AudioRouteState.unsupported);
      expect(log.map((c) => c.method).toList(), [
        'getAudioRouteState',
        'setAudioRoute',
        'setAudioRoute',
        'setAudioRoute',
        'setAudioRoute',
      ]);
    });

    test('refresh handles platform errors gracefully', () async {
      const channel = MethodChannel('test.ensemble.audio/error');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'UNAVAILABLE', message: 'no audio');
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final service = AudioRouteService(channel: channel, isAndroid: true);
      final state = await service.refresh();
      expect(state, AudioRouteState.unsupported);
    });

    test('setRoute keeps actual route when native reports routeApplied=false',
        () async {
      const channel = MethodChannel('test.ensemble.audio/rejected');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'setAudioRoute') {
          return {
            'supported': true,
            'activeRoute': 'earpiece',
            'availableRoutes': ['speaker', 'earpiece'],
            'speakerphoneOn': false,
            'headsetConnected': false,
            'routeApplied': false,
            'error': "Failed to switch audio route to 'speaker'",
          };
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final service = AudioRouteService(channel: channel, isAndroid: true);
      service.applyRawState({
        'supported': true,
        'activeRoute': 'earpiece',
        'availableRoutes': ['speaker', 'earpiece'],
        'speakerphoneOn': false,
        'headsetConnected': false,
      });

      final next = await service.setRoute(AudioRoute.speaker);
      expect(next.activeRoute, AudioRoute.earpiece);
      expect(next.speakerphoneOn, isFalse);
      expect(service.state.activeRoute, AudioRoute.earpiece);
    });
  });

  group('LiveCallBanner audio route UI', () {
    Widget wrapBanner({
      required LiveVoiceState state,
      AudioRouteState? audioRoute,
      VoidCallback? onToggleSpeaker,
      ValueChanged<AudioRoute>? onSelectAudioRoute,
    }) {
      return MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: LiveCallBanner(
                state: state,
                audioRoute: audioRoute,
                onToggleSpeaker: onToggleSpeaker,
                onSelectAudioRoute: onSelectAudioRoute,
                onToggleMute: () {},
                onInterrupt: () {},
                onEndCall: () {},
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('hides route control when unsupported or single route',
        (tester) async {
      await tester.pumpWidget(wrapBanner(
        state: const LiveVoiceState(status: 'listening'),
        audioRoute: AudioRouteState.unsupported,
        onToggleSpeaker: () {},
      ));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('live-call-audio-route-toggle')), findsNothing);
      expect(find.byKey(const Key('live-call-audio-route-menu')), findsNothing);

      await tester.pumpWidget(wrapBanner(
        state: const LiveVoiceState(status: 'listening'),
        audioRoute: const AudioRouteState(
          supported: true,
          activeRoute: AudioRoute.speaker,
          availableRoutes: [AudioRoute.speaker],
          speakerphoneOn: true,
          headsetConnected: false,
        ),
        onToggleSpeaker: () {},
      ));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('live-call-audio-route-toggle')), findsNothing);
      expect(find.byKey(const Key('live-call-audio-route-menu')), findsNothing);
    });

    testWidgets('shows toggle button for speaker/earpiece and calls callback',
        (tester) async {
      var toggled = 0;
      await tester.pumpWidget(wrapBanner(
        state: const LiveVoiceState(
          status: 'speaking',
          liveModel: 'gemini-live-2.5',
        ),
        audioRoute: const AudioRouteState(
          supported: true,
          activeRoute: AudioRoute.speaker,
          availableRoutes: [AudioRoute.speaker, AudioRoute.earpiece],
          speakerphoneOn: true,
          headsetConnected: false,
        ),
        onToggleSpeaker: () => toggled++,
      ));
      await tester.pumpAndSettle();

      final toggle = find.byKey(const Key('live-call-audio-route-toggle'));
      expect(toggle, findsOneWidget);
      expect(find.byIcon(LucideIcons.volume2), findsOneWidget);

      await tester.tap(toggle);
      await tester.pump();
      expect(toggled, 1);

      await tester.pumpWidget(wrapBanner(
        state: const LiveVoiceState(status: 'listening'),
        audioRoute: const AudioRouteState(
          supported: true,
          activeRoute: AudioRoute.earpiece,
          availableRoutes: [AudioRoute.speaker, AudioRoute.earpiece],
          speakerphoneOn: false,
          headsetConnected: false,
        ),
        onToggleSpeaker: () => toggled++,
      ));
      await tester.pumpAndSettle();
      expect(find.byIcon(LucideIcons.phone), findsOneWidget);
    });

    testWidgets('shows popup menu when 3+ routes including Bluetooth are available',
        (tester) async {
      AudioRoute? selected;
      await tester.pumpWidget(wrapBanner(
        state: const LiveVoiceState(status: 'listening'),
        audioRoute: const AudioRouteState(
          supported: true,
          activeRoute: AudioRoute.bluetooth,
          availableRoutes: [
            AudioRoute.speaker,
            AudioRoute.earpiece,
            AudioRoute.bluetooth,
          ],
          speakerphoneOn: false,
          headsetConnected: true,
        ),
        onSelectAudioRoute: (r) => selected = r,
      ));
      await tester.pumpAndSettle();

      final menu = find.byKey(const Key('live-call-audio-route-menu'));
      expect(menu, findsOneWidget);
      expect(find.byIcon(LucideIcons.bluetooth), findsOneWidget);

      await tester.tap(menu);
      await tester.pumpAndSettle();
      expect(find.text('Speaker'), findsOneWidget);
      expect(find.text('Earpiece'), findsOneWidget);
      expect(find.text('Bluetooth'), findsOneWidget);

      await tester.tap(find.text('Speaker'));
      await tester.pumpAndSettle();
      expect(selected, AudioRoute.speaker);
    });

    testWidgets('fits cleanly without overflow at 360x640 while speaking',
        (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(wrapBanner(
        state: const LiveVoiceState(
          status: 'speaking',
          liveModel: 'gemini-2.5-flash-native-audio-preview',
          assistantTranscript: 'Testing live call audio routing on narrow screen.',
        ),
        audioRoute: const AudioRouteState(
          supported: true,
          activeRoute: AudioRoute.speaker,
          availableRoutes: [AudioRoute.speaker, AudioRoute.earpiece],
          speakerphoneOn: true,
          headsetConnected: false,
        ),
        onToggleSpeaker: () {},
      ));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('live-call-audio-route-toggle')), findsOneWidget);
      expect(find.byIcon(LucideIcons.hand), findsOneWidget);
      expect(find.byIcon(LucideIcons.mic), findsOneWidget);
      expect(find.byIcon(LucideIcons.phoneOff), findsOneWidget);
    });
  });
}
