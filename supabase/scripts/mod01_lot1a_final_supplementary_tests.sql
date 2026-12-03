-- MOD-01 LOT 1A FINAL — contrôles complémentaires suspicious_auto + JWT contexts
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL TIME ZONE 'UTC';

CREATE TEMP TABLE mod01_actors AS
SELECT
  (SELECT u.id FROM auth.users u WHERE NOT EXISTS (
    SELECT 1 FROM public.admin_users a WHERE a.email = u.email
  ) ORDER BY u.id LIMIT 1) AS owner_id,
  (SELECT u.id FROM auth.users u WHERE NOT EXISTS (
    SELECT 1 FROM public.admin_users a WHERE a.email = u.email
  ) ORDER BY u.id LIMIT 1 OFFSET 1) AS other_id,
  (SELECT u.id FROM auth.users u JOIN public.admin_users a ON a.email = u.email ORDER BY u.id LIMIT 1) AS admin_id;

DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM mod01_actors WHERE owner_id IS NULL OR other_id IS NULL OR owner_id = other_id) THEN
    RAISE EXCEPTION 'BLOCKED: need distinct owner/other fixtures';
  END IF;
END $$;

CREATE TEMP TABLE mod01_owner_listing (id uuid PRIMARY KEY);
CREATE TEMP TABLE mod01_other_listing (id uuid PRIMARY KEY);

WITH a AS (
  INSERT INTO public.listings (user_id, title, description, city, price, status)
  SELECT owner_id, 'MOD01-FINAL owner', '', 'Douala', 100, 'active' FROM mod01_actors RETURNING id
)
INSERT INTO mod01_owner_listing SELECT id FROM a;

WITH b AS (
  INSERT INTO public.listings (user_id, title, description, city, price, status)
  SELECT other_id, 'MOD01-FINAL other', '', 'Douala', 100, 'active' FROM mod01_actors RETURNING id
)
INSERT INTO mod01_other_listing SELECT id FROM b;

-- AUTO-01 owner cannot target other's listing
DO $$
DECLARE v_owner uuid; v_other_listing uuid;
BEGIN
  SELECT owner_id INTO v_owner FROM mod01_actors;
  SELECT id INTO v_other_listing FROM mod01_other_listing;
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_owner::text, 'role', 'authenticated')::text, true);
  BEGIN
    PERFORM public.create_system_report_for_listing(v_other_listing, 'suspicious_auto', 'x');
    RAISE EXCEPTION 'AUTO-01 FAIL';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT ILIKE '%non autoris%' AND SQLERRM NOT ILIKE '%introuvable%' THEN RAISE; END IF;
  END;
  RESET ROLE;
END $$;

-- AUTO-02 motif locked for owner (cannot impersonate arbitrary server reason)
DO $$
DECLARE v_owner uuid; v_listing uuid;
BEGIN
  SELECT owner_id INTO v_owner FROM mod01_actors;
  SELECT id INTO v_listing FROM mod01_owner_listing;
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_owner::text, 'role', 'authenticated')::text, true);
  BEGIN
    PERFORM public.create_system_report_for_listing(v_listing, 'suspicious_auto_server', 'x');
    RAISE EXCEPTION 'AUTO-02 FAIL';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT ILIKE '%motif%' AND SQLERRM NOT ILIKE '%42501%' THEN RAISE; END IF;
  END;
  RESET ROLE;
END $$;

-- AUTO-03 listing status unchanged after legitimate call
DO $$
DECLARE v_owner uuid; v_listing uuid; st text;
BEGIN
  SELECT owner_id INTO v_owner FROM mod01_actors;
  SELECT id INTO v_listing FROM mod01_owner_listing;
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_owner::text, 'role', 'authenticated')::text, true);
  PERFORM public.create_system_report_for_listing(v_listing, 'suspicious_auto', 'legit');
  RESET ROLE;
  SELECT status::text INTO st FROM public.listings WHERE id = v_listing;
  IF st <> 'active' THEN RAISE EXCEPTION 'AUTO-03 FAIL status=%', st; END IF;
END $$;

-- AUTO-04 dedup: 5 rapid calls => single system row for listing
DO $$
DECLARE v_owner uuid; v_listing uuid; n bigint; i int;
BEGIN
  SELECT owner_id INTO v_owner FROM mod01_actors;
  SELECT id INTO v_listing FROM mod01_owner_listing;
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_owner::text, 'role', 'authenticated')::text, true);
  FOR i IN 1..5 LOOP
    PERFORM public.create_system_report_for_listing(v_listing, 'suspicious_auto', 'burst ' || i::text);
  END LOOP;
  RESET ROLE;
  SELECT COUNT(*) INTO n FROM public.reports WHERE listing_id = v_listing AND reporter_user_id IS NULL;
  IF n <> 1 THEN RAISE EXCEPTION 'AUTO-04 FAIL count=%', n; END IF;
END $$;

-- CTX-01 JWT absent / role authenticated sans sub
DO $$
DECLARE v_listing uuid;
BEGIN
  SELECT id INTO v_listing FROM mod01_owner_listing;
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('role', 'authenticated')::text, true);
  BEGIN
    PERFORM public.create_system_report_for_listing(v_listing, 'suspicious_auto', 'x');
    RAISE EXCEPTION 'CTX-01 FAIL';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT ILIKE '%non autoris%' THEN RAISE; END IF;
  END;
  RESET ROLE;
END $$;

-- CTX-02 anon (no EXECUTE grant)
DO $$
DECLARE v_listing uuid; denied boolean := false;
BEGIN
  SELECT id INTO v_listing FROM mod01_owner_listing;
  SET LOCAL ROLE anon;
  BEGIN
    PERFORM public.create_system_report_for_listing(v_listing, 'suspicious_auto', 'x');
  EXCEPTION
    WHEN insufficient_privilege THEN denied := true;
    WHEN OTHERS THEN
      IF SQLERRM ILIKE '%permission denied%' THEN denied := true; ELSE RAISE; END IF;
  END;
  RESET ROLE;
  IF NOT denied THEN RAISE EXCEPTION 'CTX-02 FAIL'; END IF;
END $$;

-- CTX-03 service_role JWT
DO $$
DECLARE v_listing uuid;
BEGIN
  SELECT id INTO v_listing FROM mod01_other_listing;
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
  PERFORM public.create_system_report_for_listing(v_listing, 'internal_probe', 'ok');
  RESET ROLE;
  IF NOT EXISTS (SELECT 1 FROM public.reports WHERE listing_id = v_listing AND reason = 'internal_probe') THEN
    RAISE EXCEPTION 'CTX-03 FAIL';
  END IF;
END $$;

-- CTX-04 admin authenticated on listing they do not own (no elevation via is_admin in RPC)
DO $$
DECLARE v_admin uuid; v_other_listing uuid;
BEGIN
  SELECT admin_id, (SELECT id FROM mod01_other_listing) INTO v_admin, v_other_listing FROM mod01_actors;
  IF v_admin IS NULL THEN
    RAISE NOTICE 'CTX-04 SKIP: no admin fixture';
  ELSE
    SET LOCAL ROLE authenticated;
    PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin::text, 'role', 'authenticated')::text, true);
    BEGIN
      PERFORM public.create_system_report_for_listing(v_other_listing, 'suspicious_auto', 'x');
      RAISE EXCEPTION 'CTX-04 FAIL';
    EXCEPTION WHEN OTHERS THEN
      IF SQLERRM NOT ILIKE '%non autoris%' AND SQLERRM NOT ILIKE '%introuvable%' THEN RAISE; END IF;
    END;
    RESET ROLE;
  END IF;
END $$;

-- CTX-05 effective grants
DO $$
BEGIN
  IF has_function_privilege('public', 'public.create_system_report_for_listing(uuid,text,text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'CTX-05 FAIL: PUBLIC inherit EXECUTE';
  END IF;
  IF has_function_privilege('anon', 'public.create_system_report_for_listing(uuid,text,text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'CTX-05 FAIL: anon EXECUTE';
  END IF;
END $$;

DO $$ BEGIN RAISE NOTICE 'MOD01 LOT1A FINAL supplementary: ALL PASS'; END $$;
ROLLBACK;