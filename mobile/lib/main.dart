import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'app.dart';
import 'bridge/bridge_client.dart';
import 'bridge/hub_connection.dart';
import 'capture/capture_service.dart';
import 'data/database.dart';
import 'data/local_store.dart';
import 'sync/api_client.dart';
import 'sync/sync_worker.dart';

/// API origin, e.g. `flutter run --dart-define=API_BASE_URL=https://api.example.com/`.
/// Default = Android emulator alias of the host + the API's launchSettings port.
const _apiBaseUrl = String.fromEnvironment('API_BASE_URL', defaultValue: 'http://10.0.2.2:5080/');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final db = await LocalDatabase.open(p.join(await getDatabasesPath(), 'vaultrecall.db'));
  final store = await LocalStore.open(db);
  final api = ApiClient(baseUri: Uri.parse(_apiBaseUrl), tokens: SecureTokenStore());
  final sync = SyncWorker(store, api); // 3 s debounce after local writes
  final docsDir = await getApplicationDocumentsDirectory();

  runApp(VaultRecallApp(
    services: AppServices(
      store: store,
      sync: sync,
      api: api,
      capture: CaptureService(store: store, sync: sync, pagesDir: Directory(p.join(docsDir.path, 'pages'))),
      changes: ValueNotifier<int>(0),
      newBridge: () => BridgeClient(
        api: api,
        connectHub: (uri) async => HubConnection.start(await WebSocketHubTransport.connect(uri)),
      ),
    ),
  ));
}
