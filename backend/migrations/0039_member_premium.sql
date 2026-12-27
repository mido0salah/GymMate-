-- GymMate Premium for members: a monthly subscription paid to GymMate itself
-- (no coach, gym or seller payee), which raises the daily AI limits.
ALTER TABLE orders DROP CONSTRAINT orders_kind_check;
ALTER TABLE orders ADD CONSTRAINT orders_kind_check CHECK (kind IN ('coach_package', 'gym_plan', 'shop', 'premium'));
ALTER TABLE orders DROP CONSTRAINT orders_payee_type_check;
ALTER TABLE orders ADD CONSTRAINT orders_payee_type_check CHECK (payee_type IN ('coach', 'gym', 'seller', 'platform'));
-- GymMate's own sales keep all of the amount as commission (rate 1).
ALTER TABLE orders DROP CONSTRAINT orders_commission_rate_check;
ALTER TABLE orders ADD CONSTRAINT orders_commission_rate_check CHECK (commission_rate >= 0 AND (commission_rate < 1 OR payee_type = 'platform') AND commission_rate <= 1);
ALTER TABLE orders ADD CONSTRAINT orders_platform_payee_check CHECK (payee_type <> 'platform' OR (payee_amount = 0 AND partner_amount = 0));

CREATE TABLE premium_periods (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id    uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  order_id   uuid NOT NULL UNIQUE REFERENCES orders(id) ON DELETE CASCADE,
  starts_on  date NOT NULL,
  ends_on    date NOT NULL CHECK (ends_on >= starts_on),
  status     text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'refunded')),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX premium_periods_user_idx ON premium_periods (user_id, ends_on DESC) WHERE status = 'active';

DO $$
BEGIN
  ALTER TABLE public.premium_periods ENABLE ROW LEVEL SECURITY;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
