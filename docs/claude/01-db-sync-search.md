# Specification 01: PostgreSQL Schema, Fuzzy OCR Search & HLC Delta-Sync

## 1. Extensions & Primary Key Standard
- Required PostgreSQL 17 extensions: `pg_trgm`, `unaccent`.
- All synced tables use `UUIDv7` generated on client or server (monotonic 48-bit unix_ts_ms + randomness) to prevent B-Tree index fragmentation during offline sync merges.
- Soft deletes only (`deleted_at TIMESTAMPTZ NULL`) on synced entities so offline clients receive tombstones during pull sync.

## 2. Core Table Contracts
- `users`: `id (uuid PK)`, `email (NULL until known; first sync push auto-provisions the row from JWT sub)`, `sync_version (bigint, per-user pull counter)`, `tier ('free'|'pro')`, `tier_expires_at`, `storage_used_bytes`, `created_at`.
- `documents`: `id (uuid PK)`, `user_id (uuid FK)`, `title`, `doc_category ('study'|'office'|'receipt'|'general')`, `page_count (smallint)`, `hlc_ts (varchar(48))`, `updated_at`, `deleted_at`.
- `document_pages`:
  - `id (uuid PK)`, `document_id (uuid FK)`, `user_id (uuid FK)`, `page_index (smallint)`
  - `r2_object_key (text)` — original compressed WebP/JPEG key in Cloudflare R2
  - `ocr_raw_text (text)` — concatenated text extracted on-device
  - `ocr_blocks_json (jsonb)` — compressed array of `{t: text, b: [x, y, w, h]}` normalized `0.0..1.0` coordinates
  - `ocr_search_vec (tsvector GENERATED ALWAYS)` — weighted `title` ('A') + `ocr_raw_text` ('B') using `simple` + `unaccent` config (language-agnostic for TR/EN mixed notes)
  - `hlc_ts (varchar(48))`, `updated_at`, `deleted_at`.
- `knowledge_items` (Unified Flashcards & Alerts anchored to a page):
  - `id (uuid PK)`, `user_id (uuid FK)`, `page_id (uuid FK NULL)`, `document_id (uuid FK NULL)`
  - `item_type ('occlusion_card'|'text_card'|'deadline_alert'|'action_note')`
  - `prompt_text (text NULL)`, `answer_text (text NULL)`
  - `occlusion_masks_json (jsonb NULL)` — `{target_mask: [x,y,w,h], context_masks: [[x,y,w,h], ...]}` normalized `0.0..1.0`
  - `meta_json (jsonb NULL)` — for receipts/contracts: `{merchant, amount, currency, expiry_date, alert_days_before}`
  - `hlc_ts (varchar(48))`, `updated_at`, `deleted_at`.
- `review_schedules` (Unified FSRS + Deadline Scheduler):
  - `item_id (uuid PK/FK -> knowledge_items.id)`, `user_id (uuid FK)`
  - `schedule_mode ('fsrs'|'fixed_date')`
  - `fsrs_state (smallint)` — `0=New, 1=Learning, 2=Review, 3=Relearning`
  - `stability (real)`, `difficulty (real)`, `elapsed_days (int)`, `scheduled_days (int)`, `reps (int)`, `lapses (int)`
  - `next_due_at (timestamptz NOT NULL)`, `last_reviewed_at (timestamptz NULL)`
  - `hlc_ts (varchar(48))`, `updated_at`.
- `sync_mutations_dedup`: `mutation_id (uuid PK)`, `user_id (uuid)`, `applied_at (timestamptz)` (purged older than 30 days via cron).
- `background_jobs`: `id (bigserial PK)`, `job_type`, `payload_json (jsonb)`, `status ('pending'|'processing'|'failed')`, `attempts (smallint)`, `run_at (timestamptz)`.

## 3. Critical Indexes & Fuzzy OCR Search Strategy
- **Due Items Hot Path:** `CREATE INDEX ix_reviews_user_due ON review_schedules (user_id, next_due_at) WHERE fsrs_state >= 0;`
- **Sync Pull Cursor:** `CREATE INDEX ix_docs_pull ON documents (user_id, server_version);` (replicate on `document_pages`, `knowledge_items`, `review_schedules`). `server_version` is assigned from `users.sync_version` under the user's row lock in `fn_apply_sync_batch` => per-user commit order. NEVER page by `hlc_ts`: late offline pushes carry old HLCs and would be skipped (migration 0002).
- **Hybrid OCR Search (Handles OCR typos like `Fatvra` instead of `Fatura`):**
  1. `CREATE INDEX ix_pages_fts ON document_pages USING GIN (ocr_search_vec);`
  2. `CREATE INDEX ix_pages_trgm ON document_pages USING GIN (ocr_raw_text gin_trgm_ops);`
  - **Query Pattern (`fn_search_pages` PL/pgSQL):** Always filter by `user_id = p_user_id AND deleted_at IS NULL` first. Execute fast `ocr_search_vec @@ websearch_to_tsquery('simple', unaccent(p_query))` UNION fallback `ocr_raw_text %> p_query` (= `word_similarity(p_query, ocr_raw_text) >= 0.28`, set via the function's `SET pg_trgm.word_similarity_threshold`; indexed column on the left so `ix_pages_trgm` serves it; whole-string `%` never matches a short query against a page), rank by `(ts_rank * 2.0 + word_similarity(p_query, ocr_raw_text))`, return top 30 with keyset pagination and highlighted snippet.

## 4. HLC Offline Delta-Sync Protocol (`PL/pgSQL` Batch Upsert)
- Format of `hlc_ts`: `{13_digit_epoch_ms}-{4_hex_counter}-{8_char_device_id}` (lexicographically sortable).
- **Push (`POST /api/v1/sync/push`):** Client sends gzipped batch of up to 200 mutations, each carrying `mutation_id` and entity `hlc_ts`.
  - Wrapped in single PostgreSQL function `fn_apply_sync_batch(p_user_id, p_mutations_jsonb)`:
  - Step 1: Insert `mutation_id` into `sync_mutations_dedup ON CONFLICT DO NOTHING`; if conflict, skip (idempotent retry).
  - Step 2: `INSERT ... ON CONFLICT (id) DO UPDATE ... WHERE excluded.hlc_ts > target.hlc_ts` (strict HLC Last-Write-Wins per entity).
  - Step 3: For `review_schedules`, if client pushes a review log event, compute or accept updated FSRS state only if `excluded.hlc_ts` is newer.
- **Pull (`GET /api/v1/sync/pull?after_version=0&limit=500`):** Keyset query across synced tables returning rows where `user_id = @uid AND server_version > @after_version ORDER BY server_version ASC LIMIT 500`, plus `next_after_version` and `has_more`. `hlc_ts` remains the LWW comparator only.

## 5. Durable Job Queue Pattern
- Workers CLAIM (lease) with `FOR UPDATE SKIP LOCKED` instead of holding row locks while running:
  `WITH c AS (SELECT id FROM background_jobs WHERE status = 'pending' AND run_at <= now() ORDER BY run_at LIMIT 10 FOR UPDATE SKIP LOCKED) UPDATE background_jobs j SET status = 'processing', attempts = attempts + 1, locked_at = now() FROM c WHERE j.id = c.id RETURNING ...;`
  - Complete = `DELETE`, fail = backoff retry (`failed` after 5 attempts); both fenced on `(id, status = 'processing', attempts = claimed)`. Leases older than 10 min are reaped to `pending`.
  - `dedupe_key` + partial unique index => at most one active job per key (periodic singletons such as `purge_sync_dedup`, every 6 h).
  - `/health` is degraded when the oldest DUE pending job waits > 5 min.
- Schema changes ship only as `db/migrations/NNNN_*.sql` (embedded, applied by the API's `MigrationRunner` under `pg_advisory_lock`, tracked in `schema_migrations` with LF-normalized SHA-256; never edit an applied file).
- Used for: FCM push notification digests (morning FSRS + warranty alerts), expired R2 orphan cleanup, account deletion purges.