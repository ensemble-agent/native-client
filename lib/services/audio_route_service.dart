import 'dart:io' show Platform;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Output audio route for a live voice call on supported platforms (Android).
enum AudioRoute {
  speaker,
  earpiece,
  headset,
  bluetooth;

  String get wireName => name;

  String get label {
    switch (this) {
      case AudioRoute.speaker:
        return 'Speaker';
      case AudioRoute.earpiece:
        return 'Earpiece';
      case AudioRoute.headset:
        return 'Headset';
      case AudioRoute.bluetooth:
        return 'Bluetooth';
    }
  }

  static AudioRoute fromWire(Object? raw) {
    final s = raw?.toString().toLowerCase() ?? '';
    for (final route in AudioRoute.values) {
      if (route.wireName == s) return route;
    }
    return AudioRoute.speaker;
  }
}

/// Snapshot of live voice call audio routing reported by the native host.
@immutable
class AudioRouteState {
  const AudioRouteState({
    required this.supported,
    required this.activeRoute,
    required this.availableRoutes,
    required this.speakerphoneOn,
    required this.headsetConnected,
  });

  static const AudioRouteState unsupported = AudioRouteState(
    supported: false,
    activeRoute: AudioRoute.speaker,
    availableRoutes: <AudioRoute>[],
    speakerphoneOn: false,
    headsetConnected: false,
  );

  final bool supported;
  final AudioRoute activeRoute;
  final List<AudioRoute> availableRoutes;
  final bool speakerphoneOn;
  final bool headsetConnected;

  bool get canSwitchRoute => supported && availableRoutes.length > 1;
  bool get isSpeaker => activeRoute == AudioRoute.speaker;
  bool get isHeadset =>
      activeRoute == AudioRoute.bluetooth || activeRoute == AudioRoute.headset;

  factory AudioRouteState.fromMap(Map<Object?, Object?> map) {
    final supported = map['supported'] == true;
    final activeRoute = AudioRoute.fromWire(map['activeRoute']);
    final rawRoutes = map['availableRoutes'];
    final routes = <AudioRoute>[];
    if (rawRoutes is List) {
      for (final item in rawRoutes) {
        final parsed = AudioRoute.fromWire(item);
        if (!routes.contains(parsed)) {
          routes.add(parsed);
        }
      }
    }
    final speakerphoneOn =
        map['speakerphoneOn'] == true || activeRoute == AudioRoute.speaker;
    final headsetConnected = map['headsetConnected'] == true ||
        routes.contains(AudioRoute.bluetooth) ||
        routes.contains(AudioRoute.headset);
    return AudioRouteState(
      supported: supported,
      activeRoute: activeRoute,
      availableRoutes: List<AudioRoute>.unmodifiable(routes),
      speakerphoneOn: speakerphoneOn,
      headsetConnected: headsetConnected,
    );
  }

  AudioRouteState copyWith({
    bool? supported,
    AudioRoute? activeRoute,
    List<AudioRoute>? availableRoutes,
    bool? speakerphoneOn,
    bool? headsetConnected,
  }) {
    return AudioRouteState(
      supported: supported ?? this.supported,
      activeRoute: activeRoute ?? this.activeRoute,
      availableRoutes: availableRoutes ?? this.availableRoutes,
      speakerphoneOn: speakerphoneOn ?? this.speakerphoneOn,
      headsetConnected: headsetConnected ?? this.headsetConnected,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AudioRouteState &&
        other.supported == supported &&
        other.activeRoute == activeRoute &&
        other.speakerphoneOn == speakerphoneOn &&
        other.headsetConnected == headsetConnected &&
        listEquals(other.availableRoutes, availableRoutes);
  }

  @override
  int get hashCode => Object.hash(
        supported,
        activeRoute,
        Object.hashAll(availableRoutes),
        speakerphoneOn,
        headsetConnected,
      );

  @override
  String toString() =>
      'AudioRouteState(supported: $supported, active: ${activeRoute.wireName}, '
      'available: ${availableRoutes.map((r) => r.wireName).toList()}, '
      'speaker: $speakerphoneOn, headset: $headsetConnected)';
}

/// Manages live call audio route switching over `dev.ensemble.ensemble_client/audio`.
///
/// On non-Android platforms all operations are safe no-ops and [state] stays
/// [AudioRouteState.unsupported].
class AudioRouteService {
  AudioRouteService({
    MethodChannel? channel,
    bool? isAndroid,
  })  : _channel = channel ?? const MethodChannel(channelName),
        _isAndroid = isAndroid ?? Platform.isAndroid;

  static const String channelName = 'dev.ensemble.ensemble_client/audio';

  final MethodChannel _channel;
  final bool _isAndroid;
  bool _attached = false;

  final ValueNotifier<AudioRouteState> stateNotifier =
      ValueNotifier<AudioRouteState>(AudioRouteState.unsupported);

  AudioRouteState get state => stateNotifier.value;

  void attach() {
    if (!_isAndroid || _attached) return;
    _attached = true;
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  void detach() {
    if (!_attached) return;
    _attached = false;
    _channel.setMethodCallHandler(null);
  }

  void reset() {
    stateNotifier.value = AudioRouteState.unsupported;
  }

  /// Updates [stateNotifier] directly from a state map returned by
  /// `initLivePlayback` (avoids an extra platform round-trip on call start).
  AudioRouteState applyRawState(Object? raw) {
    if (raw is Map) {
      final parsed = AudioRouteState.fromMap(raw);
      stateNotifier.value = parsed;
      return parsed;
    }
    return stateNotifier.value;
  }

  Future<AudioRouteState> refresh() async {
    if (!_isAndroid) {
      stateNotifier.value = AudioRouteState.unsupported;
      return AudioRouteState.unsupported;
    }
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'getAudioRouteState',
      );
      if (raw != null) {
        final next = AudioRouteState.fromMap(raw);
        stateNotifier.value = next;
        return next;
      }
    } catch (e) {
      debugPrint('getAudioRouteState unavailable: $e');
    }
    return stateNotifier.value;
  }

  Future<AudioRouteState> setRoute(AudioRoute route) async {
    if (!_isAndroid) return stateNotifier.value;
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'setAudioRoute',
        <String, Object?>{'route': route.wireName},
      );
      if (raw != null) {
        final applied = raw['routeApplied'];
        if (applied == false) {
          debugPrint(
            'setAudioRoute(${route.wireName}) rejected: '
            '${raw['error'] ?? 'route unchanged'}',
          );
        }
        final next = AudioRouteState.fromMap(raw);
        stateNotifier.value = next;
        return next;
      }
    } catch (e) {
      debugPrint('setAudioRoute(${route.wireName}) failed: $e');
    }
    return stateNotifier.value;
  }

  /// Toggles between speaker and the best non-speaker route
  /// (Bluetooth -> wired headset -> earpiece).
  Future<AudioRouteState> toggleSpeaker() async {
    if (!_isAndroid) return stateNotifier.value;
    final current = stateNotifier.value;
    if (!current.canSwitchRoute) return current;
    if (current.activeRoute == AudioRoute.speaker) {
      for (final candidate in const <AudioRoute>[
        AudioRoute.bluetooth,
        AudioRoute.headset,
        AudioRoute.earpiece,
      ]) {
        if (current.availableRoutes.contains(candidate)) {
          return setRoute(candidate);
        }
      }
      return current;
    }
    if (current.availableRoutes.contains(AudioRoute.speaker)) {
      return setRoute(AudioRoute.speaker);
    }
    return current;
  }

  Future<Object?> _handleNativeCall(MethodCall call) async {
    if (call.method == 'audioRouteChanged' && call.arguments is Map) {
      stateNotifier.value = AudioRouteState.fromMap(call.arguments as Map);
    }
    return null;
  }
}
