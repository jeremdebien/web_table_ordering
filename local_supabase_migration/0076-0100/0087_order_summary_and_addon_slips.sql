-- 0087_order_summary_and_addon_slips.sql
--
-- Two opt-in slip features. Both are no-ops until configured, so a store that
-- never sets them up prints exactly as before.
--
-- 1. Order Summary Slip (app_config 'order_summary_slip'):
--      {"enabled": true, "printers": [{"slot", "clientId", "label", "copies"}]}
--    One extra slip per configured printer listing EVERY line of a newly placed
--    round (kds batch), whatever printer each item is assigned to. Lines of the
--    round append to one held-back job per printer (same 2s merge window as the
--    perOrder slip, 0084). Payload lines carry slipKind 'summary'.
--
-- 2. Add-on slips (option_values.print_on_item_printer):
--    A customization option flagged "Also Print on Item's Printer" whose linked
--    item resolves to a different printer than its parent line prints an extra
--    "ADD-ON FOR: <qty>x <parent> (<parent station>)" line there, carrying the
--    parent's ticket / round code so both slips match at the pass. Follows the
--    Web Order Slip Mode: perOrder appends to the round's job for that printer,
--    perItem = one slip, perQuantity = one slip per parent unit. The parent's
--    own slip marks the option "<name> -> <station>". With
--    order_summary_slip.addOnSamePrinter = true the add-on line also prints
--    when the option's printer IS the parent's (no marker then).
--
-- Implemented as a SEPARATE trigger (trg_order_summary_addon_slips) that fires
-- after trg_kds_ingest_sales_order_item (row triggers fire in name order), so
-- the ingest function is untouched and the round / tickets already exist.
-- print_job_fill_customization (0085) is extended for the parent marker.
--
-- Idempotent. Applied MANUALLY against Supabase (see consolidator-migrations-manual).

-- ── Option flag (mirrors local sqlite db v85) ────────────────────
ALTER TABLE option_values
  ADD COLUMN IF NOT EXISTS print_on_item_printer SMALLINT NOT NULL DEFAULT 0;

-- ── Helper: an item's zone-resolved printer ──────────────────────
CREATE OR REPLACE FUNCTION slip_item_printer(p_zone_id BIGINT, p_barcode TEXT)
RETURNS TABLE (o_slot TEXT, o_label TEXT, o_print_client_id TEXT)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  m  RECORD;
  rp RECORD;
BEGIN
  SELECT i.assigned_printer, i.assigned_printer_client_id INTO m
    FROM item i WHERE i.barcode = p_barcode;
  IF NOT FOUND OR NULLIF(btrim(m.assigned_printer), '') IS NULL THEN
    RETURN;
  END IF;
  SELECT * INTO rp FROM kds_resolve_line_printer(p_zone_id, m.assigned_printer, m.assigned_printer_client_id);
  o_slot := rp.o_slot;
  o_label := COALESCE(NULLIF(btrim(rp.o_label), ''), rp.o_slot);
  o_print_client_id := rp.o_print_client_id;
  RETURN NEXT;
END $$;

-- ── Helper: open-or-append a held-back job ───────────────────────
-- Appends [p_line] to the newest pending, unattempted job matching
-- (sales order, printer, target, merge key | round ticket) or opens a new one
-- held 2s.
CREATE OR REPLACE FUNCTION slip_append_or_open_job(
  p_sales_order_id   BIGINT,
  p_printer          TEXT,
  p_target_client_id TEXT,
  p_copies           INTEGER,
  p_merge_key        TEXT,
  p_line             JSONB,
  p_header           JSONB,
  p_round_ticket_id  BIGINT DEFAULT NULL
) RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_job_id BIGINT;
BEGIN
  SELECT j.id INTO v_job_id
    FROM print_job j
   WHERE j.sales_order_id = p_sales_order_id
     AND j.printer_name = p_printer
     AND j.target_client_id IS NOT DISTINCT FROM p_target_client_id
     -- perOrder rounds merge with the ingest's own job for that printer (0084
     -- matches on order_round_ticket_id too); everything else by merge key.
     AND (CASE WHEN p_round_ticket_id IS NOT NULL
               THEN j.order_round_ticket_id = p_round_ticket_id
               ELSE j.payload->>'slipMergeKey' = p_merge_key END)
     AND j.status = 'pending'
     AND COALESCE(j.attempts, 0) = 0
   ORDER BY j.id DESC
   LIMIT 1
   FOR UPDATE SKIP LOCKED;

  IF v_job_id IS NOT NULL THEN
    UPDATE print_job
       SET payload         = jsonb_set(payload, '{orders}', (payload->'orders') || jsonb_build_array(p_line)),
           next_attempt_at = now() + INTERVAL '2 seconds'
     WHERE id = v_job_id;
  ELSE
    INSERT INTO print_job (sales_order_id, printer_name, target_client_id, copies, payload,
                           order_round_ticket_id, next_attempt_at)
    VALUES (p_sales_order_id, p_printer, p_target_client_id, GREATEST(COALESCE(p_copies, 1), 1),
            p_header || jsonb_build_object('orders', jsonb_build_array(p_line), 'slipMergeKey', p_merge_key),
            p_round_ticket_id, now() + INTERVAL '2 seconds');
  END IF;
END $$;

-- ── Trigger: summary + add-on slips ──────────────────────────────
CREATE OR REPLACE FUNCTION order_summary_addon_slips()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_delta        NUMERIC(12, 2);
  v_summary      JSONB;
  v_has_summary  BOOLEAN;
  v_has_addons   BOOLEAN;
  m              RECORD;
  v_so_number    BIGINT;
  v_table_id     BIGINT;
  v_order_type   INTEGER;
  v_zone_id      BIGINT;
  v_zone_name    TEXT;
  v_table_name   TEXT;
  v_order_number TEXT;
  v_cashier_name TEXT;
  v_batch_key    TEXT;
  v_round_id     BIGINT;
  v_round_code   TEXT;
  v_slip_mode    TEXT;
  v_tickets      TEXT[];
  v_parent       RECORD;
  v_opt_printer  RECORD;
  v_header       JSONB;
  v_base         JSONB;
  v_line         JSONB;
  v_printer      JSONB;
  v_cust         JSONB;
  v_group        RECORD;
  v_opt          JSONB;
  v_opt_barcode  TEXT;
  v_opt_name     TEXT;
  v_opt_qty      NUMERIC;
  v_t            TEXT;
BEGIN
  v_delta := NEW.quantity - COALESCE(NEW.printed_quantity, 0);
  IF v_delta <= 0 THEN
    RETURN NULL;
  END IF;

  SELECT value INTO v_summary FROM app_config WHERE key = 'order_summary_slip';
  v_has_summary := COALESCE((v_summary->>'enabled')::boolean, false)
                   AND jsonb_typeof(v_summary->'printers') = 'array'
                   AND jsonb_array_length(v_summary->'printers') > 0;

  v_cust := NULL;
  IF NEW.customization IS NOT NULL AND btrim(NEW.customization) NOT IN ('', '{}', 'null') THEN
    BEGIN
      v_cust := NEW.customization::jsonb;
    EXCEPTION WHEN OTHERS THEN
      v_cust := NULL;
    END;
  END IF;
  v_has_addons := v_cust IS NOT NULL AND jsonb_typeof(v_cust) = 'object'
                  AND EXISTS (SELECT 1 FROM option_values WHERE print_on_item_printer = 1);

  -- Unconfigured store: nothing to do.
  IF NOT v_has_summary AND NOT v_has_addons THEN
    RETURN NULL;
  END IF;

  SELECT i.barcode, i.item_desc, i.print_desc, i.non_vat INTO m
    FROM item i WHERE i.barcode = NEW.item_barcode;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  SELECT so.so_number, so.table_id, so.order_type INTO v_so_number, v_table_id, v_order_type
    FROM sales_order_2 so WHERE so.sales_order_id = NEW.sales_order_id;
  SELECT z.o_zone_id, z.o_zone_name INTO v_zone_id, v_zone_name FROM resolve_print_zone(v_table_id) z;
  IF v_table_id IS NOT NULL THEN
    SELECT t.table_desc INTO v_table_name FROM tables t WHERE t.table_id = v_table_id;
  END IF;
  v_order_number := COALESCE(v_so_number::text, NEW.sales_order_id::text);
  SELECT u.name INTO v_cashier_name
    FROM "user" u
   WHERE u.id = COALESCE(NEW.added_by,
                         (SELECT so.created_by FROM sales_order_2 so WHERE so.sales_order_id = NEW.sales_order_id));

  v_batch_key := COALESCE(NULLIF(btrim(NEW.kds_batch_id), ''), 'so:' || NEW.sales_order_id::text);
  SELECT rt.id, rt.ticket_code INTO v_round_id, v_round_code
    FROM order_round_ticket rt JOIN kds_orders ko ON ko.id = rt.kds_order_id
   WHERE ko.kds_batch_id = v_batch_key;
  SELECT value->>'mode' INTO v_slip_mode FROM app_config WHERE key = 'web_order_slip_mode';

  -- Tickets the ingest just minted for this line (oldest first).
  SELECT array_agg(ticket_code ORDER BY id) INTO v_tickets
    FROM (SELECT id, ticket_code FROM order_item_ticket
           WHERE order_item_id = NEW.order_item_id
           ORDER BY id DESC
           LIMIT GREATEST(v_delta::int, 1)) t;

  v_header := jsonb_build_object('tableId', v_table_id, 'zoneName', v_zone_name, 'simpleWebSlip', true);
  v_base := jsonb_build_object(
    'orderTypeCode',     COALESCE(NEW.order_type, v_order_type, 1),
    'orderType',         NEW.order_type_desc,
    'nonVat',            (COALESCE(m.non_vat, 0) = 1),
    'assignedTableName', v_table_name,
    'zoneName',          v_zone_name,
    'customerName',      NEW.customer_name,
    'cashierName',       v_cashier_name,
    'orderNumber',       v_order_number,
    'orderTicketCode',   v_round_code
  );

  -- ── Summary ──────────────────────────────────────────────────
  IF v_has_summary THEN
    v_line := v_base || jsonb_build_object(
      'productBarcode',      m.barcode,
      'productName',         m.item_desc,
      'receiptName',         COALESCE(m.print_desc, m.item_desc),
      'quantity',            v_delta::int,
      'price',               NEW.amount,
      'specialInstructions', NEW.special_instructions,
      'note',                NEW.note,
      'servingBarcode',      CASE WHEN v_round_code IS NULL THEN v_tickets[1] END,
      'orderItemId',         NEW.order_item_id,   -- 0085 fills customization
      'slipKind',            'summary'
    );
    FOR v_printer IN SELECT * FROM jsonb_array_elements(v_summary->'printers') LOOP
      CONTINUE WHEN NULLIF(btrim(v_printer->>'slot'), '') IS NULL;
      PERFORM slip_append_or_open_job(
        NEW.sales_order_id,
        v_printer->>'slot',
        NULLIF(btrim(v_printer->>'clientId'), ''),
        COALESCE((v_printer->>'copies')::int, 1),
        'summary:' || v_batch_key,
        -- The drain groups lines by assignedPrinter; without it the job never prints.
        v_line || jsonb_build_object('assignedPrinter', v_printer->>'slot'),
        v_header || jsonb_build_object('slipKind', 'summary', 'orderTicketCode', v_round_code),
        NULL
      );
    END LOOP;
  END IF;

  -- ── Summary prints first ─────────────────────────────────────
  -- The summary is held ~2s to collect the round; hold this order's fresh
  -- kitchen / add-on slips until 1s after it so the summary always comes out
  -- first. Runs after the add-on block too (below), so add-ons are held as well.

  -- ── Add-on lines ─────────────────────────────────────────────
  IF v_has_addons THEN
    SELECT * INTO v_parent FROM slip_item_printer(v_zone_id, NEW.item_barcode);
    -- json_each keeps the stored group order for the add-on lines.
    FOR v_group IN SELECT * FROM json_each(v_cust::json) LOOP
      CONTINUE WHEN json_typeof(v_group.value) <> 'array';
      FOR v_opt IN SELECT * FROM jsonb_array_elements(v_group.value::jsonb) LOOP
        v_opt_barcode := COALESCE(v_opt->>'productBarcode', v_opt->>'barcode');
        CONTINUE WHEN v_opt_barcode IS NULL;
        CONTINUE WHEN NOT EXISTS (SELECT 1 FROM option_values
                                   WHERE barcode = v_opt_barcode AND print_on_item_printer = 1);
        v_opt_printer := NULL;
        SELECT * INTO v_opt_printer FROM slip_item_printer(v_zone_id, v_opt_barcode);
        CONTINUE WHEN v_opt_printer.o_slot IS NULL;
        -- Same printer as the parent: skipped unless the store opted in
        -- (Device Settings → Print Add-on Slip on Same Printer).
        CONTINUE WHEN v_opt_printer.o_slot = v_parent.o_slot
                  AND v_opt_printer.o_print_client_id IS NOT DISTINCT FROM v_parent.o_print_client_id
                  AND NOT COALESCE((v_summary->>'addOnSamePrinter')::boolean, false);

        v_opt_name := COALESCE(NULLIF(v_opt->>'productName', ''), v_opt_barcode);
        v_opt_qty := GREATEST(COALESCE((v_opt->>'quantity')::numeric, 1), 1);
        v_line := v_base || jsonb_build_object(
          'productBarcode', v_opt_barcode,
          'productName',    v_opt_name,
          'receiptName',    v_opt_name,
          'price',          COALESCE((v_opt->>'price')::numeric, 0),
          'assignedPrinter', v_opt_printer.o_slot,
          'customization',  '{}',                 -- blocks 0085 copying the parent's options
          'parentName',     COALESCE(m.print_desc, m.item_desc),
          'parentQuantity', v_delta::int,
          'parentStation',  COALESCE(v_parent.o_label, v_parent.o_slot, 'Unassigned')
        );

        IF v_slip_mode IN ('perOrder', 'consolidated') THEN
          -- Same job the round's own lines for that printer append to.
          PERFORM slip_append_or_open_job(
            NEW.sales_order_id, v_opt_printer.o_slot, v_opt_printer.o_print_client_id, 1,
            'round:' || v_batch_key,
            v_line || jsonb_build_object('quantity', (v_opt_qty * v_delta)::int),
            v_header || jsonb_build_object('orderTicketCode', v_round_code),
            v_round_id
          );
        ELSIF v_slip_mode = 'perQuantity' THEN
          FOREACH v_t IN ARRAY COALESCE(v_tickets, ARRAY[NULL::text]) LOOP
            INSERT INTO print_job (sales_order_id, printer_name, target_client_id, copies, payload)
            VALUES (NEW.sales_order_id, v_opt_printer.o_slot, v_opt_printer.o_print_client_id, 1,
                    v_header || jsonb_build_object('orders', jsonb_build_array(
                      v_line || jsonb_build_object('quantity', v_opt_qty::int, 'parentQuantity', 1,
                                                   'servingBarcode', v_t))));
          END LOOP;
        ELSE
          INSERT INTO print_job (sales_order_id, printer_name, target_client_id, copies, payload)
          VALUES (NEW.sales_order_id, v_opt_printer.o_slot, v_opt_printer.o_print_client_id, 1,
                  v_header || jsonb_build_object('orders', jsonb_build_array(
                    v_line || jsonb_build_object('quantity', (v_opt_qty * v_delta)::int,
                                                 'servingBarcode', v_tickets[1]))));
        END IF;
      END LOOP;
    END LOOP;
  END IF;

  IF v_has_summary THEN
    UPDATE print_job j
       SET next_attempt_at = GREATEST(COALESCE(j.next_attempt_at, now()),
                                      (SELECT max(s.next_attempt_at) FROM print_job s
                                        WHERE s.sales_order_id = NEW.sales_order_id
                                          AND s.payload->>'slipMergeKey' = 'summary:' || v_batch_key
                                          AND s.status = 'pending') + INTERVAL '1 second')
     WHERE j.sales_order_id = NEW.sales_order_id
       AND j.status = 'pending'
       AND COALESCE(j.attempts, 0) = 0
       AND COALESCE(j.payload->>'slipKind', 'new') <> 'summary'
       AND j.created_at > now() - INTERVAL '1 minute'
       AND EXISTS (SELECT 1 FROM print_job s
                    WHERE s.sales_order_id = NEW.sales_order_id
                      AND s.payload->>'slipMergeKey' = 'summary:' || v_batch_key
                      AND s.status = 'pending');
  END IF;

  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  -- Never block an order (or the kitchen slips) over the optional extras.
  RAISE WARNING 'order_summary_addon_slips failed for order_item_id=%: %', NEW.order_item_id, SQLERRM;
  RETURN NULL;
END $$;

-- Name sorts after trg_kds_ingest_sales_order_item, so it fires second.
DROP TRIGGER IF EXISTS trg_order_summary_addon_slips ON sales_order_item;
CREATE TRIGGER trg_order_summary_addon_slips
  AFTER INSERT OR UPDATE OF quantity ON sales_order_item
  FOR EACH ROW EXECUTE FUNCTION order_summary_addon_slips();

-- ── Parent marker: "<option> -> <station>" (0085 + marker) ───────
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
    IF NOT (v_line ? 'customization') AND (v_line->>'orderItemId') IS NOT NULL THEN
      SELECT s.customization INTO v_cust
        FROM sales_order_item s
       WHERE s.order_item_id::text = v_line->>'orderItemId';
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

-- ── Manual reprint: summary of one round ─────────────────────────
-- p_batch_key NULL = the sales order's latest round. Queues one summary job per
-- configured printer with the round's current quantities. Returns the number of
-- jobs queued (0 = summary not configured or nothing to print).
CREATE OR REPLACE FUNCTION enqueue_order_summary(
  p_sales_order_id BIGINT,
  p_batch_key      TEXT DEFAULT NULL
) RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_summary JSONB;
  v_key     TEXT := p_batch_key;
  v_orders  JSONB;
  v_table   BIGINT;
  v_zone    TEXT;
  v_code    TEXT;
  v_printer JSONB;
  v_count   INTEGER := 0;
BEGIN
  SELECT value INTO v_summary FROM app_config WHERE key = 'order_summary_slip';
  IF v_summary IS NULL OR jsonb_typeof(v_summary->'printers') <> 'array' THEN
    RETURN 0;
  END IF;

  IF v_key IS NULL THEN
    SELECT kds_batch_id INTO v_key FROM kds_orders
     WHERE sales_order_id = p_sales_order_id ORDER BY id DESC LIMIT 1;
  END IF;
  IF v_key IS NULL THEN
    RETURN 0;
  END IF;

  SELECT ko.print_zone_name, rt.ticket_code
    INTO v_zone, v_code
    FROM kds_orders ko LEFT JOIN order_round_ticket rt ON rt.kds_order_id = ko.id
   WHERE ko.kds_batch_id = v_key;
  SELECT so.table_id INTO v_table FROM sales_order_2 so WHERE so.sales_order_id = p_sales_order_id;

  SELECT jsonb_agg(jsonb_build_object(
           'productBarcode',      s.item_barcode,
           'productName',         i.item_desc,
           'receiptName',         COALESCE(i.print_desc, i.item_desc),
           'quantity',            s.quantity::int,
           'price',               s.amount,
           'orderTypeCode',       COALESCE(s.order_type, so.order_type, 1),
           'orderType',           s.order_type_desc,
           'specialInstructions', s.special_instructions,
           'note',                s.note,
           'assignedTableName',   t.table_desc,
           'customerName',        s.customer_name,
           'orderNumber',         COALESCE(so.so_number::text, so.sales_order_id::text),
           'orderTicketCode',     v_code,
           'orderItemId',         s.order_item_id,
           'slipKind',            'summary'
         ) ORDER BY s.order_item_id)
    INTO v_orders
    FROM sales_order_item s
    JOIN sales_order_2 so ON so.sales_order_id = s.sales_order_id
    LEFT JOIN item i ON i.barcode = s.item_barcode
    LEFT JOIN tables t ON t.table_id = so.table_id
   WHERE s.sales_order_id = p_sales_order_id
     AND COALESCE(NULLIF(btrim(s.kds_batch_id), ''), 'so:' || s.sales_order_id::text) = v_key
     AND COALESCE(s.quantity, 0) > 0;

  IF v_orders IS NULL THEN
    RETURN 0;
  END IF;

  FOR v_printer IN SELECT * FROM jsonb_array_elements(v_summary->'printers') LOOP
    CONTINUE WHEN NULLIF(btrim(v_printer->>'slot'), '') IS NULL;
    INSERT INTO print_job (sales_order_id, printer_name, target_client_id, copies, payload)
    VALUES (p_sales_order_id, v_printer->>'slot', NULLIF(btrim(v_printer->>'clientId'), ''),
            GREATEST(COALESCE((v_printer->>'copies')::int, 1), 1),
            jsonb_build_object('orders', (SELECT jsonb_agg(o || jsonb_build_object('assignedPrinter', v_printer->>'slot'))
                                            FROM jsonb_array_elements(v_orders) o),
                               'tableId', v_table, 'zoneName', v_zone,
                               'simpleWebSlip', true, 'slipKind', 'summary', 'orderTicketCode', v_code));
    v_count := v_count + 1;
  END LOOP;
  RETURN v_count;
END $$;

GRANT EXECUTE ON FUNCTION enqueue_order_summary(BIGINT, TEXT) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
