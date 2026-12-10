import 'dart:io';

import 'package:flutter/material.dart';

import '../capture/image_size.dart';

/// Loads a page image's intrinsic size, then builds [builder]. Missing path / missing file / undecodable image ->
/// a neutral placeholder instead of an Image.file error.
class PageImageLoader extends StatefulWidget {
  const PageImageLoader({super.key, required this.path, required this.builder, required this.placeholderLabel});

  final String? path;
  final Widget Function(BuildContext context, Widget image, Size imageSize) builder;
  final String placeholderLabel;

  @override
  State<PageImageLoader> createState() => _PageImageLoaderState();
}

class _PageImageLoaderState extends State<PageImageLoader> {
  late Future<Size?> _size = readImageSize(widget.path);

  @override
  void didUpdateWidget(PageImageLoader old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path) {
      _size = readImageSize(widget.path);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Size?>(
        future: _size,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          final size = snap.data;
          if (size == null) {
            return PagePlaceholder(label: widget.placeholderLabel);
          }
          final image = Image.file(File(widget.path!),
              fit: BoxFit.contain, errorBuilder: (_, _, _) => PagePlaceholder(label: widget.placeholderLabel));
          return widget.builder(context, image, size);
        },
      );
}

class PagePlaceholder extends StatelessWidget {
  const PagePlaceholder({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, spacing: 8, children: [
            const Icon(Icons.image_not_supported_outlined, size: 48),
            Text(label, textAlign: TextAlign.center),
          ]),
        ),
      );
}
