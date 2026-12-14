-- Phase 5: online payments and payouts. A provider-neutral order, verified
-- provider callbacks, fulfilment (coach packages, gym plans), and a ledger
-- that holds each party's money until it's paid out.

-- What a coach sells.
CREATE TABLE coach_packages (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  coach_user_id   uuid NOT NULL REFERENCES coach_profiles(user_id) ON DELETE CASCADE,
  title_en        text NOT NULL CHECK (char_length(title_en) BETWEEN 2 AND 80),
  title_ar        text NOT NULL CHECK (char_length(title_ar) BETWEEN 2 AND 80),
  description     text NOT NULL DEFAULT '' CHECK (char_length(description) <= 1000),
  mode            text NOT NULL DEFAULT 'online' CHECK (mode IN ('online', 'in_gym')),
  duration_days   int  NOT NULL CHECK (duration_days BETWEEN 7 AND 365),
  price           numeric(10,2) NOT NULL CHECK (price >= 50 AND price <= 100000),
  status          text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'archived')),
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX coach_packages_coach_idx ON coach_packages(coach_user_id) WHERE status = 'active';
CREATE TRIGGER coach_packages_updated BEFORE UPDATE ON coach_packages FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- Gyms choose which plans members can buy or renew in the app.
ALTER TABLE membership_plans ADD COLUMN sell_online boolean NOT NULL DEFAULT false;

-- One purchase. Amounts are frozen at checkout, including the commission.
CREATE TABLE orders (
  id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id            uuid NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
  kind               text NOT NULL CHECK (kind IN ('coach_package', 'gym_plan')),
  coach_package_id   uuid REFERENCES coach_packages(id),
  plan_id            uuid REFERENCES membership_plans(id),
  payee_type         text NOT NULL CHECK (payee_type IN ('coach', 'gym')),
  payee_id           uuid NOT NULL,          -- coach user id or gym id
  title              text NOT NULL,
  amount             numeric(10,2) NOT NULL CHECK (amount > 0),
  currency           text NOT NULL DEFAULT 'EGP' CHECK (currency = 'EGP'),
  commission_rate    numeric(5,4) NOT NULL CHECK (commission_rate >= 0 AND commission_rate < 1),
  commission_amount  numeric(10,2) NOT NULL CHECK (commission_amount >= 0),
  payee_amount       numeric(10,2) NOT NULL CHECK (payee_amount >= 0),
  status             text NOT NULL DEFAULT 'pending'
                     CHECK (status IN ('pending', 'paid', 'failed', 'expired', 'refunded')),
  provider           text NOT NULL CHECK (provider IN ('paymob', 'test')),
  provider_ref       text,                   -- intention / checkout id
  provider_txn_id    text,                   -- the successful transaction
  checkout_url       text,
  idempotency_key    text NOT NULL CHECK (char_length(idempotency_key) BETWEEN 8 AND 80),
  failure_reason     text,
  paid_at            timestamptz,
  refunded_at        timestamptz,
  fulfilled_ref      uuid,                   -- membership or coach subscription created
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now(),
  CHECK (commission_amount + payee_amount = amount),
  CHECK ((kind = 'coach_package') = (coach_package_id IS NOT NULL)),
  CHECK ((kind = 'gym_plan') = (plan_id IS NOT NULL)),
  UNIQUE (user_id, idempotency_key)
);
CREATE UNIQUE INDEX orders_provider_txn_uidx ON orders(provider, provider_txn_id) WHERE provider_txn_id IS NOT NULL;
CREATE INDEX orders_user_idx ON orders(user_id, created_at DESC);
CREATE INDEX orders_payee_idx ON orders(payee_type, payee_id, created_at DESC);
CREATE INDEX orders_pending_idx ON orders(created_at) WHERE status = 'pending';
CREATE TRIGGER orders_updated BEFORE UPDATE ON orders FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- Every callback we receive, verified or not. Append-only.
CREATE TABLE payment_events (
  id            bigserial PRIMARY KEY,
  provider      text NOT NULL,
  order_id      uuid REFERENCES orders(id),
  txn_id        text,
  type          text NOT NULL,              -- payment / refund / void / unknown
  success       boolean,
  verified      boolean NOT NULL,
  payload       jsonb NOT NULL,
  received_at   timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX payment_events_order_idx ON payment_events(order_id, received_at);
CREATE TRIGGER payment_events_immutable BEFORE UPDATE OR DELETE ON payment_events
  FOR EACH ROW EXECUTE FUNCTION forbid_change();

-- Paid coaching periods.
CREATE TABLE coach_subscriptions (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  coach_client_id  uuid NOT NULL REFERENCES coach_clients(id) ON DELETE CASCADE,
  package_id       uuid NOT NULL REFERENCES coach_packages(id),
  order_id         uuid NOT NULL UNIQUE REFERENCES orders(id),
  starts_on        date NOT NULL,
  ends_on          date NOT NULL,
  status           text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'ended', 'refunded')),
  created_at       timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_on >= starts_on)
);
CREATE INDEX coach_subscriptions_link_idx ON coach_subscriptions(coach_client_id, ends_on DESC);

-- Money owed to coaches, gyms and the platform. Append-only; a balance is
-- the sum of its entries. Sales are held for a few days (refund window)
-- before they can be paid out.
CREATE TABLE ledger_entries (
  id            bigserial PRIMARY KEY,
  account_type  text NOT NULL CHECK (account_type IN ('coach', 'gym', 'platform')),
  account_id    uuid,                       -- NULL for the platform
  order_id      uuid REFERENCES orders(id),
  payout_id     uuid,
  kind          text NOT NULL CHECK (kind IN ('sale', 'commission', 'refund', 'payout', 'payout_reversal')),
  amount        numeric(12,2) NOT NULL CHECK (amount <> 0),
  available_at  timestamptz NOT NULL DEFAULT now(),
  created_at    timestamptz NOT NULL DEFAULT now(),
  CHECK ((account_type = 'platform') = (account_id IS NULL))
);
CREATE INDEX ledger_account_idx ON ledger_entries(account_type, account_id, created_at DESC);
CREATE TRIGGER ledger_entries_immutable BEFORE UPDATE OR DELETE ON ledger_entries
  FOR EACH ROW EXECUTE FUNCTION forbid_change();

CREATE TABLE payouts (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  account_type    text NOT NULL CHECK (account_type IN ('coach', 'gym')),
  account_id      uuid NOT NULL,
  amount          numeric(12,2) NOT NULL CHECK (amount >= 100),
  method          text NOT NULL CHECK (method IN ('instapay', 'bank_transfer', 'mobile_wallet')),
  destination     text NOT NULL CHECK (char_length(destination) BETWEEN 4 AND 120),
  status          text NOT NULL DEFAULT 'requested' CHECK (status IN ('requested', 'paid', 'rejected')),
  reference       text,
  note            text,
  requested_by    uuid REFERENCES users(id) ON DELETE SET NULL,
  reviewed_by     uuid REFERENCES users(id) ON DELETE SET NULL,
  reviewed_at     timestamptz,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now()
);
-- One open request per account keeps the balance check simple.
CREATE UNIQUE INDEX payouts_open_uidx ON payouts(account_type, account_id) WHERE status = 'requested';
CREATE TRIGGER payouts_updated BEFORE UPDATE ON payouts FOR EACH ROW EXECUTE FUNCTION set_updated_at();
ALTER TABLE ledger_entries ADD CONSTRAINT ledger_payout_fk FOREIGN KEY (payout_id) REFERENCES payouts(id);

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['coach_packages','orders','payment_events','coach_subscriptions','ledger_entries','payouts'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
