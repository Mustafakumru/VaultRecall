-- 0003_storage_keys_and_jobs.sql — R2 key ownership constraint + lease-based durable job queue.
-- Runs inside the MigrationRunner's transaction (no BEGIN/COMMIT here).

-- ---------------------------------------------------------------- R2 key ownership
-- A page may only reference its own canonical object: users/{user_id}/pages/{id}.webp (uuid::text is lowercase).
-- Enforced on the table itself, so every write path (sync push, future endpoints, manual SQL) is covered and one
-- tenant can never point a page at another tenant's R2 object.
-- Pre-existing non-canonical keys are cleared and re-versioned so devices pull the correction and re-upload.
WITH bad AS (
    SELECT p.id, p.user_id,
           row_number() OVER (PARTITION BY p.user_id ORDER BY p.id) AS n
      FROM public.document_pages p
     WHERE p.r2_object_key IS NOT NULL
       AND p.r2_object_key <> 'users/' || p.user_id::text || '/pages/' || p.id::text || '.webp'
), fixed AS (
    UPDATE public.document_pages p
       SET r2_object_key = NULL,
           server_version = u.sync_version + b.n,
           updated_at = now()
      FROM bad b
      JOIN public.users u ON u.id = b.user_id
     WHERE p.id = b.id
    RETURNING p.user_id
)
UPDATE public.users u
   SET sync_version = u.sync_version + f.cnt
  FROM (SELECT user_id, count(*) AS cnt FROM fixed GROUP BY user_id) f
 WHERE u.id = f.user_id;

ALTER TABLE public.document_pages
    ADD CONSTRAINT ck_pages_r2_key_owner CHECK (
        r2_object_key IS NULL
        OR r2_object_key = 'users/' || user_id::text || '/pages/' || id::text || '.webp');

-- ---------------------------------------------------------------- background_jobs lease
-- Workers claim with FOR UPDATE SKIP LOCKED, flip to 'processing' + locked_at and run the job OUTSIDE the row lock.
-- (id, attempts) is the lease fence: completion/failure writes require the attempts value the worker claimed, so a
-- worker whose lease expired (reaped after 10 min and re-claimed elsewhere) can no longer overwrite the job.
ALTER TABLE public.background_jobs ADD COLUMN locked_at  timestamptz NULL;
-- Optional idempotency key: at most one pending/processing job per key (e.g. periodic maintenance singletons).
ALTER TABLE public.background_jobs ADD COLUMN dedupe_key text NULL;

CREATE INDEX ix_jobs_processing ON public.background_jobs (locked_at) WHERE status = 'processing';
CREATE UNIQUE INDEX ux_jobs_active_dedupe ON public.background_jobs (dedupe_key)
    WHERE dedupe_key IS NOT NULL AND status IN ('pending', 'processing');
