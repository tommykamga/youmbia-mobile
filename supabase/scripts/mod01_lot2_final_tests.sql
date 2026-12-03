\set ON_ERROR_STOP on
BEGIN;

DO $$
BEGIN
  IF to_regprocedure('public.admin_moderation_queue_grouped(boolean,integer,integer)') IS NULL THEN
    RAISE EXCEPTION 'Apply migration 20261207120000';
  END IF;
END $$;

-- Grant manager + moderator QA
INSERT INTO public.listing_moderators (email, can_manage_moderators, note)
SELECT a.email, true, 'lot2 final qa'
FROM public.admin_users AS a
ORDER BY a.email LIMIT 1
ON CONFLICT (email) DO UPDATE SET can_manage_moderators = true;

CREATE TEMP TABLE lot2f_ctx AS
SELECT
  (SELECT u.id FROM auth.users u JOIN public.admin_users a ON a.email = u.email LIMIT 1) AS admin_id,
  (SELECT u.email FROM auth.users u JOIN public.admin_users a ON a.email = u.email LIMIT 1) AS admin_email,
  (SELECT u.id FROM auth.users u WHERE NOT EXISTS (SELECT 1 FROM public.admin_users a WHERE a.email = u.email) LIMIT 1) AS owner_id;

CREATE TEMP TABLE lot2f_listing AS
WITH ins AS (
  INSERT INTO public.listings (user_id, title, description, city, price, status)
  SELECT owner_id, 'LOT2-FINAL', 'desc', 'Douala', 1000, 'active' FROM lot2f_ctx
  RETURNING id
)
SELECT id AS listing_id FROM ins;

INSERT INTO public.reports (listing_id, reason, message, status, report_source)
SELECT listing_id, 'spam', 'test', 'open', 'web' FROM lot2f_listing;

DO $$
DECLARE v_admin uuid; v_email text; v_listing uuid; v_updated jsonb;
BEGIN
  SELECT admin_id, admin_email, listing_id INTO v_admin, v_email, v_listing FROM lot2f_ctx, lot2f_listing;
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin::text, 'role', 'authenticated', 'email', v_email)::text, true);

  v_updated := public.admin_close_reports_without_sanction(
    v_listing, NULL::uuid[], 'dismissed_no_sanction', 'Clôture QA sans suspension'
  );
  IF coalesce(v_updated->>'success', 'false') <> 'true' THEN
    RAISE EXCEPTION 'close reports FAIL';
  END IF;
  IF EXISTS (SELECT 1 FROM public.listings WHERE id = v_listing AND status <> 'active') THEN
    RAISE EXCEPTION 'listing must stay active';
  END IF;
  RESET ROLE;
END $$;

DO $$
DECLARE v_admin uuid; v_email text; denied boolean := false;
BEGIN
  SELECT admin_id, admin_email INTO v_admin, v_email FROM lot2f_ctx;
  DELETE FROM public.listing_moderators WHERE lower(email) = lower(v_email);
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', v_admin::text, 'role', 'authenticated', 'email', v_email)::text, true);
  BEGIN
    PERFORM public.admin_moderation_queue_grouped(true, 10, 0);
  EXCEPTION WHEN OTHERS THEN denied := true; END;
  RESET ROLE;
  IF NOT denied THEN RAISE EXCEPTION 'revoked moderator should fail';
  END IF;
END $$;

ROLLBACK;
SELECT 'MOD01 LOT2 FINAL SQL: ALL PASS';