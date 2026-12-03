-- MOD-01 LOT 2 — ADM-06 / ADM-07 (QA 55432)
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL TIME ZONE 'UTC';

DO $$
BEGIN
  IF to_regprocedure('public.is_listing_moderator()') IS NULL THEN
    RAISE EXCEPTION 'BLOCKED: apply migration 20261206120000';
  END IF;
END $$;

CREATE TEMP TABLE mod02_actors AS
SELECT
  (SELECT u.id FROM auth.users u WHERE NOT EXISTS (
    SELECT 1 FROM public.admin_users a WHERE a.email = u.email
  ) ORDER BY u.id LIMIT 1) AS owner_id,
  (SELECT u.id FROM auth.users u
    JOIN public.admin_users a ON a.email = u.email
    ORDER BY u.id LIMIT 1) AS admin_id,
  (SELECT u.email FROM auth.users u
    JOIN public.admin_users a ON a.email = u.email
    ORDER BY u.id LIMIT 1) AS admin_email,
  (SELECT a.email FROM public.admin_users a
    WHERE NOT EXISTS (SELECT 1 FROM public.listing_moderators m WHERE m.email = a.email)
    ORDER BY a.email LIMIT 1) AS marketing_only_email;

CREATE TEMP TABLE mod02_listing (listing_id uuid PRIMARY KEY);

WITH ins AS (
  INSERT INTO public.listings (user_id, title, description, city, price, status)
  SELECT owner_id, 'MOD01-2 suspend guard', '', 'Douala', 1000, 'active'
  FROM mod02_actors
  RETURNING id
)
INSERT INTO mod02_listing SELECT id FROM ins;

-- Grant moderator for primary admin fixture (non-destructive QA seed)
INSERT INTO public.listing_moderators (email, note)
SELECT admin_email, 'mod01 lot2 qa'
FROM mod02_actors
WHERE admin_email IS NOT NULL
ON CONFLICT (email) DO NOTHING;

-- ADM-06 marketing admin without moderation grant
DO $$
DECLARE
  v_email text;
  v_listing uuid;
  denied boolean := false;
BEGIN
  SELECT marketing_only_email INTO v_email FROM mod02_actors;
  IF v_email IS NULL THEN
  -- create synthetic marketing-only admin
    INSERT INTO public.admin_users (email) VALUES ('marketing-only-mod02@test')
      ON CONFLICT DO NOTHING;
    v_email := 'marketing-only-mod02@test';
  END IF;

  SELECT listing_id INTO v_listing FROM mod02_listing;

  SET LOCAL ROLE authenticated;
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', gen_random_uuid()::text, 'role', 'authenticated', 'email', v_email)::text,
    true
  );
  BEGIN
    PERFORM public.admin_suspend_listing(v_listing, 'FRAUD', NULL, NULL, NULL);
  EXCEPTION WHEN OTHERS THEN denied := true; END;
  RESET ROLE;
  IF NOT denied THEN RAISE EXCEPTION 'ADM-06 RPC FAIL'; END IF;
END $$;

-- ADM-07 direct UPDATE as admin without session flag
DO $$
DECLARE
  v_admin uuid;
  v_email text;
  v_listing uuid;
  denied boolean := false;
BEGIN
  SELECT admin_id, admin_email, listing_id INTO v_admin, v_email, v_listing
  FROM mod02_actors, mod02_listing;

  SET LOCAL ROLE authenticated;
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_admin::text, 'role', 'authenticated', 'email', v_email)::text,
    true
  );
  BEGIN
    UPDATE public.listings SET status = 'suspended' WHERE id = v_listing;
  EXCEPTION WHEN OTHERS THEN denied := true; END;
  RESET ROLE;
  IF NOT denied THEN RAISE EXCEPTION 'ADM-07 UPDATE FAIL'; END IF;
END $$;

-- Moderator RPC suspend OK
DO $$
DECLARE
  v_admin uuid;
  v_email text;
  v_listing uuid;
  v_res jsonb;
BEGIN
  SELECT admin_id, admin_email, listing_id INTO v_admin, v_email, v_listing
  FROM mod02_actors, mod02_listing;

  SET LOCAL ROLE authenticated;
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_admin::text, 'role', 'authenticated', 'email', v_email)::text,
    true
  );
  v_res := public.admin_suspend_listing(v_listing, 'FRAUD', NULL, NULL, NULL);
  RESET ROLE;
  IF coalesce(v_res->>'success', 'false') <> 'true' THEN
    RAISE EXCEPTION 'MOD02 suspend FAIL';
  END IF;
END $$;

ROLLBACK;