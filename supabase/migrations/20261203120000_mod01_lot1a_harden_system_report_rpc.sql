-- MOD-01 LOT 1A — Harden create_system_report_for_listing (spam / usurpation signalement système).
-- Ne modifie pas les statuts listing. Compatible appel légitime Web : owner + reason suspicious_auto.
-- Rollback : rétablir définition PROD antérieure + GRANT anon/authenticated (voir MOD01_LOT1A_GATE.md).
BEGIN;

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

  -- Ne pas utiliser current_user (DEFINER = postgres). PostgREST : rôle JWT explicite.
  -- Connexion SQL directe (session_user postgres, sans JWT API) : réservé workers/cron.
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

  INSERT INTO public.reports (listing_id, reporter_user_id, reason, message, status)
  VALUES (
    p_listing_id,
    NULL,
    v_reason,
    nullif(trim(coalesce(p_message, '')), ''),
    'open'::public.report_status
  );
END;
$$;

COMMENT ON FUNCTION public.create_system_report_for_listing(uuid, text, text) IS
  'Signalement système (reporter_user_id NULL). Owner authentifié : suspicious_auto sur sa propre annonce uniquement. service_role/postgres : motifs arbitraires.';

REVOKE ALL ON FUNCTION public.create_system_report_for_listing(uuid, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.create_system_report_for_listing(uuid, text, text) FROM anon;
GRANT EXECUTE ON FUNCTION public.create_system_report_for_listing(uuid, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_system_report_for_listing(uuid, text, text) TO service_role;

COMMIT;