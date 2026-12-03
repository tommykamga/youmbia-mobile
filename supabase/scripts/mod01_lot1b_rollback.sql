-- MOD-01 LOT 1B rollback (QA). Ne supprime pas les lignes listing_moderation_events existantes.
\set ON_ERROR_STOP on
BEGIN;

DROP FUNCTION IF EXISTS public.admin_reactivate_listing(uuid, text, uuid, public.listing_status);
DROP FUNCTION IF EXISTS public.admin_suspend_listing(uuid, text, text, uuid[], uuid);
DROP FUNCTION IF EXISTS public.mod01_moderation_payload_hash(uuid, text, text, text, uuid[]);
DROP FUNCTION IF EXISTS public.mod01_moderation_reason_allowed(text, text);

DROP TRIGGER IF EXISTS trg_listing_moderation_events_immutable ON public.listing_moderation_events;
DROP FUNCTION IF EXISTS public.prevent_listing_moderation_events_mutation();
DROP TABLE IF EXISTS public.listing_moderation_notify_outbox;
DROP TABLE IF EXISTS public.listing_moderation_events;

COMMIT;