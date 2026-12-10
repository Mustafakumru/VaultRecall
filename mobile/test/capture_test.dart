import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vaultrecall/capture/capture_service.dart';
import 'package:vaultrecall/capture/ocr_normalizer.dart';
import 'package:vaultrecall/data/database.dart';
import 'package:vaultrecall/data/local_store.dart';

void main() {
  group('OcrNormalizer', () {
    List<Object?> box(List<Map<String, Object?>> out) => out.single['b']! as List<Object?>;

    test('normalizes against image size and rounds to 4 decimals', () {
      final out = OcrNormalizer.normalize([const RawOcrBox(' Çiğdem şüphe ı ö ', 100, 50, 333, 25)], 1000, 2200);
      expect(out.single['t'], 'Çiğdem şüphe ı ö'); // Turkish diacritics kept verbatim, whitespace trimmed
      expect(box(out), [0.1, 0.0227, 0.333, 0.0114]);
    });

    test('clips boxes that spill past the borders instead of shifting them', () {
      final out = OcrNormalizer.normalize([const RawOcrBox('edge', -20, 1990, 140, 50)], 1000, 2000);
      expect(box(out), [0.0, 0.995, 0.12, 0.005]);
    });

    test('every value and x+w / y+h stay inside [0, 1] after rounding', () {
      final out = OcrNormalizer.normalize([
        const RawOcrBox('a', 0.00004, 0, 2999.99996, 7),
        const RawOcrBox('b', 2999.7, 1.5, 0.29, 1),
        const RawOcrBox('c', 0, 0, 3000, 7),
      ], 3000, 7);
      for (final m in out) {
        final b = (m['b']! as List<Object?>).cast<double>();
        expect(b.every((v) => v >= 0 && v <= 1), isTrue, reason: '$b');
        expect(b[0] + b[2], lessThanOrEqualTo(1.0000000001));
        expect(b[1] + b[3], lessThanOrEqualTo(1.0000000001));
        for (final v in b) {
          expect(v, OcrNormalizer.round4(v));
        }
      }
      expect(box([out.last]), [0.0, 0.0, 1.0, 1.0]);
    });

    test('drops empty text, zero-size, fully outside and non-finite boxes', () {
      final out = OcrNormalizer.normalize([
        const RawOcrBox('  ', 10, 10, 10, 10),
        const RawOcrBox('zero', 10, 10, 0, 10),
        const RawOcrBox('outside', 1200, 10, 50, 10),
        const RawOcrBox('nan', double.nan, 10, 5, 5),
        const RawOcrBox('tiny', 10, 10, 0.01, 10), // rounds to w = 0
      ], 1000, 1000);
      expect(out, isEmpty);
    });

    test('rejects a non-positive image size', () {
      expect(() => OcrNormalizer.normalize(const [], 0, 10), throwsArgumentError);
    });
  });

  group('PageImageSpec.fit', () {
    test('caps the long edge at 2200 keeping aspect ratio, never upscales', () {
      expect(PageImageSpec.fit(4000, 3000), (2200, 1650));
      expect(PageImageSpec.fit(3000, 4000), (1650, 2200));
      expect(PageImageSpec.fit(1200, 1600), (1200, 1600));
      expect(PageImageSpec.fit(2200, 100), (2200, 100));
    });
  });

  test('createScannedDocument writes document + all pages + outbox in one transaction', () async {
    sqfliteFfiInit();
    final dir = await Directory.systemTemp.createTemp('vr_capture');
    addTearDown(() => dir.delete(recursive: true));
    final db = await LocalDatabase.open('${dir.path}/t.db', factory: databaseFactoryFfi);
    final store = await LocalStore.open(db);
    final blocks = OcrNormalizer.normalize([const RawOcrBox('Fatura Tarihi', 10, 10, 100, 20)], 1000, 1000);

    final id = await store.createScannedDocument('Tarama', [
      ScannedPage(localImagePath: '/p/1.webp', ocrRawText: 'Fatura Tarihi', ocrBlocks: blocks),
      const ScannedPage(localImagePath: '/p/2.webp', ocrRawText: '', ocrBlocks: []),
    ]);

    final docs = await store.listDocuments();
    expect(docs.single.id, id);
    expect(docs.single.pageCount, 2);
    final pages = await store.listPages(id);
    expect(pages.map((p) => p.pageIndex), [0, 1]);
    expect(pages.first.localImagePath, '/p/1.webp');
    expect(await store.pendingCount(), 3);

    final row = await store.readRow(SyncEntity.page, pages.first.id);
    expect(jsonDecode(row!['ocr_blocks_json']! as String), [
      {'t': 'Fatura Tarihi', 'b': [0.01, 0.01, 0.1, 0.02]},
    ]);
    await db.close();
  });
}
