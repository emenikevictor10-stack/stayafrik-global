-- Keep the scheduled escrow release request pointed at this Supabase project.
DO $$
DECLARE
  existing_job_id bigint;
BEGIN
  SELECT jobid INTO existing_job_id
  FROM cron.job
  WHERE jobname = 'auto-release-escrow-hourly'
  LIMIT 1;

  IF existing_job_id IS NOT NULL THEN
    PERFORM cron.unschedule(existing_job_id);
  END IF;

  PERFORM cron.schedule(
    'auto-release-escrow-hourly',
    '0 * * * *',
    $job$
      SELECT extensions.http_post(
        url := 'https://hihgmvpnznmimqybbrhy.supabase.co/functions/v1/auto-release-escrow',
        headers := '{"Content-Type":"application/json"}'::jsonb,
        body := '{}'::jsonb
      );
    $job$
  );
END;
$$;
