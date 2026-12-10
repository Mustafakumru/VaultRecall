/// A raw OCR box in pixel space of the final (post-crop, post-resize) image.
class RawOcrBox {
  const RawOcrBox(this.text, this.left, this.top, this.width, this.height);

  final String text;
  final double left;
  final double top;
  final double width;
  final double height;
}

/// Spec 03 §2.3: every box is normalized against the image it was recognized on, clamped to `[0, 1]` and rounded
/// to 4 decimals so masks/highlights align on every screen. Output shape: `{t: text, b: [x, y, w, h]}`.
abstract final class OcrNormalizer {
  static List<Map<String, Object?>> normalize(Iterable<RawOcrBox> boxes, int imageWidth, int imageHeight) {
    if (imageWidth <= 0 || imageHeight <= 0) {
      throw ArgumentError('image size must be positive: ${imageWidth}x$imageHeight');
    }
    final out = <Map<String, Object?>>[];
    for (final box in boxes) {
      final text = box.text.trim();
      final values = [box.left, box.top, box.width, box.height];
      if (text.isEmpty || values.any((v) => !v.isFinite)) {
        continue;
      }
      // Clamp edges (not origin + size independently) so a box spilling past the border is clipped, not shifted.
      final x0 = _clamp01(box.left / imageWidth);
      final y0 = _clamp01(box.top / imageHeight);
      final x1 = _clamp01((box.left + box.width) / imageWidth);
      final y1 = _clamp01((box.top + box.height) / imageHeight);
      final x = round4(x0);
      final y = round4(y0);
      final w = round4(x1 - x0);
      final h = round4(y1 - y0);
      if (w <= 0 || h <= 0) {
        continue; // degenerate or fully outside the image
      }
      out.add({
        't': text,
        // Rounding x and w separately can push x + w to 1.0001; trim w so the box never leaves the page.
        'b': [x, y, x + w > 1 ? round4(1 - x) : w, y + h > 1 ? round4(1 - y) : h],
      });
    }
    return out;
  }

  static double round4(double v) => (v * 10000).round() / 10000;

  static double _clamp01(double v) => v < 0 ? 0 : (v > 1 ? 1 : v);
}
