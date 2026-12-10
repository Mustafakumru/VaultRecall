import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'app.dart';
import 'data/database.dart';
import 'data/local_store.dart';
import 'sync/api_client.dart';
import 'sync/sync_worker.dart';

/// API origin, e.g. `flutter run --dart-define=API_BASE_URL=https://api.example.com`.
const _apiBaseUrl = String.fromEnvironment('API_BASE_URL', defaultValue: 'http://10.0.2.2:5000/');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final db = await LocalDatabase.open(p.join(await getDatabasesPath(), 'vaultrecall.db'));
  final store = await LocalStore.open(db);
  final api = ApiClient(baseUri: Uri.parse(_apiBaseUrl), tokens: SecureTokenStore());
  runApp(VaultRecallApp(store: store, sync: SyncWorker(store, api)));
}
