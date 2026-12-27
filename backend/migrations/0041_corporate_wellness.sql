-- Corporate wellness: a company buys GymMate Pass seats for its employees.
-- GymMate signs the contract and invoices the company (paid off-platform, like
-- gym subscriptions). Each employee who accepts gets the plan's credits every
-- period, and partner gyms are paid per visit exactly as for a bought pass.
-- The company sees totals only, never who visited where.

CREATE TABLE corporate_accounts (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name           text NOT NULL CHECK (char_length(name) BETWEEN 2 AND 80),
  contact_name   text NOT NULL DEFAULT '' CHECK (char_length(contact_name) <= 80),
  contact_phone  text CHECK (contact_phone ~ '^\+\d{8,15}$'),
  contact_email  text CHECK (char_length(contact_email) <= 120),
  status         text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'paused', 'ended')),
  created_by     uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER corporate_accounts_updated BEFORE UPDATE ON corporate_accounts FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- People at the company who manage employees and see reports and invoices.
CREATE TABLE corporate_managers (
  corporate_id  uuid NOT NULL REFERENCES corporate_accounts(id) ON DELETE CASCADE,
  user_id       uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  added_by      uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at    timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (corporate_id, user_id)
);
CREATE INDEX corporate_managers_user_idx ON corporate_managers(user_id);

-- What the company bought: seats on a pass plan for a date range.
-- Each period lasts the plan's duration, counted from starts_on.
CREATE TABLE corporate_contracts (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  corporate_id    uuid NOT NULL REFERENCES corporate_accounts(id) ON DELETE CASCADE,
  pass_plan_id    uuid NOT NULL REFERENCES pass_plans(id),
  seats           int  NOT NULL CHECK (seats BETWEEN 1 AND 10000),
  price_per_seat  numeric(10,2) NOT NULL CHECK (price_per_seat >= 0 AND price_per_seat <= 100000),
  starts_on       date NOT NULL,
  ends_on         date NOT NULL,
  status          text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'cancelled')),
  note            text NOT NULL DEFAULT '' CHECK (char_length(note) <= 300),
  created_by      uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_on >= starts_on)
);
CREATE INDEX corporate_contracts_account_idx ON corporate_contracts(corporate_id, ends_on DESC);
CREATE TRIGGER corporate_contracts_updated BEFORE UPDATE ON corporate_contracts FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- An employee the company made eligible. Invited by email or phone; linked to
-- an account only when that person accepts in the app.
CREATE TABLE corporate_employees (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  corporate_id  uuid NOT NULL REFERENCES corporate_accounts(id) ON DELETE CASCADE,
  full_name     text NOT NULL CHECK (char_length(full_name) BETWEEN 2 AND 80),
  email         text CHECK (email = lower(email) AND char_length(email) <= 120),
  phone         text CHECK (phone ~ '^\+\d{8,15}$'),
  user_id       uuid REFERENCES users(id) ON DELETE SET NULL,
  status        text NOT NULL DEFAULT 'invited' CHECK (status IN ('invited', 'active', 'declined', 'removed')),
  invited_by    uuid REFERENCES users(id) ON DELETE SET NULL,
  joined_at     timestamptz,
  removed_at    timestamptz,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  CHECK ((email IS NULL) <> (phone IS NULL)),
  CHECK (status <> 'active' OR (user_id IS NOT NULL AND joined_at IS NOT NULL))
);
CREATE UNIQUE INDEX corporate_employees_email_idx ON corporate_employees(corporate_id, email) WHERE email IS NOT NULL AND status IN ('invited', 'active');
CREATE UNIQUE INDEX corporate_employees_phone_idx ON corporate_employees(corporate_id, phone) WHERE phone IS NOT NULL AND status IN ('invited', 'active');
CREATE UNIQUE INDEX corporate_employees_user_idx ON corporate_employees(corporate_id, user_id) WHERE user_id IS NOT NULL AND status IN ('invited', 'active');
CREATE INDEX corporate_employees_lookup_idx ON corporate_employees(status, email, phone);
CREATE TRIGGER corporate_employees_updated BEFORE UPDATE ON corporate_employees FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- Company-paid credits are pass subscriptions with no order behind them.
ALTER TABLE pass_subscriptions ALTER COLUMN order_id DROP NOT NULL;
ALTER TABLE pass_subscriptions ADD COLUMN corporate_contract_id uuid REFERENCES corporate_contracts(id);
ALTER TABLE pass_subscriptions ADD CONSTRAINT pass_subscriptions_source_check CHECK ((order_id IS NULL) <> (corporate_contract_id IS NULL));
ALTER TABLE pass_subscriptions DROP CONSTRAINT pass_subscriptions_status_check;
ALTER TABLE pass_subscriptions ADD CONSTRAINT pass_subscriptions_status_check CHECK (status IN ('active', 'refunded', 'revoked'));
CREATE UNIQUE INDEX pass_subscriptions_corporate_period_idx ON pass_subscriptions(corporate_contract_id, user_id, starts_on) WHERE corporate_contract_id IS NOT NULL;

-- One invoice per contract period. Recorded by hand when the company pays.
CREATE TABLE corporate_invoices (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  contract_id   uuid NOT NULL REFERENCES corporate_contracts(id) ON DELETE CASCADE,
  period_start  date NOT NULL,
  period_end    date NOT NULL,
  seats         int  NOT NULL CHECK (seats > 0),
  amount        numeric(12,2) NOT NULL CHECK (amount >= 0),
  due_on        date NOT NULL,
  status        text NOT NULL DEFAULT 'due' CHECK (status IN ('due', 'paid', 'void')),
  paid_at       timestamptz,
  method        text CHECK (method IN ('cash', 'bank_transfer', 'wallet', 'card', 'instapay')),
  reference     text CHECK (char_length(reference) <= 100),
  recorded_by   uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at    timestamptz NOT NULL DEFAULT now(),
  CHECK (period_end >= period_start),
  CHECK (status <> 'paid' OR (paid_at IS NOT NULL AND method IS NOT NULL))
);
-- A voided invoice can be issued again.
CREATE UNIQUE INDEX corporate_invoices_period_idx ON corporate_invoices(contract_id, period_start) WHERE status <> 'void';
CREATE INDEX corporate_invoices_due_idx ON corporate_invoices(status, due_on);

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['corporate_accounts','corporate_managers','corporate_contracts','corporate_employees','corporate_invoices'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
