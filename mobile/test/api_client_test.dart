import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vaultrecall/sync/api_client.dart';

/// Fake API: access token "a{n}" is valid only for the current generation n; refresh token "r{n}" rotates to n+1
/// and any older refresh token is "reuse" (401), exactly like the server.
class _FakeAuthServer {
  int generation = 1;
  int refreshCalls = 0;
  int reuseHits = 0;
  final _refreshGate = Completer<void>();

  void releaseRefresh() => _refreshGate.complete();

  Future<http.Response> handle(http.Request req) async {
    if (req.url.path == '/api/v1/auth/refresh') {
      refreshCalls++;
      await _refreshGate.future; // hold the refresh so every 401 is in flight concurrently
      final token = (jsonDecode(req.body) as Map)['refresh_token'];
      if (token != 'r$generation') {
        reuseHits++;
        return http.Response('{"title":"auth.refresh_reuse_detected"}', 401);
      }
      generation++;
      return http.Response(
          jsonEncode({'access_token': 'a$generation', 'refresh_token': 'r$generation', 'user_id': 'u1'}), 200);
    }
    final ok = req.headers['authorization'] == 'Bearer a$generation';
    return ok ? http.Response('{"ok":true}', 200) : http.Response('', 401);
  }
}

void main() {
  test('5 concurrent 401s trigger exactly ONE refresh; all requests retry with the new token', () async {
    final server = _FakeAuthServer()..generation = 2; // stored "a1" is already expired
    final tokens = MemoryTokenStore(const AuthSession(accessToken: 'a1', refreshToken: 'r2', userId: 'u1'));
    final api = ApiClient(baseUri: Uri.parse('https://api.test/'), tokens: tokens, client: MockClient(server.handle));

    final calls = List.generate(5, (_) => api.send('GET', '/api/v1/me/entitlements'));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    server.releaseRefresh();
    final responses = await Future.wait(calls);

    expect(responses.map((r) => r.statusCode), everyElement(200));
    expect(server.refreshCalls, 1);
    expect(server.reuseHits, 0);
    expect(tokens.writes, 1);
    expect((await tokens.read())!.accessToken, 'a3');
  });

  test('a 401 for a token that was already refreshed retries without a second refresh', () async {
    final server = _FakeAuthServer()
      ..generation = 2
      ..releaseRefresh();
    final tokens = MemoryTokenStore(const AuthSession(accessToken: 'a1', refreshToken: 'r2', userId: 'u1'));
    final api = ApiClient(baseUri: Uri.parse('https://api.test/'), tokens: tokens, client: MockClient(server.handle));

    expect((await api.send('GET', '/x')).statusCode, 200); // refresh #1 -> a3
    expect((await api.send('GET', '/x')).statusCode, 200); // uses a3 directly
    expect(server.refreshCalls, 1);
  });

  test('rejected refresh clears the session and signals sign-out once', () async {
    final server = _FakeAuthServer()
      ..generation = 5
      ..releaseRefresh();
    var signedOut = 0;
    final tokens = MemoryTokenStore(const AuthSession(accessToken: 'a1', refreshToken: 'r1', userId: 'u1'));
    final api = ApiClient(
        baseUri: Uri.parse('https://api.test/'),
        tokens: tokens,
        client: MockClient(server.handle),
        onSignedOut: () => signedOut++);

    final results = await Future.wait([api.send('GET', '/x'), api.send('GET', '/y')]);

    expect(results.map((r) => r.statusCode), everyElement(401));
    expect(server.refreshCalls, 1);
    expect(signedOut, 1);
    expect(await tokens.read(), isNull);
    expect(api.isSignedIn, isFalse);
  });

  test('dev sign-in: no refresh token, so a 401 signs out without calling /auth/refresh', () async {
    final paths = <String>[];
    var signedOut = 0;
    final tokens = MemoryTokenStore();
    final api = ApiClient(
      baseUri: Uri.parse('http://10.0.2.2:5080/'),
      tokens: tokens,
      onSignedOut: () => signedOut++,
      client: MockClient((req) async {
        paths.add(req.url.path);
        return req.url.path == '/api/v1/dev/token'
            ? http.Response(jsonEncode({'access_token': 'dev', 'token_type': 'Bearer', 'user_id': 'dev-user'}), 200)
            : http.Response('', 401);
      }),
    );

    final session = await api.signInDev();
    expect(session.userId, 'dev-user');
    expect(await api.currentAccessToken(), 'dev');

    final res = await api.send('GET', '/api/v1/me/entitlements');
    expect(res.statusCode, 401);
    expect(paths, ['/api/v1/dev/token', '/api/v1/me/entitlements']);
    expect(signedOut, 1);
    expect(await tokens.read(), isNull);
  });
}
