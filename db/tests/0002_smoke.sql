-- 0002_smoke.sql — self-checking smoke test for fn_apply_sync_batch / fn_search_pages. Leaves no data behind.
-- Run: docker exec -i vaultrecall-pg psql -U vaultrecall -d vaultrecall -v ON_ERROR_STOP=1 < db/tests/0002_smoke.sql
BEGIN;

CREATE TEMP TABLE t_ids AS SELECT
    '01936f3a-0000-7000-8000-0000000000a1'::uuid AS u1,
    '01936f3a-0000-7000-8000-0000000000a2'::uuid AS u2,
    '01936f3a-0000-7000-8000-0000000000d1'::uuid AS d1,
    '01936f3a-0000-7000-8000-0000000000f1'::uuid AS p1,
    '01936f3a-0000-7000-8000-0000000000f2'::uuid AS p2,
    '01936f3a-0000-7000-8000-0000000000c1'::uuid AS k1;

CREATE FUNCTION pg_temp.mut(p_mid int, p_type text, p_id uuid, p_hlc text, p jsonb) RETURNS jsonb
    LANGUAGE sql AS $$
    SELECT jsonb_build_object('mutation_id', ('01936f3a-0000-7000-8000-' || lpad(p_mid::text, 12, '0'))::uuid,
                              'entity_type', p_type, 'entity_id', p_id, 'hlc_ts', p_hlc, 'payload', p) $$;

DO $$
DECLARE
    i  t_ids;
    r  record;
    n  int;
    v1 bigint;
    v2 bigint;
    s  text;
    seen uuid[] := '{}';
    cur_score double precision;
    cur_id uuid;
BEGIN
    SELECT * INTO i FROM t_ids;

    -- 1) Page pushed BEFORE its document in one batch (deferred FK) + auto user provisioning.
    SELECT count(*) FILTER (WHERE out_status = 'applied') INTO n FROM public.fn_apply_sync_batch(i.u1, jsonb_build_array(
        pg_temp.mut(1, 'document_page', i.p1, '1765000000000-0000-dev00001',
            jsonb_build_object('document_id', i.d1, 'page_index', 0, 'ocr_raw_text', 'Fatura Tarihi 01.02.2025 Son Ödeme 15.02.2025 Toplam 1.250,50 TL')),
        pg_temp.mut(2, 'document', i.d1, '1765000000000-0001-dev00001',
            jsonb_build_object('title', 'Elektrik Faturası', 'doc_category', 'receipt'))));
    ASSERT n = 2, format('batch 1: expected 2 applied, got %s', n);
    ASSERT EXISTS (SELECT 1 FROM public.users WHERE id = i.u1 AND email IS NULL), 'user auto-provisioned';
    ASSERT (SELECT doc_title FROM public.document_pages WHERE id = i.p1) = 'Elektrik Faturası', 'doc_title propagated';

    -- 2) Idempotent retry -> duplicate, nothing re-applied.
    SELECT server_version INTO v1 FROM public.documents WHERE id = i.d1;
    SELECT out_status INTO s FROM public.fn_apply_sync_batch(i.u1, jsonb_build_array(
        pg_temp.mut(2, 'document', i.d1, '1765000000000-0001-dev00001', '{"title":"x"}')));
    ASSERT s = 'duplicate', 'retry must be duplicate, got ' || s;

    -- 3) Older HLC loses (stale); newer HLC wins and gets a higher server_version.
    SELECT out_status INTO s FROM public.fn_apply_sync_batch(i.u1, jsonb_build_array(
        pg_temp.mut(3, 'document', i.d1, '1764000000000-0000-dev00002', '{"title":"old offline edit"}')));
    ASSERT s = 'stale', 'older hlc must be stale, got ' || s;
    SELECT out_status INTO s FROM public.fn_apply_sync_batch(i.u1, jsonb_build_array(
        pg_temp.mut(4, 'document', i.d1, '1766000000000-0000-dev00002', '{"title":"Elektrik Faturası Şubat","doc_category":"receipt"}')));
    ASSERT s = 'applied', 'newer hlc must apply, got ' || s;
    SELECT server_version INTO v2 FROM public.documents WHERE id = i.d1;
    ASSERT v2 > v1, 'server_version must grow';
    ASSERT (SELECT title FROM public.documents WHERE id = i.d1) = 'Elektrik Faturası Şubat', 'LWW title';

    -- 4) Cross-tenant: u2 cannot overwrite u1's document nor hang a page under it.
    SELECT string_agg(out_status, ',' ORDER BY out_mutation_id) INTO s FROM public.fn_apply_sync_batch(i.u2, jsonb_build_array(
        pg_temp.mut(5, 'document', i.d1, '1799000000000-0000-evil0001', '{"title":"pwned"}'),
        pg_temp.mut(6, 'document_page', '01936f3a-0000-7000-8000-0000000000e1', '1799000000000-0001-evil0001',
            jsonb_build_object('document_id', i.d1, 'page_index', 9))));
    ASSERT s = 'rejected,rejected', 'cross-tenant must be rejected, got ' || s;
    ASSERT (SELECT title FROM public.documents WHERE id = i.d1) = 'Elektrik Faturası Şubat', 'victim untouched';

    -- 5) Bad payload is rejected without poisoning the batch, and its dedup row is rolled back (retryable).
    SELECT string_agg(out_status, ',' ORDER BY out_mutation_id) INTO s FROM public.fn_apply_sync_batch(i.u1, jsonb_build_array(
        pg_temp.mut(7, 'document', '01936f3a-0000-7000-8000-0000000000d9', '1766000000000-0001-dev00001', '{"doc_category":"bogus"}'),
        pg_temp.mut(8, 'knowledge_item', i.k1, '1766000000000-0002-dev00001',
            jsonb_build_object('page_id', i.p1, 'item_type', 'deadline_alert', 'meta_json', '{"expiry_date":"2027-02-01"}'::jsonb)),
        pg_temp.mut(9, 'review_schedule', i.k1, '1766000000000-0003-dev00001',
            jsonb_build_object('schedule_mode', 'fixed_date', 'next_due_at', '2027-01-17T09:00:00Z')),
        pg_temp.mut(10, 'document', '01936f3a-0000-7000-8000-0000000000d8', 'not-an-hlc', '{}')));
    ASSERT s = 'rejected,applied,applied,rejected', 'mixed batch, got ' || s;
    ASSERT NOT EXISTS (SELECT 1 FROM public.sync_mutations_dedup
                        WHERE mutation_id = '01936f3a-0000-7000-8000-000000000007'), 'rejected mutation not deduped';

    -- 6) Pull cursor: every row of u1 has a unique server_version and user counter covers them.
    SELECT count(*), count(DISTINCT v) INTO n, v1 FROM (
        SELECT server_version v FROM public.documents WHERE user_id = i.u1
        UNION ALL SELECT server_version FROM public.document_pages WHERE user_id = i.u1
        UNION ALL SELECT server_version FROM public.knowledge_items WHERE user_id = i.u1
        UNION ALL SELECT server_version FROM public.review_schedules WHERE user_id = i.u1) x;
    ASSERT n = v1 AND n = 4, format('unique versions: rows=%s distinct=%s', n, v1);
    ASSERT (SELECT sync_version FROM public.users WHERE id = i.u1) >= (SELECT max(server_version) FROM public.documents WHERE user_id = i.u1);

    -- 7) Search: exact FTS, OCR typo via trigram, accent-insensitive, tenant isolation, snippet highlight.
    ASSERT (SELECT count(*) FROM public.fn_search_pages(i.u1, 'fatura', 30, NULL, NULL)) = 1, 'FTS hit';
    ASSERT (SELECT count(*) FROM public.fn_search_pages(i.u1, 'Fatvra', 30, NULL, NULL)) = 1, 'trigram typo hit';
    ASSERT (SELECT count(*) FROM public.fn_search_pages(i.u1, 'odeme', 30, NULL, NULL)) = 1, 'unaccent hit';
    ASSERT (SELECT count(*) FROM public.fn_search_pages(i.u2, 'fatura', 30, NULL, NULL)) = 0, 'tenant isolation';
    ASSERT (SELECT snippet FROM public.fn_search_pages(i.u1, 'Ödeme', 30, NULL, NULL)) LIKE '%<mark>Ödeme</mark>%', 'snippet highlight';
    ASSERT current_setting('pg_trgm.word_similarity_threshold') <> '0.28'
        OR current_setting('pg_trgm.word_similarity_threshold') IS NULL, 'threshold must not leak out of the function';

    -- 8) Soft-deleted pages disappear from search.
    PERFORM public.fn_apply_sync_batch(i.u1, jsonb_build_array(
        pg_temp.mut(11, 'document_page', i.p2, '1766000000000-0004-dev00001',
            jsonb_build_object('document_id', i.d1, 'page_index', 1, 'ocr_raw_text', 'Garanti belgesi', 'deleted_at', '2026-01-01T00:00:00Z'))));
    ASSERT (SELECT count(*) FROM public.fn_search_pages(i.u1, 'garanti', 30, NULL, NULL)) = 0, 'deleted excluded';

    -- 9) Keyset pagination over identical scores: 5 pages, limit 2 -> 2+2+1, no overlap.
    FOR n IN 1..5 LOOP
        PERFORM public.fn_apply_sync_batch(i.u1, jsonb_build_array(
            pg_temp.mut(100 + n, 'document_page', ('01936f3a-0000-7000-8000-0000000001' || lpad(n::text, 2, '0'))::uuid,
                '1767000000000-' || lpad(to_hex(n), 4, '0') || '-dev00001',
                jsonb_build_object('document_id', i.d1, 'page_index', 10 + n, 'ocr_raw_text', 'Sözleşme Bitiş tarihi 2027'))));
    END LOOP;
    FOR n IN 1..4 LOOP
        cur_id := NULL;
        FOR r IN SELECT * FROM public.fn_search_pages(i.u1, 'sözleşme', 2, cur_score, (SELECT seen[array_upper(seen, 1)])) LOOP
            ASSERT NOT r.page_id = ANY (seen), 'page repeated across keyset pages';
            seen := seen || r.page_id;
            cur_score := r.score;
            cur_id := r.page_id;
        END LOOP;
        EXIT WHEN cur_id IS NULL;
    END LOOP;
    ASSERT cardinality(seen) = 5, format('keyset returned %s of 5', cardinality(seen));

    RAISE NOTICE 'sync/search smoke: OK';
END $$;

-- 10) `ocr_raw_text %> q` must be servable by the trigram GIN index.
DO $$
DECLARE
    v_plan text := '';
    r record;
BEGIN
    SET LOCAL enable_seqscan = off;
    FOR r IN EXECUTE $q$EXPLAIN SELECT id FROM public.document_pages WHERE ocr_raw_text %> 'Fatvra'$q$ LOOP
        v_plan := v_plan || r."QUERY PLAN" || E'\n';
    END LOOP;
    ASSERT v_plan LIKE '%ix_pages_trgm%', E'trigram GIN index not used:\n' || v_plan;
    RAISE NOTICE 'index check: OK (ix_pages_trgm)';
END $$;

ROLLBACK;
