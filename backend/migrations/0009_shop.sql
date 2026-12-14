-- Phase 7: shop. Approved sellers list supplements and gear; members check
-- out one seller's items at a time through the same orders, callbacks and
-- ledger as coaching and gym plans.

CREATE TABLE sellers (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_user_id  uuid NOT NULL UNIQUE REFERENCES users(id) ON DELETE RESTRICT,
  name           text NOT NULL CHECK (char_length(name) BETWEEN 2 AND 80),
  phone          text NOT NULL CHECK (phone ~ '^\+\d{8,15}$'),
  city           text NOT NULL CHECK (char_length(city) BETWEEN 2 AND 60),
  -- Commercial register / tax card, checked by an admin before approval.
  license_no     text NOT NULL CHECK (char_length(license_no) BETWEEN 3 AND 60),
  shipping_fee   numeric(10,2) NOT NULL DEFAULT 50 CHECK (shipping_fee BETWEEN 0 AND 1000),
  status         text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'suspended')),
  review_note    text,
  reviewed_by    uuid REFERENCES users(id) ON DELETE SET NULL,
  reviewed_at    timestamptz,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER sellers_updated BEFORE UPDATE ON sellers FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE products (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  seller_id     uuid NOT NULL REFERENCES sellers(id) ON DELETE CASCADE,
  title_en      text NOT NULL CHECK (char_length(title_en) BETWEEN 2 AND 120),
  title_ar      text NOT NULL CHECK (char_length(title_ar) BETWEEN 2 AND 120),
  description   text NOT NULL DEFAULT '' CHECK (char_length(description) <= 3000),
  category      text NOT NULL CHECK (category IN ('protein', 'creatine', 'pre_workout', 'vitamins', 'snacks', 'gear', 'apparel', 'other')),
  brand         text NOT NULL DEFAULT '' CHECK (char_length(brand) <= 60),
  price         numeric(10,2) NOT NULL CHECK (price >= 1 AND price <= 100000),
  stock         int NOT NULL DEFAULT 0 CHECK (stock >= 0),
  image_path    text,
  status        text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'archived', 'blocked')),
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX products_list_idx ON products(category, created_at DESC) WHERE status = 'active';
CREATE INDEX products_seller_idx ON products(seller_id);
CREATE INDEX products_title_idx ON products USING gin ((title_en || ' ' || title_ar || ' ' || brand) gin_trgm_ops);
CREATE TRIGGER products_updated BEFORE UPDATE ON products FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- Shop purchases ride on orders/ledger/payouts.
ALTER TABLE orders DROP CONSTRAINT orders_kind_check;
ALTER TABLE orders ADD CONSTRAINT orders_kind_check CHECK (kind IN ('coach_package', 'gym_plan', 'shop'));
ALTER TABLE orders DROP CONSTRAINT orders_payee_type_check;
ALTER TABLE orders ADD CONSTRAINT orders_payee_type_check CHECK (payee_type IN ('coach', 'gym', 'seller'));
ALTER TABLE ledger_entries DROP CONSTRAINT ledger_entries_account_type_check;
ALTER TABLE ledger_entries ADD CONSTRAINT ledger_entries_account_type_check CHECK (account_type IN ('coach', 'gym', 'seller', 'platform'));
ALTER TABLE payouts DROP CONSTRAINT payouts_account_type_check;
ALTER TABLE payouts ADD CONSTRAINT payouts_account_type_check CHECK (account_type IN ('coach', 'gym', 'seller'));

CREATE TABLE shop_orders (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id         uuid NOT NULL UNIQUE REFERENCES orders(id),
  user_id          uuid NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
  seller_id        uuid NOT NULL REFERENCES sellers(id),
  status           text NOT NULL DEFAULT 'awaiting_payment'
                   CHECK (status IN ('awaiting_payment', 'paid', 'preparing', 'shipped', 'delivered', 'cancelled', 'refunded')),
  items_total      numeric(10,2) NOT NULL CHECK (items_total > 0),
  shipping_fee     numeric(10,2) NOT NULL CHECK (shipping_fee >= 0),
  ship_name        text NOT NULL CHECK (char_length(ship_name) BETWEEN 2 AND 80),
  ship_phone       text NOT NULL CHECK (ship_phone ~ '^\+\d{8,15}$'),
  ship_city        text NOT NULL CHECK (char_length(ship_city) BETWEEN 2 AND 60),
  ship_address     text NOT NULL CHECK (char_length(ship_address) BETWEEN 5 AND 300),
  tracking         text CHECK (char_length(tracking) <= 120),
  stock_released   boolean NOT NULL DEFAULT false,
  shipped_at       timestamptz,
  delivered_at     timestamptz,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX shop_orders_user_idx ON shop_orders(user_id, created_at DESC);
CREATE INDEX shop_orders_seller_idx ON shop_orders(seller_id, status, created_at DESC);
CREATE TRIGGER shop_orders_updated BEFORE UPDATE ON shop_orders FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE shop_order_items (
  shop_order_id  uuid NOT NULL REFERENCES shop_orders(id) ON DELETE CASCADE,
  product_id     uuid NOT NULL REFERENCES products(id),
  title          text NOT NULL,
  unit_price     numeric(10,2) NOT NULL CHECK (unit_price > 0),
  quantity       int NOT NULL CHECK (quantity BETWEEN 1 AND 20),
  PRIMARY KEY (shop_order_id, product_id)
);

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['sellers','products','shop_orders','shop_order_items'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
