-- MOD-01 LOT 1C — Signalements annonce Mobile → public.reports (source unique).
-- Compat legacy : vue listing_reports + INSERT INSTEAD OF pour binaires store ≤ 5.0.0.
-- Préserve create_system_report_for_listing (LOT 1A) avec report_source = system.
BEGIN;

ALTER TABLE public.reports
  ADD COLUMN IF NOT EXISTS report_source text NOT NULL DEFAULT 'unknown';

ALTER TABLE public.reports
  DROP CONSTRAINT IF EXISTS reports_report_source_check;

ALTER TABLE public.reports
  ADD CONSTRAINT reports_report_source_check
  CHECK (report_source IN ('unknown', 'mobile', 'mobile_legacy', 'web', 'system'));

COMMENT ON COLUMN public.reports.report_source IS
  'Provenance fiable : mobile (RPC), mobile_legacy (vue), web (insert direct), system (RPC système), unknown (historique).';

CREATE OR REPLACE FUNCTION public.create_system_report_for_listing(
  p_listing_id uuid,
  p_reason text,
  p_message text DEFAULT NULL::text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid;
  v_privileged boolean;
  v_reason text;
  v_jwt_role text;
BEGIN
  IF p_listing_id IS NULL OR trim(coalesce(p_reason, '')) = '' THEN
    RETURN;
  END IF;

  v_reason := trim(p_reason);
  v_jwt_role := coalesce(nullif(trim(auth.jwt() ->> 'role'), ''), '');

  v_privileged := v_jwt_role = 'service_role'
    OR (
      auth.uid() IS NULL
      AND v_jwt_role NOT IN ('authenticated', 'anon')
      AND session_user IN ('postgres', 'supabase_admin', 'service_role')
    );

  IF NOT v_privileged THEN
    v_uid := auth.uid();
    IF v_uid IS NULL THEN
      RAISE EXCEPTION 'Non autorisé' USING ERRCODE = '42501';
    END IF;
    IF v_reason <> 'suspicious_auto' THEN
      RAISE EXCEPTION 'Motif système non autorisé' USING ERRCODE = '42501';
    END IF;
    IF NOT EXISTS (
      SELECT 1
      FROM public.listings AS l
      WHERE l.id = p_listing_id AND l.user_id = v_uid
    ) THEN
      RAISE EXCEPTION 'Annonce introuvable ou non autorisée' USING ERRCODE = '42501';
    END IF;
  END IF;

  DELETE FROM public.reports
  WHERE listing_id = p_listing_id AND reporter_user_id IS NULL;

  INSERT INTO public.reports (
    listing_id,
    reporter_user_id,
    reason,
    message,
    status,
    report_source
  )
  VALUES (
    p_listing_id,
    NULL,
    v_reason,
    nullif(trim(coalesce(p_message, '')), ''),
    'open'::public.report_status,
    'system'
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.create_user_report_for_listing(
  p_listing_id uuid,
  p_reason text,
  p_message text DEFAULT NULL::text,
  p_source text DEFAULT 'mobile'
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid;
  v_reason text;
  v_message text;
  v_count integer;
  v_id uuid;
BEGIN
  v_uid := auth.uid();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Non autorisé' USING ERRCODE = '42501';
  END IF;

  v_reason := trim(coalesce(p_reason, ''));
  IF char_length(v_reason) = 0 THEN
    RAISE EXCEPTION 'Motif requis' USING ERRCODE = '22023';
  END IF;
  IF char_length(v_reason) > 500 THEN
    RAISE EXCEPTION 'Motif trop long' USING ERRCODE = '22023';
  END IF;

  IF v_reason = 'suspicious_auto' OR v_reason ILIKE 'suspicious_auto%' THEN
    RAISE EXCEPTION 'Motif réservé au système' USING ERRCODE = '42501';
  END IF;

  v_message := nullif(trim(coalesce(p_message, '')), '');
  IF v_message IS NOT NULL AND char_length(v_message) > 500 THEN
    RAISE EXCEPTION 'Message trop long' USING ERRCODE = '22023';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.listings AS l
    WHERE l.id = p_listing_id
  ) THEN
    RAISE EXCEPTION 'Annonce introuvable' USING ERRCODE = '23503';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.listings AS l
    WHERE l.id = p_listing_id AND l.user_id = v_uid
  ) THEN
    RAISE EXCEPTION 'Auto-signalement interdit' USING ERRCODE = '42501';
  END IF;

  SELECT count(*)::integer
  INTO v_count
  FROM public.reports AS r
  WHERE r.reporter_user_id = v_uid
    AND r.created_at >= (now() - interval '1 hour');

  IF v_count >= 5 THEN
    RAISE EXCEPTION 'Trop de signalements. Réessaie plus tard.' USING ERRCODE = '42501';
  END IF;

  IF p_source NOT IN ('mobile', 'mobile_legacy') THEN
    RAISE EXCEPTION 'Provenance invalide' USING ERRCODE = '42501';
  END IF;

  PERFORM set_config('mod01.allow_report_source', '1', true);

  BEGIN
    INSERT INTO public.reports (
      listing_id,
      reporter_user_id,
      reason,
      message,
      status,
      report_source
    )
    VALUES (
      p_listing_id,
      v_uid,
      v_reason,
      v_message,
      'open'::public.report_status,
      p_source
    )
    RETURNING id INTO v_id;
  EXCEPTION
    WHEN unique_violation THEN
      SELECT r.id
      INTO v_id
      FROM public.reports AS r
      WHERE r.listing_id = p_listing_id
        AND r.reporter_user_id = v_uid;
  END;

  RETURN v_id;
END;
$$;

COMMENT ON FUNCTION public.create_user_report_for_listing(uuid, text, text, text) IS
  'Signalement utilisateur mobile (et clients) vers public.reports. Identité et validations serveur.';

REVOKE ALL ON FUNCTION public.create_user_report_for_listing(uuid, text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.create_user_report_for_listing(uuid, text, text, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.reports_before_insert_guard()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_jwt_role text;
BEGIN
  v_jwt_role := coalesce(nullif(trim(current_setting('request.jwt.claim.role', true)), ''), '');

  IF NEW.reporter_user_id IS NULL THEN
    IF v_jwt_role IN ('anon', 'authenticated') THEN
      RAISE EXCEPTION 'Signalement système interdit via API' USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
  END IF;

  IF NEW.reporter_user_id IS DISTINCT FROM auth.uid() THEN
    RAISE EXCEPTION 'Usurpation du déclarant interdite' USING ERRCODE = '42501';
  END IF;

  IF NEW.reason = 'suspicious_auto' OR NEW.reason ILIKE 'suspicious_auto%' THEN
    RAISE EXCEPTION 'Motif réservé au système' USING ERRCODE = '42501';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.listings AS l
    WHERE l.id = NEW.listing_id AND l.user_id = NEW.reporter_user_id
  ) THEN
    RAISE EXCEPTION 'Auto-signalement interdit' USING ERRCODE = '42501';
  END IF;

  IF current_setting('mod01.allow_report_source', true) IS DISTINCT FROM '1'
    AND v_jwt_role IN ('anon', 'authenticated') THEN
    IF NEW.report_source IN ('system', 'mobile', 'mobile_legacy') THEN
      NEW.report_source := 'unknown';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS reports_before_insert_guard_trg ON public.reports;

CREATE TRIGGER reports_before_insert_guard_trg
  BEFORE INSERT ON public.reports
  FOR EACH ROW
  EXECUTE FUNCTION public.reports_before_insert_guard();

CREATE OR REPLACE FUNCTION public.listing_reports_legacy_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_reason text;
  v_message text;
  v_packed text;
  v_id uuid;
  v_row public.reports%ROWTYPE;
BEGIN
  IF NEW.user_id IS DISTINCT FROM auth.uid() THEN
    RAISE EXCEPTION 'Usurpation du déclarant interdite' USING ERRCODE = '42501';
  END IF;

  v_packed := trim(coalesce(NEW.reason, ''));
  IF v_packed ~~ 'other:%' THEN
    v_reason := 'other';
    v_message := nullif(trim(substring(v_packed from 7)), '');
  ELSE
    v_reason := v_packed;
    v_message := NULL;
  END IF;

  v_id := public.create_user_report_for_listing(
    NEW.listing_id,
    v_reason,
    v_message,
    'mobile_legacy'
  );

  SELECT * INTO v_row FROM public.reports AS r WHERE r.id = v_id;

  NEW.id := v_row.id;
  NEW.listing_id := v_row.listing_id;
  NEW.user_id := v_row.reporter_user_id;
  NEW.created_at := v_row.created_at;
  NEW.reason := CASE
    WHEN v_row.reason = 'other' AND v_row.message IS NOT NULL AND v_row.message <> '' THEN
      'other: ' || v_row.message
    ELSE
      v_row.reason
  END;

  RETURN NEW;
END;
$$;

DROP VIEW IF EXISTS public.listing_reports;

CREATE VIEW public.listing_reports (
  id,
  listing_id,
  user_id,
  reason,
  created_at
)
AS
SELECT
  r.id,
  r.listing_id,
  r.reporter_user_id AS user_id,
  CASE
    WHEN r.reason = 'other' AND r.message IS NOT NULL AND r.message <> '' THEN
      'other: ' || r.message
    ELSE
      r.reason
  END AS reason,
  r.created_at
FROM public.reports AS r
WHERE r.reporter_user_id IS NOT NULL;

CREATE TRIGGER listing_reports_instead_of_insert_trg
  INSTEAD OF INSERT ON public.listing_reports
  FOR EACH ROW
  EXECUTE FUNCTION public.listing_reports_legacy_insert();

REVOKE ALL ON public.listing_reports FROM PUBLIC;
REVOKE ALL ON public.listing_reports FROM anon;
GRANT INSERT ON public.listing_reports TO authenticated;

GRANT EXECUTE ON FUNCTION public.create_user_report_for_listing(uuid, text, text, text) TO authenticator;
GRANT EXECUTE ON FUNCTION public.create_system_report_for_listing(uuid, text, text) TO authenticator;

COMMIT;