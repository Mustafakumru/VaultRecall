import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaultrecall/data/local_store.dart';
import 'package:vaultrecall/ui/occlusion/canvas_mapper.dart';
import 'package:vaultrecall/ui/occlusion/occlusion_canvas.dart';
import 'package:vaultrecall/ui/occlusion/occlusion_editor_screen.dart';

import 'helpers.dart';

void main() {
  group('CanvasMapper', () {
    // 1000x2000 portrait image in a 400x400 viewport -> 200x400 image rect, 100 px letterbox on each side.
    final m = CanvasMapper(const Size(400, 400), const Size(1000, 2000));

    test('contain layout is centered and letterboxed', () {
      expect(m.imageRect, const Rect.fromLTWH(100, 0, 200, 400));
    });

    test('screen -> normalized -> screen round trip', () {
      const r = NormRect(0.25, 0.5, 0.5, 0.125);
      final screen = m.toScreen(r);
      expect(screen, const Rect.fromLTWH(150, 200, 100, 50));
      expect(m.toNormRect(screen.topLeft, screen.bottomRight), r);
    });

    test('drag in any direction gives the same rect; letterbox clamps to the image edge', () {
      expect(m.toNormRect(const Offset(250, 250), const Offset(150, 200)), const NormRect(0.25, 0.5, 0.5, 0.125));
      expect(m.toNormPoint(const Offset(20, -30)), Offset.zero);
      expect(m.toNormPoint(const Offset(390, 500)), const Offset(1, 1));
      final r = m.toNormRect(const Offset(0, 0), const Offset(400, 400));
      expect(r, const NormRect(0, 0, 1, 1));
    });

    test('values are rounded to 4 decimals and never leave [0, 1]', () {
      final r = m.toNormRect(const Offset(100.0123, 0.0456), const Offset(299.9999, 399.97));
      for (final v in r.toJson()) {
        expect(v, inInclusiveRange(0, 1));
        expect(v, (v * 10000).round() / 10000);
      }
      expect(r.x + r.w, lessThanOrEqualTo(1));
      expect(r.y + r.h, lessThanOrEqualTo(1));
    });
  });

  group('OcclusionEdits', () {
    const a = OcrBox('Mitokondri', NormRect(0.1, 0.1, 0.3, 0.05));
    const b = OcrBox('Ribozom', NormRect(0.1, 0.3, 0.3, 0.05));

    test('tap on OCR box snaps a mask to its exact rect; tap on the mask removes it', () {
      var masks = OcclusionEdits.tap(const [], [a, b], const Offset(0.2, 0.12));
      expect(masks, [a.rect]);
      masks = OcclusionEdits.tap(masks, [a, b], const Offset(0.2, 0.32));
      expect(masks, [a.rect, b.rect]);
      masks = OcclusionEdits.tap(masks, [a, b], const Offset(0.2, 0.12));
      expect(masks, [b.rect]);
      expect(OcclusionEdits.tap(masks, [a, b], const Offset(0.9, 0.9)), same(masks)); // empty area: no-op
    });

    test('tiny or duplicate drawn boxes are ignored', () {
      expect(OcclusionEdits.addDrawn(const [], const NormRect(0.1, 0.1, 0.005, 0.2)), isEmpty);
      const r = NormRect(0.1, 0.1, 0.2, 0.2);
      expect(OcclusionEdits.addDrawn(const [r], r), [r]);
    });

    test('OcrBox.parseAll skips malformed entries', () {
      expect(
          OcrBox.parseAll([
            {'t': 'ok', 'b': [0.1, 0.2, 0.3, 0.4]},
            {'t': 'bad', 'b': [0.1, 0.2]},
            {'b': [0.1, 0.2, 0.3, 0.4]},
            'junk',
          ]).map((o) => o.text),
          ['ok']);
    });
  });

  group('OcclusionCanvas widget', () {
    testWidgets('1-tap OCR snap then tap-to-delete', (tester) async {
      tester.view.physicalSize = const Size(400, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var masks = <NormRect>[];
      await tester.pumpWidget(MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) => OcclusionCanvas(
            image: const ColoredBox(color: Colors.white),
            imageSize: const Size(1000, 1000),
            blocks: const [OcrBox('ATP', NormRect(0.25, 0.25, 0.5, 0.1))],
            masks: masks,
            drawMode: false,
            onChanged: (m) => setState(() => masks = m),
          ),
        ),
      ));
      await tester.tapAt(const Offset(200, 120)); // inside the OCR box (100..300, 100..140)
      await tester.pump();
      expect(masks, const [NormRect(0.25, 0.25, 0.5, 0.1)]);
      await tester.tapAt(const Offset(200, 120));
      await tester.pump();
      expect(masks, isEmpty);
    });

    testWidgets('drag draws a normalized free box only in draw mode', (tester) async {
      tester.view.physicalSize = const Size(400, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var masks = <NormRect>[];
      Future<void> pump(bool draw) => tester.pumpWidget(MaterialApp(
            home: StatefulBuilder(
              builder: (context, setState) => OcclusionCanvas(
                image: const ColoredBox(color: Colors.white),
                imageSize: const Size(1000, 1000),
                blocks: const [],
                masks: masks,
                drawMode: draw,
                onChanged: (m) => setState(() => masks = m),
              ),
            ),
          ));
      await pump(true);
      final gesture = await tester.startGesture(const Offset(40, 200));
      await gesture.moveTo(const Offset(120, 260));
      await gesture.moveTo(const Offset(200, 300));
      await gesture.up();
      await tester.pump();
      expect(masks, const [NormRect(0.1, 0.5, 0.4, 0.25)]);

      await pump(false);
      await tester.dragFrom(const Offset(300, 40), const Offset(60, 60));
      await tester.pump();
      expect(masks, hasLength(1));
    });

  });

  testWidgets('editor: missing image -> placeholder, save disabled without masks', (tester) async {
    final env = (await tester.runAsync(() => TestEnv.open(TestClock(DateTime.utc(2026, 12, 10)))))!;
    await tester.pumpWidget(localized(OcclusionEditorScreen(
      services: env.services,
      page: const PageRecord('p1', 0, 'text', '/does/not/exist.webp', '[{"t":"x","b":[0.1,0.1,0.2,0.2]}]'),
    )));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
    expect(find.text('Image is not available on this device.'), findsOneWidget);
    final save = tester.widget<FilledButton>(find.byKey(const Key('occlusion-save')));
    expect(save.onPressed, isNull);
    await tester.runAsync(env.close);
  });
}
