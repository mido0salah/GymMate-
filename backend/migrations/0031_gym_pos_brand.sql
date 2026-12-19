-- Gym management, part 5a: the gym's brand in the member app, a cashier for
-- the canteen / supplements with stock, and door devices (turnstiles) that
-- open for a valid member QR.

ALTER TABLE gyms
  ADD COLUMN logo_url text CHECK (logo_url IS NULL OR (logo_url ~ '^https://' AND char_length(logo_url) <= 500)),
  ADD COLUMN brand_color text CHECK (brand_color IS NULL OR brand_color ~ '^#[0-9A-Fa-f]{6}$'),
  ADD COLUMN tagline text NOT NULL DEFAULT '' CHECK (char_length(tagline) <= 120);

CREATE TABLE gym_products (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id        uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  name          text NOT NULL CHECK (char_length(name) BETWEEN 1 AND 80),
  category      text NOT NULL DEFAULT 'other' CHECK (category IN ('drinks', 'snacks', 'supplements', 'gear', 'services', 'other')),
  price         numeric(10,2) NOT NULL CHECK (price >= 0),
  cost          numeric(10,2) NOT NULL DEFAULT 0 CHECK (cost >= 0),
  -- NULL stock means it isn't counted (a service, like a locker or sauna).
  stock         int CHECK (stock IS NULL OR stock >= 0),
  low_stock_at  int NOT NULL DEFAULT 5 CHECK (low_stock_at >= 0),
  barcode       text CHECK (barcode IS NULL OR char_length(barcode) <= 40),
  status        text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'archived')),
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX gym_products_gym_idx ON gym_products(gym_id, status);
CREATE UNIQUE INDEX gym_products_barcode_idx ON gym_products(gym_id, barcode) WHERE barcode IS NOT NULL;
CREATE TRIGGER gym_products_touch BEFORE UPDATE ON gym_products FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE gym_sales (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id      uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  branch_id   uuid,
  member_id   uuid REFERENCES gym_members(id) ON DELETE SET NULL,
  total       numeric(10,2) NOT NULL CHECK (total >= 0),
  cost_total  numeric(10,2) NOT NULL DEFAULT 0,
  method      text NOT NULL CHECK (method IN ('cash', 'card', 'wallet', 'bank_transfer')),
  sold_by     uuid REFERENCES users(id) ON DELETE SET NULL,
  voided_at   timestamptz,
  voided_by   uuid REFERENCES users(id) ON DELETE SET NULL,
  void_reason text,
  created_at  timestamptz NOT NULL DEFAULT now(),
  FOREIGN KEY (gym_id, branch_id) REFERENCES gym_branches(gym_id, id)
);
CREATE INDEX gym_sales_day_idx ON gym_sales(gym_id, created_at);

CREATE TABLE gym_sale_items (
  sale_id     uuid NOT NULL REFERENCES gym_sales(id) ON DELETE CASCADE,
  product_id  uuid REFERENCES gym_products(id) ON DELETE SET NULL,
  name        text NOT NULL,
  qty         int NOT NULL CHECK (qty BETWEEN 1 AND 1000),
  unit_price  numeric(10,2) NOT NULL CHECK (unit_price >= 0),
  unit_cost   numeric(10,2) NOT NULL DEFAULT 0
);
CREATE INDEX gym_sale_items_sale_idx ON gym_sale_items(sale_id);

CREATE TABLE gym_stock_moves (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id      uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  product_id  uuid NOT NULL REFERENCES gym_products(id) ON DELETE CASCADE,
  qty         int NOT NULL CHECK (qty <> 0),
  reason      text NOT NULL CHECK (reason IN ('sale', 'restock', 'count', 'void')),
  sale_id     uuid REFERENCES gym_sales(id) ON DELETE SET NULL,
  note        text NOT NULL DEFAULT '' CHECK (char_length(note) <= 200),
  created_by  uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX gym_stock_moves_product_idx ON gym_stock_moves(product_id, created_at DESC);

-- A sale is also a payment, so it shows in income, receipts and the cash close.
ALTER TABLE gym_payments ADD COLUMN sale_id uuid REFERENCES gym_sales(id) ON DELETE SET NULL;

CREATE TABLE gym_devices (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id        uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  branch_id     uuid NOT NULL,
  name          text NOT NULL CHECK (char_length(name) BETWEEN 1 AND 60),
  -- sha256 of the device key; the key itself is shown once.
  key_hash      text NOT NULL UNIQUE,
  key_hint      text NOT NULL,
  status        text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'revoked')),
  last_seen_at  timestamptz,
  created_by    uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at    timestamptz NOT NULL DEFAULT now(),
  FOREIGN KEY (gym_id, branch_id) REFERENCES gym_branches(gym_id, id) ON DELETE CASCADE
);

INSERT INTO permissions (code, description) VALUES
  ('pos.sell',   'Sell canteen items at the desk'),
  ('pos.manage', 'Manage canteen items, prices and stock'),
  ('gym.brand',  'Change the gym logo and colours, and door devices');
INSERT INTO role_permissions (role_code, permission_code) VALUES
  ('gym_owner', 'pos.sell'), ('gym_owner', 'pos.manage'), ('gym_owner', 'gym.brand'),
  ('gym_manager', 'pos.sell'), ('gym_manager', 'pos.manage'), ('gym_manager', 'gym.brand'),
  ('branch_manager', 'pos.sell'), ('branch_manager', 'pos.manage'),
  ('receptionist', 'pos.sell'),
  ('super_admin', 'pos.sell'), ('super_admin', 'pos.manage'), ('super_admin', 'gym.brand');

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['gym_products', 'gym_sales', 'gym_sale_items', 'gym_stock_moves', 'gym_devices'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
