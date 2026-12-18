-- Gym management, part 1: money and the front desk.
-- Fuller member records, offers and discounts, balances with a due date
-- (installments), numbered receipts, expenses, and end-of-shift cash closes.

-- ------------------------------------------------------------ members
ALTER TABLE gym_members
  ADD COLUMN gender          text CHECK (gender IN ('male', 'female')),
  ADD COLUMN birth_date      date CHECK (birth_date > '1900-01-01'),
  ADD COLUMN emergency_phone text CHECK (emergency_phone IS NULL OR emergency_phone ~ '^\+\d{8,15}$'),
  ADD COLUMN national_id     text CHECK (national_id IS NULL OR national_id ~ '^\d{14}$'),
  ADD COLUMN photo_path      text;

-- ------------------------------------------------------------- offers
CREATE TABLE gym_offers (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id      uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  name        text NOT NULL CHECK (char_length(name) BETWEEN 2 AND 80),
  -- Optional code the desk types in (or a member uses online).
  code        text CHECK (code ~ '^[A-Z0-9]{3,20}$'),
  kind        text NOT NULL CHECK (kind IN ('percent', 'amount')),
  value       numeric(10,2) NOT NULL CHECK (value > 0),
  -- Plans it applies to; empty means every plan.
  plan_ids    uuid[] NOT NULL DEFAULT '{}',
  starts_on   date,
  ends_on     date,
  max_uses    int CHECK (max_uses > 0),
  uses        int NOT NULL DEFAULT 0,
  status      text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'archived')),
  created_by  uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at  timestamptz NOT NULL DEFAULT now(),
  CHECK (kind <> 'percent' OR value <= 100),
  CHECK (ends_on IS NULL OR starts_on IS NULL OR ends_on >= starts_on)
);
CREATE INDEX gym_offers_gym_idx ON gym_offers(gym_id, status);
CREATE UNIQUE INDEX gym_offers_code_uidx ON gym_offers(gym_id, code) WHERE code IS NOT NULL AND status = 'active';

-- --------------------------------------------------------- memberships
-- `price` stays what the member owes; `list_price` is the plan's price at sale.
-- With `balance_due_on` set, the membership runs before it's fully paid and
-- the rest is due on that date (an installment).
ALTER TABLE memberships
  ADD COLUMN list_price      numeric(10,2) CHECK (list_price >= 0),
  ADD COLUMN discount        numeric(10,2) NOT NULL DEFAULT 0 CHECK (discount >= 0),
  ADD COLUMN discount_reason text CHECK (char_length(discount_reason) <= 200),
  ADD COLUMN offer_id        uuid REFERENCES gym_offers(id) ON DELETE SET NULL,
  ADD COLUMN balance_due_on  date;
UPDATE memberships SET list_price = price;
CREATE INDEX memberships_balance_idx ON memberships(gym_id, balance_due_on) WHERE amount_paid < price;

-- ------------------------------------------------------------ receipts
-- Every payment gets the gym's next receipt number (1, 2, 3, ...).
CREATE TABLE gym_receipt_counters (
  gym_id   uuid PRIMARY KEY REFERENCES gyms(id) ON DELETE CASCADE,
  last_no  int NOT NULL
);
ALTER TABLE gym_payments ADD COLUMN receipt_no int;

DO $$
BEGIN
  PERFORM set_config('gymmate.purge', 'on', true);
  UPDATE gym_payments p SET receipt_no = n.rn
    FROM (SELECT id, row_number() OVER (PARTITION BY gym_id ORDER BY created_at, id) AS rn FROM gym_payments) n
   WHERE n.id = p.id;
  INSERT INTO gym_receipt_counters (gym_id, last_no)
  SELECT gym_id, max(receipt_no) FROM gym_payments GROUP BY gym_id;
  PERFORM set_config('gymmate.purge', '', true);
END $$;

CREATE OR REPLACE FUNCTION next_receipt_no() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO gym_receipt_counters AS c (gym_id, last_no) VALUES (NEW.gym_id, 1)
  ON CONFLICT (gym_id) DO UPDATE SET last_no = c.last_no + 1
  RETURNING last_no INTO NEW.receipt_no;
  RETURN NEW;
END $$;
CREATE TRIGGER gym_payments_receipt_no BEFORE INSERT ON gym_payments FOR EACH ROW EXECUTE FUNCTION next_receipt_no();
CREATE UNIQUE INDEX gym_payments_receipt_uidx ON gym_payments(gym_id, receipt_no);
CREATE INDEX gym_payments_staff_idx ON gym_payments(gym_id, received_by, created_at);

-- ------------------------------------------------------------ expenses
CREATE TABLE gym_expenses (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id       uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  branch_id    uuid,
  category     text NOT NULL CHECK (category IN ('rent', 'salaries', 'utilities', 'maintenance', 'equipment', 'marketing', 'supplies', 'other')),
  amount       numeric(10,2) NOT NULL CHECK (amount > 0),
  method       text NOT NULL CHECK (method IN ('cash', 'card', 'wallet', 'bank_transfer')),
  spent_on     date NOT NULL,
  note         text NOT NULL DEFAULT '' CHECK (char_length(note) <= 300),
  created_by   uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at   timestamptz NOT NULL DEFAULT now(),
  -- Expenses aren't deleted; a mistake is voided with a reason.
  voided_at    timestamptz,
  voided_by    uuid REFERENCES users(id) ON DELETE SET NULL,
  void_reason  text,
  FOREIGN KEY (gym_id, branch_id) REFERENCES gym_branches(gym_id, id)
);
CREATE INDEX gym_expenses_gym_idx ON gym_expenses(gym_id, spent_on DESC);

-- --------------------------------------------------------- cash closes
-- A staff member closes their shift: the cash they took since their last
-- close, minus cash expenses they paid, against what they count in the drawer.
CREATE TABLE gym_cash_closes (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id         uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  branch_id      uuid,
  closed_by      uuid NOT NULL REFERENCES users(id),
  period_start   timestamptz NOT NULL,
  period_end     timestamptz NOT NULL,
  totals         jsonb NOT NULL,
  expected_cash  numeric(10,2) NOT NULL,
  counted_cash   numeric(10,2) NOT NULL CHECK (counted_cash >= 0),
  difference     numeric(10,2) GENERATED ALWAYS AS (counted_cash - expected_cash) STORED,
  note           text NOT NULL DEFAULT '' CHECK (char_length(note) <= 300),
  created_at     timestamptz NOT NULL DEFAULT now(),
  FOREIGN KEY (gym_id, branch_id) REFERENCES gym_branches(gym_id, id)
);
CREATE INDEX gym_cash_closes_gym_idx ON gym_cash_closes(gym_id, created_at DESC);
CREATE INDEX gym_cash_closes_staff_idx ON gym_cash_closes(gym_id, closed_by, period_end DESC);
CREATE TRIGGER gym_cash_closes_immutable BEFORE UPDATE OR DELETE ON gym_cash_closes FOR EACH ROW EXECUTE FUNCTION forbid_change();

-- --------------------------------------------------------- permissions
INSERT INTO permissions (code, description) VALUES
  ('expense.manage', 'Record and void gym expenses'),
  ('discount.give',  'Give a discount by hand when selling a plan'),
  ('offer.manage',   'Create and end offers and discount codes'),
  ('finance.close',  'Close a cash shift');
INSERT INTO role_permissions (role_code, permission_code) VALUES
  ('gym_owner', 'expense.manage'), ('gym_owner', 'discount.give'), ('gym_owner', 'offer.manage'), ('gym_owner', 'finance.close'),
  ('gym_manager', 'expense.manage'), ('gym_manager', 'discount.give'), ('gym_manager', 'offer.manage'), ('gym_manager', 'finance.close'),
  ('branch_manager', 'expense.manage'), ('branch_manager', 'discount.give'), ('branch_manager', 'finance.close'),
  ('receptionist', 'finance.close'),
  ('super_admin', 'expense.manage'), ('super_admin', 'discount.give'), ('super_admin', 'offer.manage'), ('super_admin', 'finance.close');

-- ---------------------------------------------------------------- jobs
-- Same jobs as before, plus: a renewal sold on installment starts on its date
-- even if not fully paid, and members are reminded when a balance falls due.
CREATE OR REPLACE FUNCTION run_membership_jobs(today date DEFAULT (now() AT TIME ZONE 'Africa/Cairo')::date)
RETURNS TABLE (activated int, expired int, unfrozen int, reminded int) LANGUAGE plpgsql AS $$
DECLARE a int; e int; u int; r int; r2 int;
BEGIN
  PERFORM set_config('gymmate.actor', '', true);
  WITH thawed AS (
    UPDATE memberships m
       SET status = 'active', status_reason = 'freeze_ended',
           ends_on = m.ends_on + (today - m.frozen_on),
           freeze_days_used = m.freeze_days_used + (today - m.frozen_on),
           frozen_on = NULL, freeze_until = NULL
     WHERE m.status = 'frozen' AND m.freeze_until <= today
    RETURNING 1)
  SELECT count(*) INTO u FROM thawed;

  WITH done AS (
    UPDATE memberships SET status = 'expired', status_reason = 'ended'
     WHERE status = 'active' AND ends_on < today
    RETURNING 1)
  SELECT count(*) INTO e FROM done;

  WITH started AS (
    UPDATE memberships p SET status = 'active', status_reason = 'started'
     WHERE p.status = 'pending' AND p.starts_on <= today
       AND (p.amount_paid >= p.price OR p.balance_due_on IS NOT NULL)
       AND NOT EXISTS (SELECT 1 FROM memberships x WHERE x.member_id = p.member_id AND x.status IN ('active', 'frozen'))
    RETURNING 1)
  SELECT count(*) INTO a FROM started;

  WITH ins AS (
    INSERT INTO notifications (user_id, type, title_en, title_ar, body_en, body_ar, data, dedupe_key)
    SELECT gm.user_id, 'membership.expiring',
           'Your membership ends soon', 'اشتراكك قرب يخلص',
           format('Your %s membership at %s ends on %s.', p.name_en, g.name, m.ends_on),
           format('اشتراك %s في %s بيخلص يوم %s.', p.name_ar, g.name, m.ends_on),
           json_build_object('membershipId', m.id, 'gymId', m.gym_id, 'endsOn', m.ends_on),
           'membership.expiring:' || m.id
      FROM memberships m
      JOIN gym_members gm ON gm.id = m.member_id
      JOIN membership_plans p ON p.id = m.plan_id
      JOIN gyms g ON g.id = m.gym_id
     WHERE m.status = 'active' AND gm.user_id IS NOT NULL AND m.ends_on BETWEEN today AND today + 3
       AND NOT EXISTS (SELECT 1 FROM memberships n WHERE n.member_id = m.member_id AND n.status = 'pending')
    ON CONFLICT DO NOTHING
    RETURNING 1)
  SELECT count(*) INTO r FROM ins;

  WITH ins AS (
    INSERT INTO notifications (user_id, type, title_en, title_ar, body_en, body_ar, data, dedupe_key)
    SELECT gm.user_id, 'membership.balance_due',
           'A payment is due', 'عليك قسط مستحق',
           format('%s EGP is due on your %s membership at %s.', to_char(m.price - m.amount_paid, 'FM999999990.00'), p.name_en, g.name),
           format('عليك %s جنيه لاشتراك %s في %s.', to_char(m.price - m.amount_paid, 'FM999999990.00'), p.name_ar, g.name),
           json_build_object('membershipId', m.id, 'gymId', m.gym_id, 'dueOn', m.balance_due_on),
           'membership.balance_due:' || m.id || ':' || m.balance_due_on
      FROM memberships m
      JOIN gym_members gm ON gm.id = m.member_id
      JOIN membership_plans p ON p.id = m.plan_id
      JOIN gyms g ON g.id = m.gym_id
     WHERE m.status IN ('active', 'frozen', 'pending') AND gm.user_id IS NOT NULL
       AND m.amount_paid < m.price AND m.balance_due_on <= today
    ON CONFLICT DO NOTHING
    RETURNING 1)
  SELECT count(*) INTO r2 FROM ins;

  RETURN QUERY SELECT a, e, u, r + r2;
END $$;

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['gym_offers', 'gym_receipt_counters', 'gym_expenses', 'gym_cash_closes'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
