-- MOD-01 R1 hotfix — Web RPC + legacy + refus usurpation (QA locale / schéma R1).
\set ON_ERROR_STOP on
BEGIN;

DO $$
BEGIN
  IF to_regprocedure('public.create_user_report_for_listing(uuid,text,text,text)') IS NULL THEN
    RAISE EXCEPTION 'BLOCKED: apply migration 20261208115900 first';
  END IF;
END $$;

CREATE TEMP TABLE hotfix_actors AS
SELECT
  (SELECT u.id FROM auth.users u ORDER BY u.id LIMIT 1) AS owner_id,
  (SELECT u.id FROM auth.users u ORDER BY u.id LIMIT 1 OFFSET 1) AS reporter_id;

CREATE TEMP TABLE hotfix_listing (id uuid PRIMARY KEY);

INSERT INTO hotfix_listing (id)
SELECT id FROM (
  INSERT INTO public.listings (user_id, title, description, city, price, status)
  SELECT owner_id, 'HOTFIX-WEB', 'fixture', 'Lyon', 10, 'active' FROM hotfix_actors
  RETURNING id
) ins;

-- Web source OK
DO $$
DECLARE v_rep uuid; v_lid uuid; v_id uuid;
BEGIN
  SELECT reporter_id INTO v_rep FROM hotfix_actors;
  SELECT id INTO v_lid FROM hotfix_listing;
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.sub', v_rep::text, true);
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  v_id := public.create_user_report_for_listing(v_lid, 'arnaque', 'web msg', 'web');
  IF v_id IS NULL THEN RAISE EXCEPTION 'web rpc fail'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.reports r WHERE r.id = v_id AND r.report_source = 'web') THEN
    RAISE EXCEPTION 'web source missing';
  END IF;
  RESET ROLE;
END $$;

-- client source rejected
DO $$
DECLARE v_rep uuid; v_lid uuid; denied boolean := false;
BEGIN
  SELECT reporter_id INTO v_rep FROM hotfix_actors;
  SELECT id INTO v_lid FROM hotfix_listing;
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.sub', v_rep::text, true);
  BEGIN
    PERFORM public.create_user_report_for_listing(v_lid, 'spam', NULL, 'system');
  EXCEPTION WHEN OTHERS THEN denied := true; END;
  RESET ROLE;
  IF NOT denied THEN RAISE EXCEPTION 'system source allowed'; END IF;
END $$;

ROLLBACK;