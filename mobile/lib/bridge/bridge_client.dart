import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../sync/api_client.dart';
import 'hub_connection.dart';

/// Stable error codes: server codes pass through; the client adds its own `bridge.client_*` codes.
abstract final class BridgeErrorCodes {
  static const roomNotFound = 'bridge.room_not_found';
  static const roomAlreadyClaimed = 'bridge.room_already_claimed';
  static const textEmpty = 'bridge.text_empty';
  static const textTooLarge = 'bridge.text_too_large';
  static const batchRequiresCredit = 'billing.bridge_batch_requires_credit';
  static const uploadQuotaExceeded = 'bridge.upload_quota_exceeded';
  static const signedOut = 'bridge.client_signed_out';
  static const uploadFailed = 'bridge.client_upload_failed';
  static const offline = 'bridge.client_offline';
}

class BridgeException implements Exception {
  const BridgeException(this.code);

  final String? code;

  @override
  String toString() => 'BridgeException($code)';
}

typedef HubConnector = Future<HubInvoker> Function(Uri hubUri);

/// Mobile side of the QR bridge (spec 02 §2): claim the room over REST, then talk to `/hubs/bridge`.
/// Text goes over SignalR (≤ 64 KB UTF-8); files go straight to R2 via presigned PUT, never through the API.
class BridgeClient {
  BridgeClient({required this._api, required this._connectHub, http.Client? uploadClient})
      : _upload = uploadClient ?? http.Client();

  static const int maxTextBytes = 64 * 1024; // = BridgeLimits.MaxTextBytes
  static const String hubPath = '/hubs/bridge';

  final ApiClient _api;
  final HubConnector _connectHub;
  final http.Client _upload; // separate client: the Bearer token must never reach R2
  HubInvoker? _hub;
  String? _roomToken;

  bool get isConnected => _hub != null;

  Future<void> connect(String roomToken) async {
    final http.Response res;
    try {
      res = await _api.send('POST', '/api/v1/bridge/claim',
          headers: {'Content-Type': 'application/json'}, body: utf8.encode(jsonEncode({'room_token': roomToken})));
    } on ApiException catch (e) {
      throw BridgeException(e.code);
    } on Exception {
      throw const BridgeException(BridgeErrorCodes.offline);
    }
    switch (res.statusCode) {
      case 200:
        break;
      case 401:
        throw const BridgeException(BridgeErrorCodes.signedOut);
      default:
        throw BridgeException(_problemCode(res.body));
    }
    final token = await _api.currentAccessToken();
    if (token == null) {
      throw const BridgeException(BridgeErrorCodes.signedOut);
    }
    try {
      _hub = await _connectHub(HubConnection.hubUri(_api.baseUri, hubPath, token));
    } on HubError catch (e) {
      throw BridgeException(e.code ?? BridgeErrorCodes.offline);
    } on Exception {
      throw const BridgeException(BridgeErrorCodes.offline);
    }
    _roomToken = roomToken;
  }

  Future<void> sendText(String text) async {
    if (text.trim().isEmpty) {
      throw const BridgeException(BridgeErrorCodes.textEmpty);
    }
    if (utf8.encode(text).length > maxTextBytes) {
      throw const BridgeException(BridgeErrorCodes.textTooLarge); // fail fast, no round trip
    }
    await _invoke('SendText', [_requireRoom(), text]);
  }

  /// RequestUpload → presigned PUT → NotifyFileReady. A failed PUT is never announced to the desktop.
  Future<void> sendFile({required String fileName, required String contentType, required Uint8List bytes}) async {
    final room = _requireRoom();
    final raw = await _invoke('RequestUpload', [room, fileName, contentType, bytes.length]);
    final ticket = UploadTicket.fromJson(raw);

    final req = http.Request(ticket.method, ticket.uploadUrl)
      ..headers.addAll(ticket.requiredHeaders)
      ..bodyBytes = bytes;
    final http.StreamedResponse put;
    try {
      put = await _upload.send(req);
      await put.stream.drain<void>();
    } on Exception {
      throw const BridgeException(BridgeErrorCodes.uploadFailed);
    }
    if (put.statusCode < 200 || put.statusCode > 299) {
      throw const BridgeException(BridgeErrorCodes.uploadFailed);
    }
    await _invoke('NotifyFileReady', [room, ticket.objectKey]);
  }

  Future<void> close() async {
    final hub = _hub;
    _hub = null;
    _roomToken = null;
    await hub?.close();
  }

  /// Ends the pairing and releases the upload client; the instance is unusable afterwards.
  Future<void> dispose() async {
    await close();
    _upload.close();
  }

  String _requireRoom() => _roomToken ?? (throw const BridgeException('bridge.not_paired'));

  Future<Object?> _invoke(String method, List<Object?> args) async {
    final hub = _hub ?? (throw const BridgeException('bridge.not_paired'));
    try {
      return await hub.invoke(method, args);
    } on HubError catch (e) {
      throw BridgeException(e.code);
    }
  }

  static String? _problemCode(String body) {
    try {
      final j = jsonDecode(body);
      return j is Map ? j['title'] as String? : null;
    } on FormatException {
      return null;
    }
  }
}

/// `UploadTicket` from BridgeHub, serialized with the server's snake_case_lower policy. Header names are dictionary
/// keys, which the naming policy does not touch.
class UploadTicket {
  const UploadTicket(this.objectKey, this.uploadUrl, this.method, this.requiredHeaders);

  factory UploadTicket.fromJson(Object? raw) {
    if (raw is! Map) {
      throw const BridgeException(BridgeErrorCodes.uploadFailed);
    }
    final key = raw['object_key'];
    final url = Uri.tryParse(raw['upload_url'] as String? ?? '');
    if (key is! String || url == null || !url.hasScheme) {
      throw const BridgeException(BridgeErrorCodes.uploadFailed);
    }
    final headers = raw['required_headers'];
    return UploadTicket(key, url, (raw['method'] as String? ?? 'PUT').toUpperCase(), {
      if (headers is Map)
        for (final e in headers.entries) '${e.key}': '${e.value}',
    });
  }

  final String objectKey;
  final Uri uploadUrl;
  final String method;
  final Map<String, String> requiredHeaders;
}
