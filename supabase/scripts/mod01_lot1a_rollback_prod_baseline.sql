-- Rollback QA ONLY — restore pre-LOT1A RPC shape (for rollback drill, not for PROD apply).
BEGIN;
CREATE OR REPLACE FUNCTION public.create_system_report_for_listing(
  p_listing_id uuid,
  p_reason text,
  p_message text DEFAULT NULL::text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
begin
  if p_listing_id is null or trim(coalesce(p_reason, '')) = '' then
    return;
  end if;
  delete from public.reports
  where listing_id = p_listing_id and reporter_user_id is null;
  insert into public.reports (listing_id, reporter_user_id, reason, message, status)
  values (p_listing_id, null, trim(p_reason), nullif(trim(p_message), ''));
end;
$$;
REVOKE ALL ON FUNCTION public.create_system_report_for_listing(uuid, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.create_system_report_for_listing(uuid, text, text) TO PUBLIC;
GRANT EXECUTE ON FUNCTION public.create_system_report_for_listing(uuid, text, text) TO anon;
GRANT EXECUTE ON FUNCTION public.create_system_report_for_listing(uuid, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_system_report_for_listing(uuid, text, text) TO service_role;
COMMIT;