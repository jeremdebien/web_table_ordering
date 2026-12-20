-- 0101_order_slip_placed_by.sql
--
-- "Placed by" line on kitchen + summary slips: who sent each round.
--   placed_source  'qr' | 'kiosk' | 'waiter' | 'pos'  (NULL = older client: slip prints nothing)
--   placed_label   kiosk device name / POS terminal name
--   placed_by      user id of the waiter (web app staff login)
--
-- They describe the LAST send that added quantity to the line, not who owns it:
-- the sales-order screen, bill, cart merge and receipts never read them. Every
-- send writes them next to kds_batch_id; the ingest trigger builds the round's
-- print jobs in the same transaction, so each slip shows its own sender
-- (A x3 by Juan, then +4 from Kiosk 1 on the same line: two slips, two names).
--
-- 1. Columns on sales_order_item.
-- 2. sales_order_item_keep_placed_by: an update that does not raise the quantity
--    keeps the old sender (the POS re-saves every line of the order each round).
-- 3. print_job_fill_placed_by: BEFORE INSERT on print_job fills placedSource /
--    placedLabel / placedByName on each payload line from its orderItemId, the
--    same way 0094 fills the item order type. Reaches ingest slips, Per Order
--    jobs, summary slips and print-master jobs without copying those functions.
-- 4. place_sales_order_round (0100) re-created to write the columns.
--
-- Known limit: a later reprint (transfer/cancel) shows the line's latest sender.
-- Requires 0100. Idempotent. Applied MANUALLY (see consolidator-migrations-manual).

-- ── 1. Columns ──────────────────────────────────────────────────
ALTER TABLE sales_order_item
  ADD COLUMN IF NOT EXISTS placed_source TEXT,
  ADD COLUMN IF NOT EXISTS placed_label  TEXT,
  ADD COLUMN IF NOT EXISTS placed_by     BIGINT;

-- ── 2. Keep the sender unless quantity was added ────────────────
CREATE OR REPLACE FUNCTION sales_order_item_keep_placed_by()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
  IF COALESCE(NEW.quantity, 0) <= COALESCE(OLD.quantity, 0) THEN
    NEW.placed_source := OLD.placed_source;
    NEW.placed_label  := OLD.placed_label;
    NEW.placed_by     := OLD.placed_by;
  ELSIF NEW.placed_source IS NULL THEN
    -- An older client bumped it: unknown sender, not the previous one.
    NEW.placed_label := NULL;
    NEW.placed_by    := NULL;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_sales_order_item_keep_placed_by ON sales_order_item;
CREATE TRIGGER trg_sales_order_item_keep_placed_by
  BEFORE UPDATE ON sales_order_item
  FOR EACH ROW EXECUTE FUNCTION sales_order_item_keep_placed_by();

-- ── 3. Fill print_job payload lines ─────────────────────────────
CREATE OR REPLACE FUNCTION print_job_fill_placed_by()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
  v_orders JSONB;
  v_out    JSONB := '[]'::jsonb;
  v_line   JSONB;
  v_src    TEXT;
  v_label  TEXT;
  v_name   TEXT;
BEGIN
  v_orders := NEW.payload->'orders';
  IF v_orders IS NULL OR jsonb_typeof(v_orders) <> 'array' THEN
    RETURN NEW;
  END IF;

  FOR v_line IN SELECT * FROM jsonb_array_elements(v_orders) LOOP
    IF NOT (v_line ? 'placedSource') AND (v_line->>'orderItemId') ~ '^\d+$' THEN
      v_src := NULL; v_label := NULL; v_name := NULL;
      SELECT NULLIF(btrim(s.placed_source), ''), NULLIF(btrim(s.placed_label), ''), NULLIF(btrim(u.name), '')
        INTO v_src, v_label, v_name
        FROM sales_order_item s
        LEFT JOIN "user" u ON u.id = s.placed_by
       WHERE s.order_item_id = (v_line->>'orderItemId')::bigint;
      IF v_src IS NOT NULL THEN
        v_line := v_line || jsonb_strip_nulls(jsonb_build_object(
          'placedSource', v_src, 'placedLabel', v_label, 'placedByName', v_name));
      END IF;
    END IF;
    v_out := v_out || jsonb_build_array(v_line);
  END LOOP;

  NEW.payload := jsonb_set(NEW.payload, '{orders}', v_out);
  RETURN NEW;
EXCEPTION WHEN OTHERS THEN
  -- Never block a slip over the placed-by line.
  RAISE WARNING 'print_job_fill_placed_by failed: %', SQLERRM;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_print_job_fill_placed_by ON print_job;
CREATE TRIGGER trg_print_job_fill_placed_by
  BEFORE INSERT ON print_job
  FOR EACH ROW EXECUTE FUNCTION print_job_fill_placed_by();

-- ── 4. place_sales_order_round writes the columns (0100 body otherwise unchanged)
CREATE OR REPLACE FUNCTION place_sales_order_round(
  p_round_uuid     UUID,
  p_sales_order_id BIGINT,
  p_header         JSONB,
  p_items          JSONB,
  p_keep_item_ids  BIGINT[],
  p_client_id      TEXT
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_done     JSONB;
  v_so_id    BIGINT;
  v_so_no    BIGINT;
  v_item     JSONB;
  v_line_id  BIGINT;
  v_keep     BIGINT[] := COALESCE(p_keep_item_ids, ARRAY[]::BIGINT[]);
  v_lines    JSONB := '[]'::jsonb;
  v_result   JSONB;
BEGIN
  IF p_round_uuid IS NULL THEN
    RAISE EXCEPTION 'place_sales_order_round: p_round_uuid is required';
  END IF;

  -- Serialize concurrent retries of the same round.
  PERFORM pg_advisory_xact_lock(hashtextextended(p_round_uuid::text, 0));

  SELECT result INTO v_done FROM sales_order_round WHERE round_uuid = p_round_uuid;
  IF FOUND THEN
    RETURN v_done || jsonb_build_object('replayed', true);
  END IF;

  -- ── Header ────────────────────────────────────────────────────
  IF p_sales_order_id IS NULL THEN
    SELECT sales_order_id INTO v_so_id FROM sales_order_2 WHERE client_order_uuid = p_round_uuid;
    IF v_so_id IS NULL THEN
      INSERT INTO sales_order_2 (
        pos_client_id, client_order_uuid, table_id, guest_count, order_type, payment_status,
        applied_discount_id, supabase_sales_order_id, applied_coupon_id, coupon_serial,
        coupon_type, coupon_value, is_combine, created_by)
      VALUES (
        p_client_id, p_round_uuid,
        (p_header->>'table_id')::bigint,
        COALESCE((p_header->>'guest_count')::int, 0),
        COALESCE((p_header->>'order_type')::int, 1),
        COALESCE((p_header->>'payment_status')::int, 0),
        (p_header->>'applied_discount_id')::int,
        (p_header->>'supabase_sales_order_id')::bigint,
        (p_header->>'applied_coupon_id')::int,
        p_header->>'coupon_serial',
        (p_header->>'coupon_type')::int,
        (p_header->>'coupon_value')::numeric,
        COALESCE((p_header->>'is_combine')::boolean, false),
        (p_header->>'created_by')::int)
      RETURNING sales_order_id INTO v_so_id;
    END IF;
  ELSE
    v_so_id := p_sales_order_id;
    UPDATE sales_order_2 SET
      guest_count          = COALESCE((p_header->>'guest_count')::int, guest_count),
      order_type           = COALESCE((p_header->>'order_type')::int, order_type),
      payment_status       = COALESCE((p_header->>'payment_status')::int, payment_status),
      applied_discount_id  = (p_header->>'applied_discount_id')::int,
      eligible_guest_count = (p_header->>'eligible_guest_count')::int,
      applied_coupon_id    = (p_header->>'applied_coupon_id')::int,
      coupon_serial        = p_header->>'coupon_serial',
      coupon_type          = (p_header->>'coupon_type')::int,
      coupon_value         = (p_header->>'coupon_value')::numeric,
      created_by           = COALESCE((p_header->>'created_by')::int, created_by)
    WHERE sales_order_id = v_so_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'place_sales_order_round: sales order % not found', v_so_id;
    END IF;
  END IF;

  -- ── Lines ─────────────────────────────────────────────────────
  FOR v_item IN SELECT * FROM jsonb_array_elements(COALESCE(p_items, '[]'::jsonb)) LOOP
    -- A new line already saved under its uuid (an earlier round lost its reply)
    -- becomes an existing line: updated with this round's values, never
    -- inserted again.
    IF v_item->>'order_item_id' IS NULL AND v_item->>'client_line_uuid' IS NOT NULL THEN
      SELECT order_item_id INTO v_line_id
        FROM sales_order_item
       WHERE client_line_uuid = (v_item->>'client_line_uuid')::uuid AND sales_order_id = v_so_id;
      IF v_line_id IS NOT NULL THEN
        v_item := v_item || jsonb_build_object('order_item_id', v_line_id);
        v_lines := v_lines || jsonb_build_object('client_line_uuid', v_item->>'client_line_uuid', 'order_item_id', v_line_id);
      END IF;
    END IF;

    IF v_item->>'order_item_id' IS NOT NULL THEN
      -- Existing line: absolute values, so repeating is harmless (the ingest
      -- trigger only punches quantity - printed_quantity).
      UPDATE sales_order_item SET
        quantity                = (v_item->>'quantity')::numeric,
        amount                  = (v_item->>'amount')::numeric,
        customization           = v_item->>'customization',
        base_variant_barcode    = COALESCE(v_item->>'base_variant_barcode', base_variant_barcode),
        is_disc_exempt          = COALESCE((v_item->>'is_disc_exempt')::boolean, false),
        item_discount           = (v_item->>'item_discount')::numeric,
        applied_discount_id     = (v_item->>'applied_discount_id')::int,
        applied_discount_name   = v_item->>'applied_discount_name',
        applied_discount_amount = (v_item->>'applied_discount_amount')::numeric,
        applied_vat_priv        = (v_item->>'applied_vat_priv')::numeric,
        special_price           = (v_item->>'special_price')::numeric,
        order_type              = (v_item->>'order_type')::int,
        order_type_desc         = v_item->>'order_type_desc',
        note                    = v_item->>'note',
        added_by                = COALESCE((v_item->>'added_by')::int, added_by),
        discounted_by           = COALESCE((v_item->>'discounted_by')::int, discounted_by),
        kds_batch_id            = p_round_uuid::text,
        -- Sender of this round (0101). sales_order_item_keep_placed_by keeps
        -- the old sender unless the quantity went up.
        placed_source           = COALESCE(v_item->>'placed_source', placed_source),
        placed_label            = COALESCE(v_item->>'placed_label', placed_label),
        placed_by               = COALESCE((v_item->>'placed_by')::bigint, placed_by)
      WHERE order_item_id = (v_item->>'order_item_id')::bigint
        AND sales_order_id = v_so_id;
      IF FOUND THEN
        v_keep := v_keep || (v_item->>'order_item_id')::bigint;
      END IF;
    ELSE
      IF v_item->>'client_line_uuid' IS NULL THEN
        RAISE EXCEPTION 'place_sales_order_round: new line % has no client_line_uuid', v_item->>'item_barcode';
      END IF;
      BEGIN
        INSERT INTO sales_order_item (
          pos_client_id, sales_order_id, client_line_uuid, item_barcode, quantity, amount,
          item_modifiers, customization, base_variant_barcode, is_disc_exempt, item_discount,
          applied_discount_id, applied_discount_name, applied_discount_amount, applied_vat_priv,
          special_price, added_by, discounted_by, customer_name, special_instructions,
          order_type, order_type_desc, note, kds_batch_id, printed_quantity,
          placed_source, placed_label, placed_by)
        VALUES (
          p_client_id, v_so_id, (v_item->>'client_line_uuid')::uuid, v_item->>'item_barcode',
          (v_item->>'quantity')::numeric, (v_item->>'amount')::numeric,
          v_item->>'item_modifiers', v_item->>'customization', v_item->>'base_variant_barcode',
          COALESCE((v_item->>'is_disc_exempt')::boolean, false), (v_item->>'item_discount')::numeric,
          (v_item->>'applied_discount_id')::int, v_item->>'applied_discount_name',
          (v_item->>'applied_discount_amount')::numeric, (v_item->>'applied_vat_priv')::numeric,
          (v_item->>'special_price')::numeric, (v_item->>'added_by')::int, (v_item->>'discounted_by')::int,
          v_item->>'customer_name', v_item->>'special_instructions',
          (v_item->>'order_type')::int, v_item->>'order_type_desc', v_item->>'note',
          p_round_uuid::text, COALESCE((v_item->>'printed_quantity')::numeric, 0),
          v_item->>'placed_source', v_item->>'placed_label', (v_item->>'placed_by')::bigint)
        RETURNING order_item_id INTO v_line_id;
      EXCEPTION WHEN unique_violation THEN
        -- uuid already used on another order (line moved by a split): never
        -- re-create it here.
        RAISE NOTICE 'place_sales_order_round: line % already exists elsewhere; skipped', v_item->>'client_line_uuid';
        CONTINUE;
      END;
      v_keep := v_keep || v_line_id;
      v_lines := v_lines || jsonb_build_object('client_line_uuid', v_item->>'client_line_uuid', 'order_item_id', v_line_id);
    END IF;
  END LOOP;

  -- Lines removed from the cart.
  DELETE FROM sales_order_item
   WHERE sales_order_id = v_so_id
     AND NOT (order_item_id = ANY (v_keep));

  SELECT so_number INTO v_so_no FROM sales_order_2 WHERE sales_order_id = v_so_id;
  v_result := jsonb_build_object('sales_order_id', v_so_id, 'so_number', v_so_no, 'lines', v_lines, 'replayed', false);

  INSERT INTO sales_order_round (round_uuid, sales_order_id, pos_client_id, result)
  VALUES (p_round_uuid, v_so_id, p_client_id, v_result);

  -- Keep the ledger small: a retry comes within minutes, not days.
  DELETE FROM sales_order_round WHERE created_at < now() - interval '3 days';

  RETURN v_result;
END;
$$;

GRANT EXECUTE ON FUNCTION place_sales_order_round(UUID, BIGINT, JSONB, JSONB, BIGINT[], TEXT) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
