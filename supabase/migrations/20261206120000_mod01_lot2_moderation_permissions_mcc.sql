-- MOD-01 LOT 2 — Permission modération explicite (ADM-06) + blocage UPDATE direct suspend/reactivate (ADM-07).
BEGIN;

CREATE TABLE IF NOT EXISTS public.listing_moderators (
  email text PRIMARY KEY
    REFERENCES public.admin_users (email) ON DELETE CASCADE ON UPDATE CASCADE,
  granted_at timestamptz NOT NULL DEFAULT now(),
  note text
);

COMMENT ON TABLE public.listing_moderators IS
  'Admins habilités modération annonces (MOD-01). Pas de grant automatique à tous les admin_users.';

REVOKE ALL ON TABLE public.listing_moderators FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.is_listing_moderator()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT auth.uid() IS NOT NULL
    AND public.is_admin()
    AND EXISTS (
      SELECT 1
      FROM public.listing_moderators AS m
      WHERE lower(m.email) = lower(auth.jwt() ->> 'email')
    );
$$;

COMMENT ON FUNCTION public.is_listing_moderator() IS
  'ADM-06 : admin + entrée listing_moderators (email JWT).';

REVOKE ALL ON FUNCTION public.is_listing_moderator() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_listing_moderator() TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_listing_moderator() TO authenticator;

CREATE OR REPLACE FUNCTION public.guard_listing_mod01_moderation_status()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF TG_OP <> 'UPDATE' THEN
    RETURN NEW;
  END IF;
  IF NEW.status IS NOT DISTINCT FROM OLD.status THEN
    RETURN NEW;
  END IF;
  IF NEW.status = 'suspended'::public.listing_status
     OR OLD.status = 'suspended'::public.listing_status THEN
    IF current_setting('mod01.allow_listing_moderation_status', true) = '1' THEN
      RETURN NEW;
    END IF;
    IF CURRENT_USER IN ('postgres', 'supabase_admin') THEN
      RETURN NEW;
    END IF;
    RAISE EXCEPTION 'Transition suspendue/réactivation : utiliser admin_suspend_listing / admin_reactivate_listing'
      USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.guard_listing_mod01_moderation_status() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS listings_mod01_moderation_status_guard ON public.listings;
CREATE TRIGGER listings_mod01_moderation_status_guard
  BEFORE UPDATE OF status ON public.listings
  FOR EACH ROW
  EXECUTE FUNCTION public.guard_listing_mod01_moderation_status();

CREATE OR REPLACE FUNCTION public.admin_moderation_dashboard_stats(
  p_period_days integer DEFAULT 30
)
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
    (SELECT count(*)::bigint FROM public.reports AS r WHERE r.status IN ('open', 'pending')),
    'listings_to_review',
    (SELECT count(DISTINCT r.listing_id)::bigint
     FROM public.reports AS r
     WHERE r.status IN ('open', 'pending') AND r.listing_id IS NOT NULL),
    'suspended_listings',
    (SELECT count(*)::bigint FROM public.listings AS l WHERE l.status = 'suspended'::public.listing_status),
    'moderation_actions_period',
    (SELECT count(*)::bigint
     FROM public.listing_moderation_events AS e
     WHERE e.created_at >= (now() - make_interval(days => v_days)))
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_list_moderation_events(
  p_limit integer DEFAULT 50,
  p_offset integer DEFAULT 0,
  p_listing_id uuid DEFAULT NULL::uuid
)
RETURNS TABLE (
  id uuid,
  listing_id uuid,
  listing_title text,
  action_type text,
  status_before text,
  status_after text,
  reason_code text,
  justification text,
  actor_admin_id uuid,
  created_at timestamptz,
  action_source text,
  linked_report_ids uuid[]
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
  SELECT
    e.id,
    e.listing_id,
    l.title,
    e.action_type,
    e.status_before::text,
    e.status_after::text,
    e.reason_code,
    e.justification,
    e.actor_admin_id,
    e.created_at,
    e.action_source,
    e.linked_report_ids
  FROM public.listing_moderation_events AS e
  JOIN public.listings AS l ON l.id = e.listing_id
  WHERE p_listing_id IS NULL OR e.listing_id = p_listing_id
  ORDER BY e.created_at DESC
  LIMIT greatest(1, least(coalesce(p_limit, 50), 200))
  OFFSET greatest(coalesce(p_offset, 0), 0);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_suspend_listing(
  p_listing_id uuid,
  p_reason_code text,
  p_justification text DEFAULT NULL::text,
  p_report_ids uuid[] DEFAULT NULL::uuid[],
  p_idempotency_key uuid DEFAULT NULL::uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_actor uuid;
  v_listing public.listings%ROWTYPE;
  v_event_id uuid;
  v_report_ids uuid[];
  v_hash text;
  v_existing public.listing_moderation_events%ROWTYPE;
  v_owner uuid;
BEGIN
  v_actor := auth.uid();
  IF v_actor IS NULL OR NOT public.is_listing_moderator() THEN
    RAISE EXCEPTION 'Modérateur requis' USING ERRCODE = '42501';
  END IF;
  IF p_listing_id IS NULL OR NOT public.mod01_moderation_reason_allowed(p_reason_code, p_justification) THEN
    RAISE EXCEPTION 'Motif invalide' USING ERRCODE = '22023';
  END IF;

  v_report_ids := coalesce(p_report_ids, '{}'::uuid[]);
  v_hash := public.mod01_moderation_payload_hash(
    p_listing_id, 'suspend', p_reason_code, p_justification, v_report_ids
  );

  IF p_idempotency_key IS NOT NULL THEN
    SELECT * INTO v_existing
    FROM public.listing_moderation_events AS e
    WHERE e.actor_admin_id = v_actor AND e.idempotency_key = p_idempotency_key;
    IF FOUND THEN
      IF v_existing.idempotency_payload_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Clé idempotence incompatible' USING ERRCODE = '23505';
      END IF;
      RETURN jsonb_build_object(
        'success', true,
        'idempotent', true,
        'event_id', v_existing.id,
        'listing_id', v_existing.listing_id,
        'status', v_existing.status_after::text
      );
    END IF;
  END IF;

  SELECT * INTO v_listing
  FROM public.listings AS l
  WHERE l.id = p_listing_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Annonce introuvable' USING ERRCODE = '23503';
  END IF;
  IF v_listing.status = 'suspended'::public.listing_status THEN
    RAISE EXCEPTION 'Annonce déjà suspendue' USING ERRCODE = '22023';
  END IF;
  IF v_listing.status NOT IN ('active'::public.listing_status, 'hidden'::public.listing_status) THEN
    RAISE EXCEPTION 'Transition de suspension interdite' USING ERRCODE = '22023';
  END IF;

  IF array_length(v_report_ids, 1) IS NOT NULL THEN
    IF EXISTS (
      SELECT 1
      FROM unnest(v_report_ids) AS rid
      WHERE NOT EXISTS (
        SELECT 1 FROM public.reports AS r
        WHERE r.id = rid AND r.listing_id = p_listing_id
      )
    ) THEN
      RAISE EXCEPTION 'Signalement lié invalide' USING ERRCODE = '23503';
    END IF;
  END IF;

  PERFORM set_config('mod01.allow_listing_moderation_status', '1', true);

  UPDATE public.listings
  SET status = 'suspended'::public.listing_status
  WHERE id = p_listing_id;

  INSERT INTO public.listing_moderation_events (
    listing_id,
    action_type,
    status_before,
    status_after,
    reason_code,
    justification,
    actor_admin_id,
    action_source,
    linked_report_ids,
    idempotency_key,
    idempotency_payload_hash
  )
  VALUES (
    p_listing_id,
    'suspend',
    v_listing.status,
    'suspended',
    upper(trim(p_reason_code)),
    nullif(trim(p_justification), ''),
    v_actor,
    'admin_rpc',
    v_report_ids,
    p_idempotency_key,
    v_hash
  )
  RETURNING id INTO v_event_id;

  v_owner := v_listing.user_id;

  INSERT INTO public.listing_moderation_notify_outbox (
    moderation_event_id,
    notification_type,
    recipient_user_id,
    locale,
    payload
  )
  VALUES (
    v_event_id,
    'listing_suspended',
    v_owner,
    'fr',
    jsonb_build_object(
      'event_id', v_event_id,
      'listing_id', p_listing_id,
      'reason_code', upper(trim(p_reason_code)),
      'justification_admin', nullif(trim(p_justification), ''),
      'status_before', v_listing.status::text
    )
  );

  RETURN jsonb_build_object(
    'success', true,
    'idempotent', false,
    'event_id', v_event_id,
    'listing_id', p_listing_id,
    'status', 'suspended'
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_reactivate_listing(
  p_listing_id uuid,
  p_justification text,
  p_idempotency_key uuid DEFAULT NULL::uuid,
  p_target_status public.listing_status DEFAULT NULL::public.listing_status
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_actor uuid;
  v_listing public.listings%ROWTYPE;
  v_event_id uuid;
  v_hash text;
  v_existing public.listing_moderation_events%ROWTYPE;
  v_restore public.listing_status;
  v_last_suspend public.listing_moderation_events%ROWTYPE;
  v_owner uuid;
BEGIN
  v_actor := auth.uid();
  IF v_actor IS NULL OR NOT public.is_listing_moderator() THEN
    RAISE EXCEPTION 'Modérateur requis' USING ERRCODE = '42501';
  END IF;
  IF char_length(trim(coalesce(p_justification, ''))) < 10 THEN
    RAISE EXCEPTION 'Justification requise' USING ERRCODE = '22023';
  END IF;

  v_hash := public.mod01_moderation_payload_hash(
    p_listing_id, 'reactivate', 'REACTIVATION', p_justification, '{}'::uuid[]
  );

  IF p_idempotency_key IS NOT NULL THEN
    SELECT * INTO v_existing
    FROM public.listing_moderation_events AS e
    WHERE e.actor_admin_id = v_actor AND e.idempotency_key = p_idempotency_key;
    IF FOUND THEN
      IF v_existing.idempotency_payload_hash IS DISTINCT FROM v_hash THEN
        RAISE EXCEPTION 'Clé idempotence incompatible' USING ERRCODE = '23505';
      END IF;
      RETURN jsonb_build_object(
        'success', true,
        'idempotent', true,
        'event_id', v_existing.id,
        'listing_id', v_existing.listing_id,
        'status', v_existing.status_after::text
      );
    END IF;
  END IF;

  SELECT * INTO v_listing
  FROM public.listings AS l
  WHERE l.id = p_listing_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Annonce introuvable' USING ERRCODE = '23503';
  END IF;
  IF v_listing.status IS DISTINCT FROM 'suspended'::public.listing_status THEN
    RAISE EXCEPTION 'Seules les annonces suspendues peuvent être réactivées' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_last_suspend
  FROM public.listing_moderation_events AS e
  WHERE e.listing_id = p_listing_id AND e.action_type = 'suspend'
  ORDER BY e.created_at DESC
  LIMIT 1;

  IF p_target_status IS NOT NULL THEN
    IF p_target_status NOT IN ('active'::public.listing_status, 'hidden'::public.listing_status) THEN
      RAISE EXCEPTION 'Statut cible invalide' USING ERRCODE = '22023';
    END IF;
    v_restore := p_target_status;
  ELSIF FOUND AND v_last_suspend.status_before IN ('active'::public.listing_status, 'hidden'::public.listing_status) THEN
    v_restore := v_last_suspend.status_before;
  ELSE
    v_restore := 'active'::public.listing_status;
  END IF;

  PERFORM set_config('mod01.allow_listing_moderation_status', '1', true);

  UPDATE public.listings
  SET status = v_restore
  WHERE id = p_listing_id;

  INSERT INTO public.listing_moderation_events (
    listing_id,
    action_type,
    status_before,
    status_after,
    reason_code,
    justification,
    actor_admin_id,
    action_source,
    linked_report_ids,
    idempotency_key,
    idempotency_payload_hash
  )
  VALUES (
    p_listing_id,
    'reactivate',
    'suspended',
    v_restore,
    'REACTIVATION',
    nullif(trim(p_justification), ''),
    v_actor,
    'admin_rpc',
    '{}'::uuid[],
    p_idempotency_key,
    v_hash
  )
  RETURNING id INTO v_event_id;

  v_owner := v_listing.user_id;

  INSERT INTO public.listing_moderation_notify_outbox (
    moderation_event_id,
    notification_type,
    recipient_user_id,
    locale,
    payload
  )
  VALUES (
    v_event_id,
    'listing_reactivated',
    v_owner,
    'fr',
    jsonb_build_object(
      'event_id', v_event_id,
      'listing_id', p_listing_id,
      'status_after', v_restore::text,
      'justification_admin', nullif(trim(p_justification), '')
    )
  );

  RETURN jsonb_build_object(
    'success', true,
    'idempotent', false,
    'event_id', v_event_id,
    'listing_id', p_listing_id,
    'status', v_restore::text
  );
END;
$$;

COMMENT ON FUNCTION public.admin_suspend_listing(uuid, text, text, uuid[], uuid) IS
  'Suspension admin (MOD-01). is_listing_moderator() obligatoire.';
COMMENT ON FUNCTION public.admin_reactivate_listing(uuid, text, uuid, public.listing_status) IS
  'Réactivation admin. is_listing_moderator() + justification obligatoire.';

REVOKE ALL ON FUNCTION public.admin_moderation_dashboard_stats(integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_moderation_dashboard_stats(integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_moderation_dashboard_stats(integer) TO authenticator;

REVOKE ALL ON FUNCTION public.admin_list_moderation_events(integer, integer, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_list_moderation_events(integer, integer, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_list_moderation_events(integer, integer, uuid) TO authenticator;

COMMIT;