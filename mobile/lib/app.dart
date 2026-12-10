import 'package:flutter/material.dart';

import 'bridge/bridge_client.dart';
import 'capture/capture_service.dart';
import 'data/local_store.dart';
import 'l10n/gen/app_localizations.dart';
import 'sync/api_client.dart';
import 'sync/sync_worker.dart';
import 'ui/home_screen.dart';

/// Composition root handed down the widget tree (no DI framework needed for a handful of singletons).
class AppServices {
  const AppServices({
    required this.store,
    required this.sync,
    required this.api,
    required this.capture,
    required this.newBridge,
  });

  final LocalStore store;
  final SyncWorker sync;
  final ApiClient api;
  final CaptureService capture;

  /// One client per pairing: a bridge room is single-use.
  final BridgeClient Function() newBridge;
}

class VaultRecallApp extends StatelessWidget {
  const VaultRecallApp({super.key, required this.services});

  final AppServices services;

  @override
  Widget build(BuildContext context) => MaterialApp(
        onGenerateTitle: (c) => AppLocalizations.of(c).appTitle,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(colorSchemeSeed: const Color(0xFF3949AB), useMaterial3: true),
        home: HomeScreen(services: services),
      );
}
