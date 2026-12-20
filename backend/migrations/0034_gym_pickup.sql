-- Gym pickup for shop orders (click and collect). A gym opts in branch by
-- branch; a member picks that branch at checkout instead of a home address.
-- The seller sends the parcel to the gym, the desk marks it received, and
-- the member collects it with a 6-digit code. The pickup gym earns a share
-- of GymMate's commission on the goods (the seller pays the same as before).

CREATE TABLE gym_pickup_points (
  branch_id   uuid PRIMARY KEY,
  gym_id      uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  enabled     boolean NOT NULL DEFAULT true,
  -- Most parcels the desk will hold at once (received, not yet collected).
  capacity    int NOT NULL DEFAULT 30 CHECK (capacity BETWEEN 1 AND 1000),
  -- Shown to members, e.g. "Collect from reception, 10 am to 10 pm".
  note        text NOT NULL DEFAULT '' CHECK (char_length(note) <= 200),
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now(),
  FOREIGN KEY (gym_id, branch_id) REFERENCES gym_branches(gym_id, id) ON DELETE CASCADE
);
CREATE INDEX gym_pickup_points_gym_idx ON gym_pickup_points(gym_id);
CREATE TRIGGER gym_pickup_points_updated BEFORE UPDATE ON gym_pickup_points FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- What a seller charges to send an order to a gym (often less than home delivery).
ALTER TABLE sellers ADD COLUMN pickup_fee numeric(10,2) NOT NULL DEFAULT 0 CHECK (pickup_fee BETWEEN 0 AND 1000);

ALTER TABLE shop_orders
  ADD COLUMN fulfilment        text NOT NULL DEFAULT 'delivery' CHECK (fulfilment IN ('delivery', 'gym_pickup')),
  ADD COLUMN pickup_gym_id     uuid REFERENCES gyms(id) ON DELETE RESTRICT,
  ADD COLUMN pickup_branch_id  uuid,
  ADD COLUMN pickup_code       text CHECK (pickup_code ~ '^\d{6}$'),
  ADD COLUMN pickup_attempts   int NOT NULL DEFAULT 0,
  ADD COLUMN arrived_at        timestamptz,
  ADD COLUMN arrived_by        uuid REFERENCES users(id) ON DELETE SET NULL,
  ADD COLUMN collected_by      uuid REFERENCES users(id) ON DELETE SET NULL,
  ADD CONSTRAINT shop_orders_pickup_branch_fk FOREIGN KEY (pickup_gym_id, pickup_branch_id) REFERENCES gym_branches(gym_id, id);
ALTER TABLE shop_orders ALTER COLUMN ship_city DROP NOT NULL, ALTER COLUMN ship_address DROP NOT NULL;
ALTER TABLE shop_orders ADD CONSTRAINT shop_orders_fulfilment_fields_check CHECK (
  (fulfilment = 'delivery' AND ship_city IS NOT NULL AND ship_address IS NOT NULL)
  OR (fulfilment = 'gym_pickup' AND pickup_branch_id IS NOT NULL AND pickup_code IS NOT NULL)
);
-- at_gym: the desk has the parcel and the member can collect it.
ALTER TABLE shop_orders DROP CONSTRAINT shop_orders_status_check;
ALTER TABLE shop_orders ADD CONSTRAINT shop_orders_status_check
  CHECK (status IN ('awaiting_payment', 'paid', 'preparing', 'shipped', 'at_gym', 'delivered', 'cancelled', 'refunded'));
CREATE INDEX shop_orders_pickup_idx ON shop_orders(pickup_gym_id, status, created_at DESC) WHERE fulfilment = 'gym_pickup';

-- A partner gym's share of an order (taken out of GymMate's commission).
ALTER TABLE orders
  ADD COLUMN partner_gym_id  uuid REFERENCES gyms(id) ON DELETE RESTRICT,
  ADD COLUMN partner_amount  numeric(10,2) NOT NULL DEFAULT 0 CHECK (partner_amount >= 0);
-- The amount now splits three ways: payee + GymMate + partner gym.
DO $$
DECLARE c text;
BEGIN
  FOR c IN SELECT conname FROM pg_constraint WHERE conrelid = 'public.orders'::regclass AND contype = 'c'
           AND pg_get_constraintdef(oid) LIKE '%commission_amount + payee_amount%' LOOP
    EXECUTE format('ALTER TABLE public.orders DROP CONSTRAINT %I', c);
  END LOOP;
END $$;
ALTER TABLE orders ADD CONSTRAINT orders_amount_split_check CHECK (commission_amount + payee_amount + partner_amount = amount);
ALTER TABLE orders ADD CONSTRAINT orders_partner_check CHECK (partner_gym_id IS NOT NULL OR partner_amount = 0);

INSERT INTO permissions (code, description) VALUES
  ('pickup.manage', 'Receive shop parcels for members and hand them over');
INSERT INTO role_permissions (role_code, permission_code) VALUES
  ('gym_owner', 'pickup.manage'), ('gym_manager', 'pickup.manage'), ('branch_manager', 'pickup.manage'),
  ('receptionist', 'pickup.manage'), ('super_admin', 'pickup.manage');

DO $$
BEGIN
  ALTER TABLE public.gym_pickup_points ENABLE ROW LEVEL SECURITY;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
