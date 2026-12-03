-- MOD-01 LOT 1B — Gate SQL ADM/MOD/AUD (QA 55432)
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL TIME ZONE 'UTC';

DO $$
BEGIN
  IF to_regprocedure('public.admin_suspend_listing(uuid,text,text,uuid[],uuid)') IS NULL THEN
    RAISE EXCEPTION 'BLOCKED: apply migration 20261205120000';
  END IF;
END $$;

-- LOT 2 : les RPC exigent listing_moderators (ADM-06).
INSERT INTO public.listing_moderators (email, note)
SELECT a.email, 'mod01 lot1b qa compat'
FROM public.admin_users AS a
ON CONFLICT (email) DO NOTHING;

CREATE TEMP TABLE mod01b_actors AS
SELECT
  (SELECT u.id FROM auth.users u WHERE NOT EXISTS (
    SELECT 1 FROM public.admin_users a WHERE a.email = u.email
  ) ORDER BY u.id LIMIT 1) AS owner_id,
  (SELECT u.id FROM auth.users u WHERE NOT EXISTS (
    SELECT 1 FROM public.admin_users a WHERE a.email = u.email
  ) ORDER BY u.id LIMIT 1 OFFSET 1) AS other_id,
  (SELECT u.id FROM auth.users u
    JOIN public.admin_users a ON a.email = u.email
    ORDER BY u.id LIMIT 1) AS admin_id,
  (SELECT u.email FROM auth.users u
    JOIN public.admin_users a ON a.email = u.email
    ORDER BY u.id LIMIT 1) AS admin_email;

CREATE TEMP TABLE mod01b_listing (listing_id uuid PRIMARY KEY, status_before text);

WITH ins AS (
  INSERT INTO public.listings (user_id, title, description, city, price, status)
  SELECT owner_id, 'MOD01-1B active', '', 'Douala', 1000, 'active'
  FROM mod01b_actors
  RETURNING id, status::text
)
INSERT INTO mod01b_listing SELECT id, status FROM ins;

-- ADM-04 anon
DO $$
DECLARE denied boolean := false;
  v_listing uuid;
BEGIN
  SELECT listing_id INTO v_listing FROM mod01b_listing;
  SET LOCAL ROLE anon;
  BEGIN
    PERFORM public.admin_suspend_listing(v_listing, 'FRAUD', 'test', NULL, NULL);
  EXCEPTION WHEN OTHERS THEN denied := true; END;
  RESET ROLE;
  IF NOT denied THEN RAISE EXCEPTION 'ADM-04 FAIL'; END IF;
END $$;

-- ADM-02 autres
DO $$
DECLARE v_other uuid; v_listing uuid; denied boolean := false;
BEGIN
  SELECT other_id, listing_id INTO v_other, v_listing FROM mod01b_actors, mod01b_listing;
  SET LOCAL ROLE authenticated;
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_other::text, 'role', 'authenticated', 'email', 'not-admin@test')::text,
    true
  );
  BEGIN
    PERFORM public.admin_suspend_listing(v_listing, 'FRAUD', NULL, NULL, NULL);
  EXCEPTION WHEN OTHERS THEN denied := true; END;
  RESET ROLE;
  IF NOT denied THEN RAISE EXCEPTION 'ADM-02 FAIL'; END IF;
END $$;

-- ADM-03 owner
DO $$
DECLARE v_owner uuid; v_listing uuid; denied boolean := false;
BEGIN
  SELECT owner_id, listing_id INTO v_owner, v_listing FROM mod01b_actors, mod01b_listing;
  SET LOCAL ROLE authenticated;
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_owner::text, 'role', 'authenticated')::text,
    true
  );
  BEGIN
    PERFORM public.admin_suspend_listing(v_listing, 'FRAUD', NULL, NULL, NULL);
  EXCEPTION WHEN OTHERS THEN denied := true; END;
  RESET ROLE;
  IF NOT denied THEN RAISE EXCEPTION 'ADM-03 FAIL'; END IF;
END $$;

-- MOD-01 admin suspend
DO $$
DECLARE
  v_admin uuid;
  v_email text;
  v_listing uuid;
  v_result jsonb;
BEGIN
  SELECT admin_id, admin_email, listing_id INTO v_admin, v_email, v_listing FROM mod01b_actors, mod01b_listing;
  SET LOCAL ROLE authenticated;
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_admin::text, 'email', v_email, 'role', 'authenticated')::text,
    true
  );
  v_result := public.admin_suspend_listing(
    v_listing, 'FRAUD', 'Fraude signalée', NULL, gen_random_uuid()
  );
  RESET ROLE;
  IF (v_result ->> 'success')::boolean IS NOT TRUE THEN RAISE EXCEPTION 'MOD-01 FAIL'; END IF;
  IF (SELECT status::text FROM public.listings WHERE id = v_listing) <> 'suspended' THEN
    RAISE EXCEPTION 'MOD-01 status FAIL';
  END IF;
END $$;

-- MOD-02 motif absent
DO $$
DECLARE v_admin uuid; v_email text; denied boolean := false;
  v_extra uuid;
BEGIN
  SELECT admin_id, admin_email INTO v_admin, v_email FROM mod01b_actors;
  INSERT INTO public.listings (user_id, title, description, city, price, status)
  SELECT owner_id, 'MOD01-1B mod02', '', 'Douala', 100, 'active' FROM mod01b_actors
  RETURNING id INTO v_extra;
  SET LOCAL ROLE authenticated;
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_admin::text, 'email', v_email, 'role', 'authenticated')::text,
    true
  );
  BEGIN
    PERFORM public.admin_suspend_listing(v_extra, '', NULL, NULL, NULL);
  EXCEPTION WHEN OTHERS THEN denied := true; END;
  RESET ROLE;
  IF NOT denied THEN RAISE EXCEPTION 'MOD-02 FAIL'; END IF;
END $$;

-- MOD-06 reactivate
DO $$
DECLARE v_admin uuid; v_email text; v_listing uuid; v_result jsonb;
BEGIN
  SELECT admin_id, admin_email, listing_id INTO v_admin, v_email, v_listing FROM mod01b_actors, mod01b_listing;
  SET LOCAL ROLE authenticated;
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_admin::text, 'email', v_email, 'role', 'authenticated')::text,
    true
  );
  v_result := public.admin_reactivate_listing(
    v_listing, 'Réactivation après vérification', gen_random_uuid(), NULL
  );
  RESET ROLE;
  IF (v_result ->> 'success')::boolean IS NOT TRUE THEN RAISE EXCEPTION 'MOD-06 FAIL'; END IF;
  IF (SELECT status::text FROM public.listings WHERE id = v_listing) <> 'active' THEN
    RAISE EXCEPTION 'MOD-06 restore FAIL';
  END IF;
END $$;

-- AUD-01 / AUD-02
DO $$
DECLARE v_listing uuid; v_admin uuid;
BEGIN
  SELECT listing_id, admin_id INTO v_listing, v_admin FROM mod01b_listing, mod01b_actors;
  IF NOT EXISTS (
    SELECT 1 FROM public.listing_moderation_events
    WHERE listing_id = v_listing AND actor_admin_id = v_admin AND action_type = 'suspend'
  ) THEN
    RAISE EXCEPTION 'AUD-01 FAIL';
  END IF;
  IF (SELECT count(*) FROM public.listing_moderation_notify_outbox o
      JOIN public.listing_moderation_events e ON e.id = o.moderation_event_id
      WHERE e.listing_id = v_listing) < 1 THEN
    RAISE EXCEPTION 'outbox FAIL';
  END IF;
END $$;

-- AUD-03 immutabilité
DO $$
DECLARE denied boolean := false;
BEGIN
  BEGIN
    UPDATE public.listing_moderation_events SET reason_code = 'X' WHERE true;
  EXCEPTION WHEN OTHERS THEN denied := true; END;
  IF NOT denied THEN RAISE EXCEPTION 'AUD-03 FAIL'; END IF;
END $$;

-- AUD-05 idempotency
DO $$
DECLARE
  v_admin uuid; v_email text; v_idem uuid := gen_random_uuid();
  v_listing uuid;
  r1 jsonb;
  r2 jsonb;
  c int;
BEGIN
  SELECT admin_id, admin_email INTO v_admin, v_email FROM mod01b_actors;
  INSERT INTO public.listings (user_id, title, description, city, price, status)
  SELECT owner_id, 'MOD01-1B idem', '', 'Douala', 50, 'active' FROM mod01b_actors
  RETURNING id INTO v_listing;
  SET LOCAL ROLE authenticated;
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_admin::text, 'email', v_email, 'role', 'authenticated')::text,
    true
  );
  r1 := public.admin_suspend_listing(v_listing, 'SPAM_DUPLICATE', NULL, NULL, v_idem);
  r2 := public.admin_suspend_listing(v_listing, 'SPAM_DUPLICATE', NULL, NULL, v_idem);
  RESET ROLE;
  IF (r2 ->> 'idempotent')::boolean IS NOT TRUE THEN RAISE EXCEPTION 'AUD-05 FAIL'; END IF;
  SELECT count(*)::int INTO c FROM public.listing_moderation_events WHERE idempotency_key = v_idem;
  IF c <> 1 THEN RAISE EXCEPTION 'AUD-05 count FAIL'; END IF;
END $$;

-- AUD-09 idempotency conflict
DO $$
DECLARE v_admin uuid; v_email text; v_idem uuid := gen_random_uuid(); v_listing uuid; denied boolean := false;
BEGIN
  SELECT admin_id, admin_email INTO v_admin, v_email FROM mod01b_actors;
  INSERT INTO public.listings (user_id, title, description, city, price, status)
  SELECT owner_id, 'MOD01-1B idem2', '', 'Douala', 60, 'active' FROM mod01b_actors
  RETURNING id INTO v_listing;
  SET LOCAL ROLE authenticated;
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_admin::text, 'email', v_email, 'role', 'authenticated')::text,
    true
  );
  PERFORM public.admin_suspend_listing(v_listing, 'FRAUD', NULL, NULL, v_idem);
  BEGIN
    PERFORM public.admin_suspend_listing(v_listing, 'FRAUD', 'autre contenu', NULL, v_idem);
  EXCEPTION WHEN OTHERS THEN denied := true; END;
  RESET ROLE;
  IF NOT denied THEN RAISE EXCEPTION 'AUD-09 FAIL'; END IF;
END $$;

-- MOD-07 owner cannot reactivate suspended (V5-02A) — fixture
DO $$
DECLARE v_owner uuid; v_listing uuid; denied boolean := false;
BEGIN
  SELECT owner_id INTO v_owner FROM mod01b_actors;
  INSERT INTO public.listings (user_id, title, description, city, price, status)
  VALUES (v_owner, 'MOD01-1B suspended', '', 'Douala', 10, 'suspended')
  RETURNING id INTO v_listing;
  SET LOCAL ROLE authenticated;
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_owner::text, 'role', 'authenticated')::text,
    true
  );
  BEGIN
    UPDATE public.listings SET status = 'active' WHERE id = v_listing;
  EXCEPTION WHEN OTHERS THEN denied := true; END;
  RESET ROLE;
  IF NOT denied THEN RAISE EXCEPTION 'MOD-07 FAIL'; END IF;
END $$;

-- Visibility suspended absent from discovery
DO $$
DECLARE v_owner uuid; v_listing uuid;
BEGIN
  SELECT owner_id INTO v_owner FROM mod01b_actors;
  INSERT INTO public.listings (user_id, title, description, city, price, status)
  VALUES (v_owner, 'MOD01-1B disc', '', 'Douala', 10, 'suspended')
  RETURNING id INTO v_listing;
  IF EXISTS (SELECT 1 FROM public.get_v5_discovery_listing_ids(0, 1000) d WHERE d.listing_id = v_listing) THEN
    RAISE EXCEPTION 'discovery leak FAIL';
  END IF;
END $$;

ROLLBACK;

\echo 'MOD01 LOT 1B SQL: ALL PASS'