-- MOD-01 R1 hotfix — Signalement Web via RPC sécurisée (provenance web, pas de lecture tiers).
BEGIN;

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
  v_source text;
BEGIN
  v_uid := auth.uid();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Non autorisé' USING ERRCODE = '42501';
  END IF;

  v_source := lower(trim(coalesce(p_source, 'mobile')));
  IF v_source NOT IN ('mobile', 'mobile_legacy', 'web') THEN
    RAISE EXCEPTION 'Provenance invalide' USING ERRCODE = '42501';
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
      v_source
    )
    RETURNING id INTO v_id;
  EXCEPTION
    WHEN unique_violation THEN
      SELECT r.id
      INTO v_id
      FROM public.reports AS r
      WHERE r.listing_id = p_listing_id
        AND r.reporter_user_id = v_uid;
      IF v_id IS NULL THEN
        RAISE;
      END IF;
  END;

  RETURN v_id;
END;
$$;

COMMENT ON FUNCTION public.create_user_report_for_listing(uuid, text, text, text) IS
  'Signalement utilisateur (mobile + web) vers public.reports. JWT obligatoire.';

REVOKE ALL ON FUNCTION public.create_user_report_for_listing(uuid, text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.create_user_report_for_listing(uuid, text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_user_report_for_listing(uuid, text, text, text) TO authenticator;

COMMIT;