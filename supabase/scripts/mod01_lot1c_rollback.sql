-- MOD-01 LOT 1C rollback (QA / staging drill). Réactive l’insert mobile cassé si vue supprimée.
\set ON_ERROR_STOP on
BEGIN;

DROP TRIGGER IF EXISTS listing_reports_instead_of_insert_trg ON public.listing_reports;
DROP VIEW IF EXISTS public.listing_reports;
DROP TRIGGER IF EXISTS reports_before_insert_guard_trg ON public.reports;
DROP FUNCTION IF EXISTS public.listing_reports_legacy_insert();
DROP FUNCTION IF EXISTS public.reports_before_insert_guard();
DROP FUNCTION IF EXISTS public.create_user_report_for_listing(uuid, text, text, text);

ALTER TABLE public.reports DROP CONSTRAINT IF EXISTS reports_report_source_check;
ALTER TABLE public.reports DROP COLUMN IF EXISTS report_source;

COMMIT;