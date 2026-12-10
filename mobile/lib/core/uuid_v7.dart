import 'dart:math';

/// RFC 9562 UUIDv7, bit-identical to the C# `UuidV7Generator`:
/// 48-bit big-endian unix_ts_ms | ver(7) | 12-bit rand_a used as a monotonic sequence (method 1) | var(10) | 62 random.
/// The sequence is seeded in the lower half (< 0x800); on exhaustion or a backwards clock it borrows the next ms,
/// so ids from one generator are strictly increasing (string order == byte order == time order).
class UuidV7 {
  UuidV7({DateTime Function()? clock, Random? random})
      : _clock = clock ?? DateTime.now,
        _random = random ?? Random.secure();

  static const int _seqMax = 0xFFF;
  static const int _seqSeedMax = 0x800;
  static final RegExp _pattern = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');

  final DateTime Function() _clock;
  final Random _random;
  int _lastMs = -1;
  int _seq = 0;

  /// Lowercase canonical 8-4-4-4-12 string (what the API and SQLite store).
  String next() {
    var ms = _clock().toUtc().millisecondsSinceEpoch;
    if (ms > _lastMs) {
      _lastMs = ms;
      _seq = _random.nextInt(_seqSeedMax);
    } else if (++_seq > _seqMax) {
      _lastMs++;
      _seq = 0;
    }
    ms = _lastMs;

    final b = List<int>.filled(16, 0);
    for (var i = 0; i < 6; i++) {
      b[i] = (ms >> (8 * (5 - i))) & 0xFF;
    }
    b[6] = 0x70 | (_seq >> 8);
    b[7] = _seq & 0xFF;
    for (var i = 8; i < 16; i++) {
      b[i] = _random.nextInt(256);
    }
    b[8] = 0x80 | (b[8] & 0x3F);
    return _format(b);
  }

  static bool isValid(String? value) => value != null && _pattern.hasMatch(value);

  /// Embedded unix-ms timestamp (UTC).
  static DateTime timestampOf(String uuid) {
    if (!isValid(uuid)) {
      throw FormatException('Not a UUIDv7', uuid);
    }
    final hex = uuid.replaceAll('-', '').substring(0, 12);
    return DateTime.fromMillisecondsSinceEpoch(int.parse(hex, radix: 16), isUtc: true);
  }

  static String _format(List<int> b) {
    final hex = StringBuffer();
    for (var i = 0; i < 16; i++) {
      if (i == 4 || i == 6 || i == 8 || i == 10) {
        hex.write('-');
      }
      hex.write(b[i].toRadixString(16).padLeft(2, '0'));
    }
    return hex.toString();
  }
}
