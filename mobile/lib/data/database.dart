import 'package:sqflite/sqflite.dart';

/// Local SQLite schema (single source of truth for the UI). Synced tables mirror the server columns
/// (spec 01 §2); `local_image_path` is device-only. Timestamps are fixed-width UTC strings (see [Ts]) so string
/// order == time order; `hlc_ts` is fixed-width too, so BINARY comparison == HLC order.
/// FKs are DEFERRABLE INITIALLY DEFERRED: a pull applies a whole commit-ordered page set in one transaction in which a
/// child may precede its parent.
abstract final class LocalDatabase {
  static const int schemaVersion = 1;

  static Future<Database> open(String path, {DatabaseFactory? factory}) {
    final f = factory ?? databaseFactory;
    return f.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: schemaVersion,
        onConfigure: configure,
        onCreate: (db, _) => createSchema(db),
      ),
    );
  }

  /// WAL + FKs. `journal_mode` returns a row, so it must go through rawQuery on Android.
  static Future<void> configure(Database db) async {
    await db.rawQuery('PRAGMA journal_mode=WAL');
    await db.execute('PRAGMA foreign_keys=ON');
  }

  static Future<void> createSchema(DatabaseExecutor db) async {
    final statements = <String>[
      '''
CREATE TABLE documents (
  id           TEXT PRIMARY KEY NOT NULL,
  title        TEXT NOT NULL DEFAULT '' CHECK (length(title) <= 300),
  doc_category TEXT NOT NULL DEFAULT 'general' CHECK (doc_category IN ('study','office','receipt','general')),
  page_count   INTEGER NOT NULL DEFAULT 0,
  hlc_ts       TEXT NOT NULL,
  updated_at   TEXT NOT NULL,
  deleted_at   TEXT NULL
)''',
      '''
CREATE TABLE document_pages (
  id               TEXT PRIMARY KEY NOT NULL,
  document_id      TEXT NOT NULL REFERENCES documents (id) DEFERRABLE INITIALLY DEFERRED,
  page_index       INTEGER NOT NULL,
  r2_object_key    TEXT NULL,
  ocr_raw_text     TEXT NOT NULL DEFAULT '',
  ocr_blocks_json  TEXT NULL,
  local_image_path TEXT NULL,
  hlc_ts           TEXT NOT NULL,
  updated_at       TEXT NOT NULL,
  deleted_at       TEXT NULL
)''',
      'CREATE INDEX ix_pages_document ON document_pages (document_id, page_index)',
      '''
CREATE TABLE knowledge_items (
  id                   TEXT PRIMARY KEY NOT NULL,
  page_id              TEXT NULL REFERENCES document_pages (id) DEFERRABLE INITIALLY DEFERRED,
  document_id          TEXT NULL REFERENCES documents (id) DEFERRABLE INITIALLY DEFERRED,
  item_type            TEXT NOT NULL CHECK (item_type IN ('occlusion_card','text_card','deadline_alert','action_note')),
  prompt_text          TEXT NULL,
  answer_text          TEXT NULL,
  occlusion_masks_json TEXT NULL,
  meta_json            TEXT NULL,
  hlc_ts               TEXT NOT NULL,
  updated_at           TEXT NOT NULL,
  deleted_at           TEXT NULL
)''',
      'CREATE INDEX ix_items_page ON knowledge_items (page_id)',
      '''
CREATE TABLE review_schedules (
  item_id          TEXT PRIMARY KEY NOT NULL REFERENCES knowledge_items (id) DEFERRABLE INITIALLY DEFERRED,
  schedule_mode    TEXT NOT NULL DEFAULT 'fsrs' CHECK (schedule_mode IN ('fsrs','fixed_date')),
  fsrs_state       INTEGER NOT NULL DEFAULT 0 CHECK (fsrs_state BETWEEN 0 AND 3),
  stability        REAL NOT NULL DEFAULT 0,
  difficulty       REAL NOT NULL DEFAULT 0,
  elapsed_days     INTEGER NOT NULL DEFAULT 0,
  scheduled_days   INTEGER NOT NULL DEFAULT 0,
  reps             INTEGER NOT NULL DEFAULT 0,
  lapses           INTEGER NOT NULL DEFAULT 0,
  next_due_at      TEXT NOT NULL,
  last_reviewed_at TEXT NULL,
  hlc_ts           TEXT NOT NULL,
  updated_at       TEXT NOT NULL
)''',
      'CREATE INDEX ix_reviews_due ON review_schedules (next_due_at)',
      // seq keeps creation order (parents before children); coalesced rewrites keep the original seq.
      '''
CREATE TABLE outbox_mutations (
  seq          INTEGER PRIMARY KEY AUTOINCREMENT,
  mutation_id  TEXT NOT NULL UNIQUE,
  entity_type  TEXT NOT NULL CHECK (entity_type IN ('document','document_page','knowledge_item','review_schedule')),
  entity_id    TEXT NOT NULL,
  hlc_ts       TEXT NOT NULL,
  payload_json TEXT NOT NULL,
  created_at   TEXT NOT NULL,
  status       TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','blocked')),
  last_error   TEXT NULL
)''',
      'CREATE UNIQUE INDEX ux_outbox_entity ON outbox_mutations (entity_type, entity_id)',
      'CREATE INDEX ix_outbox_status ON outbox_mutations (status, seq)',
      'CREATE TABLE sync_meta (key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL)',
      // Staging for pull pages (no FKs): applied atomically once has_more == false, then cleared.
      '''
CREATE TABLE sync_inbox (
  version     INTEGER PRIMARY KEY NOT NULL,
  entity_type TEXT NOT NULL,
  data_json   TEXT NOT NULL
)''',
    ];
    final batch = db.batch();
    for (final s in statements) {
      batch.execute(s);
    }
    await batch.commit(noResult: true);
  }
}

/// Fixed-width UTC timestamps: `yyyy-MM-ddTHH:mm:ss.ffffffZ` (27 chars) so SQLite string comparison orders by time.
abstract final class Ts {
  static String format(DateTime t) {
    final u = t.toUtc();
    String two(int v) => v.toString().padLeft(2, '0');
    final micros = (u.millisecond * 1000 + u.microsecond).toString().padLeft(6, '0');
    return '${u.year.toString().padLeft(4, '0')}-${two(u.month)}-${two(u.day)}'
        'T${two(u.hour)}:${two(u.minute)}:${two(u.second)}.${micros}Z';
  }

  static DateTime parse(String s) => DateTime.parse(s).toUtc();

  /// Normalizes any ISO-8601 instant (e.g. PostgreSQL `...+00:00`) to [format].
  static String? normalize(Object? s) => s is String ? format(parse(s)) : null;
}
