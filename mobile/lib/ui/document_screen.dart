import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../app.dart';
import '../data/local_store.dart';
import '../l10n/gen/app_localizations.dart';
import '../capture/receipt_client.dart';
import 'bridge_screen.dart';
import 'deadline_sheet.dart';
import 'occlusion/occlusion_editor_screen.dart';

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
  bool _parsing = false;

  /// Receipt/contract -> deadline suggestion. Offline/signed out/no match -> the same sheet, empty, for manual entry.
  Future<void> _scanDeadline() async {
    final pages = _pages ?? const <PageRecord>[];
    final locale = Localizations.localeOf(context).languageCode;
    setState(() => _parsing = true);
    final suggestion = await ReceiptClient(widget.services.api)
        .parse(pages.map((p) => p.ocrRawText).join('\n'), locale: locale, today: DateTime.now());
    if (!mounted) {
      return;
    }
    setState(() => _parsing = false);
    await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => DeadlineSheet(
          services: widget.services, documentId: widget.documentId, defaultTitle: widget.title, suggestion: suggestion),
    );
  }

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
      appBar: AppBar(title: Text(widget.title), actions: [
        IconButton(
          tooltip: l.deadlineScan,
          icon: _parsing
              ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.alarm_add_outlined),
          onPressed: _parsing || pages == null ? null : _scanDeadline,
        ),
      ]),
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
        FilledButton.tonalIcon(
          icon: const Icon(Icons.crop_free),
          label: Text(l.occlusionCreate),
          onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => OcclusionEditorScreen(services: services, page: page))),
        ),
        const SizedBox(height: 8),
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
