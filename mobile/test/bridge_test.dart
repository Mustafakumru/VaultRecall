import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vaultrecall/bridge/bridge_client.dart';
import 'package:vaultrecall/bridge/bridge_uri.dart';
import 'package:vaultrecall/bridge/hub_connection.dart';
import 'package:vaultrecall/sync/api_client.dart';

const _token = 'AbCdEfGhIjKlMnOpQr_-12'; // 22 chars Base64Url = 128 bits
const _rs = HubConnection.recordSeparator;

/// In-memory socket: frames the client sends land in [sent]; [push] plays the server.
class _FakeTransport implements HubTransport {
  final _incoming = StreamController<String>();
  final sent = <Map<String, Object?>>[];
  bool autoHandshake = true;
  bool closed = false;

  void push(Object frame) => _incoming.add(jsonEncode(frame) + _rs);

  @override
  Stream<String> get messages => _incoming.stream;

  @override
  void send(String frame) {
    expect(frame.endsWith(_rs), isTrue);
    final msg = (jsonDecode(frame.substring(0, frame.length - 1)) as Map).cast<String, Object?>();
    sent.add(msg);
    if (msg.containsKey('protocol') && autoHandshake) {
      push(<String, Object?>{});
    }
  }

  @override
  Future<void> close() async {
    closed = true;
    await _incoming.close();
  }
}

/// Scripted hub: answers per method, records calls.
class _FakeHub implements HubInvoker {
  final calls = <(String, List<Object?>)>[];
  final answers = <String, Object? Function(List<Object?>)>{};
  bool closed = false;

  @override
  Future<Object?> invoke(String method, List<Object?> args) async {
    calls.add((method, args));
    return (answers[method] ?? (_) => null)(args);
  }

  @override
  Future<void> close() async => closed = true;
}

void main() {
  group('BridgeUri', () {
    test('accepts vr://bridge/{22-char base64url}', () {
      expect(BridgeUri.parseRoomToken('vr://bridge/$_token'), _token);
      expect(BridgeUri.parseRoomToken('  VR://BRIDGE/$_token\n'), _token);
    });

    test('rejects other schemes, hosts, lengths, characters and extra segments', () {
      for (final raw in [
        null,
        '',
        'https://vaultrecall.app/qr',
        'vr://bridge/',
        'vr://bridge/${_token.substring(1)}',
        'vr://bridge/${_token}A',
        'vr://bridge/AbCdEfGhIjKlMnOpQr+/12',
        'vr://bridge/AbCdEfGhIjKlMnOpQr==12',
        'vr://other/$_token',
        'vr://bridge/$_token/x',
        'xvr://bridge/$_token',
      ]) {
        expect(BridgeUri.parseRoomToken(raw), isNull, reason: raw);
      }
    });
  });

  group('HubConnection', () {
    test('hubUri maps http->ws / https->wss and carries the access token', () {
      expect(HubConnection.hubUri(Uri.parse('http://10.0.2.2:5080/'), '/hubs/bridge', 'a b').toString(),
          'ws://10.0.2.2:5080/hubs/bridge?access_token=a+b');
      expect(HubConnection.hubUri(Uri.parse('https://api.example.com/'), '/hubs/bridge', 't').toString(),
          'wss://api.example.com/hubs/bridge?access_token=t');
    });

    test('extracts bridge/billing codes from wrapped HubException text', () {
      expect(
          HubError.extractCode(
              "An unexpected error occurred invoking 'RequestUpload' on the server. HubException: billing.bridge_batch_requires_credit"),
          'billing.bridge_batch_requires_credit');
      expect(HubError.extractCode('HubException: bridge.text_too_large'), 'bridge.text_too_large');
      expect(HubError.extractCode('bridge.not_paired'), 'bridge.not_paired');
      expect(HubError.extractCode("Failed to invoke 'SendText' because user is unauthorized"), isNull);
      expect(HubError.extractCode(null), isNull);
    });

    test('handshake, invoke → completion result, batched frames, ping ignored', () async {
      final t = _FakeTransport();
      final hub = await HubConnection.start(t);
      expect(t.sent.first, {'protocol': 'json', 'version': 1});

      final first = hub.invoke('RequestUpload', ['r', 'a.webp', 'image/webp', 3]);
      final second = hub.invoke('SendText', ['r', 'x']);
      expect(t.sent[1], {
        'type': 1,
        'invocationId': '0',
        'target': 'RequestUpload',
        'arguments': ['r', 'a.webp', 'image/webp', 3],
      });
      // two completions + a ping in ONE websocket frame
      t._incoming.add('${jsonEncode({'type': 6})}$_rs'
          '${jsonEncode({'type': 3, 'invocationId': '1', 'result': null})}$_rs'
          '${jsonEncode({'type': 3, 'invocationId': '0', 'result': {'object_key': 'k'}})}$_rs');
      expect(await first, {'object_key': 'k'});
      expect(await second, isNull);
      await hub.close();
      expect(t.closed, isTrue);
    });

    test('completion error becomes HubError with the server code', () async {
      final t = _FakeTransport();
      final hub = await HubConnection.start(t);
      final call = hub.invoke('RequestUpload', const []);
      t.push({
        'type': 3,
        'invocationId': '0',
        'error': "An unexpected error occurred invoking 'RequestUpload' on the server. "
            'HubException: billing.bridge_batch_requires_credit',
      });
      await expectLater(
          call, throwsA(isA<HubError>().having((e) => e.code, 'code', 'billing.bridge_batch_requires_credit')));
      await hub.close();
    });

    test('server close fails pending calls and rejects new ones', () async {
      final t = _FakeTransport();
      final hub = await HubConnection.start(t);
      final call = hub.invoke('SendText', const []);
      t.push({'type': 7, 'error': 'Connection closed with an error.'});
      await expectLater(call, throwsA(isA<HubError>()));
      await expectLater(hub.invoke('SendText', const []), throwsA(isA<HubError>()));
      await hub.close();
    });

    test('handshake error and timeout fail start()', () async {
      final bad = _FakeTransport()..autoHandshake = false;
      final started = HubConnection.start(bad);
      bad.push({'error': 'Requested protocol is not available'});
      await expectLater(started, throwsA(isA<HubError>()));
      expect(bad.closed, isTrue);

      final silent = _FakeTransport()..autoHandshake = false;
      await expectLater(HubConnection.start(silent, handshakeTimeout: const Duration(milliseconds: 20)),
          throwsA(isA<TimeoutException>()));
    });
  });

  group('BridgeClient', () {
    late List<http.Request> apiRequests;
    late List<http.Request> r2Requests;
    late _FakeHub hub;
    late Uri? hubUri;
    late int claimStatus;
    late int putStatus;

    BridgeClient client() {
      final api = ApiClient(
        baseUri: Uri.parse('http://10.0.2.2:5080/'),
        tokens: MemoryTokenStore(const AuthSession(accessToken: 'jwt', refreshToken: 'r', userId: 'u1')),
        client: MockClient((req) async {
          apiRequests.add(req);
          return claimStatus == 200
              ? http.Response(jsonEncode({'room_token': _token, 'expires_at': '2026-12-10T10:00:00Z'}), 200)
              : http.Response(jsonEncode({'title': claimStatus == 404 ? 'bridge.room_not_found' : 'bridge.room_already_claimed'}),
                  claimStatus);
        }),
      );
      return BridgeClient(
        api: api,
        connectHub: (uri) async {
          hubUri = uri;
          return hub;
        },
        uploadClient: MockClient((req) async {
          r2Requests.add(req);
          return http.Response('', putStatus);
        }),
      );
    }

    setUp(() {
      apiRequests = [];
      r2Requests = [];
      hub = _FakeHub();
      hubUri = null;
      claimStatus = 200;
      putStatus = 200;
    });

    test('claim (JWT, snake_case body) then hub with access_token on ws://', () async {
      final c = client();
      await c.connect(_token);
      final claim = apiRequests.single;
      expect(claim.url.path, '/api/v1/bridge/claim');
      expect(claim.headers['Authorization'], 'Bearer jwt');
      expect(jsonDecode(claim.body), {'room_token': _token});
      expect(hubUri.toString(), 'ws://10.0.2.2:5080/hubs/bridge?access_token=jwt');
      expect(c.isConnected, isTrue);
    });

    test('claim failures map to codes and never open the hub', () async {
      claimStatus = 404;
      await expectLater(
          client().connect(_token), throwsA(isA<BridgeException>().having((e) => e.code, 'code', 'bridge.room_not_found')));
      claimStatus = 409;
      await expectLater(client().connect(_token),
          throwsA(isA<BridgeException>().having((e) => e.code, 'code', 'bridge.room_already_claimed')));
      expect(hubUri, isNull);
    });

    test('sendText enforces 64 KB UTF-8 on the client (multi-byte chars count as bytes)', () async {
      final c = client();
      await c.connect(_token);
      await c.sendText('Merhaba ğüşıöç');
      expect(hub.calls.single.$1, 'SendText');
      expect(hub.calls.single.$2, [_token, 'Merhaba ğüşıöç']);

      final exact = 'ş' * (BridgeClient.maxTextBytes ~/ 2); // 2 bytes each = exactly 64 KB
      await c.sendText(exact);
      await expectLater(c.sendText('${exact}a'),
          throwsA(isA<BridgeException>().having((e) => e.code, 'code', BridgeErrorCodes.textTooLarge)));
      await expectLater(c.sendText('   '),
          throwsA(isA<BridgeException>().having((e) => e.code, 'code', BridgeErrorCodes.textEmpty)));
      expect(hub.calls, hasLength(2)); // rejected texts never hit the wire
    });

    test('sendFile: RequestUpload → PUT to R2 with required headers, no Bearer → NotifyFileReady', () async {
      hub.answers['RequestUpload'] = (_) => {
            'object_key': 'bridge-ephemeral/0193',
            'upload_url': 'https://r2.example/bridge-ephemeral/0193?X-Amz-Signature=s',
            'method': 'PUT',
            'required_headers': {'Content-Type': 'image/webp'},
            'expires_at': '2026-12-10T10:00:00Z',
          };
      final c = client();
      await c.connect(_token);
      await c.sendFile(fileName: 'p.webp', contentType: 'image/webp', bytes: Uint8List.fromList([1, 2, 3]));

      expect(hub.calls.map((c) => c.$1), ['RequestUpload', 'NotifyFileReady']);
      expect(hub.calls.first.$2, [_token, 'p.webp', 'image/webp', 3]);
      expect(hub.calls.last.$2, [_token, 'bridge-ephemeral/0193']);
      final put = r2Requests.single;
      expect(put.method, 'PUT');
      expect(put.url.host, 'r2.example');
      expect(put.headers['Content-Type'], startsWith('image/webp'));
      expect(put.headers.containsKey('Authorization'), isFalse);
      expect(put.bodyBytes, [1, 2, 3]);
    });

    test('failed PUT is never announced to the desktop', () async {
      hub.answers['RequestUpload'] = (_) => {'object_key': 'k', 'upload_url': 'https://r2.example/k', 'method': 'PUT'};
      putStatus = 403;
      final c = client();
      await c.connect(_token);
      await expectLater(c.sendFile(fileName: 'a', contentType: 'image/webp', bytes: Uint8List(1)),
          throwsA(isA<BridgeException>().having((e) => e.code, 'code', BridgeErrorCodes.uploadFailed)));
      expect(hub.calls.map((c) => c.$1), ['RequestUpload']);
    });

    test('second file without credit surfaces billing.bridge_batch_requires_credit', () async {
      hub.answers['RequestUpload'] = (_) => throw HubError.fromServer(
          "An unexpected error occurred invoking 'RequestUpload' on the server. HubException: billing.bridge_batch_requires_credit");
      final c = client();
      await c.connect(_token);
      await expectLater(c.sendFile(fileName: 'a', contentType: 'image/webp', bytes: Uint8List(1)),
          throwsA(isA<BridgeException>().having((e) => e.code, 'code', BridgeErrorCodes.batchRequiresCredit)));
      expect(r2Requests, isEmpty);
    });

    test('close tears the hub down; sending afterwards is rejected locally', () async {
      final c = client();
      await c.connect(_token);
      await c.close();
      expect(hub.closed, isTrue);
      await expectLater(c.sendText('x'), throwsA(isA<BridgeException>()));
    });
  });
}
