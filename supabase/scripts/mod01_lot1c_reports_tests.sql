-- MOD-01 LOT 1C — Gate SQL (REP-01..REP-18 ciblés). Conteneur youmbia-v5-02a-qa-20261101.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL TIME ZONE 'UTC';

DO $$
BEGIN
  IF to_regprocedure('public.create_user_report_for_listing(uuid,text,text,text)') IS NULL THEN
    RAISE EXCEPTION 'BLOCKED: apply migration 20261204120000 first';
  END IF;
END $$;

CREATE TEMP TABLE mod01c_actors AS
SELECT
  (SELECT u.id FROM auth.users u ORDER BY u.id LIMIT 1) AS owner_id,
  (SELECT u.id FROM auth.users u ORDER BY u.id LIMIT 1 OFFSET 1) AS reporter_id;

DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM mod01c_actors WHERE owner_id IS NULL OR reporter_id IS NULL) THEN
    RAISE EXCEPTION 'BLOCKED: need two auth fixtures';
  END IF;
END $$;

CREATE TEMP TABLE mod01c_fixture (listing_id uuid PRIMARY KEY);

WITH ins AS (
  INSERT INTO public.listings (user_id, title, description, city, price, status)
  SELECT owner_id, 'MOD01-1C fixture', '', 'Douala', 1000, 'active'
  FROM mod01c_actors
  RETURNING id
)
INSERT INTO mod01c_fixture (listing_id) SELECT id FROM ins;

-- REP-01 / REP-04 : RPC user légitime vs anon
DO $$
DECLARE
  v_rep uuid; v_listing uuid; v_id uuid;
  denied boolean := false;
BEGIN
  SELECT reporter_id INTO v_rep FROM mod01c_actors;
  SELECT listing_id INTO v_listing FROM mod01c_fixture;

  SET LOCAL ROLE authenticated;
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_rep::text, 'role', 'authenticated')::text,
    true
  );
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);

  v_id := public.create_user_report_for_listing(v_listing, 'scam', NULL, 'mobile');
  IF v_id IS NULL THEN
    RAISE EXCEPTION 'REP-01 FAIL';
  END IF;
  RESET ROLE;

  SET LOCAL ROLE anon;
  BEGIN
    PERFORM public.create_user_report_for_listing(v_listing, 'scam', NULL, 'mobile');
  EXCEPTION WHEN OTHERS THEN denied := true; END;
  RESET ROLE;
  IF NOT denied THEN
    RAISE EXCEPTION 'REP-04 FAIL: anon allowed';
  END IF;
END $$;

-- REP-05 : usurpation user_id dans vue legacy
DO $$
DECLARE v_rep uuid; v_other uuid; v_listing uuid; denied boolean := false;
BEGIN
  SELECT reporter_id, owner_id INTO v_rep, v_other FROM mod01c_actors;
  SELECT listing_id INTO v_listing FROM mod01c_fixture;
  SET LOCAL ROLE authenticated;
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_rep::text, 'role', 'authenticated')::text,
    true
  );
  BEGIN
    INSERT INTO public.listing_reports (listing_id, user_id, reason)
    VALUES (v_listing, v_other, 'scam');
  EXCEPTION WHEN OTHERS THEN denied := true; END;
  RESET ROLE;
  IF NOT denied THEN RAISE EXCEPTION 'REP-05 FAIL'; END IF;
END $$;

-- REP-06 : motif système interdit
DO $$
DECLARE v_rep uuid; v_listing uuid; denied boolean := false;
BEGIN
  SELECT reporter_id INTO v_rep FROM mod01c_actors;
  SELECT listing_id INTO v_listing FROM mod01c_fixture;
  SET LOCAL ROLE authenticated;
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_rep::text, 'role', 'authenticated')::text,
    true
  );
  BEGIN
    PERFORM public.create_user_report_for_listing(v_listing, 'suspicious_auto', NULL, 'mobile');
  EXCEPTION WHEN OTHERS THEN denied := true; END;
  RESET ROLE;
  IF NOT denied THEN RAISE EXCEPTION 'REP-06 FAIL'; END IF;
END $$;

-- REP-07 : listing inexistant
DO $$
DECLARE v_rep uuid; denied boolean := false;
BEGIN
  SELECT reporter_id INTO v_rep FROM mod01c_actors;
  SET LOCAL ROLE authenticated;
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_rep::text, 'role', 'authenticated')::text,
    true
  );
  BEGIN
    PERFORM public.create_user_report_for_listing(
      gen_random_uuid(),
      'scam',
      NULL,
      'mobile'
    );
  EXCEPTION WHEN OTHERS THEN denied := true; END;
  RESET ROLE;
  IF NOT denied THEN RAISE EXCEPTION 'REP-07 FAIL'; END IF;
END $$;

-- REP-08 / REP-09 : doublon vs deux reporters
DO $$
DECLARE
  v_rep uuid;
  v_owner uuid;
  v_listing uuid;
  v_second uuid;
  u1 uuid;
  u2 uuid;
BEGIN
  SELECT reporter_id, owner_id INTO v_rep, v_owner FROM mod01c_actors;
  SELECT listing_id INTO v_listing FROM mod01c_fixture;

  INSERT INTO auth.users (id, email, encrypted_password, email_confirmed_at)
  VALUES (gen_random_uuid(), 'mod01c-extra-' || gen_random_uuid()::text || '@example.test', crypt('x', gen_salt('bf')), now())
  RETURNING id INTO v_second;

  SET LOCAL ROLE authenticated;
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_rep::text, 'role', 'authenticated')::text,
    true
  );
  u1 := public.create_user_report_for_listing(v_listing, 'scam', NULL, 'mobile');
  IF public.create_user_report_for_listing(v_listing, 'duplicate', NULL, 'mobile') IS DISTINCT FROM u1 THEN
    RAISE EXCEPTION 'REP-08 FAIL: duplicate id mismatch';
  END IF;
  RESET ROLE;

  SET LOCAL ROLE authenticated;
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_second::text, 'role', 'authenticated')::text,
    true
  );
  u2 := public.create_user_report_for_listing(v_listing, 'scam', NULL, 'mobile');
  RESET ROLE;

  IF (SELECT count(*) FROM public.reports WHERE listing_id = v_listing AND reporter_user_id IS NOT NULL) <> 2 THEN
    RAISE EXCEPTION 'REP-09 FAIL';
  END IF;
END $$;

-- REP-03 : visible source admin (lecture postgres)
DO $$
DECLARE v_count int;
BEGIN
  SELECT count(*)::int INTO v_count
  FROM public.reports
  WHERE report_source IN ('mobile', 'mobile_legacy');
  IF v_count < 1 THEN RAISE EXCEPTION 'REP-03 FAIL'; END IF;
END $$;

-- REP-13 legacy vue (deuxième annonce)
DO $$
DECLARE v_rep uuid; v_listing uuid; v_id uuid;
BEGIN
  RESET ROLE;
  SELECT reporter_id INTO v_rep FROM mod01c_actors;
  INSERT INTO public.listings (user_id, title, description, city, price, status)
  SELECT owner_id, 'MOD01-1C legacy', '', 'Douala', 1000, 'active'
  FROM mod01c_actors
  RETURNING id INTO v_listing;
  SET LOCAL ROLE authenticated;
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', v_rep::text, 'role', 'authenticated')::text,
    true
  );
  INSERT INTO public.listing_reports (listing_id, user_id, reason)
  VALUES (v_listing, v_rep, 'other: legacy probe');
  RESET ROLE;
  IF NOT EXISTS (
    SELECT 1 FROM public.reports r
    WHERE r.listing_id = v_listing
      AND r.reporter_user_id = v_rep
      AND r.report_source = 'mobile_legacy'
  ) THEN
    RAISE EXCEPTION 'REP-13 FAIL';
  END IF;
END $$;

ROLLBACK;

\echo 'MOD01 LOT 1C SQL: ALL PASS'