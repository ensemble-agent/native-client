import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ensemble_client/services/ensemble_ws_client.dart';

class _FakeWebSocket extends Stream<dynamic> implements WebSocket {
  final StreamController<dynamic> _incoming = StreamController<dynamic>();
  final List<dynamic> sent = [];
  int _readyState = WebSocket.open;
  bool closed = false;

  void emitJson(Map<String, dynamic> payload) {
    _incoming.add(jsonEncode(payload));
  }

  @override
  int get readyState => _readyState;

  @override
  void add(dynamic data) {
    sent.add(data);
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    closed = true;
    _readyState = WebSocket.closed;
    if (!_incoming.isClosed) {
      await _incoming.close();
    }
  }

  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return _incoming.stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('EnsembleWsClient deduplicates concurrent connect/ensureConnected handshakes', () async {
    var connectCalls = 0;
    final completers = <Completer<WebSocket>>[];
    final received = <Map<String, dynamic>>[];

    final wsClient = EnsembleWsClient(
      onMessage: received.add,
      connector: (url, {headers}) {
        connectCalls++;
        final c = Completer<WebSocket>();
        completers.add(c);
        return c.future;
      },
    );
    addTearDown(wsClient.dispose);

    // Simulates _bootstrapWorkspace calling connect() followed immediately by
    // openConversation calling send(subscribe) -> ensureConnected() while the
    // first TCP/TLS WebSocket handshake is still in flight.
    wsClient.connect(baseUrl: 'http://localhost:3001', cookie: 'sid=1');
    final ensureFut = wsClient.ensureConnected();
    wsClient.send({'type': 'subscribe', 'conversationId': 'conv_1'});
    wsClient.reconnectNow();

    expect(connectCalls, 1);

    final sock = _FakeWebSocket();
    completers.first.complete(sock);
    expect(await ensureFut, isTrue);

    sock.emitJson({'type': 'turn_delta', 'delta': 'hello '});
    await Future<void>.delayed(Duration.zero);
    expect(received.length, 1);
    expect(received.first['delta'], 'hello ');
  });

  test('EnsembleWsClient closes superseded socket and ignores late frames from old cookie', () async {
    final sockets = <_FakeWebSocket>[];
    final received = <Map<String, dynamic>>[];

    final wsClient = EnsembleWsClient(
      onMessage: received.add,
      connector: (url, {headers}) async {
        final s = _FakeWebSocket();
        sockets.add(s);
        return s;
      },
    );
    addTearDown(wsClient.dispose);

    wsClient.connect(baseUrl: 'http://localhost:3001', cookie: 'sid=1');
    await wsClient.ensureConnected();
    expect(sockets.length, 1);
    final oldSock = sockets[0];

    wsClient.connect(baseUrl: 'http://localhost:3001', cookie: 'sid=2');
    await wsClient.ensureConnected();
    expect(sockets.length, 2);
    expect(oldSock.closed, isTrue);

    final newSock = sockets[1];
    // Late duplicate frame on old socket must be dropped.
    if (!oldSock._incoming.isClosed) {
      oldSock.emitJson({'type': 'turn_delta', 'delta': 'dup '});
    }
    newSock.emitJson({'type': 'turn_delta', 'delta': 'real'});
    await Future<void>.delayed(Duration.zero);

    expect(received.map((m) => m['delta']).toList(), ['real']);
  });

  test('EnsembleWsClient closes stale handshake resolving after credential change', () async {
    final completers = <Completer<WebSocket>>[];
    final received = <Map<String, dynamic>>[];

    final wsClient = EnsembleWsClient(
      onMessage: received.add,
      connector: (url, {headers}) {
        final c = Completer<WebSocket>();
        completers.add(c);
        return c.future;
      },
    );
    addTearDown(wsClient.dispose);

    wsClient.connect(baseUrl: 'http://localhost:3001', cookie: 'sid=1');
    wsClient.connect(baseUrl: 'http://localhost:3001', cookie: 'sid=2');
    expect(completers.length, 2);

    final staleSock = _FakeWebSocket();
    final freshSock = _FakeWebSocket();
    completers[1].complete(freshSock);
    completers[0].complete(staleSock);
    await Future<void>.delayed(Duration.zero);

    expect(staleSock.closed, isTrue);
    expect(freshSock.closed, isFalse);

    freshSock.emitJson({'type': 'turn_delta', 'delta': 'ok'});
    await Future<void>.delayed(Duration.zero);
    expect(received.map((m) => m['delta']).toList(), ['ok']);
  });
}
