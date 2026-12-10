import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';

import '../../data/local_store.dart';
import 'canvas_mapper.dart';

/// One OCR line from `ocr_blocks_json` (`{t, b: [x, y, w, h]}`).
class OcrBox {
  const OcrBox(this.text, this.rect);

  final String text;
  final NormRect rect;

  static List<OcrBox> parseAll(Object? decoded) => [
        if (decoded is List)
          for (final b in decoded)
            if (b is Map && b['t'] is String && NormRect.tryParse(b['b']) != null)
              OcrBox(b['t']! as String, NormRect.tryParse(b['b'])!),
      ];
}

/// Pure edit rules, kept out of the widget so they are unit-testable.
abstract final class OcclusionEdits {
  /// Masks smaller than this (normalized) on either side are accidental drags.
  static const double minSide = 0.01;

  /// Tap: on an existing mask -> remove it (topmost first); else on an OCR box -> snap a mask to it; else no-op.
  static List<NormRect> tap(List<NormRect> masks, List<OcrBox> blocks, Offset norm) {
    for (var i = masks.length - 1; i >= 0; i--) {
      if (masks[i].contains(norm.dx, norm.dy)) {
        return [...masks]..removeAt(i);
      }
    }
    for (final b in blocks.reversed) {
      if (b.rect.contains(norm.dx, norm.dy)) {
        return [...masks, b.rect];
      }
    }
    return masks;
  }

  static List<NormRect> addDrawn(List<NormRect> masks, NormRect drawn) =>
      drawn.w < minSide || drawn.h < minSide || masks.contains(drawn) ? masks : [...masks, drawn];
}

/// Image + OCR hints + masks. In [drawMode] a drag draws a free box; a tap always toggles (snap / delete).
class OcclusionCanvas extends StatefulWidget {
  const OcclusionCanvas({
    super.key,
    required this.image,
    required this.imageSize,
    required this.blocks,
    required this.masks,
    required this.onChanged,
    required this.drawMode,
  });

  final Widget image;
  final Size imageSize;
  final List<OcrBox> blocks;
  final List<NormRect> masks;
  final ValueChanged<List<NormRect>> onChanged;
  final bool drawMode;

  @override
  State<OcclusionCanvas> createState() => _OcclusionCanvasState();
}

class _OcclusionCanvasState extends State<OcclusionCanvas> {
  Offset? _dragStart;
  Offset? _dragEnd;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, constraints) {
        final mapper = CanvasMapper(constraints.biggest, widget.imageSize);
        final scheme = Theme.of(context).colorScheme;
        final start = _dragStart;
        final end = _dragEnd;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          dragStartBehavior: DragStartBehavior.down, // the box starts where the finger landed, not after slop
          onTapUp: (d) => widget.onChanged(OcclusionEdits.tap(widget.masks, widget.blocks, mapper.toNormPoint(d.localPosition))),
          onPanStart: widget.drawMode ? (d) => setState(() => _dragStart = _dragEnd = d.localPosition) : null,
          onPanUpdate: widget.drawMode ? (d) => setState(() => _dragEnd = d.localPosition) : null,
          onPanEnd: widget.drawMode
              ? (_) {
                  final a = _dragStart;
                  final b = _dragEnd;
                  setState(() => _dragStart = _dragEnd = null);
                  if (a != null && b != null) {
                    widget.onChanged(OcclusionEdits.addDrawn(widget.masks, mapper.toNormRect(a, b)));
                  }
                }
              : null,
          child: Stack(fit: StackFit.expand, children: [
            Positioned.fromRect(rect: mapper.imageRect, child: widget.image),
            CustomPaint(
              painter: _EditorPainter(
                mapper: mapper,
                blocks: widget.blocks,
                masks: widget.masks,
                drawing: start != null && end != null ? Rect.fromPoints(start, end) : null,
                hint: scheme.primary,
                mask: scheme.tertiary,
              ),
            ),
          ]),
        );
      });
}

class _EditorPainter extends CustomPainter {
  _EditorPainter(
      {required this.mapper, required this.blocks, required this.masks, required this.drawing, required this.hint, required this.mask});

  final CanvasMapper mapper;
  final List<OcrBox> blocks;
  final List<NormRect> masks;
  final Rect? drawing;
  final Color hint;
  final Color mask;

  @override
  void paint(Canvas canvas, Size size) {
    final hintFill = Paint()..color = hint.withValues(alpha: 0.12);
    final hintStroke = Paint()
      ..color = hint.withValues(alpha: 0.45)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final b in blocks) {
      final r = mapper.toScreen(b.rect);
      canvas
        ..drawRect(r, hintFill)
        ..drawRect(r, hintStroke);
    }
    final maskFill = Paint()..color = mask.withValues(alpha: 0.85);
    final maskStroke = Paint()
      ..color = mask
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    for (final m in masks) {
      final r = RRect.fromRectAndRadius(mapper.toScreen(m), const Radius.circular(3));
      canvas
        ..drawRRect(r, maskFill)
        ..drawRRect(r, maskStroke);
    }
    final d = drawing;
    if (d != null) {
      canvas
        ..drawRect(d, Paint()..color = mask.withValues(alpha: 0.35))
        ..drawRect(d, maskStroke);
    }
  }

  @override
  bool shouldRepaint(_EditorPainter old) =>
      old.masks != masks || old.drawing != drawing || old.blocks != blocks || old.mapper.imageRect != mapper.imageRect;
}
