import 'dart:io';
import 'dart:ui' as ui;

import 'package:cunning_document_scanner/cunning_document_scanner.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:path/path.dart' as p;

import '../core/uuid_v7.dart';
import '../data/local_store.dart';
import '../sync/sync_worker.dart';
import 'ocr_normalizer.dart';

/// Spec 03 §2.1 output budget.
abstract final class PageImageSpec {
  static const int maxLongEdge = 2200;
  static const int webpQuality = 82;

  /// Target size that keeps the aspect ratio, never upscales and caps the long edge.
  static (int, int) fit(int width, int height) {
    final longEdge = width > height ? width : height;
    if (longEdge <= maxLongEdge) {
      return (width, height);
    }
    final scale = maxLongEdge / longEdge;
    return ((width * scale).round().clamp(1, maxLongEdge), (height * scale).round().clamp(1, maxLongEdge));
  }
}

/// Scan → WebP (≤2200 px, q82) in the app folder → on-device OCR (ML Kit Latin, Turkish diacritics offline) →
/// one atomic SQLite transaction → debounced sync. Nothing leaves the device here.
class CaptureService {
  CaptureService({required this._store, required this._sync, required this._pagesDir, UuidV7? ids})
      : _ids = ids ?? UuidV7();

  final LocalStore _store;
  final SyncWorker _sync;
  final Directory _pagesDir;
  final UuidV7 _ids;

  /// Opens the native scanner (edge detection + perspective warp). Returns the new document id, or null if the
  /// user cancelled.
  Future<String?> scanDocument(String title) async {
    final sources = (await CunningDocumentScanner.scanDocuments(scannerSource: ScannerSource.cameraAndGallery))?.images ??
        const <String>[];
    if (sources.isEmpty) {
      return null;
    }
    await _pagesDir.create(recursive: true);
    final written = <File>[];
    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    try {
      final pages = <ScannedPage>[];
      for (final source in sources) {
        final file = await _toWebp(source);
        written.add(file);
        pages.add(await _recognize(recognizer, file).catchError(
            (Object _) => ScannedPage(localImagePath: file.path, ocrRawText: '', ocrBlocks: const []),
            test: (e) => e is PlatformException)); // OCR failure must not lose the scan
      }
      final id = await _store.createScannedDocument(title, pages);
      _sync.requestSync();
      return id;
    } catch (_) {
      for (final f in written) {
        await _deleteQuietly(f); // no orphan blobs when the DB write (or a later page) fails
      }
      rethrow;
    } finally {
      await recognizer.close();
      for (final s in sources) {
        await _deleteQuietly(File(s)); // scanner temp output
      }
    }
  }

  Future<File> _toWebp(String sourcePath) async {
    final (w, h) = await _imageSize(sourcePath);
    final (tw, th) = PageImageSpec.fit(w, h);
    final target = p.join(_pagesDir.path, '${_ids.next()}.webp');
    final out = await FlutterImageCompress.compressAndGetFile(sourcePath, target,
        minWidth: tw, minHeight: th, quality: PageImageSpec.webpQuality, format: CompressFormat.webp,
        autoCorrectionAngle: false);
    if (out == null) {
      throw const FileSystemException('webp encode failed');
    }
    return File(out.path);
  }

  /// OCR runs on the final WebP so the pixel space the boxes come from is exactly the stored image's.
  Future<ScannedPage> _recognize(TextRecognizer recognizer, File page) async {
    final (w, h) = await _imageSize(page.path);
    final result = await recognizer.processImage(InputImage.fromFilePath(page.path));
    final boxes = [
      for (final block in result.blocks)
        for (final line in block.lines)
          RawOcrBox(line.text, line.boundingBox.left, line.boundingBox.top, line.boundingBox.width,
              line.boundingBox.height),
    ];
    return ScannedPage(
        localImagePath: page.path, ocrRawText: result.text, ocrBlocks: OcrNormalizer.normalize(boxes, w, h));
  }

  /// Reads the header only (no full decode).
  static Future<(int, int)> _imageSize(String path) async {
    final buffer = await ui.ImmutableBuffer.fromFilePath(path);
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      return (descriptor.width, descriptor.height);
    } finally {
      descriptor.dispose();
      buffer.dispose();
    }
  }

  static Future<void> _deleteQuietly(File f) async {
    try {
      await f.delete();
    } on FileSystemException {
      // already gone
    }
  }
}
