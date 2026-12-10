-- vr:applied-if: SELECT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'documents' AND column_name = 'server_version')
-- 0002_sync_and_search.sql — HLC delta-sync batch upsert, commit-ordered pull cursor, hybrid fuzzy OCR search.
--
-- Pull cursor = per-user server_version, NOT hlc_ts: a device that was offline for days pushes rows with OLD hlc_ts
-- values; an hlc_ts cursor on other devices has already moved past them, so those rows would never be pulled.
-- users.sync_version is bumped under the user's row lock inside fn_apply_sync_batch, which serializes a user's
-- pushes: per-user server_version order == commit order, so "server_version > cursor" never skips a row.
-- hlc_ts stays the Last-Write-Wins comparator.


-- JWT carries only `sub`; the first push provisions the user row without an email (unique index ignores NULLs).
ALTER TABLE public.users ALTER COLUMN email DROP NOT NULL;

ALTER TABLE public.users            ADD COLUMN sync_version   bigint NOT NULL DEFAULT 0;
ALTER TABLE public.documents        ADD COLUMN server_version bigint NOT NULL DEFAULT 0;
ALTER TABLE public.document_pages   ADD COLUMN server_version bigint NOT NULL DEFAULT 0;
ALTER TABLE public.knowledge_items  ADD COLUMN server_version bigint NOT NULL DEFAULT 0;
ALTER TABLE public.review_schedules ADD COLUMN server_version bigint NOT NULL DEFAULT 0;

-- Backfill pre-existing rows with unique per-user versions (1..n in HLC order) so after_version=0 returns them all.
WITH all_rows AS (
    SELECT 1 AS kind, id, user_id, hlc_ts FROM public.documents
    UNION ALL SELECT 2, id, user_id, hlc_ts FROM public.document_pages
    UNION ALL SELECT 3, id, user_id, hlc_ts FROM public.knowledge_items
    UNION ALL SELECT 4, item_id, user_id, hlc_ts FROM public.review_schedules
), numbered AS (
    SELECT kind, id, user_id, row_number() OVER (PARTITION BY user_id ORDER BY hlc_ts, kind, id) AS v FROM all_rows
), u1 AS (
    UPDATE public.documents t SET server_version = n.v FROM numbered n WHERE n.kind = 1 AND n.id = t.id RETURNING 1
), u2 AS (
    UPDATE public.document_pages t SET server_version = n.v FROM numbered n WHERE n.kind = 2 AND n.id = t.id RETURNING 1
), u3 AS (
    UPDATE public.knowledge_items t SET server_version = n.v FROM numbered n WHERE n.kind = 3 AND n.id = t.id RETURNING 1
), u4 AS (
    UPDATE public.review_schedules t SET server_version = n.v FROM numbered n WHERE n.kind = 4 AND n.id = t.item_id RETURNING 1
)
UPDATE public.users u
   SET sync_version = m.v
  FROM (SELECT user_id, max(v) AS v FROM numbered GROUP BY user_id) m
 WHERE m.user_id = u.id;

-- hlc_ts sync indexes are superseded by the server_version pull cursor.
DROP INDEX public.ix_docs_sync, public.ix_pages_sync, public.ix_ki_sync, public.ix_reviews_sync;
CREATE INDEX ix_docs_pull    ON public.documents        (user_id, server_version);
CREATE INDEX ix_pages_pull   ON public.document_pages   (user_id, server_version);
CREATE INDEX ix_ki_pull      ON public.knowledge_items  (user_id, server_version);
CREATE INDEX ix_reviews_pull ON public.review_schedules (user_id, server_version);

-- ================================================================ per-entity LWW upserts
-- Contract shared by the helpers below:
--   * user_id, hlc_ts, server_version, updated_at are server-assigned; the payload never sets them.
--   * an id or parent reference owned by another user raises 42501 -> the batch marks the mutation 'rejected'.
--   * returns 'applied', or 'stale' when the stored row already has an equal/newer hlc_ts.
-- jsonb JSON null is normalized to SQL NULL with nullif(.., 'null').

CREATE OR REPLACE FUNCTION public.fn_sync_assert_owner(p_table regclass, p_key text, p_id uuid, p_user_id uuid)
    RETURNS void LANGUAGE plpgsql STABLE
AS $$
DECLARE
    v_foreign boolean;
BEGIN
    IF p_id IS NULL THEN
        RETURN;
    END IF;
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM %s WHERE %I = $1 AND user_id <> $2)', p_table, p_key)
       INTO v_foreign USING p_id, p_user_id;
    IF v_foreign THEN
        RAISE EXCEPTION '% % belongs to another user', p_table, p_id USING ERRCODE = '42501';
    END IF;
END $$;

CREATE OR REPLACE FUNCTION public.fn_sync_upsert_document(
    p_user_id uuid, p_id uuid, p_hlc varchar, p_version bigint, p jsonb)
    RETURNS text LANGUAGE plpgsql
AS $$
BEGIN
    PERFORM public.fn_sync_assert_owner('public.documents', 'id', p_id, p_user_id);

    INSERT INTO public.documents AS t
           (id, user_id, title, doc_category, page_count, hlc_ts, server_version, updated_at, deleted_at)
    VALUES (p_id, p_user_id,
            coalesce(p->>'title', ''),
            coalesce(p->>'doc_category', 'general'),
            coalesce((p->>'page_count')::smallint, 0),
            p_hlc, p_version, now(),
            (p->>'deleted_at')::timestamptz)
    ON CONFLICT (id) DO UPDATE
       SET title = excluded.title, doc_category = excluded.doc_category, page_count = excluded.page_count,
           hlc_ts = excluded.hlc_ts, server_version = excluded.server_version,
           updated_at = excluded.updated_at, deleted_at = excluded.deleted_at
     WHERE t.user_id = excluded.user_id AND excluded.hlc_ts > t.hlc_ts;

    RETURN CASE WHEN FOUND THEN 'applied' ELSE 'stale' END;
END $$;

CREATE OR REPLACE FUNCTION public.fn_sync_upsert_page(
    p_user_id uuid, p_id uuid, p_hlc varchar, p_version bigint, p jsonb)
    RETURNS text LANGUAGE plpgsql
AS $$
DECLARE
    v_document_id uuid := (p->>'document_id')::uuid;
BEGIN
    PERFORM public.fn_sync_assert_owner('public.document_pages', 'id', p_id, p_user_id);
    PERFORM public.fn_sync_assert_owner('public.documents', 'id', v_document_id, p_user_id);

    INSERT INTO public.document_pages AS t
           (id, document_id, user_id, page_index, r2_object_key, ocr_raw_text, ocr_blocks_json,
            hlc_ts, server_version, updated_at, deleted_at)
    VALUES (p_id, v_document_id, p_user_id,
            (p->>'page_index')::smallint,
            p->>'r2_object_key',
            coalesce(p->>'ocr_raw_text', ''),
            nullif(p->'ocr_blocks_json', 'null'::jsonb),
            p_hlc, p_version, now(),
            (p->>'deleted_at')::timestamptz)
    ON CONFLICT (id) DO UPDATE
       SET document_id = excluded.document_id, page_index = excluded.page_index,
           r2_object_key = excluded.r2_object_key, ocr_raw_text = excluded.ocr_raw_text,
           ocr_blocks_json = excluded.ocr_blocks_json,
           hlc_ts = excluded.hlc_ts, server_version = excluded.server_version,
           updated_at = excluded.updated_at, deleted_at = excluded.deleted_at
     WHERE t.user_id = excluded.user_id AND excluded.hlc_ts > t.hlc_ts;

    RETURN CASE WHEN FOUND THEN 'applied' ELSE 'stale' END;
END $$;

CREATE OR REPLACE FUNCTION public.fn_sync_upsert_knowledge_item(
    p_user_id uuid, p_id uuid, p_hlc varchar, p_version bigint, p jsonb)
    RETURNS text LANGUAGE plpgsql
AS $$
DECLARE
    v_page_id     uuid := (p->>'page_id')::uuid;
    v_document_id uuid := (p->>'document_id')::uuid;
BEGIN
    PERFORM public.fn_sync_assert_owner('public.knowledge_items', 'id', p_id, p_user_id);
    PERFORM public.fn_sync_assert_owner('public.document_pages', 'id', v_page_id, p_user_id);
    PERFORM public.fn_sync_assert_owner('public.documents', 'id', v_document_id, p_user_id);

    INSERT INTO public.knowledge_items AS t
           (id, user_id, page_id, document_id, item_type, prompt_text, answer_text,
            occlusion_masks_json, meta_json, hlc_ts, server_version, updated_at, deleted_at)
    VALUES (p_id, p_user_id, v_page_id, v_document_id,
            p->>'item_type',
            p->>'prompt_text',
            p->>'answer_text',
            nullif(p->'occlusion_masks_json', 'null'::jsonb),
            nullif(p->'meta_json', 'null'::jsonb),
            p_hlc, p_version, now(),
            (p->>'deleted_at')::timestamptz)
    ON CONFLICT (id) DO UPDATE
       SET page_id = excluded.page_id, document_id = excluded.document_id, item_type = excluded.item_type,
           prompt_text = excluded.prompt_text, answer_text = excluded.answer_text,
           occlusion_masks_json = excluded.occlusion_masks_json, meta_json = excluded.meta_json,
           hlc_ts = excluded.hlc_ts, server_version = excluded.server_version,
           updated_at = excluded.updated_at, deleted_at = excluded.deleted_at
     WHERE t.user_id = excluded.user_id AND excluded.hlc_ts > t.hlc_ts;

    RETURN CASE WHEN FOUND THEN 'applied' ELSE 'stale' END;
END $$;

-- FSRS state is computed deterministically on the client (identical engine in Modules.Recall) and accepted only
-- when its hlc_ts is newer: an out-of-order older review can never overwrite a newer schedule.
CREATE OR REPLACE FUNCTION public.fn_sync_upsert_review_schedule(
    p_user_id uuid, p_id uuid, p_hlc varchar, p_version bigint, p jsonb)
    RETURNS text LANGUAGE plpgsql
AS $$
BEGIN
    PERFORM public.fn_sync_assert_owner('public.review_schedules', 'item_id', p_id, p_user_id);
    PERFORM public.fn_sync_assert_owner('public.knowledge_items', 'id', p_id, p_user_id);

    INSERT INTO public.review_schedules AS t
           (item_id, user_id, schedule_mode, fsrs_state, stability, difficulty, elapsed_days, scheduled_days,
            reps, lapses, next_due_at, last_reviewed_at, hlc_ts, server_version, updated_at)
    VALUES (p_id, p_user_id,
            coalesce(p->>'schedule_mode', 'fsrs'),
            coalesce((p->>'fsrs_state')::smallint, 0),
            coalesce((p->>'stability')::real, 0),
            coalesce((p->>'difficulty')::real, 0),
            coalesce((p->>'elapsed_days')::int, 0),
            coalesce((p->>'scheduled_days')::int, 0),
            coalesce((p->>'reps')::int, 0),
            coalesce((p->>'lapses')::int, 0),
            (p->>'next_due_at')::timestamptz,
            (p->>'last_reviewed_at')::timestamptz,
            p_hlc, p_version, now())
    ON CONFLICT (item_id) DO UPDATE
       SET schedule_mode = excluded.schedule_mode, fsrs_state = excluded.fsrs_state,
           stability = excluded.stability, difficulty = excluded.difficulty,
           elapsed_days = excluded.elapsed_days, scheduled_days = excluded.scheduled_days,
           reps = excluded.reps, lapses = excluded.lapses,
           next_due_at = excluded.next_due_at, last_reviewed_at = excluded.last_reviewed_at,
           hlc_ts = excluded.hlc_ts, server_version = excluded.server_version, updated_at = excluded.updated_at
     WHERE t.user_id = excluded.user_id AND excluded.hlc_ts > t.hlc_ts;

    RETURN CASE WHEN FOUND THEN 'applied' ELSE 'stale' END;
END $$;

-- ================================================================ fn_apply_sync_batch
-- Input: [{mutation_id, entity_type, entity_id, hlc_ts, payload}, ...] (<= 200, applied in array order).
-- Output: one row per mutation: applied | stale | duplicate | rejected (+ error).
-- A rejected mutation rolls back to its own savepoint (its dedup row included), so it never blocks the batch.
-- Deferred FK violations (e.g. a page whose document never arrives) surface at COMMIT and fail the whole batch.
CREATE OR REPLACE FUNCTION public.fn_apply_sync_batch(p_user_id uuid, p_mutations jsonb)
    RETURNS TABLE (out_mutation_id uuid, out_status text, out_error text)
    LANGUAGE plpgsql
AS $$
DECLARE
    v_m       record;
    v_version bigint;
BEGIN
    IF p_user_id IS NULL THEN
        RAISE EXCEPTION 'p_user_id is required' USING ERRCODE = '22004';
    END IF;
    IF jsonb_typeof(p_mutations) IS DISTINCT FROM 'array' THEN
        RAISE EXCEPTION 'p_mutations must be a JSON array' USING ERRCODE = '22023';
    END IF;
    IF jsonb_array_length(p_mutations) > 200 THEN
        RAISE EXCEPTION 'batch exceeds 200 mutations' USING ERRCODE = '54000';
    END IF;

    INSERT INTO public.users (id) VALUES (p_user_id) ON CONFLICT (id) DO NOTHING;

    -- Row lock serializes this user's pushes until COMMIT: versions are handed out in commit order.
    SELECT u.sync_version INTO STRICT v_version FROM public.users u WHERE u.id = p_user_id FOR UPDATE;

    FOR v_m IN
        SELECT (x.e->>'mutation_id')::uuid      AS mutation_id,
               x.e->>'entity_type'              AS entity_type,
               (x.e->>'entity_id')::uuid        AS entity_id,
               (x.e->>'hlc_ts')::varchar(48)    AS hlc_ts,
               coalesce(x.e->'payload', '{}')   AS payload
          FROM jsonb_array_elements(p_mutations) WITH ORDINALITY AS x(e, ord)
         ORDER BY x.ord
    LOOP
        out_mutation_id := v_m.mutation_id;
        out_error := NULL;
        BEGIN
            IF v_m.hlc_ts IS NULL OR v_m.hlc_ts !~ '^[0-9]{13}-[0-9a-f]{4}-[0-9a-z]{8}$' THEN
                RAISE EXCEPTION 'invalid hlc_ts' USING ERRCODE = '22023';
            END IF;

            INSERT INTO public.sync_mutations_dedup (mutation_id, user_id)
            VALUES (v_m.mutation_id, p_user_id)
            ON CONFLICT (mutation_id) DO NOTHING;

            IF NOT FOUND THEN
                out_status := 'duplicate';
            ELSE
                v_version := v_version + 1;  -- gaps (stale/rejected) are harmless: the cursor needs order, not density
                out_status := CASE v_m.entity_type
                    WHEN 'document'        THEN public.fn_sync_upsert_document(p_user_id, v_m.entity_id, v_m.hlc_ts, v_version, v_m.payload)
                    WHEN 'document_page'   THEN public.fn_sync_upsert_page(p_user_id, v_m.entity_id, v_m.hlc_ts, v_version, v_m.payload)
                    WHEN 'knowledge_item'  THEN public.fn_sync_upsert_knowledge_item(p_user_id, v_m.entity_id, v_m.hlc_ts, v_version, v_m.payload)
                    WHEN 'review_schedule' THEN public.fn_sync_upsert_review_schedule(p_user_id, v_m.entity_id, v_m.hlc_ts, v_version, v_m.payload)
                END;
                IF out_status IS NULL THEN
                    RAISE EXCEPTION 'unknown entity_type %', v_m.entity_type USING ERRCODE = '22023';
                END IF;
            END IF;
        EXCEPTION WHEN data_exception OR integrity_constraint_violation OR insufficient_privilege THEN
            out_status := 'rejected';
            out_error := SQLSTATE || ': ' || left(SQLERRM, 200);
        END;
        RETURN NEXT;
    END LOOP;

    UPDATE public.users SET sync_version = v_version WHERE id = p_user_id;
END $$;

-- ================================================================ fn_search_pages
-- Hybrid OCR search: FTS over the unaccented tsvector UNION trigram fallback for OCR typos ("Fatvra" -> "Fatura").
-- `ocr_raw_text %> p_query` == word_similarity(p_query, ocr_raw_text) >= threshold, with the indexed column on
-- the left so ix_pages_trgm (gin_trgm_ops) serves it. Whole-string `%` never fires for a short query vs a page.
-- The threshold is a function-level SET: applied on entry, restored on exit (no leak into the caller's
-- transaction, unlike SET LOCAL).
-- Keyset: rows strictly after (p_after_score, p_after_id) in (score DESC, id DESC) order; pass NULLs for page 1.
-- Snippet: OCR text is HTML-escaped BEFORE highlighting, so the only markup in it is <mark>..</mark>.
CREATE OR REPLACE FUNCTION public.fn_search_pages(
    p_user_id     uuid,
    p_query       text,
    p_limit       int,
    p_after_score double precision,
    p_after_id    uuid)
    RETURNS TABLE (page_id uuid, document_id uuid, page_index smallint, doc_title text,
                   score double precision, snippet text)
    LANGUAGE plpgsql STABLE
    SET pg_trgm.word_similarity_threshold = 0.28
AS $$
DECLARE
    v_tsq   tsquery := websearch_to_tsquery('simple', public.f_unaccent(p_query));
    -- Highlight both spellings: unaccented query terms and the user's original (accented) terms.
    v_hlq   tsquery := websearch_to_tsquery('simple', public.f_unaccent(p_query)) || websearch_to_tsquery('simple', p_query);
    v_limit int     := least(greatest(coalesce(p_limit, 30), 1), 30);
BEGIN
    IF p_user_id IS NULL OR coalesce(btrim(p_query), '') = '' THEN
        RETURN;
    END IF;

    RETURN QUERY
    WITH cand AS (
        SELECT p.id FROM public.document_pages p
         WHERE p.user_id = p_user_id AND p.deleted_at IS NULL AND p.ocr_search_vec @@ v_tsq
        UNION
        SELECT p.id FROM public.document_pages p
         WHERE p.user_id = p_user_id AND p.deleted_at IS NULL AND p.ocr_raw_text %> p_query
    ), scored AS (
        SELECT p.id, p.document_id, p.page_index, p.doc_title, p.ocr_raw_text,
               ts_rank(p.ocr_search_vec, v_tsq)::double precision * 2.0
                 + word_similarity(p_query, p.ocr_raw_text)::double precision AS score
          FROM cand c
          JOIN public.document_pages p ON p.id = c.id
    ), page AS (
        SELECT s.* FROM scored s
         WHERE p_after_id IS NULL OR (s.score, s.id) < (p_after_score, p_after_id)
         ORDER BY s.score DESC, s.id DESC
         LIMIT v_limit
    )
    SELECT pg.id, pg.document_id, pg.page_index, pg.doc_title, pg.score,
           ts_headline('simple',
                       replace(replace(replace(pg.ocr_raw_text, '&', '&amp;'), '<', '&lt;'), '>', '&gt;'),
                       v_hlq,
                       'StartSel=<mark>, StopSel=</mark>, MaxFragments=2, MaxWords=20, MinWords=8, FragmentDelimiter=" … "')
      FROM page pg
     ORDER BY pg.score DESC, pg.id DESC;
END $$;
