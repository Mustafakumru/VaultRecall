import 'dart:ui';

import '../../capture/ocr_normalizer.dart';
import '../../data/local_store.dart';

/// Screen pixels <-> normalized `[0, 1]` page boxes. The image is laid out with BoxFit.contain (centered,
/// letterboxed), so masks land on the same image region on every screen size and zoom level.
class CanvasMapper {
  CanvasMapper(Size viewport, Size image) : imageRect = _contain(viewport, image);

  /// Where the image is painted inside the viewport.
  final Rect imageRect;

  static Rect _contain(Size viewport, Size image) {
    if (image.isEmpty || viewport.isEmpty) {
      return Rect.zero;
    }
    final scale = viewport.width / image.width < viewport.height / image.height
        ? viewport.width / image.width
        : viewport.height / image.height;
    final w = image.width * scale;
    final h = image.height * scale;
    return Rect.fromLTWH((viewport.width - w) / 2, (viewport.height - h) / 2, w, h);
  }

  /// Normalized point, clamped to the image (taps in the letterbox snap to the nearest edge).
  Offset toNormPoint(Offset p) => imageRect.isEmpty
      ? Offset.zero
      : Offset(((p.dx - imageRect.left) / imageRect.width).clamp(0.0, 1.0),
          ((p.dy - imageRect.top) / imageRect.height).clamp(0.0, 1.0));

  /// Rect spanned by a drag in either direction, clamped to the image and rounded to 4 decimals.
  NormRect toNormRect(Offset a, Offset b) {
    final p = toNormPoint(a);
    final q = toNormPoint(b);
    final x = OcrNormalizer.round4(p.dx < q.dx ? p.dx : q.dx);
    final y = OcrNormalizer.round4(p.dy < q.dy ? p.dy : q.dy);
    final w = OcrNormalizer.round4((p.dx - q.dx).abs());
    final h = OcrNormalizer.round4((p.dy - q.dy).abs());
    return NormRect(x, y, x + w > 1 ? OcrNormalizer.round4(1 - x) : w, y + h > 1 ? OcrNormalizer.round4(1 - y) : h);
  }

  Rect toScreen(NormRect r) => Rect.fromLTWH(imageRect.left + r.x * imageRect.width,
      imageRect.top + r.y * imageRect.height, r.w * imageRect.width, r.h * imageRect.height);
}
