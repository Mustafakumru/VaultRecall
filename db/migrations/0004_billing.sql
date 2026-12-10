-- 0004_billing.sql — tier limits, free-tier quotas in sync, RevenueCat/AdMob idempotency, action credits,
-- Pro R2 storage accounting. Limits live ONLY here (fn_billing_tier_limits): the API reads them back.

-- ================================================================ tier limits (single source of truth)
-- NULL = unlimited. Free users keep binaries on device: storage quota 0.
CREATE OR REPLACE FUNCTION public.fn_billing_tier_limits(p_pro boolean)
    RETURNS TABLE (max_cards int, max_deadline_alerts int, storage_quota_bytes bigint)
    LANGUAGE sql IMMUTABLE PARALLEL SAFE
AS $$
    SELECT CASE WHEN p_pro THEN NULL ELSE 50 END,
           CASE WHEN p_pro THEN NULL ELSE 5 END,
           CASE WHEN p_pro THEN 10737418240 ELSE 0 END  -- 10 GiB
$$;

CREATE OR REPLACE FUNCTION public.fn_billing_is_pro(p_user_id uuid)
    RETURNS boolean LANGUAGE sql STABLE
AS $$
    SELECT EXISTS (SELECT 1 FROM public.users
                    WHERE id = p_user_id AND tier = 'pro' AND (tier_expires_at IS NULL OR tier_expires_at > now()))
$$;

-- Serves the free-tier quota counts (<= 50 + 5 rows per free user).
CREATE INDEX ix_ki_active_type ON public.knowledge_items (user_id, item_type) WHERE deleted_at IS NULL;

-- ================================================================ idempotency + ledgers
CREATE TABLE public.billing_webhook_events (
    provider    text        NOT NULL CHECK (provider IN ('revenuecat', 'paddle')),
    event_id    text        NOT NULL CHECK (length(event_id) BETWEEN 1 AND 128),
    user_id     uuid        NULL,
    event_type  text        NOT NULL,
    outcome     text        NOT NULL,
    received_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (provider, event_id)
);

CREATE TABLE public.ad_reward_grants (
    transaction_id text        PRIMARY KEY CHECK (length(transaction_id) BETWEEN 1 AND 128),
    user_id        uuid        NOT NULL REFERENCES public.users (id) ON DELETE CASCADE,
    credit_kind    text        NOT NULL,
    ad_unit        text        NULL,
    granted_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ix_ad_reward_grants_user ON public.ad_reward_grants (user_id);

CREATE TABLE public.user_action_credits (
    user_id    uuid        NOT NULL REFERENCES public.users (id) ON DELETE CASCADE,
    kind       text        NOT NULL CHECK (kind IN ('bridge_batch')),
    balance    int         NOT NULL DEFAULT 0 CHECK (balance >= 0),
    updated_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, kind)
);

-- Pro R2 bytes, reserved when an upload URL is signed (the signed Content-Length is the exact size).
CREATE TABLE public.storage_objects (
    object_key text        PRIMARY KEY,
    user_id    uuid        NOT NULL REFERENCES public.users (id) ON DELETE CASCADE,
    page_id    uuid        NULL,
    size_bytes bigint      NOT NULL CHECK (size_bytes > 0),
    updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ix_storage_objects_user ON public.storage_objects (user_id);
CREATE INDEX ix_storage_objects_page ON public.storage_objects (page_id) WHERE page_id IS NOT NULL;

-- ================================================================ entitlements snapshot (one round trip)
CREATE OR REPLACE FUNCTION public.fn_billing_entitlements(p_user_id uuid, p_force_pro boolean)
    RETURNS TABLE (is_pro boolean, tier_expires_at timestamptz, storage_used_bytes bigint, storage_quota_bytes bigint,
                   active_cards int, max_cards int, active_deadline_alerts int, max_deadline_alerts int,
                   bridge_batch_credits int)
    LANGUAGE sql STABLE
AS $$
    WITH t AS (SELECT p_force_pro OR public.fn_billing_is_pro(p_user_id) AS pro),
         c AS (SELECT count(*) FILTER (WHERE k.item_type IN ('occlusion_card', 'text_card'))::int AS cards,
                      count(*) FILTER (WHERE k.item_type = 'deadline_alert')::int              AS alerts
                 FROM public.knowledge_items k
                WHERE k.user_id = p_user_id AND k.deleted_at IS NULL)
    SELECT t.pro, u.tier_expires_at, coalesce(u.storage_used_bytes, 0), l.storage_quota_bytes,
           c.cards, l.max_cards, c.alerts, l.max_deadline_alerts,
           coalesce((SELECT a.balance FROM public.user_action_credits a
                      WHERE a.user_id = p_user_id AND a.kind = 'bridge_batch'), 0)
      FROM t CROSS JOIN c
      CROSS JOIN LATERAL public.fn_billing_tier_limits(t.pro) l
      LEFT JOIN public.users u ON u.id = p_user_id
$$;

-- ================================================================ free-tier item quota (sync)
-- Raises VRQ01/VRQ02; fn_apply_sync_batch turns them into a per-mutation 'rejected' (the dedup row rolls back
-- with the subtransaction, so the client can retry the same mutation after upgrading).
CREATE OR REPLACE FUNCTION public.fn_billing_assert_item_quota(p_user_id uuid, p_bucket text)
    RETURNS void LANGUAGE plpgsql STABLE
AS $$
DECLARE
    v_limit int;
    v_count int;
BEGIN
    IF public.fn_billing_is_pro(p_user_id) THEN
        RETURN;
    END IF;

    SELECT CASE p_bucket WHEN 'card' THEN l.max_cards ELSE l.max_deadline_alerts END
      INTO v_limit FROM public.fn_billing_tier_limits(false) l;

    SELECT count(*) INTO v_count FROM public.knowledge_items k
     WHERE k.user_id = p_user_id AND k.deleted_at IS NULL
       AND (CASE WHEN k.item_type IN ('occlusion_card', 'text_card') THEN 'card'
                 WHEN k.item_type = 'deadline_alert' THEN 'alert' END) = p_bucket;

    IF v_count >= v_limit THEN
        IF p_bucket = 'card' THEN
            RAISE EXCEPTION 'quota.cards_exceeded' USING ERRCODE = 'VRQ01';
        END IF;
        RAISE EXCEPTION 'quota.alerts_exceeded' USING ERRCODE = 'VRQ02';
    END IF;
END $$;

CREATE OR REPLACE FUNCTION public.fn_sync_upsert_knowledge_item(
    p_user_id uuid, p_id uuid, p_hlc varchar, p_version bigint, p jsonb)
    RETURNS text LANGUAGE plpgsql
AS $$
DECLARE
    v_page_id     uuid := (p->>'page_id')::uuid;
    v_document_id uuid := (p->>'document_id')::uuid;
    v_type        text := p->>'item_type';
    v_bucket      text := CASE WHEN v_type IN ('occlusion_card', 'text_card') THEN 'card'
                               WHEN v_type = 'deadline_alert' THEN 'alert' END;
    v_old         record;
BEGIN
    PERFORM public.fn_sync_assert_owner('public.knowledge_items', 'id', p_id, p_user_id);
    PERFORM public.fn_sync_assert_owner('public.document_pages', 'id', v_page_id, p_user_id);
    PERFORM public.fn_sync_assert_owner('public.documents', 'id', v_document_id, p_user_id);

    -- Quota applies only when this mutation ADDS an active item to a capped bucket: a new row, a revive of a
    -- soft-deleted row, or a type change into the bucket. Edits and deletes are never blocked. Stale writes
    -- (hlc not newer) change nothing and are not checked. The caller holds the users row lock: race-free.
    IF v_bucket IS NOT NULL AND p->>'deleted_at' IS NULL THEN
        SELECT k.item_type, k.deleted_at, k.hlc_ts INTO v_old FROM public.knowledge_items k WHERE k.id = p_id;
        IF NOT FOUND
           OR (p_hlc > v_old.hlc_ts
               AND (v_old.deleted_at IS NOT NULL
                    OR (CASE WHEN v_old.item_type IN ('occlusion_card', 'text_card') THEN 'card'
                             WHEN v_old.item_type = 'deadline_alert' THEN 'alert' END) IS DISTINCT FROM v_bucket))
        THEN
            PERFORM public.fn_billing_assert_item_quota(p_user_id, v_bucket);
        END IF;
    END IF;

    INSERT INTO public.knowledge_items AS t
           (id, user_id, page_id, document_id, item_type, prompt_text, answer_text,
            occlusion_masks_json, meta_json, hlc_ts, server_version, updated_at, deleted_at)
    VALUES (p_id, p_user_id, v_page_id, v_document_id,
            v_type,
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

-- Same as 0002 plus the VRQxx quota handler (error text is the stable code, e.g. 'quota.cards_exceeded').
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
        EXCEPTION
            WHEN SQLSTATE 'VRQ01' OR SQLSTATE 'VRQ02' THEN
                out_status := 'rejected';
                out_error := SQLERRM;
            WHEN data_exception OR integrity_constraint_violation OR insufficient_privilege THEN
                out_status := 'rejected';
                out_error := SQLSTATE || ': ' || left(SQLERRM, 200);
        END;
        RETURN NEXT;
    END LOOP;

    UPDATE public.users SET sync_version = v_version WHERE id = p_user_id;
END $$;

-- ================================================================ RevenueCat
-- p_action: grant | expire (guarded: ignored when a later period is already granted) | revoke (refund: immediate)
-- | none. Idempotent on (provider, event_id); provisions the user row so a purchase is never lost.
CREATE OR REPLACE FUNCTION public.fn_billing_apply_revenuecat(
    p_event_id text, p_user_id uuid, p_event_type text, p_action text, p_expires_at timestamptz)
    RETURNS text LANGUAGE plpgsql
AS $$
DECLARE
    v_tier    text;
    v_expires timestamptz;
    v_outcome text := 'ignored';
BEGIN
    IF p_action NOT IN ('grant', 'expire', 'revoke', 'none') THEN
        RAISE EXCEPTION 'invalid action %', p_action USING ERRCODE = '22023';
    END IF;

    INSERT INTO public.billing_webhook_events (provider, event_id, user_id, event_type, outcome)
    VALUES ('revenuecat', p_event_id, p_user_id, p_event_type, 'pending')
    ON CONFLICT (provider, event_id) DO NOTHING;
    IF NOT FOUND THEN
        RETURN 'duplicate';
    END IF;

    IF p_action <> 'none' AND p_user_id IS NOT NULL THEN
        INSERT INTO public.users (id) VALUES (p_user_id) ON CONFLICT (id) DO NOTHING;
        SELECT u.tier, u.tier_expires_at INTO STRICT v_tier, v_expires FROM public.users u WHERE u.id = p_user_id FOR UPDATE;

        IF p_action = 'grant' THEN
            -- Out-of-order delivery never shortens an already granted later period. NULL expiry = lifetime.
            IF v_tier = 'pro' AND (v_expires IS NULL OR (p_expires_at IS NOT NULL AND v_expires >= p_expires_at)) THEN
                v_outcome := 'ignored';
            ELSE
                UPDATE public.users SET tier = 'pro', tier_expires_at = p_expires_at WHERE id = p_user_id;
                v_outcome := 'applied';
            END IF;
        ELSIF p_action = 'expire' THEN
            IF v_tier = 'pro' AND p_expires_at IS NOT NULL AND v_expires IS NOT NULL AND v_expires > p_expires_at THEN
                v_outcome := 'ignored';  -- a renewal already moved the period forward
            ELSE
                UPDATE public.users SET tier = 'free', tier_expires_at = NULL WHERE id = p_user_id;
                v_outcome := 'applied';
            END IF;
        ELSE -- revoke
            UPDATE public.users SET tier = 'free', tier_expires_at = NULL WHERE id = p_user_id;
            v_outcome := 'applied';
        END IF;
    END IF;

    UPDATE public.billing_webhook_events SET outcome = v_outcome
     WHERE provider = 'revenuecat' AND event_id = p_event_id;
    RETURN v_outcome;
END $$;

-- ================================================================ AdMob rewards / action credits
CREATE OR REPLACE FUNCTION public.fn_billing_grant_ad_reward(
    p_transaction_id text, p_user_id uuid, p_kind text, p_ad_unit text, p_max_balance int)
    RETURNS text LANGUAGE plpgsql
AS $$
BEGIN
    INSERT INTO public.users (id) VALUES (p_user_id) ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.ad_reward_grants (transaction_id, user_id, credit_kind, ad_unit)
    VALUES (p_transaction_id, p_user_id, p_kind, p_ad_unit)
    ON CONFLICT (transaction_id) DO NOTHING;
    IF NOT FOUND THEN
        RETURN 'duplicate';
    END IF;

    -- Capped balance: ad farming cannot stockpile unlimited unlocks.
    INSERT INTO public.user_action_credits AS c (user_id, kind, balance)
    VALUES (p_user_id, p_kind, 1)
    ON CONFLICT (user_id, kind) DO UPDATE
       SET balance = least(c.balance + 1, p_max_balance), updated_at = now();
    RETURN 'granted';
END $$;

CREATE OR REPLACE FUNCTION public.fn_billing_consume_credit(p_user_id uuid, p_kind text)
    RETURNS boolean LANGUAGE sql
AS $$
    WITH c AS (
        UPDATE public.user_action_credits SET balance = balance - 1, updated_at = now()
         WHERE user_id = p_user_id AND kind = p_kind AND balance > 0
     RETURNING 1)
    SELECT EXISTS (SELECT 1 FROM c)
$$;

-- ================================================================ Pro storage quota
-- Reserves p_bytes for p_key (re-signing the same key only charges the difference). False = quota exceeded.
CREATE OR REPLACE FUNCTION public.fn_storage_reserve(
    p_user_id uuid, p_key text, p_page_id uuid, p_bytes bigint, p_force_pro boolean)
    RETURNS boolean LANGUAGE plpgsql
AS $$
DECLARE
    v_owner uuid;
    v_old   bigint;
    v_delta bigint;
    v_quota bigint;
BEGIN
    IF p_bytes IS NULL OR p_bytes <= 0 THEN
        RAISE EXCEPTION 'p_bytes must be positive' USING ERRCODE = '22023';
    END IF;

    INSERT INTO public.users (id) VALUES (p_user_id) ON CONFLICT (id) DO NOTHING;
    PERFORM 1 FROM public.users WHERE id = p_user_id FOR UPDATE;  -- serializes this user's reservations

    SELECT s.user_id, s.size_bytes INTO v_owner, v_old FROM public.storage_objects s WHERE s.object_key = p_key;
    IF v_owner IS NOT NULL AND v_owner <> p_user_id THEN
        RAISE EXCEPTION 'object key belongs to another user' USING ERRCODE = '42501';
    END IF;

    SELECT l.storage_quota_bytes INTO v_quota
      FROM public.fn_billing_tier_limits(p_force_pro OR public.fn_billing_is_pro(p_user_id)) l;
    v_delta := p_bytes - coalesce(v_old, 0);

    UPDATE public.users SET storage_used_bytes = greatest(0, storage_used_bytes + v_delta)
     WHERE id = p_user_id AND (v_delta <= 0 OR storage_used_bytes + v_delta <= v_quota);
    IF NOT FOUND THEN
        RETURN false;
    END IF;

    INSERT INTO public.storage_objects (object_key, user_id, page_id, size_bytes)
    VALUES (p_key, p_user_id, p_page_id, p_bytes)
    ON CONFLICT (object_key) DO UPDATE SET size_bytes = excluded.size_bytes, updated_at = now();
    RETURN true;
END $$;

-- First soft delete of a page releases its reserved bytes (floored at 0).
CREATE OR REPLACE FUNCTION public.trg_pages_release_storage()
    RETURNS trigger LANGUAGE plpgsql
AS $$
DECLARE
    v_bytes bigint;
BEGIN
    WITH d AS (
        DELETE FROM public.storage_objects s
         WHERE s.page_id = NEW.id AND s.user_id = NEW.user_id
     RETURNING s.size_bytes)
    SELECT coalesce(sum(d.size_bytes), 0) INTO v_bytes FROM d;

    IF v_bytes > 0 THEN
        UPDATE public.users SET storage_used_bytes = greatest(0, storage_used_bytes - v_bytes) WHERE id = NEW.user_id;
    END IF;
    RETURN NULL;
END $$;

CREATE TRIGGER trg_pages_release_storage_upd
    AFTER UPDATE OF deleted_at ON public.document_pages
    FOR EACH ROW WHEN (OLD.deleted_at IS NULL AND NEW.deleted_at IS NOT NULL)
    EXECUTE FUNCTION public.trg_pages_release_storage();

CREATE TRIGGER trg_pages_release_storage_ins
    AFTER INSERT ON public.document_pages
    FOR EACH ROW WHEN (NEW.deleted_at IS NOT NULL)
    EXECUTE FUNCTION public.trg_pages_release_storage();
