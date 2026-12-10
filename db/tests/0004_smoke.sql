-- 0004_smoke.sql — free-tier quotas in sync, RevenueCat idempotency/guards, ad credits, Pro storage quota.
-- Leaves no data behind.
-- Run: docker exec -i vaultrecall-pg psql -U vaultrecall -d vaultrecall -v ON_ERROR_STOP=1 < db/tests/0004_smoke.sql
BEGIN;

CREATE FUNCTION pg_temp.card(p_mid int, p_id uuid, p_hlc_ms bigint, p_type text, p_deleted boolean DEFAULT false)
    RETURNS jsonb LANGUAGE sql
AS $$
    SELECT jsonb_build_object(
        'mutation_id', ('01936f3a-0000-7000-8000-' || lpad(p_mid::text, 12, '0'))::uuid,
        'entity_type', 'knowledge_item', 'entity_id', p_id,
        'hlc_ts', p_hlc_ms::text || '-0000-dev00004',
        'payload', jsonb_build_object('item_type', p_type, 'prompt_text', 'q',
                                      'deleted_at', CASE WHEN p_deleted THEN now() END))
$$;

CREATE FUNCTION pg_temp.kid(n int) RETURNS uuid LANGUAGE sql
AS $$ SELECT ('01936f3a-0000-7000-8000-4' || lpad(n::text, 11, '0'))::uuid $$;

DO $$
DECLARE
    u_free uuid := '01936f3a-0000-7000-8000-0000000004a1';
    u_pro  uuid := '01936f3a-0000-7000-8000-0000000004a2';
    p1     uuid := '01936f3a-0000-7000-8000-0000000004f1';
    d1     uuid := '01936f3a-0000-7000-8000-0000000004d1';
    r      record;
    s      text;
    n      int;
    b      boolean;
    e      record;
BEGIN
    -- ---------------------------------------------------------------- free: 50 cards, 51st rejected
    SELECT count(*) FILTER (WHERE out_status = 'applied') INTO n
      FROM public.fn_apply_sync_batch(u_free,
           (SELECT jsonb_agg(pg_temp.card(i, pg_temp.kid(i), 1765000000000 + i, 'text_card'))
              FROM generate_series(1, 50) i));
    IF n <> 50 THEN RAISE EXCEPTION 'expected 50 cards applied, got %', n; END IF;

    SELECT * INTO r FROM public.fn_apply_sync_batch(u_free, jsonb_build_array(
        pg_temp.card(200, pg_temp.kid(200), 1765000002000, 'text_card')));
    IF r.out_status <> 'rejected' OR r.out_error <> 'quota.cards_exceeded' THEN
        RAISE EXCEPTION '51st card must be rejected, got % %', r.out_status, r.out_error;
    END IF;
    -- dedup row rolled back with the subtransaction: the same mutation can be retried later
    IF EXISTS (SELECT 1 FROM public.sync_mutations_dedup WHERE mutation_id = (pg_temp.card(200, pg_temp.kid(200), 0, 'x')->>'mutation_id')::uuid) THEN
        RAISE EXCEPTION 'rejected mutation left a dedup row';
    END IF;

    -- edit of an existing card at the cap: allowed
    SELECT out_status INTO s FROM public.fn_apply_sync_batch(u_free, jsonb_build_array(
        pg_temp.card(201, pg_temp.kid(2), 1765000003000, 'text_card')));
    IF s <> 'applied' THEN RAISE EXCEPTION 'edit at cap must apply, got %', s; END IF;

    -- soft delete at the cap: allowed; then one new card fits again
    SELECT out_status INTO s FROM public.fn_apply_sync_batch(u_free, jsonb_build_array(
        pg_temp.card(202, pg_temp.kid(4), 1765000004000, 'text_card', true)));
    IF s <> 'applied' THEN RAISE EXCEPTION 'delete at cap must apply, got %', s; END IF;

    SELECT out_status INTO s FROM public.fn_apply_sync_batch(u_free, jsonb_build_array(
        pg_temp.card(203, pg_temp.kid(203), 1765000005000, 'text_card')));
    IF s <> 'applied' THEN RAISE EXCEPTION 'card after delete must apply, got %', s; END IF;

    -- revive of the deleted card at the cap: rejected (it would add an active card)
    SELECT out_error INTO s FROM public.fn_apply_sync_batch(u_free, jsonb_build_array(
        pg_temp.card(204, pg_temp.kid(4), 1765000006000, 'text_card')));
    IF s IS DISTINCT FROM 'quota.cards_exceeded' THEN RAISE EXCEPTION 'revive at cap must be rejected, got %', s; END IF;

    -- ---------------------------------------------------------------- free: 5 alerts, 6th rejected; action_note unlimited
    SELECT string_agg(coalesce(out_error, out_status), ',' ORDER BY out_mutation_id) INTO s
      FROM public.fn_apply_sync_batch(u_free,
           (SELECT jsonb_agg(pg_temp.card(300 + i, pg_temp.kid(300 + i), 1765000007000 + i, 'deadline_alert'))
              FROM generate_series(1, 6) i));
    IF s <> 'applied,applied,applied,applied,applied,quota.alerts_exceeded' THEN RAISE EXCEPTION 'alerts: %', s; END IF;

    -- card -> alert type change at both caps: rejected
    SELECT out_error INTO s FROM public.fn_apply_sync_batch(u_free, jsonb_build_array(
        pg_temp.card(310, pg_temp.kid(6), 1765000008000, 'deadline_alert')));
    IF s IS DISTINCT FROM 'quota.alerts_exceeded' THEN RAISE EXCEPTION 'type change into full bucket: %', s; END IF;

    SELECT out_status INTO s FROM public.fn_apply_sync_batch(u_free, jsonb_build_array(
        pg_temp.card(311, pg_temp.kid(311), 1765000009000, 'action_note')));
    IF s <> 'applied' THEN RAISE EXCEPTION 'action_note is uncapped, got %', s; END IF;

    SELECT * INTO e FROM public.fn_billing_entitlements(u_free, false);
    IF e.is_pro OR e.active_cards <> 50 OR e.max_cards <> 50 OR e.active_deadline_alerts <> 5 OR e.storage_quota_bytes <> 0 THEN
        RAISE EXCEPTION 'free snapshot wrong: %', e;
    END IF;

    -- ---------------------------------------------------------------- RevenueCat: unknown user provisioned, idempotent
    s := public.fn_billing_apply_revenuecat('evt-1', u_pro, 'INITIAL_PURCHASE', 'grant', now() + interval '30 days');
    IF s <> 'applied' OR NOT public.fn_billing_is_pro(u_pro) THEN RAISE EXCEPTION 'grant failed: %', s; END IF;
    s := public.fn_billing_apply_revenuecat('evt-1', u_pro, 'INITIAL_PURCHASE', 'grant', now() + interval '30 days');
    IF s <> 'duplicate' THEN RAISE EXCEPTION 'replay must be duplicate, got %', s; END IF;

    -- renewal moves the period forward; a late EXPIRATION of the old period is ignored
    s := public.fn_billing_apply_revenuecat('evt-2', u_pro, 'RENEWAL', 'grant', now() + interval '60 days');
    s := public.fn_billing_apply_revenuecat('evt-3', u_pro, 'EXPIRATION', 'expire', now() + interval '30 days');
    IF s <> 'ignored' OR NOT public.fn_billing_is_pro(u_pro) THEN RAISE EXCEPTION 'stale expiration downgraded: %', s; END IF;
    -- an out-of-order older RENEWAL never shortens the period
    s := public.fn_billing_apply_revenuecat('evt-4', u_pro, 'RENEWAL', 'grant', now() + interval '30 days');
    IF s <> 'ignored' THEN RAISE EXCEPTION 'older renewal must be ignored, got %', s; END IF;

    -- Pro: unlimited cards
    SELECT count(*) FILTER (WHERE out_status = 'applied') INTO n
      FROM public.fn_apply_sync_batch(u_pro,
           (SELECT jsonb_agg(pg_temp.card(400 + i, pg_temp.kid(400 + i), 1765000010000 + i, 'text_card'))
              FROM generate_series(1, 60) i));
    IF n <> 60 THEN RAISE EXCEPTION 'pro must have unlimited cards, got %', n; END IF;

    -- ---------------------------------------------------------------- Pro storage quota + refund on page delete
    PERFORM public.fn_apply_sync_batch(u_pro, jsonb_build_array(
        jsonb_build_object('mutation_id', '01936f3a-0000-7000-8000-000000000501', 'entity_type', 'document',
                           'entity_id', d1, 'hlc_ts', '1765000020000-0000-dev00004', 'payload', '{}'::jsonb),
        jsonb_build_object('mutation_id', '01936f3a-0000-7000-8000-000000000502', 'entity_type', 'document_page',
                           'entity_id', p1, 'hlc_ts', '1765000020000-0001-dev00004',
                           'payload', jsonb_build_object('document_id', d1, 'page_index', 0))));

    b := public.fn_storage_reserve(u_pro, 'users/' || u_pro || '/pages/' || p1 || '.webp', p1, 300000, false);
    IF NOT b THEN RAISE EXCEPTION 'reservation within quota failed'; END IF;
    b := public.fn_storage_reserve(u_pro, 'users/' || u_pro || '/pages/' || p1 || '.webp', p1, 200000, false);
    IF NOT b OR (SELECT storage_used_bytes FROM public.users WHERE id = u_pro) <> 200000 THEN
        RAISE EXCEPTION 're-sign must charge only the difference';
    END IF;
    b := public.fn_storage_reserve(u_pro, 'users/' || u_pro || '/pages/big.webp', NULL, 10737418240, false);
    IF b THEN RAISE EXCEPTION 'over-quota reservation must fail'; END IF;
    b := public.fn_storage_reserve(u_free, 'users/' || u_free || '/pages/x.webp', NULL, 1, false);
    IF b THEN RAISE EXCEPTION 'free tier has no cloud storage'; END IF;

    PERFORM public.fn_apply_sync_batch(u_pro, jsonb_build_array(
        jsonb_build_object('mutation_id', '01936f3a-0000-7000-8000-000000000503', 'entity_type', 'document_page',
                           'entity_id', p1, 'hlc_ts', '1765000021000-0000-dev00004',
                           'payload', jsonb_build_object('document_id', d1, 'page_index', 0, 'deleted_at', now()))));
    IF (SELECT storage_used_bytes FROM public.users WHERE id = u_pro) <> 0
       OR EXISTS (SELECT 1 FROM public.storage_objects WHERE page_id = p1) THEN
        RAISE EXCEPTION 'page delete must release its storage';
    END IF;

    -- refund: immediate revoke even though the period has not ended
    s := public.fn_billing_apply_revenuecat('evt-5', u_pro, 'CANCELLATION', 'revoke', NULL);
    IF s <> 'applied' OR public.fn_billing_is_pro(u_pro) THEN RAISE EXCEPTION 'refund must revoke, got %', s; END IF;
    -- downgrade never blocks edits/deletes of existing cards (61 active > 50)
    SELECT out_status INTO s FROM public.fn_apply_sync_batch(u_pro, jsonb_build_array(
        pg_temp.card(600, pg_temp.kid(401), 1765000030000, 'text_card', true)));
    IF s <> 'applied' THEN RAISE EXCEPTION 'delete after downgrade must apply, got %', s; END IF;

    -- ---------------------------------------------------------------- ad credits: idempotent grant, atomic consume
    IF public.fn_billing_grant_ad_reward('tx-1', u_free, 'bridge_batch', 'unit', 20) <> 'granted'
       OR public.fn_billing_grant_ad_reward('tx-1', u_free, 'bridge_batch', 'unit', 20) <> 'duplicate' THEN
        RAISE EXCEPTION 'ad reward idempotency broken';
    END IF;
    IF NOT public.fn_billing_consume_credit(u_free, 'bridge_batch') OR public.fn_billing_consume_credit(u_free, 'bridge_batch') THEN
        RAISE EXCEPTION 'credit must be consumable exactly once';
    END IF;
    IF (SELECT balance FROM public.user_action_credits WHERE user_id = u_free) <> 0 THEN
        RAISE EXCEPTION 'balance went negative';
    END IF;

    PERFORM public.fn_billing_grant_ad_reward('tx-cap-' || i, u_free, 'bridge_batch', NULL, 3) FROM generate_series(1, 5) i;
    IF (SELECT balance FROM public.user_action_credits WHERE user_id = u_free) <> 3 THEN
        RAISE EXCEPTION 'credit balance cap broken';
    END IF;

    RAISE NOTICE 'billing smoke: OK';
END $$;

ROLLBACK;
