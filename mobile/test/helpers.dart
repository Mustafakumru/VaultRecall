import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vaultrecall/app.dart';
import 'package:vaultrecall/bridge/bridge_client.dart';
import 'package:vaultrecall/capture/capture_service.dart';
import 'package:vaultrecall/data/database.dart';
import 'package:vaultrecall/data/local_store.dart';
import 'package:vaultrecall/l10n/gen/app_localizations.dart';
import 'package:vaultrecall/sync/api_client.dart';
import 'package:vaultrecall/sync/sync_worker.dart';

/// Mutable test clock shared by the store and the screens.
class TestClock {
  TestClock(this.now);

  DateTime now;

  DateTime call() => now;
}

/// File-backed FFI database in a temp dir (WAL needs a real file).
class TestEnv {
  TestEnv._(this.dir, this.db, this.store, this.services);

  final Directory dir;
  final Database db;
  final LocalStore store;
  final AppServices services;

  static Future<TestEnv> open(TestClock clock) async {
    sqfliteFfiInit();
    final dir = await Directory.systemTemp.createTemp('vr_test');
    final db = await LocalDatabase.open('${dir.path}/t.db', factory: databaseFactoryFfi);
    final store = await LocalStore.open(db, clock: clock.call);
    final api = ApiClient(
        baseUri: Uri.parse('http://localhost:5080/'),
        tokens: MemoryTokenStore(),
        client: MockClient((_) async => http.Response('', 503)));
    final sync = SyncWorker(store, api, debounce: const Duration(days: 1)); // never fires inside a test
    final services = AppServices(
      store: store,
      sync: sync,
      api: api,
      capture: CaptureService(store: store, sync: sync, pagesDir: Directory('${dir.path}/pages')),
      newBridge: () => BridgeClient(api: api, connectHub: (_) => throw UnimplementedError()),
      changes: ValueNotifier<int>(0),
    );
    return TestEnv._(dir, db, store, services);
  }

  Future<void> close() async {
    services.sync.dispose();
    await db.close();
    await dir.delete(recursive: true);
  }
}

Widget localized(Widget child, {Locale locale = const Locale('en')}) => MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: child,
    );
