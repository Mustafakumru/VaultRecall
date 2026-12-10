import 'dart:convert';

import 'package:flutter/material.dart';

import '../../app.dart';
import '../../data/local_store.dart';
import '../../l10n/gen/app_localizations.dart';
import '../page_image.dart';
import 'occlusion_canvas.dart';

/// Zero-typing Image Occlusion editor (spec 03 §3): tap an OCR line to snap a mask, drag to draw a free box, tap a
/// mask to delete it. Saving writes one card per mask on the SAME page (no image copies).
class OcclusionEditorScreen extends StatefulWidget {
  const OcclusionEditorScreen({super.key, required this.services, required this.page});

  final AppServices services;
  final PageRecord page;

  @override
  State<OcclusionEditorScreen> createState() => _OcclusionEditorScreenState();
}

class _OcclusionEditorScreenState extends State<OcclusionEditorScreen> {
  final _transform = TransformationController();
  late final List<OcrBox> _blocks = _parseBlocks(widget.page.ocrBlocksJson);
  List<NormRect> _masks = const [];
  bool _drawMode = false;
  bool _saving = false;

  static List<OcrBox> _parseBlocks(String? json) {
    if (json == null) {
      return const [];
    }
    try {
      return OcrBox.parseAll(jsonDecode(json));
    } on FormatException {
      return const [];
    }
  }

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    setState(() => _saving = true);
    try {
      final ids = await widget.services.store.createOcclusionCards(widget.page.id, _masks);
      widget.services.afterLocalWrite();
      messenger.showSnackBar(SnackBar(content: Text(l.occlusionSaved(ids.length))));
      navigator.pop();
    } on Exception {
      messenger.showSnackBar(SnackBar(content: Text(l.occlusionSaveFailed)));
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(l.occlusionTitle),
        actions: [
          IconButton(
            tooltip: l.occlusionUndo,
            icon: const Icon(Icons.undo),
            onPressed: _masks.isEmpty ? null : () => setState(() => _masks = _masks.sublist(0, _masks.length - 1)),
          ),
        ],
      ),
      body: Column(children: [
        Expanded(
          child: ClipRect(
            child: PageImageLoader(
              path: widget.page.localImagePath,
              placeholderLabel: l.pageImageMissing,
              builder: (context, image, size) {
                final canvas = OcclusionCanvas(
                  image: image,
                  imageSize: size,
                  blocks: _blocks,
                  masks: _masks,
                  drawMode: _drawMode,
                  onChanged: (m) => setState(() => _masks = m),
                );
                // Draw mode freezes the current zoom (Transform hit-tests in child space) so drags draw, not pan.
                return _drawMode
                    ? Transform(transform: _transform.value, child: canvas)
                    : InteractiveViewer(transformationController: _transform, maxScale: 6, child: canvas);
              },
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Text(_drawMode ? l.occlusionHintDraw : l.occlusionHintTap, textAlign: TextAlign.center),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(spacing: 12, children: [
              SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(value: false, icon: const Icon(Icons.zoom_in), tooltip: l.occlusionModeZoom),
                  ButtonSegment(value: true, icon: const Icon(Icons.crop_square), tooltip: l.occlusionModeDraw),
                ],
                selected: {_drawMode},
                onSelectionChanged: (s) => setState(() => _drawMode = s.single),
              ),
              Expanded(
                child: FilledButton.icon(
                  key: const Key('occlusion-save'),
                  icon: const Icon(Icons.save_outlined),
                  label: Text(l.occlusionSave(_masks.length)),
                  onPressed: _masks.isEmpty || _saving ? null : _save, // at least one mask
                ),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}
