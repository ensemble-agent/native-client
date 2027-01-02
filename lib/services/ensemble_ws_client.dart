import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'app_logger.dart';

typedef WsConnector = Future<WebSocket> Function(
  String url, {
  Map<String, dynamic>? headers,
});

class EnsembleWsClient {
  EnsembleWsClient({
    required this.onMessage,
    this.onConnected,
    this.onConnectionChanged,
    @visibleForTesting WsConnector? connector,
  }) : _connector = connector ?? WebSocket.connect;

  final void Function(Map<String, dynamic> event) onMessage;
  final void Function(bool isReconnect)? onConnected;
  final void Function(bool connected)? onConnectionChanged;
  final WsConnector _connector;

  WebSocket? _socket;
  Timer? _pingTimer;
  Timer? _pongTimeoutTimer;
  Timer? _reconnectTimer;
  String _baseUrl = '';
  String? _cookie;
  bool _disposed = false;
  bool _shouldConnect = false;
  bool _hasConnectedOnce = false;
  bool _isConnecting = false;
  int _socketGeneration = 0;
  int _reconnectAttempt = 0;

  final List<Map<String, dynamic>> _pendingQueue = [];
  Completer<bool>? _connectCompleter;

  bool get isConnected => _socket?.readyState == WebSocket.open;

  void connect({required String baseUrl, required String cookie}) {
    final changed = _baseUrl != baseUrl || _cookie != cookie;
    _baseUrl = baseUrl;
    _cookie = cookie;
    _shouldConnect = true;
    _disposed = false;
    if (changed) {
      _socketGeneration++;
      _isConnecting = false;
      final prev = _socket;
      _socket = null;
      if (prev != null) {
        try {
          prev.close();
        } catch (_) {}
      }
    }
    _openSocket();
  }

  void disconnect() {
    _shouldConnect = false;
    _hasConnectedOnce = false;
    _isConnecting = false;
    _socketGeneration++;
    _pendingQueue.clear();
    _completeConnect(false);
    _clearTimers();
    final prev = _socket;
    _socket = null;
    if (prev != null) {
      try {
        prev.close();
      } catch (_) {}
    }
    onConnectionChanged?.call(false);
  }

  void dispose() {
    _disposed = true;
    disconnect();
  }

  /// Sends a payload immediately if connected, or queues non-ping messages
  /// until the socket connects so prompts sent right after wake/start aren't lost.
  void send(Map<String, dynamic> payload) {
    final sock = _socket;
    if (sock != null && sock.readyState == WebSocket.open) {
      try {
        sock.add(jsonEncode(payload));
        return;
      } catch (e) {
        AppLogger.instance.warn('WS send failed: ${AppLogger.describeError(e)}');
      }
    }
    if (payload['type'] != 'ping' && _shouldConnect && !_disposed) {
      if (_pendingQueue.length > 32) {
        _pendingQueue.removeAt(0);
      }
      _pendingQueue.add(payload);
      ensureConnected();
    }
  }

  /// Sends [payload] immediately only if the socket is currently open.
  /// Returns `false` without queueing when disconnected.
  bool sendIfConnected(Map<String, dynamic> payload) {
    final sock = _socket;
    if (sock != null && sock.readyState == WebSocket.open) {
      try {
        sock.add(jsonEncode(payload));
        return true;
      } catch (e) {
        AppLogger.instance.warn('WS send failed: ${AppLogger.describeError(e)}');
      }
    }
    return false;
  }

  Future<bool> ensureConnected({Duration timeout = const Duration(seconds: 6)}) {
    if (_disposed || !_shouldConnect || _baseUrl.isEmpty || _cookie == null) {
      return Future.value(false);
    }
    final sock = _socket;
    if (sock != null && sock.readyState == WebSocket.open) {
      return Future.value(true);
    }
    final completer = _connectCompleter ??= Completer<bool>();
    if (sock == null ||
        sock.readyState == WebSocket.closed ||
        sock.readyState == WebSocket.closing) {
      _openSocket();
    }
    return completer.future.timeout(timeout, onTimeout: () => isConnected);
  }

  void _completeConnect(bool value) {
    final c = _connectCompleter;
    if (c != null && !c.isCompleted) {
      c.complete(value);
    }
    _connectCompleter = null;
  }

  void _flushPendingQueue() {
    final sock = _socket;
    if (sock == null || sock.readyState != WebSocket.open) return;
    if (_pendingQueue.isEmpty) return;
    final items = List<Map<String, dynamic>>.from(_pendingQueue);
    _pendingQueue.clear();
    for (final item in items) {
      try {
        sock.add(jsonEncode(item));
      } catch (e) {
        AppLogger.instance.warn('WS flush failed: ${AppLogger.describeError(e)}');
      }
    }
  }

  Uri _wsUri() {
    final parsed = Uri.parse(_baseUrl);
    final scheme = parsed.scheme == 'https' ? 'wss' : 'ws';
    return parsed.replace(scheme: scheme, path: '/ws', query: null);
  }

  void _clearTimers() {
    _pingTimer?.cancel();
    _pingTimer = null;
    _pongTimeoutTimer?.cancel();
    _pongTimeoutTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
  }

  Future<void> _openSocket() async {
    if (_disposed || !_shouldConnect || _baseUrl.isEmpty || _cookie == null) {
      return;
    }
    if (_isConnecting) {
      return;
    }
    if (_socket != null &&
        (_socket!.readyState == WebSocket.open ||
            _socket!.readyState == WebSocket.connecting)) {
      return;
    }
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _isConnecting = true;
    final gen = ++_socketGeneration;

    try {
      final ws = await _connector(
        _wsUri().toString(),
        headers: {'Cookie': _cookie!},
      ).timeout(const Duration(seconds: 12));

      if (gen != _socketGeneration || _disposed || !_shouldConnect) {
        try {
          await ws.close();
        } catch (_) {}
        if (gen == _socketGeneration) {
          _isConnecting = false;
          _completeConnect(false);
        }
        return;
      }

      _isConnecting = false;
      final prev = _socket;
      _socket = ws;
      if (prev != null && !identical(prev, ws)) {
        try {
          unawaited(prev.close());
        } catch (_) {}
      }
      final isReconnect = _hasConnectedOnce;
      _hasConnectedOnce = true;
      _reconnectAttempt = 0;
      AppLogger.instance.info(isReconnect ? 'WS reconnected' : 'WS connected');
      onConnectionChanged?.call(true);
      onConnected?.call(isReconnect);
      _flushPendingQueue();
      _completeConnect(true);

      _pingTimer?.cancel();
      _pingTimer = Timer.periodic(const Duration(seconds: 20), (_) {
        if (_socket != ws || ws.readyState != WebSocket.open) return;
        send({'type': 'ping'});
        _pongTimeoutTimer?.cancel();
        _pongTimeoutTimer = Timer(const Duration(seconds: 10), () {
          if (_socket == ws && ws.readyState == WebSocket.open) {
            ws.close();
          }
        });
      });

      ws.listen(
        (raw) {
          if (_socket != ws || gen != _socketGeneration) return;
          if (raw is! String) return;
          try {
            final decoded = jsonDecode(raw);
            if (decoded is Map<String, dynamic>) {
              if (decoded['type'] == 'pong') {
                _pongTimeoutTimer?.cancel();
                _pongTimeoutTimer = null;
                return;
              }
              onMessage(decoded);
            }
          } catch (e) {
            AppLogger.instance.warn('WS decode failed: ${AppLogger.describeError(e)}');
          }
        },
        onDone: () {
          if (_socket == ws && gen == _socketGeneration) {
            AppLogger.instance.warn(
              'WS disconnected (code ${ws.closeCode ?? 'none'})',
            );
            _socket = null;
            _pingTimer?.cancel();
            _pongTimeoutTimer?.cancel();
            onConnectionChanged?.call(false);
            _scheduleReconnect();
          }
        },
        onError: (Object err) {
          AppLogger.instance.warn('WS error: ${AppLogger.describeError(err)}');
          if (_socket == ws && gen == _socketGeneration) {
            _socket = null;
            _pingTimer?.cancel();
            _pongTimeoutTimer?.cancel();
            onConnectionChanged?.call(false);
            _scheduleReconnect();
          }
        },
        cancelOnError: true,
      );
    } catch (e) {
      AppLogger.instance.warn('WS connect failed: ${AppLogger.describeError(e)}');
      if (gen == _socketGeneration) {
        _isConnecting = false;
        _socket = null;
        _completeConnect(false);
        onConnectionChanged?.call(false);
        _scheduleReconnect();
      }
    }
  }

  void reconnectNow() {
    if (_disposed || !_shouldConnect) return;
    _reconnectAttempt = 0;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    if (!isConnected) {
      _openSocket();
    }
  }

  void _scheduleReconnect() {
    if (_disposed || !_shouldConnect) return;
    _reconnectTimer?.cancel();
    final delayMs = (1000 * (1 << _reconnectAttempt.clamp(0, 4))).clamp(1000, 15000);
    _reconnectAttempt = (_reconnectAttempt + 1).clamp(0, 4);
    _reconnectTimer = Timer(Duration(milliseconds: delayMs), _openSocket);
  }
}
