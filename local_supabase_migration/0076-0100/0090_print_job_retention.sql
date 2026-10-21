-- ═══════════════════════════════════════════════════════════════════
-- 0090  Print-job retention — keep 7 days, server-side, no cron needed
-- ═══════════════════════════════════════════════════════════════════
-- print_job is a queue, but nothing ever emptied it: purge_print_jobs (0063)
-- only runs where pg_cron is installed, which most stores don't have, and the
-- devices don't call it (a device-side cleanup was considered and dropped).
--
--   * purge_print_jobs(p_keep_days) now removes EVERY job created more than
--     p_keep_days ago, whatever its status (0063 removed only 'done'): a slip
--     still pending / failed / parked after a week will never be wanted.
--   * print_job_retention holds keep_days (default 7) and when the last purge
--     ran. A statement trigger on print_job runs the purge at most once a day,
--     piggybacking on normal order traffic. Every other insert pays one
--     single-row read; an advisory lock lets only one transaction purge, so
--     concurrent order saves never wait on each other.
--   * The first purge runs here, so the daily ones only remove about a day of
--     rows (indexed on created_at).
--   * Where pg_cron exists, 0063's nightly job keeps running too; both purges
--     are idempotent.
--
-- Change the window:  UPDATE print_job_retention SET keep_days = 14;
-- Run it now:         SELECT purge_print_jobs();
--
-- Requires 0063. Idempotent. Applied MANUALLY (see consolidator-migrations-manual).

CREATE TABLE IF NOT EXISTS print_job_retention (
  id            BOOLEAN PRIMARY KEY DEFAULT TRUE CHECK (id),
  keep_days     INTEGER NOT NULL DEFAULT 7 CHECK (keep_days >= 1),
  last_purge_at TIMESTAMPTZ
);
INSERT INTO print_job_retention (id) VALUES (TRUE) ON CONFLICT (id) DO NOTHING;

CREATE INDEX IF NOT EXISTS idx_print_job_created_at ON print_job (created_at);

-- ── Purge (0063, now every status) ───────────────────────────────
-- NULL keep days = the configured window.
DROP FUNCTION IF EXISTS purge_print_jobs(INTEGER);

CREATE OR REPLACE FUNCTION purge_print_jobs(p_keep_days INTEGER DEFAULT NULL)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_keep  INTEGER := COALESCE(p_keep_days,
                              (SELECT keep_days FROM print_job_retention WHERE id),
                              7);
  v_count INTEGER;
BEGIN
  DELETE FROM print_job
   WHERE created_at < now() - make_interval(days => greatest(v_keep, 1));
  GET DIAGNOSTICS v_count = ROW_COUNT;
  UPDATE print_job_retention SET last_purge_at = now() WHERE id;
  RETURN v_count;
END $$;
-- Supabase grants every new function to PUBLIC and anon by default; devices
-- hold the anon key, and this deletes rows, so only the trigger below (it runs
-- as the owner) and signed-in admins may call it.
REVOKE EXECUTE ON FUNCTION purge_print_jobs(INTEGER) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION purge_print_jobs(INTEGER) TO authenticated;

-- ── Daily purge on normal traffic ────────────────────────────────
CREATE OR REPLACE FUNCTION print_job_retention_tick()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  -- Cheap check first; the lock only when a purge is actually due, and only
  -- one transaction gets it (the others carry on without waiting).
  IF EXISTS (SELECT 1 FROM print_job_retention
              WHERE id AND (last_purge_at IS NULL OR last_purge_at < now() - INTERVAL '1 day'))
     AND pg_try_advisory_xact_lock(hashtext('print_job_retention')) THEN
    PERFORM purge_print_jobs(NULL);
  END IF;
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  -- Never fail an order save over housekeeping.
  RAISE WARNING 'print_job_retention_tick failed: %', SQLERRM;
  RETURN NULL;
END $$;
REVOKE EXECUTE ON FUNCTION print_job_retention_tick() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS print_job_retention_tick ON print_job;
CREATE TRIGGER print_job_retention_tick
  AFTER INSERT ON print_job
  FOR EACH STATEMENT EXECUTE FUNCTION print_job_retention_tick();

-- Keep 0063's nightly cron job (where pg_cron exists) on the new signature.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.unschedule(jobid) FROM cron.job WHERE jobname = 'purge-print-jobs';
    PERFORM cron.schedule('purge-print-jobs', '15 4 * * *', 'SELECT purge_print_jobs()');
  END IF;
END $$;

-- First purge now, so the daily ones stay small.
SELECT purge_print_jobs();

NOTIFY pgrst, 'reload schema';
