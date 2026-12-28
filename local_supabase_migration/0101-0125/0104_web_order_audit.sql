-- 0104_web_order_audit.sql
--
-- Web Table Ordering in the Audit Trail (usage_logs). The POS logs its own
-- actions; the web app logged nothing, and a web cancel deleted the order
-- without a trace. The rows are written here, in the same transaction as the
-- action, so a lost connection cannot skip them.
--
--   web cancel        CANCEL TRANSACTION   (staff name)
--   web mark as paid  WEB ORDER CLOSED     (staff name)
--   web round         NEW TRANSACTION for the order's first lines, else SAVE ORDER
--                     (waiter name / kiosk name / "<guest> (QR)")
--
-- Every row carries the guest name(s) from sales_order_item.customer_name, and
-- sales_order_2.so_number as the bill slip number, like the POS rows.
--
-- 1. web_audit_*: helpers, not callable by the apps.
-- 2. web_cancel_table_order(id, staff, client): 0081 plus the audit row. The old
--    one-argument version stays for older web builds and logs "Web Staff".
-- 3. web_close_table_order(id, staff, client): payment_status = 2 plus the row.
-- 4. Statement triggers on sales_order_item log web rounds. New lines of one send
--    make one row; a bump of an existing line is its own request, so its own row
--    (same batch_id in details).
--
-- A cancel or close whose audit row fails is rolled back. A round is never
-- blocked: a failure there only raises a warning.
--
-- Known limit: a web build older than this one marks orders paid with a plain
-- update, which cannot be told apart from a POS settlement, so it is not logged.
-- The staff id is what the web app reports (shared anon key), not a verified login.
--
-- Requires 0096 (audit columns) and 0101 (placed_*). Idempotent.
-- Applied MANUALLY (see consolidator-migrations-manual).

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                  WHERE table_schema = 'public' AND table_name = 'usage_logs' AND column_name = 'audit_function') THEN
    RAISE EXCEPTION '0104 needs migration 0096 (usage_logs audit columns) first';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                  WHERE table_schema = 'public' AND table_name = 'sales_order_item' AND column_name = 'placed_source') THEN
    RAISE EXCEPTION '0104 needs migration 0101 (sales_order_item.placed_source) first';
  END IF;
END $$;

-- ── 1. Helpers ──────────────────────────────────────────────────

-- A line's guest name, or NULL. A kiosk order without a typed name is saved
-- under the kiosk's own name: that is not a guest.
CREATE OR REPLACE FUNCTION web_audit_guest(p_name TEXT, p_source TEXT, p_label TEXT)
RETURNS TEXT
LANGUAGE sql
IMMUTABLE
AS $$
  SELECT CASE
    WHEN p_source = 'kiosk' AND btrim(p_name) = COALESCE(NULLIF(btrim(p_label), ''), 'Kiosk') THEN NULL
    ELSE NULLIF(btrim(p_name), '')
  END;
$$;

-- p_lines: [{barcode, item, quantity, amount, guest, added?}]. "added" marks a
-- bump of an existing line and prints as "+1" instead of "x1".
CREATE OR REPLACE FUNCTION web_audit_items_text(p_lines JSONB, p_show_guest BOOLEAN)
RETURNS TEXT
LANGUAGE sql
STABLE
AS $$
  SELECT string_agg(
           (l->>'item')
           || CASE WHEN l ? 'added' THEN ' +' ELSE ' x' END
           || trim_scale((l->>'quantity')::numeric)::text
           || CASE WHEN p_show_guest AND l->>'guest' IS NOT NULL THEN ' (' || (l->>'guest') || ')' ELSE '' END,
           ', ' ORDER BY n)
    FROM jsonb_array_elements(p_lines) WITH ORDINALITY AS t(l, n);
$$;

-- Distinct guest names in order of appearance.
CREATE OR REPLACE FUNCTION web_audit_guests(p_lines JSONB)
RETURNS TEXT[]
LANGUAGE sql
STABLE
AS $$
  SELECT COALESCE(array_agg(g ORDER BY first_n), '{}')
    FROM (SELECT l->>'guest' AS g, min(n) AS first_n
            FROM jsonb_array_elements(p_lines) WITH ORDINALITY AS t(l, n)
           WHERE l->>'guest' IS NOT NULL
           GROUP BY l->>'guest') d;
$$;

-- All lines of an order, as p_lines above.
CREATE OR REPLACE FUNCTION web_audit_order_lines(p_sales_order_id BIGINT)
RETURNS JSONB
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'barcode', i.item_barcode,
           'item', COALESCE((SELECT NULLIF(btrim(m.item_desc), '') FROM item m WHERE m.barcode = i.item_barcode LIMIT 1),
                            i.item_barcode, 'Item'),
           'quantity', i.quantity,
           'amount', i.amount,
           'guest', web_audit_guest(i.customer_name, i.placed_source, i.placed_label)
         ) ORDER BY i.order_item_id), '[]'::jsonb)
    FROM sales_order_item i
   WHERE i.sales_order_id = p_sales_order_id;
$$;

-- The only insert into usage_logs for web actions. module / action / severity
-- are the POS enum names (LogModule, LogAction, LogSeverity).
CREATE OR REPLACE FUNCTION web_audit_insert(
  p_function   TEXT,
  p_action     TEXT,
  p_severity   TEXT,
  p_user       TEXT,
  p_role       TEXT,
  p_client_id  TEXT,
  p_terminal   TEXT,
  p_bill_slip  TEXT,
  p_remarks    TEXT,
  p_extras     JSONB
) RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  INSERT INTO usage_logs (pos_client_id, "user", role, module, action, description, details, severity, datetime,
                          audit_function, bill_slip_no, terminal_no)
  VALUES (
    (SELECT client_id FROM pos_clients WHERE client_id = p_client_id),
    p_user, p_role, 'salesOrder', p_action,
    p_function || ' — ' || p_remarks,
    (COALESCE(p_extras, '{}'::jsonb) || jsonb_build_object(
      'source', 'web',
      'terminal_no', p_terminal,
      'bill_slip_no', p_bill_slip,
      'function', p_function,
      'remarks', p_remarks))::text,
    p_severity,
    -- Store wall time without an offset, as the POS writes it.
    clock_timestamp() AT TIME ZONE 'Asia/Manila',
    p_function, p_bill_slip, p_terminal);
END;
$$;

-- Shared by cancel and close: a staff action on a whole order.
CREATE OR REPLACE FUNCTION web_audit_staff_action(
  p_function       TEXT,
  p_action         TEXT,
  p_scope          TEXT,
  p_sales_order_id BIGINT,
  p_staff_id       BIGINT,
  p_client_id      TEXT,
  p_with_items     BOOLEAN
) RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_lines    JSONB := web_audit_order_lines(p_sales_order_id);
  v_guests   TEXT[] := web_audit_guests(v_lines);
  v_total    NUMERIC;
  v_slip     TEXT;
  v_table_id BIGINT;
  v_table    TEXT;
  v_user     TEXT;
  v_role     TEXT;
  v_remarks  TEXT;
BEGIN
  SELECT COALESCE(so.so_number, so.sales_order_id)::text, so.table_id,
         COALESCE((SELECT t.table_desc FROM tables t WHERE t.table_id = so.table_id LIMIT 1), so.table_id::text)
    INTO v_slip, v_table_id, v_table
    FROM sales_order_2 so
   WHERE so.sales_order_id = p_sales_order_id;

  SELECT NULLIF(btrim(u.name), ''), a.name
    INTO v_user, v_role
    FROM "user" u
    LEFT JOIN users_access_level a ON a.id = u.access_level_id
   WHERE u.id = p_staff_id;

  SELECT COALESCE(sum((l->>'amount')::numeric), 0) INTO v_total FROM jsonb_array_elements(v_lines) l;

  v_remarks := format('TABLE# %s %s GUEST: %s - %s item(s) TOTAL: %s',
                      v_table, p_scope,
                      COALESCE(NULLIF(array_to_string(v_guests, ', '), ''), '-'),
                      jsonb_array_length(v_lines),
                      round(v_total, 2));
  IF p_with_items AND jsonb_array_length(v_lines) > 0 THEN
    v_remarks := v_remarks || ' - ' || web_audit_items_text(v_lines, cardinality(v_guests) > 1);
  END IF;

  PERFORM web_audit_insert(
    p_function, p_action, 'warning',
    COALESCE(v_user, 'Web Staff'), v_role,
    p_client_id, 'WEB', v_slip, v_remarks,
    jsonb_build_object('sales_order_id', p_sales_order_id, 'table_id', v_table_id, 'table_name', v_table,
                       'staff_id', p_staff_id, 'guest_names', to_jsonb(v_guests), 'total', round(v_total, 2),
                       'items', v_lines));
END;
$$;

-- ── 2. Cancel ───────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION web_cancel_table_order(p_sales_order_id BIGINT, p_staff_id BIGINT, p_client_id TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_parent BIGINT;
  v_status INTEGER;
BEGIN
  SELECT so.parent_sales_order_id, so.payment_status
    INTO v_parent, v_status
    FROM sales_order_2 so
   WHERE so.sales_order_id = p_sales_order_id
   FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Sales order % not found', p_sales_order_id;
  END IF;
  IF v_status NOT IN (0, 1) THEN
    RAISE EXCEPTION 'Sales order % is already closed', p_sales_order_id;
  END IF;

  -- Before the deletes: the row is all that is left of the order.
  PERFORM web_audit_staff_action('CANCEL TRANSACTION', 'cancelTable', 'WEB CANCELLED',
                                 p_sales_order_id, p_staff_id, p_client_id, TRUE);

  DELETE FROM sales_order_item WHERE sales_order_id = p_sales_order_id;
  DELETE FROM sales_order_2 WHERE sales_order_id = p_sales_order_id;

  UPDATE sales_order_2
     SET is_combine = false, parent_sales_order_id = NULL
   WHERE parent_sales_order_id = COALESCE(v_parent, p_sales_order_id);
END $$;

-- Older web builds. No defaults above, so PostgREST never finds the two ambiguous.
CREATE OR REPLACE FUNCTION web_cancel_table_order(p_sales_order_id BIGINT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM web_cancel_table_order(p_sales_order_id, NULL::bigint, NULL::text);
END $$;

-- ── 3. Mark as paid ─────────────────────────────────────────────
CREATE OR REPLACE FUNCTION web_close_table_order(p_sales_order_id BIGINT, p_staff_id BIGINT, p_client_id TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_status INTEGER;
BEGIN
  SELECT so.payment_status INTO v_status
    FROM sales_order_2 so
   WHERE so.sales_order_id = p_sales_order_id
   FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Sales order % not found', p_sales_order_id;
  END IF;
  IF v_status NOT IN (0, 1) THEN
    RAISE EXCEPTION 'Sales order % is already closed', p_sales_order_id;
  END IF;

  UPDATE sales_order_2 SET payment_status = 2 WHERE sales_order_id = p_sales_order_id;

  PERFORM web_audit_staff_action('WEB ORDER CLOSED', 'updateOrder', 'WEB MARKED AS PAID',
                                 p_sales_order_id, p_staff_id, p_client_id, FALSE);
END $$;

-- ── 4. Rounds ───────────────────────────────────────────────────
-- p_rows: the web lines one statement wrote, [{sales_order_id, order_item_id,
-- pos_client_id, barcode, quantity (sent now), amount, guest, source, label,
-- staff_id, batch_id, added?}].
CREATE OR REPLACE FUNCTION web_audit_round(p_rows JSONB, p_is_insert BOOLEAN)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  r         RECORD;
  v_guests  TEXT[];
  v_names   TEXT;
  v_slip    TEXT;
  v_table   TEXT;
  v_table_id BIGINT;
  v_user    TEXT;
  v_role    TEXT;
  v_first   BOOLEAN;
BEGIN
  FOR r IN
    SELECT (x->>'sales_order_id')::bigint AS so_id,
           x->>'source' AS source, x->>'label' AS label, (x->>'staff_id')::bigint AS staff_id,
           x->>'batch_id' AS batch_id, max(x->>'pos_client_id') AS client_id,
           array_agg((x->>'order_item_id')::bigint) AS ids,
           jsonb_agg((x - ARRAY['sales_order_id', 'order_item_id', 'pos_client_id', 'source', 'label', 'staff_id', 'batch_id'])
                     || jsonb_build_object('item', COALESCE(
                          (SELECT NULLIF(btrim(m.item_desc), '') FROM item m WHERE m.barcode = x->>'barcode' LIMIT 1),
                          x->>'barcode', 'Item'))
                     ORDER BY (x->>'order_item_id')::bigint) AS lines
      FROM jsonb_array_elements(p_rows) x
     GROUP BY 1, 2, 3, 4, 5
  LOOP
    SELECT COALESCE(so.so_number, so.sales_order_id)::text, so.table_id,
           COALESCE((SELECT t.table_desc FROM tables t WHERE t.table_id = so.table_id LIMIT 1), so.table_id::text)
      INTO v_slip, v_table_id, v_table
      FROM sales_order_2 so
     WHERE so.sales_order_id = r.so_id;

    v_guests := web_audit_guests(r.lines);
    v_names  := NULLIF(array_to_string(v_guests, ', '), '');
    v_user := NULL; v_role := NULL;
    IF r.source = 'waiter' THEN
      SELECT NULLIF(btrim(u.name), ''), a.name INTO v_user, v_role
        FROM "user" u LEFT JOIN users_access_level a ON a.id = u.access_level_id
       WHERE u.id = r.staff_id;
      v_user := COALESCE(v_user, 'Web Staff');
    ELSIF r.source = 'kiosk' THEN
      v_user := COALESCE(NULLIF(btrim(r.label), ''), 'Kiosk');
    ELSE
      v_user := COALESCE(v_names || ' (QR)', 'QR Guest');
    END IF;

    v_first := p_is_insert AND NOT EXISTS (
      SELECT 1 FROM sales_order_item i
       WHERE i.sales_order_id = r.so_id AND i.order_item_id <> ALL (r.ids));

    PERFORM web_audit_insert(
      CASE WHEN v_first THEN 'NEW TRANSACTION' ELSE 'SAVE ORDER' END,
      CASE WHEN v_first THEN 'placeOrder' ELSE 'updateOrder' END,
      'info', v_user, v_role, r.client_id,
      CASE WHEN r.source = 'kiosk' THEN v_user ELSE 'WEB' END,
      v_slip,
      format('TABLE# %s WEB (%s) GUEST: %s - %s', v_table, upper(r.source), COALESCE(v_names, '-'),
             web_audit_items_text(r.lines, cardinality(v_guests) > 1)),
      jsonb_build_object('sales_order_id', r.so_id, 'table_id', v_table_id, 'table_name', v_table,
                         'placed_source', r.source, 'staff_id', r.staff_id, 'batch_id', r.batch_id,
                         'guest_names', to_jsonb(v_guests), 'items', r.lines));
  END LOOP;
END;
$$;

CREATE OR REPLACE FUNCTION web_audit_on_item_insert()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_rows JSONB;
BEGIN
  SELECT jsonb_agg(jsonb_build_object(
           'sales_order_id', n.sales_order_id, 'order_item_id', n.order_item_id, 'pos_client_id', n.pos_client_id,
           'barcode', n.item_barcode, 'quantity', n.quantity, 'amount', n.amount,
           'guest', web_audit_guest(n.customer_name, n.placed_source, n.placed_label),
           'source', n.placed_source, 'label', n.placed_label, 'staff_id', n.placed_by, 'batch_id', n.kds_batch_id))
    INTO v_rows
    FROM new_rows n
   WHERE n.placed_source IN ('qr', 'kiosk', 'waiter');
  IF v_rows IS NOT NULL THEN
    PERFORM web_audit_round(v_rows, TRUE);
  END IF;
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  -- Never block an order over its audit row.
  RAISE WARNING 'web_audit_on_item_insert failed: %', SQLERRM;
  RETURN NULL;
END;
$$;

-- A web bump raises the quantity and stamps a new batch. POS saves stamp 'pos'.
CREATE OR REPLACE FUNCTION web_audit_on_item_update()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_rows JSONB;
BEGIN
  SELECT jsonb_agg(jsonb_build_object(
           'sales_order_id', n.sales_order_id, 'order_item_id', n.order_item_id, 'pos_client_id', n.pos_client_id,
           'barcode', n.item_barcode, 'quantity', n.quantity - o.quantity, 'amount', n.amount - o.amount, 'added', TRUE,
           'guest', web_audit_guest(n.customer_name, n.placed_source, n.placed_label),
           'source', n.placed_source, 'label', n.placed_label, 'staff_id', n.placed_by, 'batch_id', n.kds_batch_id))
    INTO v_rows
    FROM new_rows n
    JOIN old_rows o USING (order_item_id)
   WHERE n.placed_source IN ('qr', 'kiosk', 'waiter')
     AND n.quantity > o.quantity
     AND n.kds_batch_id IS DISTINCT FROM o.kds_batch_id;
  IF v_rows IS NOT NULL THEN
    PERFORM web_audit_round(v_rows, FALSE);
  END IF;
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'web_audit_on_item_update failed: %', SQLERRM;
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_web_audit_item_insert ON sales_order_item;
CREATE TRIGGER trg_web_audit_item_insert
  AFTER INSERT ON sales_order_item
  REFERENCING NEW TABLE AS new_rows
  FOR EACH STATEMENT EXECUTE FUNCTION web_audit_on_item_insert();

DROP TRIGGER IF EXISTS trg_web_audit_item_update ON sales_order_item;
CREATE TRIGGER trg_web_audit_item_update
  AFTER UPDATE ON sales_order_item
  REFERENCING OLD TABLE AS old_rows NEW TABLE AS new_rows
  FOR EACH STATEMENT EXECUTE FUNCTION web_audit_on_item_update();

-- ── Grants ──────────────────────────────────────────────────────
-- Supabase grants new functions to anon/authenticated by default: the helpers
-- must not be callable, or anyone could write any audit row through them.
REVOKE EXECUTE ON FUNCTION web_audit_guest(TEXT, TEXT, TEXT) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION web_audit_items_text(JSONB, BOOLEAN) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION web_audit_guests(JSONB) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION web_audit_order_lines(BIGINT) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION web_audit_insert(TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, JSONB) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION web_audit_staff_action(TEXT, TEXT, TEXT, BIGINT, BIGINT, TEXT, BOOLEAN) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION web_audit_round(JSONB, BOOLEAN) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION web_cancel_table_order(BIGINT, BIGINT, TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION web_cancel_table_order(BIGINT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION web_close_table_order(BIGINT, BIGINT, TEXT) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
