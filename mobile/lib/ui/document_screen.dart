import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../app.dart';
import '../data/local_store.dart';
import '../l10n/gen/app_localizations.dart';
import 'bridge_screen.dart';

/// Pages of one document: image, extracted OCR text and the QR bridge entry point.
class DocumentScreen extends StatefulWidget {
  const DocumentScreen({super.key, required this.services, required this.documentId, required this.title});

  final AppServices services;
  final String documentId;
  final String title;

  @override
  State<DocumentScreen> createState() => _DocumentScreenState();
}

class _DocumentScreenState extends State<DocumentScreen> {
  List<PageRecord>? _pages;

  @override
  void initState() {
    super.initState();
    unawaited(widget.services.store.listPages(widget.documentId).then((p) {
      if (mounted) {
        setState(() => _pages = p);
      }
    }));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final pages = _pages;
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: pages == null
          ? const Center(child: CircularProgressIndicator())
          : ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: pages.length,
              separatorBuilder: (_, _) => const Divider(height: 32),
              itemBuilder: (context, i) => _PageCard(services: widget.services, page: pages[i], l: l),
            ),
    );
  }
}

class _PageCard extends StatelessWidget {
  const _PageCard({required this.services, required this.page, required this.l});

  final AppServices services;
  final PageRecord page;
  final AppLocalizations l;

  @override
  Widget build(BuildContext context) {
    final path = page.localImagePath;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l.pageTitle(page.pageIndex + 1), style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        if (path != null)
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.file(File(path), cacheWidth: 1080, fit: BoxFit.contain,
                errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined, size: 48)),
          ),
        const SizedBox(height: 12),
        SelectableText(page.ocrRawText.isEmpty ? l.pageNoText : page.ocrRawText),
        const SizedBox(height: 12),
        FilledButton.icon(
          icon: const Icon(Icons.qr_code_scanner),
          label: Text(l.pageSendToPc),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => BridgeScreen(
                  client: services.newBridge(), text: page.ocrRawText, imagePath: page.localImagePath))),
        ),
      ],
    );
  }
}
