-- MOD-01 LOT 2 — report_status n'inclut pas 'pending' (alignement enum).
BEGIN;

CREATE OR REPLACE FUNCTION public.admin_moderation_dashboard_stats(p_period_days integer DEFAULT 30)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_days integer;
BEGIN
  IF NOT public.is_listing_moderator() THEN
    RAISE EXCEPTION 'Modérateur requis' USING ERRCODE = '42501';
  END IF;
  v_days := greatest(1, least(coalesce(p_period_days, 30), 365));
  RETURN jsonb_build_object(
    'open_reports',
    (SELECT count(*)::bigint FROM public.reports AS r WHERE r.status = 'open'::public.report_status),
    'listings_to_review',
    (SELECT count(DISTINCT r.listing_id)::bigint
     FROM public.reports AS r
     WHERE r.status = 'open'::public.report_status AND r.listing_id IS NOT NULL),
    'suspended_listings',
    (SELECT count(*)::bigint FROM public.listings AS l WHERE l.status = 'suspended'::public.listing_status),
    'moderation_actions_period',
    (SELECT count(*)::bigint
     FROM public.listing_moderation_events AS e
     WHERE e.created_at >= (now() - make_interval(days => v_days)))
  );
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
    WHERE r.listing_id = p_listing_id AND r.status = 'open'::public.report_status;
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
      count(*) FILTER (WHERE r.status = 'open'::public.report_status)::bigint AS open_report_count,
      array_agg(DISTINCT r.reason) AS distinct_reasons,
      array_agg(DISTINCT r.report_source) AS report_sources,
      max(r.created_at) AS last_report_at
    FROM public.reports AS r
    WHERE r.listing_id IS NOT NULL
      AND (NOT p_only_open OR r.status = 'open'::public.report_status)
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

COMMIT;