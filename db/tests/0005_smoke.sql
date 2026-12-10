-- 0005_smoke.sql — identity upsert, e-mail non-linking, refresh rotation, reuse detection, expiry, active cap.
-- Leaves no data behind.
-- Run: docker exec -i vaultrecall-pg psql -U vaultrecall -d vaultrecall -v ON_ERROR_STOP=1 < db/tests/0005_smoke.sql
BEGIN;

CREATE FUNCTION pg_temp.h(n int) RETURNS char(64) LANGUAGE sql
AS $$ SELECT encode(sha256(convert_to('smoke-token-' || n, 'UTF8')), 'hex')::char(64) $$;

CREATE FUNCTION pg_temp.uid(n int) RETURNS uuid LANGUAGE sql
AS $$ SELECT ('01936f3a-0000-7000-8000-5' || lpad(n::text, 11, '0'))::uuid $$;

DO $$
DECLARE
    r      record;
    u1     uuid;
    u2     uuid;
    n      int;
BEGIN
    -- ---------------------------------------------------------------- login provisions once, then maps to same user
    SELECT * INTO r FROM public.fn_auth_login('google', 'g-sub-0005', 'smoke0005@example.com',
                                              pg_temp.uid(1), pg_temp.uid(2), pg_temp.uid(3), pg_temp.h(1), '30 days');
    IF r.out_user_id <> pg_temp.uid(1) OR NOT r.out_is_new THEN RAISE EXCEPTION 'first login must provision, got %', r; END IF;
    u1 := r.out_user_id;

    SELECT * INTO r FROM public.fn_auth_login('google', 'g-sub-0005', 'smoke0005@example.com',
                                              pg_temp.uid(11), pg_temp.uid(12), pg_temp.uid(13), pg_temp.h(2), '30 days');
    IF r.out_user_id <> u1 OR r.out_is_new THEN RAISE EXCEPTION 'second login must map to same user, got %', r; END IF;
    IF EXISTS (SELECT 1 FROM public.users WHERE id = pg_temp.uid(11)) THEN RAISE EXCEPTION 'orphan user created'; END IF;

    -- ---------------------------------------------------------------- same e-mail, other provider: NOT linked
    SELECT * INTO r FROM public.fn_auth_login('apple', 'a-sub-0005', 'SMOKE0005@example.com',
                                              pg_temp.uid(21), pg_temp.uid(22), pg_temp.uid(23), pg_temp.h(3), '30 days');
    u2 := r.out_user_id;
    IF u2 = u1 OR NOT r.out_is_new THEN RAISE EXCEPTION 'apple identity must be a new user'; END IF;
    IF (SELECT email FROM public.users WHERE id = u2) IS NOT NULL THEN RAISE EXCEPTION 'duplicate e-mail must stay NULL'; END IF;
    IF (SELECT email FROM public.user_identities WHERE provider = 'apple' AND provider_subject = 'a-sub-0005')
       <> 'SMOKE0005@example.com' THEN RAISE EXCEPTION 'identity e-mail must be kept'; END IF;

    -- ---------------------------------------------------------------- rotation: h1 -> h4
    SELECT * INTO r FROM public.fn_auth_rotate_refresh(pg_temp.h(1), pg_temp.uid(31), pg_temp.h(4), '30 days');
    IF r.out_status <> 'rotated' OR r.out_user_id <> u1 THEN RAISE EXCEPTION 'rotate failed: %', r; END IF;
    IF (SELECT replaced_by_hash FROM public.refresh_tokens WHERE token_hash = pg_temp.h(1)) <> pg_temp.h(4)
       OR (SELECT revoked_at FROM public.refresh_tokens WHERE token_hash = pg_temp.h(1)) IS NULL THEN
        RAISE EXCEPTION 'old token must be revoked and chained';
    END IF;

    -- ---------------------------------------------------------------- reuse of h1: all active u1 tokens revoked
    SELECT * INTO r FROM public.fn_auth_rotate_refresh(pg_temp.h(1), pg_temp.uid(32), pg_temp.h(5), '30 days');
    IF r.out_status <> 'reuse_detected' THEN RAISE EXCEPTION 'reuse not detected: %', r; END IF;
    SELECT count(*) INTO n FROM public.refresh_tokens WHERE user_id = u1 AND revoked_at IS NULL;
    IF n <> 0 THEN RAISE EXCEPTION 'reuse must revoke all active tokens, % left', n; END IF;
    IF EXISTS (SELECT 1 FROM public.refresh_tokens WHERE token_hash = pg_temp.h(5)) THEN RAISE EXCEPTION 'no new token on reuse'; END IF;
    -- other users untouched
    IF NOT EXISTS (SELECT 1 FROM public.refresh_tokens WHERE user_id = u2 AND revoked_at IS NULL) THEN
        RAISE EXCEPTION 'reuse must not touch other users';
    END IF;

    -- revoked successor h4 is reuse as well
    SELECT * INTO r FROM public.fn_auth_rotate_refresh(pg_temp.h(4), pg_temp.uid(33), pg_temp.h(6), '30 days');
    IF r.out_status <> 'reuse_detected' THEN RAISE EXCEPTION 'revoked token must be reuse: %', r; END IF;

    -- ---------------------------------------------------------------- unknown / expired
    SELECT * INTO r FROM public.fn_auth_rotate_refresh(pg_temp.h(99), pg_temp.uid(34), pg_temp.h(7), '30 days');
    IF r.out_status <> 'not_found' THEN RAISE EXCEPTION 'unknown token: %', r; END IF;

    PERFORM public.fn_auth_issue_refresh(u2, pg_temp.uid(35), pg_temp.h(8), '-1 second');
    SELECT * INTO r FROM public.fn_auth_rotate_refresh(pg_temp.h(8), pg_temp.uid(36), pg_temp.h(9), '30 days');
    IF r.out_status <> 'expired' OR EXISTS (SELECT 1 FROM public.refresh_tokens WHERE token_hash = pg_temp.h(9)) THEN
        RAISE EXCEPTION 'expired token must be rejected: %', r;
    END IF;

    -- ---------------------------------------------------------------- active cap: 20 per user, oldest deleted
    PERFORM public.fn_auth_issue_refresh(u2, pg_temp.uid(100 + i), pg_temp.h(100 + i), '30 days')
       FROM generate_series(1, 25) i;
    SELECT count(*) INTO n FROM public.refresh_tokens WHERE user_id = u2 AND revoked_at IS NULL;
    IF n <> 20 THEN RAISE EXCEPTION 'active cap must be 20, got %', n; END IF;

    -- ---------------------------------------------------------------- cascade on account delete
    DELETE FROM public.users WHERE id IN (u1, u2);
    IF EXISTS (SELECT 1 FROM public.user_identities WHERE user_id IN (u1, u2))
       OR EXISTS (SELECT 1 FROM public.refresh_tokens WHERE user_id IN (u1, u2)) THEN
        RAISE EXCEPTION 'user delete must cascade';
    END IF;

    RAISE NOTICE 'auth smoke: OK';
END $$;

ROLLBACK;
