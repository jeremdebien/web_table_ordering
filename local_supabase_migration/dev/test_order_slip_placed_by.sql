-- DEV ONLY. Checks migration 0101: each round's slip shows its own sender, and
-- the line itself is unchanged (one row, quantity adds up).
-- Runs in a transaction that is rolled back, so nothing is left behind.
-- Raises an exception if a check fails; prints NOTICE 'OK ...' when all pass.
-- Needs one row in "tables", one in "item" and one in "user".

BEGIN;

DO $$
DECLARE
  v_table  BIGINT;
  v_a      TEXT;
  v_user   BIGINT;
  v_uname  TEXT;
  v_so     BIGINT;
  v_line   BIGINT;
  v_line2  BIGINT;
  v_job    JSONB;
  v_n      INT;
  v_qty    NUMERIC;
  r        JSONB;
BEGIN
  SELECT table_id INTO v_table FROM tables ORDER BY table_id LIMIT 1;
  SELECT barcode INTO v_a FROM item ORDER BY barcode LIMIT 1;
  SELECT id, name INTO v_user, v_uname FROM "user" ORDER BY id LIMIT 1;

  INSERT INTO sales_order_2 (pos_client_id, table_id, guest_count, order_type, payment_status)
  VALUES ('dev-test', v_table, 2, 1, 0) RETURNING sales_order_id INTO v_so;

  -- Round 1: waiter sends A x3.
  INSERT INTO sales_order_item (pos_client_id, sales_order_id, item_barcode, quantity, amount, kds_batch_id,
                                placed_source, placed_by)
  VALUES ('dev-test', v_so, v_a, 3, 300, 'round-1', 'waiter', v_user)
  RETURNING order_item_id INTO v_line;

  INSERT INTO print_job (printer_name, payload, status)
  VALUES ('dev-printer', jsonb_build_object('orders', jsonb_build_array(
            jsonb_build_object('orderItemId', v_line, 'productName', 'A', 'quantity', 3))), 'pending')
  RETURNING payload INTO v_job;
  IF v_job->'orders'->0->>'placedSource' IS DISTINCT FROM 'waiter' THEN
    RAISE EXCEPTION 'round 1 slip: expected waiter, got %', v_job->'orders'->0; END IF;
  IF v_job->'orders'->0->>'placedByName' IS DISTINCT FROM v_uname THEN
    RAISE EXCEPTION 'round 1 slip: expected waiter name %, got %', v_uname, v_job->'orders'->0; END IF;

  -- Round 2: a kiosk adds 4 more onto the same line (web same-line bump).
  UPDATE sales_order_item SET quantity = 7, amount = 700, kds_batch_id = 'round-2',
         placed_source = 'kiosk', placed_label = 'Kiosk 1', placed_by = NULL
   WHERE order_item_id = v_line;
  INSERT INTO print_job (printer_name, payload, status)
  VALUES ('dev-printer', jsonb_build_object('orders', jsonb_build_array(
            jsonb_build_object('orderItemId', v_line, 'productName', 'A', 'quantity', 4))), 'pending')
  RETURNING payload INTO v_job;
  IF v_job->'orders'->0->>'placedSource' IS DISTINCT FROM 'kiosk'
     OR v_job->'orders'->0->>'placedLabel' IS DISTINCT FROM 'Kiosk 1'
     OR v_job->'orders'->0 ? 'placedByName' THEN
    RAISE EXCEPTION 'round 2 slip: expected kiosk/Kiosk 1, got %', v_job->'orders'->0; END IF;

  -- The line itself: still one row, A x7.
  SELECT count(*), max(quantity) INTO v_n, v_qty FROM sales_order_item WHERE sales_order_id = v_so;
  IF v_n <> 1 OR v_qty <> 7 THEN RAISE EXCEPTION 'expected one line x7, got % rows / qty %', v_n, v_qty; END IF;

  -- A POS re-save that does not add quantity keeps the kiosk as sender.
  UPDATE sales_order_item SET quantity = 7, placed_source = 'pos', placed_label = 'POS-1'
   WHERE order_item_id = v_line;
  SELECT count(*) INTO v_n FROM sales_order_item
   WHERE order_item_id = v_line AND placed_source = 'kiosk' AND placed_label = 'Kiosk 1';
  IF v_n <> 1 THEN RAISE EXCEPTION 'unchanged-quantity re-save overwrote the sender'; END IF;

  -- An older client bump (no placed_source) makes the sender unknown, not stale.
  UPDATE sales_order_item SET quantity = 8, placed_source = NULL WHERE order_item_id = v_line;
  SELECT count(*) INTO v_n FROM sales_order_item
   WHERE order_item_id = v_line AND placed_source IS NULL AND placed_label IS NULL AND placed_by IS NULL;
  IF v_n <> 1 THEN RAISE EXCEPTION 'legacy bump kept a stale sender'; END IF;
  INSERT INTO print_job (printer_name, payload, status)
  VALUES ('dev-printer', jsonb_build_object('orders', jsonb_build_array(
            jsonb_build_object('orderItemId', v_line, 'productName', 'A', 'quantity', 1))), 'pending')
  RETURNING payload INTO v_job;
  IF v_job->'orders'->0 ? 'placedSource' THEN RAISE EXCEPTION 'unknown sender still printed'; END IF;

  -- place_sales_order_round writes the columns on a new POS line.
  r := place_sales_order_round(gen_random_uuid(), v_so, '{}'::jsonb, jsonb_build_array(
         jsonb_build_object('order_item_id', v_line, 'item_barcode', v_a, 'quantity', 8, 'amount', 800),
         jsonb_build_object('client_line_uuid', gen_random_uuid(), 'item_barcode', v_a, 'quantity', 1, 'amount', 100,
                            'note', 'dev', 'placed_source', 'pos', 'placed_label', 'POS-1')), NULL, 'dev-test');
  v_line2 := (r->'lines'->0->>'order_item_id')::bigint;
  SELECT count(*) INTO v_n FROM sales_order_item
   WHERE order_item_id = v_line2 AND placed_source = 'pos' AND placed_label = 'POS-1';
  IF v_n <> 1 THEN RAISE EXCEPTION 'round RPC did not write placed_* on the new line'; END IF;

  RAISE NOTICE 'OK 0101: per-round sender on slips, line unchanged, re-save keeps sender, RPC writes columns';
END $$;

ROLLBACK;
