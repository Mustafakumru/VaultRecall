/// Parses the desktop `/qr` payload `vr://bridge/{room_token}` (spec 02 §2.1).
abstract final class BridgeUri {
  /// 128-bit token, Base64Url without padding = 22 chars.
  static final RegExp _token = RegExp(r'^[A-Za-z0-9_-]{22}$');
  static const _prefix = 'vr://bridge/';

  /// Returns the room token, or null for anything that is not a well-formed bridge QR.
  static String? parseRoomToken(String? raw) {
    final value = raw?.trim();
    if (value == null || value.length != _prefix.length + 22 || !value.toLowerCase().startsWith(_prefix)) {
      return null;
    }
    final token = value.substring(_prefix.length);
    return _token.hasMatch(token) ? token : null;
  }
}
