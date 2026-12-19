-- GymMate Pass: a monthly bundle of credits a member spends at partner gyms.
-- GymMate sells the pass (the whole price is GymMate's), and pays the gym a
-- fixed amount for each visit, agreed when the gym is approved as a partner.

-- What GymMate sells. Credits don't roll over to the next pass.
CREATE TABLE pass_plans (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name_en        text NOT NULL CHECK (char_length(name_en) BETWEEN 2 AND 60),
  name_ar        text NOT NULL CHECK (char_length(name_ar) BETWEEN 2 AND 60),
  credits        int  NOT NULL CHECK (credits BETWEEN 1 AND 500),
  duration_days  int  NOT NULL DEFAULT 30 CHECK (duration_days BETWEEN 7 AND 90),
  price          numeric(10,2) NOT NULL CHECK (price >= 50 AND price <= 100000),
  status         text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'archived')),
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER pass_plans_updated BEFORE UPDATE ON pass_plans FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- A gym asks to join; GymMate approves it with a credit price and a payout.
CREATE TABLE pass_partners (
  gym_id             uuid PRIMARY KEY REFERENCES gyms(id) ON DELETE CASCADE,
  status             text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'active', 'paused', 'rejected')),
  requested_payout   numeric(10,2) NOT NULL CHECK (requested_payout >= 10 AND requested_payout <= 5000),
  note               text NOT NULL DEFAULT '' CHECK (char_length(note) <= 500),
  credits_per_visit  int CHECK (credits_per_visit BETWEEN 1 AND 50),
  payout_per_visit   numeric(10,2) CHECK (payout_per_visit >= 0 AND payout_per_visit <= 5000),
  review_note        text CHECK (char_length(review_note) <= 300),
  approved_at        timestamptz,
  reviewed_by        uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now(),
  CHECK (status NOT IN ('active', 'paused') OR (credits_per_visit IS NOT NULL AND payout_per_visit IS NOT NULL AND approved_at IS NOT NULL))
);
CREATE INDEX pass_partners_status_idx ON pass_partners(status);
CREATE TRIGGER pass_partners_updated BEFORE UPDATE ON pass_partners FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- Pass purchases ride on orders. The payee is GymMate itself.
ALTER TABLE orders ADD COLUMN pass_plan_id uuid REFERENCES pass_plans(id);
ALTER TABLE orders DROP CONSTRAINT orders_kind_check;
ALTER TABLE orders ADD CONSTRAINT orders_kind_check CHECK (kind IN ('coach_package', 'gym_plan', 'shop', 'pass'));
ALTER TABLE orders ADD CONSTRAINT orders_pass_plan_check CHECK ((kind = 'pass') = (pass_plan_id IS NOT NULL));
ALTER TABLE orders DROP CONSTRAINT orders_payee_type_check;
ALTER TABLE orders ADD CONSTRAINT orders_payee_type_check CHECK (payee_type IN ('coach', 'gym', 'seller', 'platform'));
ALTER TABLE orders ALTER COLUMN payee_id DROP NOT NULL;
ALTER TABLE orders ADD CONSTRAINT orders_payee_platform_check CHECK ((payee_type = 'platform') = (payee_id IS NULL));

-- One bought pass. Several can be active; visits use the one ending first.
CREATE TABLE pass_subscriptions (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id        uuid NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
  plan_id        uuid NOT NULL REFERENCES pass_plans(id),
  order_id       uuid NOT NULL UNIQUE REFERENCES orders(id),
  starts_on      date NOT NULL,
  ends_on        date NOT NULL,
  credits_total  int  NOT NULL CHECK (credits_total > 0),
  credits_used   int  NOT NULL DEFAULT 0 CHECK (credits_used >= 0),
  status         text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'refunded')),
  created_at     timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_on >= starts_on),
  CHECK (credits_used <= credits_total)
);
CREATE INDEX pass_subscriptions_user_idx ON pass_subscriptions(user_id, ends_on DESC);

-- A visit with the pass. One per member, gym and day. Amounts are frozen.
CREATE TABLE pass_visits (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id          uuid NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
  subscription_id  uuid NOT NULL REFERENCES pass_subscriptions(id),
  gym_id           uuid NOT NULL REFERENCES gyms(id),
  branch_id        uuid NOT NULL,
  visited_on       date NOT NULL,
  credits          int  NOT NULL CHECK (credits > 0),
  payout_amount    numeric(10,2) NOT NULL CHECK (payout_amount >= 0),
  device           jsonb NOT NULL DEFAULT '{}',
  created_at       timestamptz NOT NULL DEFAULT now(),
  FOREIGN KEY (gym_id, branch_id) REFERENCES gym_branches(gym_id, id),
  UNIQUE (user_id, gym_id, visited_on)
);
CREATE INDEX pass_visits_gym_idx ON pass_visits(gym_id, created_at DESC);
CREATE INDEX pass_visits_user_idx ON pass_visits(user_id, created_at DESC);
CREATE TRIGGER pass_visits_immutable BEFORE UPDATE OR DELETE ON pass_visits
  FOR EACH ROW EXECUTE FUNCTION forbid_change();

-- The gym earns per visit; GymMate's balance pays for it.
ALTER TABLE ledger_entries ADD COLUMN pass_visit_id uuid REFERENCES pass_visits(id);
ALTER TABLE ledger_entries DROP CONSTRAINT ledger_entries_kind_check;
ALTER TABLE ledger_entries ADD CONSTRAINT ledger_entries_kind_check
  CHECK (kind IN ('sale', 'commission', 'refund', 'payout', 'payout_reversal', 'pass_visit'));

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['pass_plans','pass_partners','pass_subscriptions','pass_visits'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
