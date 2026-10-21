-- ═══════════════════════════════════════════════════════════════════
-- 0089  Print-job robustness — outages, crashed devices, uncertain slips
-- ═══════════════════════════════════════════════════════════════════
-- Measured 2026-10-12 (6 simulated devices against the real RPCs):
--   * After a 90 s printer outage the OLDEST slips printed 20-48 s after the
--     printer was back, after newer ones: each job carried its own retry wait
--     (0077, up to 60 s) although the printer was working again.
--   * A device that crashed while holding a claim blocked that printer for
--     every device for ~120 s (the hard-coded 2-minute takeover).
--   * maybe_printed slips (sent, never confirmed) stayed parked forever.
--
--   * print_job_policy (app_config, store-wide) holds the tunables below. The
--     defaults keep today's behaviour except the shorter retry cap.
--   * Backoff capped at maxRetrySeconds (default 15, was 60).
--   * complete_print_job: a printer that just printed is working — its other
--     retrying jobs (attempts > 0) become claimable at once, oldest first. Jobs
--     with attempts = 0 keep their next_attempt_at: that is the perOrder merge
--     window (0084) / summary hold (0087), not a retry wait.
--   * touch_print_jobs: heartbeat from the printing device (refreshes
--     claimed_at), so the takeover can be shortened safely. claim_print_jobs
--     and print_queue_summary read takeoverSeconds (default 120 = unchanged).
--     Lower it only once every device runs a build that sends heartbeats.
--   * maybePrinted policy: 'off' (park, as before) | 'alert' (park; apps show
--     an alert with Reprint / Dismiss via resolve_maybe_printed) | 'reprint'
--     (reclaimable after reprintAfterSeconds, only while younger than
--     reprintMaxAgeMinutes; maybe_printed stays TRUE on the claimed row so the
--     slip carries a REPRINT banner).
--   * Hygiene: the (status, next_attempt_at) index 0077 meant to create (its
--     name was already taken by 0063), an index on sales_order_id, the
--     customization lookup now uses the order_item_id index, print_job back
--     in realtime.
--
-- Requires 0077 and 0087. Idempotent. Applied MANUALLY (see consolidator-migrations-manual).

-- ── Policy ───────────────────────────────────────────────────────
INSERT INTO app_config (key, value)
VALUES ('print_job_policy', jsonb_build_object(
  'maxRetrySeconds',      15,
  'takeoverSeconds',      120,
  'maybePrinted',         'off',
  'reprintAfterSeconds',  60,
  'reprintMaxAgeMinutes', 15))
ON CONFLICT (key) DO NOTHING;

CREATE OR REPLACE FUNCTION print_job_policy_int(p_key TEXT, p_default INTEGER)
RETURNS INTEGER
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(
    (SELECT CASE WHEN (value->>p_key) ~ '^\d+$' THEN (value->>p_key)::int END
       FROM app_config WHERE key = 'print_job_policy'),
    p_default);
$$;

CREATE OR REPLACE FUNCTION print_job_policy_text(p_key TEXT, p_default TEXT)
RETURNS TEXT
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(
    (SELECT NULLIF(btrim(value->>p_key), '') FROM app_config WHERE key = 'print_job_policy'),
    p_default);
$$;
GRANT EXECUTE ON FUNCTION print_job_policy_int(TEXT, INTEGER) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION print_job_policy_text(TEXT, TEXT) TO anon, authenticated;

-- Automatic reprints of a maybe-printed slip: at most one, then it stays
-- parked for a person (a printer that never confirms must not loop).
ALTER TABLE print_job ADD COLUMN IF NOT EXISTS auto_reprints INTEGER NOT NULL DEFAULT 0;

-- ── Backoff (0077 + cap + maybe-printed reprint timer) ───────────
CREATE OR REPLACE FUNCTION print_job_schedule_retry()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF NEW.maybe_printed AND NEW.status = 'failed' AND OLD.status = 'printing' THEN
    -- Parked as "may have printed": the policy decides if/when it reprints.
    NEW.next_attempt_at := now() + make_interval(
      secs => print_job_policy_int('reprintAfterSeconds', 60));
  ELSIF NEW.status IN ('pending', 'failed') AND OLD.status = 'printing' THEN
    IF NEW.attempts > OLD.attempts THEN
      NEW.next_attempt_at := now() + make_interval(
        secs => least(2 * power(2, least(NEW.attempts, 10) - 1),
                      print_job_policy_int('maxRetrySeconds', 15)));
    ELSE
      NEW.next_attempt_at := NULL;
    END IF;
  ELSIF NEW.status = 'done' THEN
    NEW.next_attempt_at := NULL;
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS print_job_schedule_retry ON print_job;
CREATE TRIGGER print_job_schedule_retry
  BEFORE UPDATE ON print_job
  FOR EACH ROW EXECUTE FUNCTION print_job_schedule_retry();

-- ── Indexes ──────────────────────────────────────────────────────
CREATE INDEX IF NOT EXISTS idx_print_job_retry_open
  ON print_job (status, next_attempt_at)
  WHERE status IN ('pending', 'printing', 'failed');
CREATE INDEX IF NOT EXISTS idx_print_job_sales_order
  ON print_job (sales_order_id);

-- ── Claim (0077 + policy takeover + maybe-printed reprint) ───────
CREATE OR REPLACE FUNCTION claim_print_jobs(
  p_client_id         TEXT,
  p_printer_names     TEXT[],
  p_limit             INTEGER DEFAULT 10,
  p_printer_addresses TEXT[]  DEFAULT NULL,
  p_per_printer       INTEGER DEFAULT NULL,
  p_any_network       BOOLEAN DEFAULT FALSE,
  p_skip_addresses    TEXT[]  DEFAULT NULL
)
RETURNS SETOF print_job
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_addresses TEXT[];
  v_skip      TEXT[];
  v_keys      TEXT[];
  v_locked    TEXT[] := '{}';
  v_key       TEXT;
  v_takeover  INTERVAL := make_interval(secs => greatest(print_job_policy_int('takeoverSeconds', 120), 15));
  v_reprint   BOOLEAN  := print_job_policy_text('maybePrinted', 'off') = 'reprint';
  v_max_age   INTERVAL := make_interval(mins => print_job_policy_int('reprintMaxAgeMinutes', 15));
BEGIN
  SELECT array_agg(DISTINCT a) INTO v_addresses
    FROM (SELECT normalize_printer_address(x) AS a
            FROM unnest(COALESCE(p_printer_addresses, '{}'::text[])) x) s
   WHERE a IS NOT NULL;

  SELECT COALESCE(array_agg(DISTINCT a), '{}') INTO v_skip
    FROM (SELECT normalize_printer_address(x) AS a
            FROM unnest(COALESCE(p_skip_addresses, '{}'::text[])) x) s
   WHERE a IS NOT NULL;

  -- 1. Printers with claimable work for this caller.
  SELECT array_agg(DISTINCT COALESCE(j.printer_address, j.printer_name)) INTO v_keys
    FROM print_job j
   WHERE (
           j.target_client_id = p_client_id
           OR (j.target_client_id IS NULL AND j.printer_name = ANY (p_printer_names))
           OR (j.printer_address IS NOT NULL AND j.printer_address = ANY (v_addresses))
           OR (p_any_network AND j.printer_address IS NOT NULL)
         )
     AND (j.printer_address IS NULL OR NOT (j.printer_address = ANY (v_skip)))
     AND (
           j.status = 'pending'
           OR (j.status = 'failed' AND NOT j.maybe_printed)
           OR (j.status = 'failed' AND j.maybe_printed AND v_reprint AND j.auto_reprints < 1
               AND j.created_at >= now() - v_max_age)
           OR (j.status = 'printing' AND j.claimed_at < now() - v_takeover)
         )
     AND (j.next_attempt_at IS NULL OR j.next_attempt_at <= now());

  IF v_keys IS NULL THEN
    RETURN;
  END IF;

  -- 2. One claimer per printer (see 0076).
  FOREACH v_key IN ARRAY v_keys LOOP
    IF pg_try_advisory_xact_lock(hashtext('print_job:' || v_key)) THEN
      v_locked := v_locked || v_key;
    END IF;
  END LOOP;

  IF cardinality(v_locked) = 0 THEN
    RETURN;
  END IF;

  -- 3. Fresh snapshot: skip printers another device is actively printing.
  RETURN QUERY
  WITH busy AS (
    SELECT DISTINCT COALESCE(b.printer_address, b.printer_name) AS k
      FROM print_job b
     WHERE b.status = 'printing'
       AND b.claimed_by IS DISTINCT FROM p_client_id
       AND b.claimed_at >= now() - v_takeover
       AND COALESCE(b.printer_address, b.printer_name) = ANY (v_locked)
  ),
  candidates AS (
    SELECT j.id,
           row_number() OVER (
             PARTITION BY COALESCE(j.printer_address, j.printer_name)
             ORDER BY j.id
           ) AS rn
      FROM print_job j
     WHERE COALESCE(j.printer_address, j.printer_name) = ANY (v_locked)
       AND COALESCE(j.printer_address, j.printer_name) NOT IN (SELECT k FROM busy)
       AND (
             j.target_client_id = p_client_id
             OR (j.target_client_id IS NULL AND j.printer_name = ANY (p_printer_names))
             OR (j.printer_address IS NOT NULL AND j.printer_address = ANY (v_addresses))
             OR (p_any_network AND j.printer_address IS NOT NULL)
           )
       AND (
             j.status = 'pending'
             OR (j.status = 'failed' AND NOT j.maybe_printed)
             OR (j.status = 'failed' AND j.maybe_printed AND v_reprint AND j.auto_reprints < 1
                 AND j.created_at >= now() - v_max_age)
             OR (j.status = 'printing' AND j.claimed_at < now() - v_takeover)
           )
       AND (j.next_attempt_at IS NULL OR j.next_attempt_at <= now())
  ),
  claimable AS (
    SELECT j.id
      FROM print_job j
     WHERE j.id IN (SELECT c.id FROM candidates c
                     WHERE p_per_printer IS NULL OR c.rn <= p_per_printer)
       AND (
             j.status = 'pending'
             OR (j.status = 'failed' AND NOT j.maybe_printed)
             OR (j.status = 'failed' AND j.maybe_printed AND v_reprint AND j.auto_reprints < 1
                 AND j.created_at >= now() - v_max_age)
             OR (j.status = 'printing' AND j.claimed_at < now() - v_takeover)
           )
       AND (j.next_attempt_at IS NULL OR j.next_attempt_at <= now())
     ORDER BY j.id
     LIMIT p_limit
     FOR UPDATE SKIP LOCKED
  )
  UPDATE print_job j
     SET auto_reprints = j.auto_reprints + CASE WHEN j.status = 'failed' AND j.maybe_printed THEN 1 ELSE 0 END,
         status     = 'printing',
         claimed_by = p_client_id,
         claimed_at = now()
    FROM claimable c
   WHERE j.id = c.id
  RETURNING j.*;
END $$;
GRANT EXECUTE ON FUNCTION claim_print_jobs(TEXT, TEXT[], INTEGER, TEXT[], INTEGER, BOOLEAN, TEXT[]) TO anon, authenticated;

-- ── Complete (0076 + wake the printer's retrying jobs) ───────────
CREATE OR REPLACE FUNCTION complete_print_job(
  p_id        BIGINT,
  p_client_id TEXT DEFAULT NULL
)
RETURNS SETOF print_job
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_job print_job%ROWTYPE;
BEGIN
  UPDATE print_job
     SET status        = 'done',
         printed_at    = now(),
         last_error    = NULL,
         maybe_printed = FALSE
   WHERE id = p_id
     AND (p_client_id IS NULL OR claimed_by = p_client_id)
  RETURNING * INTO v_job;

  IF v_job.id IS NULL THEN
    RETURN;
  END IF;

  -- The printer just took a slip, so it works: its retrying jobs go now, in
  -- id order, instead of each waiting out its own backoff.
  UPDATE print_job j
     SET next_attempt_at = NULL
   WHERE COALESCE(j.printer_address, j.printer_name)
         = COALESCE(v_job.printer_address, v_job.printer_name)
     AND j.status IN ('pending', 'failed')
     AND NOT j.maybe_printed
     AND j.attempts > 0
     AND j.next_attempt_at > now();

  RETURN NEXT v_job;
END $$;
GRANT EXECUTE ON FUNCTION complete_print_job(BIGINT, TEXT) TO anon, authenticated;

-- ── Heartbeat ────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION touch_print_jobs(
  p_ids       BIGINT[],
  p_client_id TEXT
)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_count INTEGER;
BEGIN
  UPDATE print_job
     SET claimed_at = now()
   WHERE id = ANY (p_ids)
     AND status = 'printing'
     AND claimed_by = p_client_id;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END $$;
GRANT EXECUTE ON FUNCTION touch_print_jobs(BIGINT[], TEXT) TO anon, authenticated;

-- ── Resolve uncertain slips (alert UI) ───────────────────────────
-- Reprint: back to pending; maybe_printed stays TRUE so the slip prints with a
-- REPRINT banner (complete clears it). Dismiss: done, nothing printed.
CREATE OR REPLACE FUNCTION resolve_maybe_printed(
  p_ids     BIGINT[],
  p_reprint BOOLEAN
)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_count INTEGER;
BEGIN
  IF p_reprint THEN
    UPDATE print_job
       SET status          = 'pending',
           attempts        = 0,
           claimed_by      = NULL,
           claimed_at      = NULL,
           next_attempt_at = NULL
     WHERE id = ANY (p_ids)
       AND status = 'failed'
       AND maybe_printed;
  ELSE
    UPDATE print_job
       SET status        = 'done',
           printed_at    = now(),
           maybe_printed = FALSE,
           last_error    = 'dismissed'
     WHERE id = ANY (p_ids)
       AND status = 'failed'
       AND maybe_printed;
  END IF;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END $$;
GRANT EXECUTE ON FUNCTION resolve_maybe_printed(BIGINT[], BOOLEAN) TO anon, authenticated;

-- ── Queue summary (0077 + policy takeover) ───────────────────────
DROP FUNCTION IF EXISTS print_queue_summary();

CREATE OR REPLACE FUNCTION print_queue_summary()
RETURNS TABLE (
  printer_name          TEXT,
  printer_address       TEXT,
  pending               INTEGER,
  printing              INTEGER,
  stuck                 INTEGER,
  failed                INTEGER,
  maybe_printed         INTEGER,
  retrying              INTEGER,
  oldest_pending_at     TIMESTAMPTZ,
  oldest_failing_since  TIMESTAMPTZ,
  last_error            TEXT
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  WITH p AS (
    SELECT make_interval(secs => greatest(print_job_policy_int('takeoverSeconds', 120), 15)) AS takeover
  )
  SELECT j.printer_name,
         max(j.printer_address),
         (count(*) FILTER (WHERE j.status = 'pending'))::int,
         (count(*) FILTER (WHERE j.status = 'printing'
                             AND j.claimed_at >= now() - p.takeover))::int,
         (count(*) FILTER (WHERE j.status = 'printing'
                             AND j.claimed_at <  now() - p.takeover))::int,
         (count(*) FILTER (WHERE j.status = 'failed' AND NOT j.maybe_printed))::int,
         (count(*) FILTER (WHERE j.status = 'failed' AND j.maybe_printed))::int,
         (count(*) FILTER (WHERE j.status = 'pending' AND j.attempts > 0))::int,
         min(j.created_at) FILTER (WHERE j.status = 'pending'),
         min(j.created_at) FILTER (WHERE j.attempts > 0 AND NOT j.maybe_printed),
         (array_agg(j.last_error ORDER BY j.id DESC)
            FILTER (WHERE j.last_error IS NOT NULL))[1]
    FROM print_job j, p
   WHERE j.status IN ('pending', 'printing', 'failed')
   GROUP BY j.printer_name, p.takeover;
$$;
GRANT EXECUTE ON FUNCTION print_queue_summary() TO anon, authenticated;

-- ── Customization lookup (0087 body, index-friendly lookup) ──────
CREATE OR REPLACE FUNCTION print_job_fill_customization()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
  v_orders  JSONB;
  v_out     JSONB := '[]'::jsonb;
  v_line    JSONB;
  v_cust    TEXT;
  v_parts   TEXT[];
  v_group   RECORD;
  v_opts    JSONB;
  v_opt     JSONB;
  v_bc      TEXT;
  v_zone_id BIGINT;
  v_zone_ok BOOLEAN := false;
  v_p       RECORD;
  v_any     BOOLEAN := EXISTS (SELECT 1 FROM option_values WHERE print_on_item_printer = 1);
BEGIN
  v_orders := NEW.payload->'orders';
  IF v_orders IS NULL OR jsonb_typeof(v_orders) <> 'array' THEN
    RETURN NEW;
  END IF;

  FOR v_line IN SELECT * FROM jsonb_array_elements(v_orders) LOOP
    -- Numeric id compared as a number so the order_item_id index is used
    -- (0085-0087 compared order_item_id::text, a sequential scan per line).
    IF NOT (v_line ? 'customization') AND (v_line->>'orderItemId') ~ '^\d+$' THEN
      SELECT s.customization INTO v_cust
        FROM sales_order_item s
       WHERE s.order_item_id = (v_line->>'orderItemId')::bigint;
      IF v_cust IS NOT NULL AND btrim(v_cust) NOT IN ('', '{}', 'null') THEN
        -- Mark options that also print on another station (0087). Unflagged
        -- stores skip this entirely and keep the 0085 behavior.
        IF v_any THEN
          BEGIN
            IF NOT v_zone_ok THEN
              SELECT z.o_zone_id INTO v_zone_id
                FROM resolve_print_zone((NEW.payload->>'tableId')::bigint) z;
              v_zone_ok := true;
            END IF;
            -- json (not jsonb) keeps the stored group order; jsonb would sort
            -- the group keys. Rebuilt as text in the original order.
            v_parts := ARRAY[]::text[];
            FOR v_group IN SELECT * FROM json_each(v_cust::json) LOOP
              v_opts := '[]'::jsonb;
              IF json_typeof(v_group.value) = 'array' THEN
                FOR v_opt IN SELECT * FROM jsonb_array_elements(v_group.value::jsonb) LOOP
                  v_bc := COALESCE(v_opt->>'productBarcode', v_opt->>'barcode');
                  IF v_bc IS NOT NULL AND EXISTS (SELECT 1 FROM option_values
                                                  WHERE barcode = v_bc AND print_on_item_printer = 1) THEN
                    v_p := NULL;
                    SELECT * INTO v_p FROM slip_item_printer(v_zone_id, v_bc);
                    IF v_p.o_slot IS NOT NULL AND v_p.o_slot IS DISTINCT FROM v_line->>'assignedPrinter' THEN
                      v_opt := v_opt || jsonb_build_object(
                        'productName', COALESCE(v_opt->>'productName', v_bc) || ' -> ' || v_p.o_label);
                    END IF;
                  END IF;
                  v_opts := v_opts || jsonb_build_array(v_opt);
                END LOOP;
                v_parts := v_parts || (to_json(v_group.key)::text || ':' || v_opts::text);
              ELSE
                v_parts := v_parts || (to_json(v_group.key)::text || ':' || v_group.value::text);
              END IF;
            END LOOP;
            v_cust := '{' || array_to_string(v_parts, ',') || '}';
          EXCEPTION WHEN OTHERS THEN
            NULL;  -- keep the unmarked customization
          END;
        END IF;
        v_line := v_line || jsonb_build_object('customization', v_cust);
      END IF;
    END IF;
    v_out := v_out || jsonb_build_array(v_line);
  END LOOP;

  NEW.payload := jsonb_set(NEW.payload, '{orders}', v_out);
  RETURN NEW;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'print_job_fill_customization failed: %', SQLERRM;
  RETURN NEW;
END;
$$;

-- ── Realtime: workers wake on insert (0075) ──────────────────────
DO $$
BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE print_job;
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

NOTIFY pgrst, 'reload schema';
