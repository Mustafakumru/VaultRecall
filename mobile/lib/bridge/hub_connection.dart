import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

/// Hub error or transport failure. [code] is the server's `bridge.*` / `billing.*` code when one was sent.
class HubError implements Exception {
  const HubError(this.code, [this.message]);

  final String? code;
  final String? message;

  /// ASP.NET Core wraps HubException text, e.g. "An unexpected error occurred invoking 'X' on the server.
  /// HubException: bridge.text_too_large" — pull the stable code out of whatever prefix it carries.
  static final RegExp _code = RegExp(r'\b((?:bridge|billing)\.[a-z0-9_]+)');

  static String? extractCode(String? message) => message == null ? null : _code.firstMatch(message)?.group(1);

  factory HubError.fromServer(String? message) => HubError(extractCode(message), message);

  @override
  String toString() => 'HubError($code, $message)';
}

/// The only hub surface the bridge needs; lets tests swap the socket out.
abstract interface class HubInvoker {
  Future<Object?> invoke(String method, List<Object?> args);
  Future<void> close();
}

/// Bytes on the wire. [WebSocketHubTransport] in the app, a fake in tests.
abstract interface class HubTransport {
  Stream<String> get messages;
  void send(String frame);
  Future<void> close();
}

class WebSocketHubTransport implements HubTransport {
  WebSocketHubTransport._(this._channel);

  final WebSocketChannel _channel;

  static Future<WebSocketHubTransport> connect(Uri uri) async {
    final channel = WebSocketChannel.connect(uri);
    await channel.ready;
    return WebSocketHubTransport._(channel);
  }

  @override
  Stream<String> get messages =>
      _channel.stream.map((m) => m is String ? m : utf8.decode(m as List<int>)); // JSON protocol is text

  @override
  void send(String frame) => _channel.sink.add(frame);

  @override
  Future<void> close() async => _channel.sink.close();
}

/// Minimal SignalR client: JSON hub protocol v1 over WebSockets, negotiation skipped. Supports exactly what the
/// mobile bridge uses — invoke + completion, ping keep-alive, server close. Server→client invocations are ignored.
class HubConnection implements HubInvoker {
  HubConnection._(this._transport);

  static const String recordSeparator = '\u001e';
  static const Duration defaultHandshakeTimeout = Duration(seconds: 15);
  static const Duration defaultPingInterval = Duration(seconds: 15); // server ClientTimeoutInterval = 30 s

  final HubTransport _transport;
  final _pending = <String, Completer<Object?>>{};
  final _handshake = Completer<void>();
  StreamSubscription<String>? _sub;
  Timer? _ping;
  int _nextId = 0;
  String _buffer = '';
  HubError? _closedWith;

  /// `http(s)://host/` + `/hubs/bridge` → `ws(s)://host/hubs/bridge?access_token=…`.
  static Uri hubUri(Uri apiBase, String path, String accessToken) {
    final resolved = apiBase.resolve(path);
    final scheme = switch (resolved.scheme) {
      'https' || 'wss' => 'wss',
      'http' || 'ws' => 'ws',
      final s => throw ArgumentError('unsupported scheme: $s'),
    };
    return resolved.replace(scheme: scheme, queryParameters: {'access_token': accessToken});
  }

  static Future<HubConnection> start(HubTransport transport,
      {Duration handshakeTimeout = defaultHandshakeTimeout, Duration pingInterval = defaultPingInterval}) async {
    final conn = HubConnection._(transport);
    conn._sub = transport.messages.listen(conn._onData, onError: (Object e) => conn._fail(HubError(null, '$e')),
        onDone: () => conn._fail(const HubError(null, 'connection closed')));
    transport.send(jsonEncode({'protocol': 'json', 'version': 1}) + recordSeparator);
    try {
      await conn._handshake.future.timeout(handshakeTimeout);
    } on Object {
      await conn.close();
      rethrow;
    }
    conn._ping = Timer.periodic(pingInterval, (_) => conn._sendFrame({'type': 6}));
    return conn;
  }

  @override
  Future<Object?> invoke(String method, List<Object?> args) {
    final closed = _closedWith;
    if (closed != null) {
      return Future.error(closed);
    }
    final id = '${_nextId++}';
    final completer = _pending[id] = Completer<Object?>();
    _sendFrame({'type': 1, 'invocationId': id, 'target': method, 'arguments': args});
    return completer.future;
  }

  @override
  Future<void> close() async {
    _fail(const HubError(null, 'connection closed'));
    await _sub?.cancel();
    await _transport.close();
  }

  void _sendFrame(Map<String, Object?> msg) {
    if (_closedWith == null) {
      _transport.send(jsonEncode(msg) + recordSeparator);
    }
  }

  void _onData(String chunk) {
    _buffer += chunk;
    var end = _buffer.indexOf(recordSeparator);
    while (end >= 0) {
      final frame = _buffer.substring(0, end);
      _buffer = _buffer.substring(end + 1);
      _onMessage(frame);
      end = _buffer.indexOf(recordSeparator);
    }
  }

  void _onMessage(String frame) {
    final Object? decoded;
    try {
      decoded = jsonDecode(frame);
    } on FormatException {
      return _fail(const HubError(null, 'malformed frame'));
    }
    if (decoded is! Map) {
      return;
    }
    final msg = decoded.cast<String, Object?>();
    if (!_handshake.isCompleted) {
      final error = msg['error'] as String?;
      return error == null ? _handshake.complete() : _fail(HubError.fromServer(error));
    }
    switch (msg['type']) {
      case 3: // completion
        final completer = _pending.remove(msg['invocationId']);
        final error = msg['error'] as String?;
        if (completer == null) {
          return;
        }
        error == null ? completer.complete(msg['result']) : completer.completeError(HubError.fromServer(error));
      case 7: // close
        _fail(HubError.fromServer(msg['error'] as String? ?? 'connection closed'));
      default: // 6 ping, 1 server invocation (desktop-only events): nothing to do on mobile
        break;
    }
  }

  void _fail(HubError error) {
    if (_closedWith != null) {
      return;
    }
    _closedWith = error;
    _ping?.cancel();
    if (!_handshake.isCompleted) {
      _handshake.completeError(error);
    }
    for (final c in _pending.values) {
      c.completeError(error);
    }
    _pending.clear();
  }
}
