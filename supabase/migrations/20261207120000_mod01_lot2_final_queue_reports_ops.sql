-- MOD-01 LOT 2 FINAL — File regroupée, clôture sans sanction, habilitations traçables.
BEGIN;

CREATE TABLE IF NOT EXISTS public.listing_moderator_grant_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  target_email text NOT NULL,
  action text NOT NULL CHECK (action IN ('grant', 'revoke')),
  actor_admin_id uuid NOT NULL REFERENCES auth.users (id),
  note text,
  created_at timestamptz NOT NULL DEFAULT now()
);

COMMENT ON TABLE public.listing_moderator_grant_events IS
  'Traçabilité attribution / révocation modérateurs (MOD-01 LOT 2).';

ALTER TABLE public.listing_moderators
  ADD COLUMN IF NOT EXISTS can_manage_moderators boolean NOT NULL DEFAULT false;

COMMENT ON COLUMN public.listing_moderators.can_manage_moderators IS
  'Si true, le modérateur peut accorder/révoquer via RPC (premiers opérateurs senior).';

REVOKE ALL ON TABLE public.listing_moderator_grant_events FROM PUBLIC, anon, authenticated, service_role;

CREATE TABLE IF NOT EXISTS public.report_moderation_resolution_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  listing_id uuid NOT NULL REFERENCES public.listings (id) ON DELETE CASCADE,
  report_ids uuid[] NOT NULL,
  resolution_code text NOT NULL CHECK (resolution_code IN ('dismissed_no_sanction', 'reviewed_no_action')),
  note text NOT NULL,
  actor_admin_id uuid NOT NULL REFERENCES auth.users (id),
  created_at timestamptz NOT NULL DEFAULT now()
);

COMMENT ON TABLE public.report_moderation_resolution_events IS
  'Clôture signalements sans suspension (MOD-01 LOT 2).';

ALTER TABLE public.report_moderation_resolution_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.report_moderation_resolution_events FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.mod01_assert_can_manage_moderators()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_email text;
BEGIN
  IF NOT public.is_listing_moderator() THEN
    RAISE EXCEPTION 'Modérateur requis' USING ERRCODE = '42501';
  END IF;
  v_email := lower(auth.jwt() ->> 'email');
  IF NOT EXISTS (
    SELECT 1
    FROM public.listing_moderators AS m
    WHERE lower(m.email) = v_email AND m.can_manage_moderators IS TRUE
  ) THEN
    RAISE EXCEPTION 'Gestion des habilitations non autorisée' USING ERRCODE = '42501';
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_grant_listing_moderator(
  p_target_email text,
  p_note text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_actor uuid;
  v_email text;
BEGIN
  PERFORM public.mod01_assert_can_manage_moderators();
  v_actor := auth.uid();
  v_email := lower(trim(coalesce(p_target_email, '')));
  IF v_email = '' THEN
    RAISE EXCEPTION 'Email invalide' USING ERRCODE = '22023';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.admin_users AS a WHERE lower(a.email) = v_email) THEN
    RAISE EXCEPTION 'Admin inconnu' USING ERRCODE = '23503';
  END IF;
  INSERT INTO public.listing_moderators (email, note, can_manage_moderators)
  VALUES (v_email, nullif(trim(p_note), ''), false)
  ON CONFLICT (email) DO UPDATE SET note = coalesce(EXCLUDED.note, public.listing_moderators.note);

  INSERT INTO public.listing_moderator_grant_events (target_email, action, actor_admin_id, note)
  VALUES (v_email, 'grant', v_actor, nullif(trim(p_note), ''));

  RETURN jsonb_build_object('success', true, 'email', v_email, 'action', 'grant');
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_revoke_listing_moderator(
  p_target_email text,
  p_note text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_actor uuid;
  v_email text;
BEGIN
  PERFORM public.mod01_assert_can_manage_moderators();
  v_actor := auth.uid();
  v_email := lower(trim(coalesce(p_target_email, '')));
  IF v_email = '' THEN
    RAISE EXCEPTION 'Email invalide' USING ERRCODE = '22023';
  END IF;
  DELETE FROM public.listing_moderators AS m WHERE lower(m.email) = v_email;

  INSERT INTO public.listing_moderator_grant_events (target_email, action, actor_admin_id, note)
  VALUES (v_email, 'revoke', v_actor, nullif(trim(p_note), ''));

  RETURN jsonb_build_object('success', true, 'email', v_email, 'action', 'revoke');
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_close_reports_without_sanction(
  p_listing_id uuid,
  p_report_ids uuid[],
  p_resolution_code text,
  p_note text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_actor uuid;
  v_code text;
  v_new_status public.report_status;
  v_ids uuid[];
  v_updated int;
BEGIN
  v_actor := auth.uid();
  IF v_actor IS NULL OR NOT public.is_listing_moderator() THEN
    RAISE EXCEPTION 'Modérateur requis' USING ERRCODE = '42501';
  END IF;
  IF p_listing_id IS NULL OR char_length(trim(coalesce(p_note, ''))) < 10 THEN
    RAISE EXCEPTION 'Note requise' USING ERRCODE = '22023';
  END IF;
  v_code := lower(trim(coalesce(p_resolution_code, '')));
  IF v_code = 'dismissed_no_sanction' THEN
    v_new_status := 'dismissed'::public.report_status;
  ELSIF v_code = 'reviewed_no_action' THEN
    v_new_status := 'reviewed'::public.report_status;
  ELSE
    RAISE EXCEPTION 'Résolution invalide' USING ERRCODE = '22023';
  END IF;

  v_ids := coalesce(p_report_ids, '{}'::uuid[]);
  IF array_length(v_ids, 1) IS NULL THEN
    SELECT array_agg(r.id) INTO v_ids
    FROM public.reports AS r
    WHERE r.listing_id = p_listing_id AND r.status IN ('open', 'pending', 'reviewed');
  END IF;
  IF v_ids IS NULL OR array_length(v_ids, 1) IS NULL THEN
    RAISE EXCEPTION 'Aucun signalement à clôturer' USING ERRCODE = '22023';
  END IF;

  IF EXISTS (
    SELECT 1 FROM unnest(v_ids) AS rid
    WHERE NOT EXISTS (
      SELECT 1 FROM public.reports AS r WHERE r.id = rid AND r.listing_id = p_listing_id
    )
  ) THEN
    RAISE EXCEPTION 'Signalement invalide' USING ERRCODE = '23503';
  END IF;

  UPDATE public.reports AS r
  SET status = v_new_status
  WHERE r.id = ANY (v_ids) AND r.listing_id = p_listing_id;

  GET DIAGNOSTICS v_updated = ROW_COUNT;

  INSERT INTO public.report_moderation_resolution_events (
    listing_id, report_ids, resolution_code, note, actor_admin_id
  )
  VALUES (p_listing_id, v_ids, v_code, trim(p_note), v_actor);

  RETURN jsonb_build_object(
    'success', true,
    'updated', v_updated,
    'listing_id', p_listing_id,
    'resolution', v_code
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_moderation_queue_grouped(
  p_only_open boolean DEFAULT true,
  p_limit integer DEFAULT 25,
  p_offset integer DEFAULT 0
)
RETURNS TABLE (
  listing_id uuid,
  listing_title text,
  listing_status text,
  report_count bigint,
  open_report_count bigint,
  distinct_reasons text[],
  report_sources text[],
  last_report_at timestamptz,
  queue_state text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NOT public.is_listing_moderator() THEN
    RAISE EXCEPTION 'Modérateur requis' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  WITH base AS (
    SELECT
      r.listing_id,
      count(*)::bigint AS report_count,
      count(*) FILTER (WHERE r.status IN ('open', 'pending'))::bigint AS open_report_count,
      array_agg(DISTINCT r.reason) AS distinct_reasons,
      array_agg(DISTINCT r.report_source) AS report_sources,
      max(r.created_at) AS last_report_at
    FROM public.reports AS r
    WHERE r.listing_id IS NOT NULL
      AND (NOT p_only_open OR r.status IN ('open', 'pending'))
    GROUP BY r.listing_id
  )
  SELECT
    b.listing_id,
    l.title,
    l.status::text,
    b.report_count,
    b.open_report_count,
    b.distinct_reasons,
    b.report_sources,
    b.last_report_at,
    CASE
      WHEN l.status = 'suspended'::public.listing_status THEN 'suspended'
      WHEN b.open_report_count > 0 THEN 'needs_review'
      ELSE 'closed'
    END
  FROM base AS b
  JOIN public.listings AS l ON l.id = b.listing_id
  WHERE NOT p_only_open OR b.open_report_count > 0
  ORDER BY b.last_report_at DESC
  LIMIT greatest(1, least(coalesce(p_limit, 25), 100))
  OFFSET greatest(coalesce(p_offset, 0), 0);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_get_listing_moderation_detail(p_listing_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_listing jsonb;
  v_reports jsonb;
  v_events jsonb;
  v_suspend jsonb;
  v_thumb text;
BEGIN
  IF NOT public.is_listing_moderator() THEN
    RAISE EXCEPTION 'Modérateur requis' USING ERRCODE = '42501';
  END IF;
  IF p_listing_id IS NULL THEN
    RAISE EXCEPTION 'Annonce invalide' USING ERRCODE = '22023';
  END IF;

  SELECT jsonb_build_object(
    'id', l.id,
    'title', l.title,
    'description', l.description,
    'price', l.price,
    'city', l.city,
    'status', l.status::text,
    'created_at', l.created_at,
    'category_id', l.category_id,
    'category_name', c.name,
    'user_id', l.user_id,
    'seller_display', coalesce(nullif(trim(p.full_name), ''), 'Vendeur')
  )
  INTO v_listing
  FROM public.listings AS l
  LEFT JOIN public.categories AS c ON c.id = l.category_id
  LEFT JOIN public.profiles AS p ON p.id = l.user_id
  WHERE l.id = p_listing_id;

  IF v_listing IS NULL THEN
    RAISE EXCEPTION 'Annonce introuvable' USING ERRCODE = '23503';
  END IF;

  SELECT coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', r.id,
        'reason', r.reason,
        'message', r.message,
        'status', r.status::text,
        'created_at', r.created_at,
        'report_source', r.report_source,
        'reporter_user_id', r.reporter_user_id
      )
      ORDER BY r.created_at DESC
    ),
    '[]'::jsonb
  )
  INTO v_reports
  FROM public.reports AS r
  WHERE r.listing_id = p_listing_id;

  SELECT coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', e.id,
        'action_type', e.action_type,
        'status_before', e.status_before::text,
        'status_after', e.status_after::text,
        'reason_code', e.reason_code,
        'justification', e.justification,
        'created_at', e.created_at,
        'action_source', e.action_source
      )
      ORDER BY e.created_at DESC
    ),
    '[]'::jsonb
  )
  INTO v_events
  FROM public.listing_moderation_events AS e
  WHERE e.listing_id = p_listing_id;

  SELECT jsonb_build_object(
    'reason_code', e.reason_code,
    'status_before', e.status_before::text,
    'created_at', e.created_at
  )
  INTO v_suspend
  FROM public.listing_moderation_events AS e
  WHERE e.listing_id = p_listing_id AND e.action_type = 'suspend'
  ORDER BY e.created_at DESC
  LIMIT 1;

  SELECT li.url
  INTO v_thumb
  FROM public.listing_images AS li
  WHERE li.listing_id = p_listing_id
  ORDER BY li.sort_order ASC NULLS LAST, li.created_at ASC
  LIMIT 1;

  RETURN jsonb_build_object(
    'listing', v_listing,
    'reports', v_reports,
    'moderation_events', v_events,
    'last_suspend', v_suspend,
    'primary_image_path', v_thumb
  );
END;
$$;

REVOKE ALL ON FUNCTION public.admin_grant_listing_moderator(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_grant_listing_moderator(text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_grant_listing_moderator(text, text) TO authenticator;

REVOKE ALL ON FUNCTION public.admin_revoke_listing_moderator(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_revoke_listing_moderator(text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_revoke_listing_moderator(text, text) TO authenticator;

REVOKE ALL ON FUNCTION public.admin_close_reports_without_sanction(uuid, uuid[], text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_close_reports_without_sanction(uuid, uuid[], text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_close_reports_without_sanction(uuid, uuid[], text, text) TO authenticator;

REVOKE ALL ON FUNCTION public.admin_moderation_queue_grouped(boolean, integer, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_moderation_queue_grouped(boolean, integer, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_moderation_queue_grouped(boolean, integer, integer) TO authenticator;

REVOKE ALL ON FUNCTION public.admin_get_listing_moderation_detail(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_get_listing_moderation_detail(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_get_listing_moderation_detail(uuid) TO authenticator;

COMMIT;