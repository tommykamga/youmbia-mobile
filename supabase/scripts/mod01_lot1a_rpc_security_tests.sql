-- MOD-01 LOT 1A — RPC security gate. Isolated QA only (127.0.0.1:55432).
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL TIME ZONE 'UTC';

DO $$
BEGIN
  IF to_regprocedure('public.create_system_report_for_listing(uuid,text,text)') IS NULL THEN
    RAISE EXCEPTION 'BLOCKED: create_system_report_for_listing missing';
  END IF;
END $$;

CREATE TEMP TABLE mod01_actors AS
SELECT
  (SELECT u.id FROM auth.users u WHERE NOT EXISTS (
    SELECT 1 FROM public.admin_users a WHERE a.email = u.email
  ) ORDER BY u.id LIMIT 1) AS owner_id,
  (SELECT u.id FROM auth.users u WHERE NOT EXISTS (
    SELECT 1 FROM public.admin_users a WHERE a.email = u.email
  ) ORDER BY u.id LIMIT 1 OFFSET 1) AS other_id;

DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM mod01_actors WHERE owner_id IS NULL OR other_id IS NULL) THEN
    RAISE EXCEPTION 'BLOCKED: need two non-admin auth fixtures';
  END IF;
END $$;

CREATE TEMP TABLE mod01_fixture (listing_id uuid PRIMARY KEY);

WITH ins AS (
  INSERT INTO public.listings (user_id, title, description, city, price, status)
  SELECT owner_id, 'MOD01-1A RPC fixture', '', 'Douala', 1000, 'active'
  FROM mod01_actors
  RETURNING id
)
INSERT INTO mod01_fixture (listing_id)
SELECT id FROM ins;

-- SEC-01 : anon
DO $$
DECLARE denied boolean := false;
  v_listing uuid;
BEGIN
  SELECT listing_id INTO v_listing FROM mod01_fixture;
  SET LOCAL ROLE anon;
  BEGIN
    PERFORM public.create_system_report_for_listing(v_listing, 'suspicious_auto', 'probe');
  EXCEPTION
    WHEN insufficient_privilege THEN denied := true;
    WHEN OTHERS THEN
      IF SQLERRM ILIKE '%permission denied%' OR SQLERRM ILIKE '%non autoris%' THEN
        denied := true;
      ELSE
        RAISE;
      END IF;
  END;
  RESET ROLE;
  IF NOT denied THEN
    RAISE EXCEPTION 'SEC-01 FAIL: anon call succeeded';
  END IF;
END $$;

-- SEC-02 / SEC-03 : authenticated autre utilisateur
DO $$
DECLARE v_other uuid; v_listing uuid;
BEGIN
  SELECT other_id INTO v_other FROM mod01_actors;
  SELECT listing_id INTO v_listing FROM mod01_fixture;
  SET LOCAL ROLE authenticated;
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_other::text, 'role', 'authenticated')::text,
    true
  );
  BEGIN
    PERFORM public.create_system_report_for_listing(v_listing, 'suspicious_auto', 'usurp');
    RAISE EXCEPTION 'SEC-03 FAIL: spoof system report allowed';
  EXCEPTION
    WHEN OTHERS THEN
      IF SQLERRM NOT ILIKE '%non autoris%' AND SQLERRM NOT ILIKE '%introuvable%' THEN
        RAISE EXCEPTION 'SEC-03 unexpected: %', SQLERRM;
      END IF;
  END;
  RESET ROLE;
END $$;

-- SEC-04 : owner légitime
DO $$
DECLARE v_owner uuid; v_listing uuid;
BEGIN
  SELECT owner_id INTO v_owner FROM mod01_actors;
  SELECT listing_id INTO v_listing FROM mod01_fixture;
  SET LOCAL ROLE authenticated;
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_owner::text, 'role', 'authenticated')::text,
    true
  );
  PERFORM public.create_system_report_for_listing(v_listing, 'suspicious_auto', 'legit');
  RESET ROLE;
  IF NOT EXISTS (
    SELECT 1 FROM public.reports r
    WHERE r.listing_id = v_listing
      AND r.reporter_user_id IS NULL
      AND r.reason = 'suspicious_auto'
  ) THEN
    RAISE EXCEPTION 'SEC-04 FAIL: missing system report';
  END IF;
END $$;

-- SEC-05 : motif arbitraire refusé (owner)
DO $$
DECLARE v_owner uuid; v_listing uuid;
BEGIN
  SELECT owner_id INTO v_owner FROM mod01_actors;
  SELECT listing_id INTO v_listing FROM mod01_fixture;
  SET LOCAL ROLE authenticated;
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_owner::text, 'role', 'authenticated')::text,
    true
  );
  BEGIN
    PERFORM public.create_system_report_for_listing(v_listing, 'scam', 'bad');
    RAISE EXCEPTION 'SEC-05 FAIL: arbitrary reason accepted';
  EXCEPTION
    WHEN OTHERS THEN
      IF SQLERRM NOT ILIKE '%motif%' AND SQLERRM NOT ILIKE '%42501%' THEN
        RAISE EXCEPTION 'SEC-05 unexpected: %', SQLERRM;
      END IF;
  END;
  RESET ROLE;
END $$;

-- SEC-07
DO $$
BEGIN
  IF has_function_privilege('anon', 'public.create_system_report_for_listing(uuid,text,text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'SEC-07 FAIL: anon EXECUTE';
  END IF;
  IF NOT has_function_privilege('authenticated', 'public.create_system_report_for_listing(uuid,text,text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'SEC-07 FAIL: authenticated missing EXECUTE';
  END IF;
  IF NOT has_function_privilege('service_role', 'public.create_system_report_for_listing(uuid,text,text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'SEC-07 FAIL: service_role missing EXECUTE';
  END IF;
END $$;

-- SEC-06
DO $$
BEGIN
  IF (
    SELECT status::text FROM public.listings WHERE id = (SELECT listing_id FROM mod01_fixture)
  ) <> 'active' THEN
    RAISE EXCEPTION 'SEC-06 FAIL: listing status mutated';
  END IF;
END $$;

DO $$ BEGIN RAISE NOTICE 'MOD01 LOT1A RPC security: ALL SEC PASS'; END $$;
ROLLBACK;