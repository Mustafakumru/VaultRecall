-- 0003_smoke.sql — R2 key ownership constraint + job queue lease fencing. Leaves no data behind.
-- Run: docker exec -i vaultrecall-pg psql -U vaultrecall -d vaultrecall -v ON_ERROR_STOP=1 < db/tests/0003_smoke.sql
BEGIN;

DO $$
DECLARE
    u1 uuid := '01936f3a-0000-7000-8000-0000000003a1';
    u2 uuid := '01936f3a-0000-7000-8000-0000000003a2';
    d1 uuid := '01936f3a-0000-7000-8000-0000000003d1';
    p1 uuid := '01936f3a-0000-7000-8000-0000000003f1';
    p2 uuid := '01936f3a-0000-7000-8000-0000000003f2';
    s  text;
    n  int;
    j  bigint;
BEGIN
    -- R2 keys: own canonical key OK; other tenant's key, uppercase variant and traversal are rejected by the CHECK.
    SELECT string_agg(out_status, ',' ORDER BY out_mutation_id) INTO s FROM public.fn_apply_sync_batch(u1, jsonb_build_array(
        jsonb_build_object('mutation_id', '01936f3a-0000-7000-8000-000000000301', 'entity_type', 'document', 'entity_id', d1,
                           'hlc_ts', '1765000000000-0000-dev00003', 'payload', '{}'::jsonb),
        jsonb_build_object('mutation_id', '01936f3a-0000-7000-8000-000000000302', 'entity_type', 'document_page', 'entity_id', p1,
                           'hlc_ts', '1765000000000-0001-dev00003',
                           'payload', jsonb_build_object('document_id', d1, 'page_index', 0,
                                                         'r2_object_key', 'users/' || u1 || '/pages/' || p1 || '.webp')),
        jsonb_build_object('mutation_id', '01936f3a-0000-7000-8000-000000000303', 'entity_type', 'document_page', 'entity_id', p2,
                           'hlc_ts', '1765000000000-0002-dev00003',
                           'payload', jsonb_build_object('document_id', d1, 'page_index', 1,
                                                         'r2_object_key', 'users/' || u2 || '/pages/' || p2 || '.webp')),
        jsonb_build_object('mutation_id', '01936f3a-0000-7000-8000-000000000304', 'entity_type', 'document_page', 'entity_id', p2,
                           'hlc_ts', '1765000000000-0003-dev00003',
                           'payload', jsonb_build_object('document_id', d1, 'page_index', 1,
                                                         'r2_object_key', upper('users/' || u1 || '/pages/' || p2 || '.webp'))),
        jsonb_build_object('mutation_id', '01936f3a-0000-7000-8000-000000000305', 'entity_type', 'document_page', 'entity_id', p2,
                           'hlc_ts', '1765000000000-0004-dev00003',
                           'payload', jsonb_build_object('document_id', d1, 'page_index', 1,
                                                         'r2_object_key', 'users/' || u1 || '/pages/../../' || u2 || '/pages/x.webp'))));
    ASSERT s = 'applied,applied,rejected,rejected,rejected', 'r2 key ownership, got ' || s;
    ASSERT (SELECT r2_object_key FROM public.document_pages WHERE id = p1) = 'users/' || u1 || '/pages/' || p1 || '.webp';

    -- Job dedupe: one active job per dedupe_key; a finished (deleted) one frees the key.
    INSERT INTO public.background_jobs (job_type, dedupe_key) VALUES ('t_smoke', 't_smoke_key');
    INSERT INTO public.background_jobs (job_type, dedupe_key) VALUES ('t_smoke', 't_smoke_key')
        ON CONFLICT (dedupe_key) WHERE dedupe_key IS NOT NULL AND status IN ('pending', 'processing') DO NOTHING;
    GET DIAGNOSTICS n = ROW_COUNT;
    ASSERT n = 0, 'duplicate singleton must be a no-op';

    -- Lease fencing: worker A claims (attempts=1), lease expires, worker B re-claims (attempts=2);
    -- A's late completion (fenced on attempts=1) must not delete B's job.
    SELECT id INTO j FROM public.background_jobs WHERE dedupe_key = 't_smoke_key';
    UPDATE public.background_jobs SET status = 'processing', attempts = attempts + 1, locked_at = now() - interval '11 minutes' WHERE id = j;
    UPDATE public.background_jobs SET status = 'pending', locked_at = NULL
     WHERE status = 'processing' AND locked_at < now() - interval '10 minutes' AND id = j;            -- reaper
    UPDATE public.background_jobs SET status = 'processing', attempts = attempts + 1, locked_at = now() WHERE id = j; -- B
    DELETE FROM public.background_jobs WHERE id = j AND status = 'processing' AND attempts = 1;         -- A (stale)
    GET DIAGNOSTICS n = ROW_COUNT;
    ASSERT n = 0, 'stale worker must be fenced out';
    DELETE FROM public.background_jobs WHERE id = j AND status = 'processing' AND attempts = 2;         -- B
    GET DIAGNOSTICS n = ROW_COUNT;
    ASSERT n = 1, 'current lease holder completes';

    RAISE NOTICE 'storage/jobs smoke: OK';
END $$;

ROLLBACK;
