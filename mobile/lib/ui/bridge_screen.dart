import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:path/path.dart' as p;

import '../bridge/bridge_client.dart';
import '../bridge/bridge_uri.dart';
import '../l10n/gen/app_localizations.dart';

enum _Phase { scanning, connecting, connected, failed }

/// Scan `vr://bridge/{token}` → claim → hub → send text / image. The scanner locks on the FIRST valid code and
/// stops the camera, so one pairing never fires two claims.
class BridgeScreen extends StatefulWidget {
  const BridgeScreen({super.key, required this.client, required this.text, required this.imagePath});

  final BridgeClient client;
  final String text;
  final String? imagePath;

  @override
  State<BridgeScreen> createState() => _BridgeScreenState();
}

class _BridgeScreenState extends State<BridgeScreen> {
  final _scanner = MobileScannerController(formats: const [BarcodeFormat.qrCode]);
  _Phase _phase = _Phase.scanning;
  bool _locked = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    unawaited(_scanner.dispose());
    unawaited(widget.client.dispose());
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_locked) {
      return;
    }
    for (final code in capture.barcodes) {
      final token = BridgeUri.parseRoomToken(code.rawValue);
      if (token != null) {
        _locked = true; // synchronous: later frames in flight see the lock before any await
        unawaited(_scanner.stop());
        unawaited(_connect(token));
        return;
      }
    }
  }

  Future<void> _connect(String token) async {
    setState(() => _phase = _Phase.connecting);
    try {
      await widget.client.connect(token);
      _set(_Phase.connected);
    } on BridgeException catch (e) {
      _set(_Phase.failed, e.code);
    }
  }

  Future<void> _rescan() async {
    await widget.client.close();
    _locked = false;
    _set(_Phase.scanning);
    await _scanner.start();
  }

  Future<void> _send(Future<void> Function() action, String Function(AppLocalizations) ok) async {
    final l = AppLocalizations.of(context); // resolved before the async gap
    setState(() => _busy = true);
    try {
      await action();
      _toast(ok(l));
    } on BridgeException catch (e) {
      _toast(bridgeErrorMessage(l, e.code));
    } on FileSystemException {
      _toast(l.bridgeErrGeneric);
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _sendImage() async {
    final path = widget.imagePath!;
    final bytes = await File(path).readAsBytes(); // ≤ ~350 KB WebP per page
    await widget.client.sendFile(fileName: p.basename(path), contentType: 'image/webp', bytes: bytes);
  }

  void _set(_Phase phase, [String? error]) {
    if (mounted) {
      setState(() {
        _phase = phase;
        _error = error;
      });
    }
  }

  void _toast(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l.bridgeScanTitle)),
      body: switch (_phase) {
        _Phase.scanning => Column(children: [
            Expanded(child: MobileScanner(controller: _scanner, onDetect: _onDetect)),
            Padding(padding: const EdgeInsets.all(16), child: Text(l.bridgeScanHint, textAlign: TextAlign.center)),
          ]),
        _Phase.connecting => _Centered(children: [const CircularProgressIndicator(), Text(l.bridgeConnecting)]),
        _Phase.connected => _Centered(children: [
            const Icon(Icons.computer, size: 56),
            Text(l.bridgeConnected, style: Theme.of(context).textTheme.titleMedium),
            FilledButton.icon(
              icon: const Icon(Icons.text_snippet_outlined),
              label: Text(l.bridgeSendText),
              onPressed: _busy ? null : () => _send(() => widget.client.sendText(widget.text), (l) => l.bridgeTextSent),
            ),
            if (widget.imagePath != null)
              OutlinedButton.icon(
                icon: const Icon(Icons.image_outlined),
                label: Text(l.bridgeSendFile),
                onPressed: _busy ? null : () => _send(_sendImage, (l) => l.bridgeFileSent),
              ),
            if (_busy) const LinearProgressIndicator(),
          ]),
        _Phase.failed => _Centered(children: [
            const Icon(Icons.error_outline, size: 56),
            Text(bridgeErrorMessage(l, _error), textAlign: TextAlign.center),
            FilledButton(onPressed: _rescan, child: Text(l.bridgeScanAgain)),
          ]),
      },
    );
  }
}

class _Centered extends StatelessWidget {
  const _Centered({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, spacing: 16, children: children),
        ),
      );
}

/// Server/client error code → localized, actionable text.
String bridgeErrorMessage(AppLocalizations l, String? code) => switch (code) {
      BridgeErrorCodes.roomNotFound || 'bridge.not_paired' => l.bridgeErrRoomNotFound,
      BridgeErrorCodes.roomAlreadyClaimed => l.bridgeErrRoomClaimed,
      BridgeErrorCodes.textEmpty => l.bridgeErrTextEmpty,
      BridgeErrorCodes.textTooLarge => l.bridgeErrTextTooLarge,
      BridgeErrorCodes.batchRequiresCredit => l.bridgeErrBatchCredit,
      BridgeErrorCodes.uploadQuotaExceeded => l.bridgeErrUploadQuota,
      BridgeErrorCodes.signedOut => l.bridgeErrSignedOut,
      BridgeErrorCodes.uploadFailed => l.bridgeErrUpload,
      BridgeErrorCodes.offline => l.bridgeErrOffline,
      _ => l.bridgeErrGeneric,
    };
