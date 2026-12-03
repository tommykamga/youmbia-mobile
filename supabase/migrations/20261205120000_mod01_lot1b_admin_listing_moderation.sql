-- MOD-01 LOT 1B — Actions administratives suspend / réactiver + audit append-only + outbox LOT 3.
-- Réutilise is_admin() et guard_listing_lifecycle_owner (V5-02A). Aucun MCC, aucun Resend.
BEGIN;

CREATE OR REPLACE FUNCTION public.mod01_moderation_reason_allowed(
  p_reason_code text,
  p_justification text
)
RETURNS boolean
LANGUAGE plpgsql
IMMUTABLE
SET search_path = ''
AS $$
DECLARE
  v_code text;
BEGIN
  v_code := upper(trim(coalesce(p_reason_code, '')));
  IF v_code = '' THEN
    RETURN false;
  END IF;
  IF v_code NOT IN (
    'PROHIBITED_ITEM',
    'FRAUD',
    'COUNTERFEIT',
    'INAPPROPRIATE_CONTENT',
    'SPAM_DUPLICATE',
    'MISLEADING_CONTENT',
    'WRONG_CATEGORY',
    'IRRELEVANT_CONTENT',
    'PRIVACY_VIOLATION',
    'OTHER_POLICY_VIOLATION'
  ) THEN
    RETURN false;
  END IF;
  IF v_code = 'OTHER_POLICY_VIOLATION'
    AND char_length(trim(coalesce(p_justification, ''))) < 10 THEN
    RETURN false;
  END IF;
  RETURN true;
END;
$$;

CREATE TABLE IF NOT EXISTS public.listing_moderation_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  listing_id uuid NOT NULL REFERENCES public.listings (id) ON DELETE CASCADE,
  action_type text NOT NULL CHECK (action_type IN ('suspend', 'reactivate')),
  status_before public.listing_status NOT NULL,
  status_after public.listing_status NOT NULL,
  reason_code text NOT NULL,
  justification text,
  actor_admin_id uuid NOT NULL REFERENCES auth.users (id),
  created_at timestamptz NOT NULL DEFAULT now(),
  action_source text NOT NULL DEFAULT 'admin_rpc'
    CHECK (action_source IN ('admin_rpc', 'legacy_web', 'system_future')),
  linked_report_ids uuid[] NOT NULL DEFAULT '{}'::uuid[],
  idempotency_key uuid,
  idempotency_payload_hash text,
  CONSTRAINT listing_moderation_events_idempotency_uq UNIQUE (actor_admin_id, idempotency_key)
);

CREATE INDEX IF NOT EXISTS listing_moderation_events_listing_id_idx
  ON public.listing_moderation_events (listing_id, created_at DESC);

COMMENT ON TABLE public.listing_moderation_events IS
  'Journal append-only des sanctions admin (MOD-01). actor_admin_id = auth admin réel.';

ALTER TABLE public.listing_moderation_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.listing_moderation_events FROM PUBLIC;
REVOKE ALL ON TABLE public.listing_moderation_events FROM anon;
REVOKE ALL ON TABLE public.listing_moderation_events FROM authenticated;
REVOKE ALL ON TABLE public.listing_moderation_events FROM service_role;

CREATE OR REPLACE FUNCTION public.prevent_listing_moderation_events_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  RAISE EXCEPTION 'listing moderation audit is append-only' USING ERRCODE = '42501';
END;
$$;

DROP TRIGGER IF EXISTS trg_listing_moderation_events_immutable ON public.listing_moderation_events;
CREATE TRIGGER trg_listing_moderation_events_immutable
  BEFORE UPDATE OR DELETE ON public.listing_moderation_events
  FOR EACH ROW
  EXECUTE FUNCTION public.prevent_listing_moderation_events_mutation();

CREATE TABLE IF NOT EXISTS public.listing_moderation_notify_outbox (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  moderation_event_id uuid NOT NULL REFERENCES public.listing_moderation_events (id) ON DELETE CASCADE,
  notification_type text NOT NULL CHECK (notification_type IN ('listing_suspended', 'listing_reactivated')),
  recipient_user_id uuid NOT NULL REFERENCES auth.users (id) ON DELETE CASCADE,
  locale text,
  payload jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  delivery_status text NOT NULL DEFAULT 'pending'
    CHECK (delivery_status IN ('pending', 'sent', 'skipped'))
);

COMMENT ON TABLE public.listing_moderation_notify_outbox IS
  'Outbox LOT 3 — aucun envoi dans LOT 1B.';

ALTER TABLE public.listing_moderation_notify_outbox ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.listing_moderation_notify_outbox FROM PUBLIC;
REVOKE ALL ON TABLE public.listing_moderation_notify_outbox FROM anon;
REVOKE ALL ON TABLE public.listing_moderation_notify_outbox FROM authenticated;
REVOKE ALL ON TABLE public.listing_moderation_notify_outbox FROM service_role;

CREATE OR REPLACE FUNCTION public.mod01_moderation_payload_hash(
  p_listing_id uuid,
  p_action text,
  p_reason_code text,
  p_justification text,
  p_report_ids uuid[]
)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = ''
AS $$
  SELECT md5(
    concat_ws(
      '|',
      p_listing_id::text,
      p_action,
      upper(trim(p_reason_code)),
      coalesce(trim(p_justification), ''),
      coalesce(array_to_string(p_report_ids, ','), '')
    )
  );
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
  IF v_actor IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin requis' USING ERRCODE = '42501';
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
  IF v_actor IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin requis' USING ERRCODE = '42501';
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
  'Suspension admin (MOD-01 1B). is_admin() obligatoire. Motif obligatoire.';

COMMENT ON FUNCTION public.admin_reactivate_listing(uuid, text, uuid, public.listing_status) IS
  'Réactivation admin réservée. Justification obligatoire.';

REVOKE ALL ON FUNCTION public.admin_suspend_listing(uuid, text, text, uuid[], uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_suspend_listing(uuid, text, text, uuid[], uuid) FROM anon;
GRANT EXECUTE ON FUNCTION public.admin_suspend_listing(uuid, text, text, uuid[], uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_suspend_listing(uuid, text, text, uuid[], uuid) TO authenticator;

REVOKE ALL ON FUNCTION public.admin_reactivate_listing(uuid, text, uuid, public.listing_status) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_reactivate_listing(uuid, text, uuid, public.listing_status) FROM anon;
GRANT EXECUTE ON FUNCTION public.admin_reactivate_listing(uuid, text, uuid, public.listing_status) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_reactivate_listing(uuid, text, uuid, public.listing_status) TO authenticator;

COMMIT;