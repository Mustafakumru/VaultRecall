-- 0005_auth.sql — external identities (Google/Apple) -> UUIDv7 users, single-use rotating refresh tokens.
-- Only SHA-256 hex digests of refresh tokens are stored. Identities are NEVER linked by e-mail (relay addresses,
-- unverified mails): one (provider, provider_subject) == one user, forever.

-- ================================================================ tables
CREATE TABLE public.user_identities (
    id               uuid         PRIMARY KEY,
    user_id          uuid         NOT NULL REFERENCES public.users (id) ON DELETE CASCADE,
    provider         varchar(20)  NOT NULL CHECK (provider IN ('google', 'apple')),
    provider_subject varchar(256) NOT NULL CHECK (char_length(provider_subject) > 0),
    email            varchar(320) NULL,
    created_at       timestamptz  NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX ux_user_identities_provider_subject ON public.user_identities (provider, provider_subject);
CREATE INDEX ix_user_identities_user ON public.user_identities (user_id);

CREATE TABLE public.refresh_tokens (
    id               uuid        PRIMARY KEY,
    user_id          uuid        NOT NULL REFERENCES public.users (id) ON DELETE CASCADE,
    token_hash       char(64)    NOT NULL UNIQUE CHECK (token_hash ~ '^[0-9a-f]{64}$'),
    expires_at       timestamptz NOT NULL,
    revoked_at       timestamptz NULL,
    replaced_by_hash char(64)    NULL,
    created_at       timestamptz NOT NULL DEFAULT now()
);
-- Reuse response ("revoke every active token of the user") and the per-user active cap.
CREATE INDEX ix_refresh_tokens_user_active ON public.refresh_tokens (user_id, created_at) WHERE revoked_at IS NULL;
-- purge_refresh_tokens job.
CREATE INDEX ix_refresh_tokens_expires ON public.refresh_tokens (expires_at);

-- ================================================================ identity -> user (race-safe)
-- Returns the user for (provider, subject); first sight provisions users + user_identities with the caller's UUIDv7s.
-- Two concurrent first logins: the loser's identity INSERT waits, hits the unique index, deletes its orphan user and
-- re-reads the winner's row (READ COMMITTED: new statement snapshot).
CREATE OR REPLACE FUNCTION public.fn_auth_upsert_identity(
    p_provider text, p_subject text, p_email text, p_new_user_id uuid, p_new_identity_id uuid,
    OUT out_user_id uuid, OUT out_is_new boolean)
    LANGUAGE plpgsql
AS $$
BEGIN
    SELECT i.user_id INTO out_user_id
      FROM public.user_identities i
     WHERE i.provider = p_provider AND i.provider_subject = p_subject;
    IF FOUND THEN
        out_is_new := false;
        IF p_email IS NOT NULL THEN
            UPDATE public.user_identities SET email = p_email
             WHERE provider = p_provider AND provider_subject = p_subject AND email IS DISTINCT FROM p_email;
        END IF;
        RETURN;
    END IF;

    -- users.email is unique (lower(email)): if another account already owns it, keep this one NULL (no linking).
    INSERT INTO public.users (id, email) VALUES (p_new_user_id, p_email) ON CONFLICT DO NOTHING;
    IF NOT FOUND THEN
        INSERT INTO public.users (id, email) VALUES (p_new_user_id, NULL);
    END IF;

    INSERT INTO public.user_identities (id, user_id, provider, provider_subject, email)
    VALUES (p_new_identity_id, p_new_user_id, p_provider, p_subject, p_email)
    ON CONFLICT (provider, provider_subject) DO NOTHING
    RETURNING user_id INTO out_user_id;

    IF out_user_id IS NULL THEN
        DELETE FROM public.users WHERE id = p_new_user_id;
        SELECT i.user_id INTO STRICT out_user_id
          FROM public.user_identities i
         WHERE i.provider = p_provider AND i.provider_subject = p_subject;
        out_is_new := false;
    ELSE
        out_is_new := true;
    END IF;
END;
$$;

-- ================================================================ refresh token issue (login)
-- Keeps at most 20 active tokens per user: the oldest are DELETED (not revoked), so an evicted device gets a plain
-- "unknown token" instead of tripping reuse detection for the whole account.
CREATE OR REPLACE FUNCTION public.fn_auth_issue_refresh(
    p_user_id uuid, p_token_id uuid, p_token_hash char(64), p_lifetime interval)
    RETURNS timestamptz
    LANGUAGE plpgsql
AS $$
DECLARE
    v_expires timestamptz := now() + p_lifetime;
BEGIN
    INSERT INTO public.refresh_tokens (id, user_id, token_hash, expires_at)
    VALUES (p_token_id, p_user_id, p_token_hash, v_expires);

    DELETE FROM public.refresh_tokens
     WHERE id IN (SELECT t.id FROM public.refresh_tokens t
                   WHERE t.user_id = p_user_id AND t.revoked_at IS NULL
                   ORDER BY t.created_at DESC, t.id DESC
                  OFFSET 20);
    RETURN v_expires;
END;
$$;

-- Login in ONE round trip / transaction: identity upsert + first refresh token.
CREATE OR REPLACE FUNCTION public.fn_auth_login(
    p_provider text, p_subject text, p_email text, p_new_user_id uuid, p_new_identity_id uuid,
    p_token_id uuid, p_token_hash char(64), p_lifetime interval)
    RETURNS TABLE (out_user_id uuid, out_is_new boolean, out_expires_at timestamptz)
    LANGUAGE plpgsql
AS $$
DECLARE
    v_user uuid;
    v_new  boolean;
BEGIN
    SELECT u.out_user_id, u.out_is_new INTO v_user, v_new
      FROM public.fn_auth_upsert_identity(p_provider, p_subject, p_email, p_new_user_id, p_new_identity_id) u;
    RETURN QUERY SELECT v_user, v_new, public.fn_auth_issue_refresh(v_user, p_token_id, p_token_hash, p_lifetime);
END;
$$;

-- ================================================================ refresh rotation + reuse detection
-- The row lock serializes concurrent presentations of the same token: exactly one rotates, the other then sees
-- replaced_by_hash and is treated as reuse. Statuses: rotated | reuse_detected | expired | not_found.
-- reuse_detected revokes every active token of the user and COMMITS (status return, not an exception).
CREATE OR REPLACE FUNCTION public.fn_auth_rotate_refresh(
    p_old_hash char(64), p_new_id uuid, p_new_hash char(64), p_lifetime interval)
    RETURNS TABLE (out_status text, out_user_id uuid, out_expires_at timestamptz)
    LANGUAGE plpgsql
AS $$
DECLARE
    r public.refresh_tokens%ROWTYPE;
    v_expires timestamptz;
BEGIN
    SELECT * INTO r FROM public.refresh_tokens WHERE token_hash = p_old_hash FOR UPDATE;
    IF NOT FOUND THEN
        RETURN QUERY SELECT 'not_found'::text, NULL::uuid, NULL::timestamptz;
        RETURN;
    END IF;

    IF r.revoked_at IS NOT NULL OR r.replaced_by_hash IS NOT NULL THEN
        UPDATE public.refresh_tokens SET revoked_at = now()
         WHERE user_id = r.user_id AND revoked_at IS NULL;
        RETURN QUERY SELECT 'reuse_detected'::text, r.user_id, NULL::timestamptz;
        RETURN;
    END IF;

    IF r.expires_at <= now() THEN
        RETURN QUERY SELECT 'expired'::text, r.user_id, NULL::timestamptz;
        RETURN;
    END IF;

    v_expires := now() + p_lifetime;
    UPDATE public.refresh_tokens SET revoked_at = now(), replaced_by_hash = p_new_hash WHERE id = r.id;
    INSERT INTO public.refresh_tokens (id, user_id, token_hash, expires_at)
    VALUES (p_new_id, r.user_id, p_new_hash, v_expires);
    RETURN QUERY SELECT 'rotated'::text, r.user_id, v_expires;
END;
$$;
