import 'dart:math';

/// `{13-digit epoch ms}-{4 hex counter}-{8-char device id}` (27 chars), identical to the C# `HlcTimestamp`.
/// Fixed width + lowercase hex => plain string comparison == logical order (SQLite BINARY / PostgreSQL "C").
class HlcTimestamp implements Comparable<HlcTimestamp> {
  HlcTimestamp(this.wallMs, this.counter, this.deviceId) {
    if (wallMs < 0 || wallMs > maxWallMs) {
      throw RangeError.range(wallMs, 0, maxWallMs, 'wallMs');
    }
    if (counter < 0 || counter > maxCounter) {
      throw RangeError.range(counter, 0, maxCounter, 'counter');
    }
    if (!isValidDeviceId(deviceId)) {
      throw ArgumentError.value(deviceId, 'deviceId', 'must be exactly $deviceIdLength chars of [0-9a-z]');
    }
  }

  static const int length = 27;
  static const int maxWallMs = 9999999999999;
  static const int maxCounter = 0xFFFF;
  static const int deviceIdLength = 8;
  static final RegExp _pattern = RegExp(r'^[0-9]{13}-[0-9a-f]{4}-[0-9a-z]{8}$');
  static final RegExp _devicePattern = RegExp(r'^[0-9a-z]{8}$');

  final int wallMs;
  final int counter;
  final String deviceId;

  static bool isValidDeviceId(String? id) => id != null && _devicePattern.hasMatch(id);

  static HlcTimestamp? tryParse(String? s) {
    if (s == null || !_pattern.hasMatch(s)) {
      return null;
    }
    return HlcTimestamp(int.parse(s.substring(0, 13)), int.parse(s.substring(14, 18), radix: 16), s.substring(19));
  }

  static HlcTimestamp parse(String s) => tryParse(s) ?? (throw FormatException('Invalid HLC timestamp', s));

  /// A fresh random device id (8 chars of [0-9a-z]).
  static String newDeviceId([Random? random]) {
    const alphabet = '0123456789abcdefghijklmnopqrstuvwxyz';
    final r = random ?? Random.secure();
    return String.fromCharCodes(List.generate(deviceIdLength, (_) => alphabet.codeUnitAt(r.nextInt(alphabet.length))));
  }

  @override
  int compareTo(HlcTimestamp other) {
    final c = wallMs.compareTo(other.wallMs);
    if (c != 0) {
      return c;
    }
    final k = counter.compareTo(other.counter);
    return k != 0 ? k : deviceId.compareTo(other.deviceId);
  }

  bool operator <(HlcTimestamp o) => compareTo(o) < 0;
  bool operator >(HlcTimestamp o) => compareTo(o) > 0;

  @override
  bool operator ==(Object other) =>
      other is HlcTimestamp && other.wallMs == wallMs && other.counter == counter && other.deviceId == deviceId;

  @override
  int get hashCode => Object.hash(wallMs, counter, deviceId);

  @override
  String toString() =>
      '${wallMs.toString().padLeft(13, '0')}-${counter.toRadixString(16).padLeft(4, '0')}-$deviceId';
}

class HlcClockDriftException implements Exception {
  HlcClockDriftException(this.remote, this.localPhysicalMs, this.maxDriftMs);

  final HlcTimestamp remote;
  final int localPhysicalMs;
  final int maxDriftMs;

  @override
  String toString() =>
      'Remote HLC $remote is ${remote.wallMs - localPhysicalMs} ms ahead of local clock (max $maxDriftMs ms).';
}

/// Hybrid Logical Clock with the exact algorithm of the C# `HybridLogicalClock` (counter overflow borrows the next ms).
/// Dart isolates are single-threaded, so no lock is needed.
class HybridLogicalClock {
  HybridLogicalClock(this.deviceId, {DateTime Function()? clock, Duration maxDrift = const Duration(hours: 1)})
      : _clock = clock ?? DateTime.now,
        _maxDriftMs = maxDrift.inMilliseconds {
    if (!HlcTimestamp.isValidDeviceId(deviceId)) {
      throw ArgumentError.value(deviceId, 'deviceId', 'must be exactly 8 chars of [0-9a-z]');
    }
    if (_maxDriftMs <= 0) {
      throw ArgumentError.value(maxDrift, 'maxDrift', 'must be positive');
    }
  }

  final String deviceId;
  final DateTime Function() _clock;
  final int _maxDriftMs;
  int _wallMs = 0;
  int _counter = 0;

  /// Restores persisted state so a backwards wall clock after restart can never reissue an older timestamp.
  void restore(HlcTimestamp last) {
    if (last.wallMs > _wallMs || (last.wallMs == _wallMs && last.counter > _counter)) {
      _wallMs = last.wallMs;
      _counter = last.counter;
    }
  }

  HlcTimestamp now() {
    final pt = _physicalMs();
    if (pt > _wallMs) {
      _wallMs = pt;
      _counter = 0;
    } else {
      _increment();
    }
    return HlcTimestamp(_wallMs, _counter, deviceId);
  }

  HlcTimestamp receive(HlcTimestamp remote) {
    final pt = _physicalMs();
    if (remote.wallMs - pt > _maxDriftMs) {
      throw HlcClockDriftException(remote, pt, _maxDriftMs);
    }

    final newWall = max(max(_wallMs, remote.wallMs), pt);
    int newCounter;
    if (newWall == _wallMs && newWall == remote.wallMs) {
      newCounter = max(_counter, remote.counter) + 1;
    } else if (newWall == _wallMs) {
      newCounter = _counter + 1;
    } else if (newWall == remote.wallMs) {
      newCounter = remote.counter + 1;
    } else {
      newCounter = 0;
    }

    _wallMs = newWall;
    _counter = newCounter - 1;
    _increment();
    return HlcTimestamp(_wallMs, _counter, deviceId);
  }

  void _increment() {
    if (++_counter > HlcTimestamp.maxCounter) {
      _wallMs++;
      _counter = 0;
    }
  }

  int _physicalMs() => _clock().toUtc().millisecondsSinceEpoch;
}
