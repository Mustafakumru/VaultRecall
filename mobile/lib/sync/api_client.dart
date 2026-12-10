import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

/// Tokens returned by `/api/v1/auth/{google|apple|refresh}`.
class AuthSession {
  const AuthSession({required this.accessToken, required this.refreshToken, required this.userId});

  factory AuthSession.fromJson(Map<String, Object?> j) => AuthSession(
        accessToken: j['access_token']! as String,
        refreshToken: j['refresh_token']! as String,
        userId: j['user_id']! as String,
      );

  final String accessToken;
  final String refreshToken;
  final String userId;

  Map<String, Object?> toJson() => {'access_token': accessToken, 'refresh_token': refreshToken, 'user_id': userId};
}

abstract interface class TokenStore {
  Future<AuthSession?> read();
  Future<void> write(AuthSession session);
  Future<void> clear();
}

/// Keychain (iOS) / EncryptedSharedPreferences-Keystore (Android) backed session storage.
class SecureTokenStore implements TokenStore {
  SecureTokenStore([FlutterSecureStorage? storage]) : _storage = storage ?? const FlutterSecureStorage();

  static const _key = 'vr.session';
  final FlutterSecureStorage _storage;

  @override
  Future<AuthSession?> read() async {
    final raw = await _storage.read(key: _key);
    return raw == null ? null : AuthSession.fromJson((jsonDecode(raw) as Map).cast<String, Object?>());
  }

  @override
  Future<void> write(AuthSession session) => _storage.write(key: _key, value: jsonEncode(session.toJson()));

  @override
  Future<void> clear() => _storage.delete(key: _key);
}

class MemoryTokenStore implements TokenStore {
  MemoryTokenStore([this._session]);

  AuthSession? _session;
  int writes = 0;

  @override
  Future<AuthSession?> read() async => _session;

  @override
  Future<void> write(AuthSession session) async {
    writes++;
    _session = session;
  }

  @override
  Future<void> clear() async => _session = null;
}

/// HTTP client for the VaultRecall API with SINGLE-FLIGHT token refresh: however many requests get 401 concurrently,
/// exactly one `POST /api/v1/auth/refresh` runs (shared [Completer]); the others await its result and retry once.
/// A second refresh with an already-rotated token would trip the server's reuse detection and sign the user out
/// everywhere, so this invariant is load-bearing.
class ApiClient {
  ApiClient({required this.baseUri, required TokenStore tokens, http.Client? client, this.onSignedOut})
      : _tokens = tokens, // ignore: prefer_initializing_formals (public named parameter, private field)
        _http = client ?? http.Client();

  final Uri baseUri;
  final TokenStore _tokens;
  final http.Client _http;

  /// Called once when the refresh token is rejected (expired/reused/revoked) and the session was cleared.
  final void Function()? onSignedOut;

  AuthSession? _session;
  bool _loaded = false;
  Completer<String?>? _refreshing;

  bool get isSignedIn => _session != null;

  Future<void> _ensureLoaded() async {
    if (!_loaded) {
      _session = await _tokens.read();
      _loaded = true;
    }
  }

  /// Exchanges a Google/Apple ID token for an API session.
  Future<AuthSession> signIn(String provider, String idToken, {String? nonce}) async {
    final res = await _raw('POST', '/api/v1/auth/$provider', null,
        jsonBody: {'id_token': idToken, 'nonce': ?nonce});
    if (res.statusCode != 200) {
      throw ApiException(res.statusCode, _problemCode(res));
    }
    final session = AuthSession.fromJson((jsonDecode(res.body) as Map).cast<String, Object?>());
    await _tokens.write(session);
    _session = session;
    _loaded = true;
    return session;
  }

  /// Debug-only shortcut: `POST /api/v1/dev/token` (route exists only in the Development environment). The dev
  /// token has no refresh token, so its expiry signs the user out instead of refreshing.
  Future<AuthSession> signInDev() async {
    final res = await _raw('POST', '/api/v1/dev/token', null, jsonBody: const {});
    if (res.statusCode != 200) {
      throw ApiException(res.statusCode, _problemCode(res));
    }
    final j = (jsonDecode(res.body) as Map).cast<String, Object?>();
    final session =
        AuthSession(accessToken: j['access_token']! as String, refreshToken: '', userId: j['user_id']! as String);
    await _tokens.write(session);
    _session = session;
    _loaded = true;
    return session;
  }

  /// Current access token (e.g. for the SignalR `access_token` query); call after a successful [send].
  Future<String?> currentAccessToken() async {
    await _ensureLoaded();
    return _session?.accessToken;
  }

  /// Best-effort server revoke; the local session is cleared regardless.
  Future<void> signOut() async {
    await _ensureLoaded();
    final refresh = _session?.refreshToken;
    _session = null;
    await _tokens.clear();
    if (refresh != null && refresh.isNotEmpty) {
      try {
        await _raw('POST', '/api/v1/auth/logout', null, jsonBody: {'refresh_token': refresh});
      } on Exception {
        // offline: the token expires server-side anyway
      }
    }
  }

  /// Authenticated request; on 401 refreshes (single-flight) and retries exactly once.
  Future<http.Response> send(String method, String path,
      {Map<String, String>? query, List<int>? body, Map<String, String>? headers}) async {
    await _ensureLoaded();
    final token = _session?.accessToken;
    final res = await _raw(method, path, token, query: query, body: body, headers: headers);
    if (res.statusCode != 401 || token == null) {
      return res;
    }
    final fresh = await _refreshAfter(token);
    return fresh == null ? res : _raw(method, path, fresh, query: query, body: body, headers: headers);
  }

  /// Synchronous up to the Completer assignment: no await between the check and the claim, so two callers in the
  /// same isolate can never both start a refresh.
  Future<String?> _refreshAfter(String failedToken) {
    final inFlight = _refreshing;
    if (inFlight != null) {
      return inFlight.future;
    }
    final current = _session?.accessToken;
    if (current == null) {
      return Future.value(null);
    }
    if (current != failedToken) {
      return Future.value(current); // someone already refreshed after this request was sent
    }
    final completer = _refreshing = Completer<String?>();
    unawaited(_doRefresh().then(completer.complete, onError: completer.completeError).whenComplete(() {
      _refreshing = null;
    }));
    return completer.future;
  }

  Future<String?> _doRefresh() async {
    final refresh = _session?.refreshToken;
    if (refresh == null) {
      return null;
    }
    final res = refresh.isEmpty
        ? http.Response('', 401) // dev session: nothing to refresh with
        : await _raw('POST', '/api/v1/auth/refresh', null, jsonBody: {'refresh_token': refresh});
    if (res.statusCode == 200) {
      final session = AuthSession.fromJson((jsonDecode(res.body) as Map).cast<String, Object?>());
      await _tokens.write(session);
      _session = session;
      return session.accessToken;
    }
    if (res.statusCode == 401) {
      _session = null;
      await _tokens.clear();
      onSignedOut?.call();
      return null;
    }
    throw ApiException(res.statusCode, _problemCode(res)); // 429/5xx: keep the session, caller retries later
  }

  Future<http.Response> _raw(String method, String path, String? bearer,
      {Map<String, String>? query, List<int>? body, Map<String, String>? headers, Map<String, Object?>? jsonBody}) async {
    final req = http.Request(method, baseUri.resolve(path).replace(queryParameters: query));
    req.headers.addAll({'Accept': 'application/json', ...?headers});
    if (bearer != null) {
      req.headers['Authorization'] = 'Bearer $bearer';
    }
    if (jsonBody != null) {
      req.headers['Content-Type'] = 'application/json';
      req.bodyBytes = utf8.encode(jsonEncode(jsonBody));
    } else if (body != null) {
      req.bodyBytes = body;
    }
    return http.Response.fromStream(await _http.send(req));
  }

  static String? _problemCode(http.Response res) {
    try {
      final j = jsonDecode(res.body);
      return j is Map ? j['title'] as String? : null;
    } on FormatException {
      return null;
    }
  }

  void close() => _http.close();
}

class ApiException implements Exception {
  const ApiException(this.statusCode, this.code);

  final int statusCode;
  final String? code;

  @override
  String toString() => 'ApiException($statusCode, $code)';
}
