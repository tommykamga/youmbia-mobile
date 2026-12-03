-- Rollback LOT 2 (QA). Appliquer uniquement après validation opérationnelle.
BEGIN;
DROP TRIGGER IF EXISTS listings_mod01_moderation_status_guard ON public.listings;
DROP FUNCTION IF EXISTS public.guard_listing_mod01_moderation_status();
DROP FUNCTION IF EXISTS public.admin_list_moderation_events(integer, integer, uuid);
DROP FUNCTION IF EXISTS public.admin_moderation_dashboard_stats(integer);
DROP FUNCTION IF EXISTS public.is_listing_moderator();
DROP TABLE IF EXISTS public.listing_moderators;
-- Restaurer les RPC 1B : réappliquer la migration 20261205120000 (CREATE OR REPLACE sans is_listing_moderator).
COMMIT;