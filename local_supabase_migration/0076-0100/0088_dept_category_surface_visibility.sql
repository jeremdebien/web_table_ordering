-- 0088_dept_category_surface_visibility.sql
--
-- Per-surface visibility for departments and categories: when 1, the row (and,
-- for a department, everything under it) is hidden from Sales Entry
-- (hide_in_sales_entry) or the Sales Order add-item picker (hide_in_sales_order).
-- INTEGER 0/1 like show_zero_price. Local db v86. Run manually against Supabase.

ALTER TABLE "Department" ADD COLUMN IF NOT EXISTS hide_in_sales_entry INTEGER NOT NULL DEFAULT 0;
ALTER TABLE "Department" ADD COLUMN IF NOT EXISTS hide_in_sales_order INTEGER NOT NULL DEFAULT 0;
ALTER TABLE "Category" ADD COLUMN IF NOT EXISTS hide_in_sales_entry INTEGER NOT NULL DEFAULT 0;
ALTER TABLE "Category" ADD COLUMN IF NOT EXISTS hide_in_sales_order INTEGER NOT NULL DEFAULT 0;

NOTIFY pgrst, 'reload schema';
