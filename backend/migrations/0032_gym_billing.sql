-- GymMate subscription for gyms: priced in tiers by active members.
-- Prices are set by platform admins; nothing here charges a card.

CREATE TABLE billing_tiers (
  id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name_en             text NOT NULL CHECK (length(name_en) BETWEEN 1 AND 40),
  name_ar             text NOT NULL CHECK (length(name_ar) BETWEEN 1 AND 40),
  -- Highest number of active members this tier covers; NULL means no limit.
  max_active_members  integer CHECK (max_active_members > 0),
  monthly_price       numeric(10,2) NOT NULL DEFAULT 0 CHECK (monthly_price >= 0),
  status              text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'archived')),
  created_at          timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX billing_tiers_size_idx ON billing_tiers (coalesce(max_active_members, 2147483647)) WHERE status = 'active';

-- Sizes only: an admin sets the prices before any invoice has an amount.
INSERT INTO billing_tiers (name_en, name_ar, max_active_members) VALUES
  ('Starter', 'البداية', 100),
  ('Growth', 'النمو', 300),
  ('Pro', 'المحترف', 700),
  ('Enterprise', 'الكبير', NULL);

CREATE TABLE gym_billing (
  gym_id         uuid PRIMARY KEY REFERENCES gyms(id) ON DELETE CASCADE,
  trial_ends_on  date NOT NULL,
  note           text NOT NULL DEFAULT '' CHECK (length(note) <= 300),
  updated_at     timestamptz NOT NULL DEFAULT now()
);
-- Every gym gets a 30-day trial from when it was created.
INSERT INTO gym_billing (gym_id, trial_ends_on) SELECT id, (created_at AT TIME ZONE 'Africa/Cairo')::date + 30 FROM gyms;

CREATE TABLE gym_invoices (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id          uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  month           date NOT NULL CHECK (extract(day FROM month) = 1),
  active_members  integer NOT NULL CHECK (active_members >= 0),
  tier_id         uuid REFERENCES billing_tiers(id) ON DELETE SET NULL,
  tier_name_en    text NOT NULL,
  tier_name_ar    text NOT NULL,
  amount          numeric(10,2) NOT NULL CHECK (amount >= 0),
  due_on          date NOT NULL,
  status          text NOT NULL DEFAULT 'due' CHECK (status IN ('due', 'paid', 'void')),
  paid_at         timestamptz,
  method          text CHECK (method IN ('cash', 'bank_transfer', 'wallet', 'card', 'instapay')),
  reference       text CHECK (length(reference) <= 100),
  recorded_by     uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at      timestamptz NOT NULL DEFAULT now(),
  UNIQUE (gym_id, month)
);
CREATE INDEX gym_invoices_due_idx ON gym_invoices (status, due_on);

INSERT INTO permissions (code, description) VALUES
  ('billing.read',     'See the gym''s GymMate subscription and invoices'),
  ('platform.billing', 'Set subscription tiers and record gym payments');
INSERT INTO role_permissions (role_code, permission_code) VALUES
  ('gym_owner', 'billing.read'), ('super_admin', 'billing.read'), ('super_admin', 'platform.billing');

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['billing_tiers', 'gym_billing', 'gym_invoices'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
