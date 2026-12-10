import 'dart:io';
import 'dart:ui' as ui;

/// Intrinsic pixel size from the encoded header (no full decode). Null when the file is missing or undecodable.
Future<ui.Size?> readImageSize(String? path) async {
  if (path == null || path.isEmpty || !await File(path).exists()) {
    return null;
  }
  try {
    final buffer = await ui.ImmutableBuffer.fromFilePath(path);
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      return ui.Size(descriptor.width.toDouble(), descriptor.height.toDouble());
    } finally {
      descriptor.dispose();
      buffer.dispose();
    }
  } on Exception {
    return null;
  }
}
