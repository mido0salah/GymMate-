-- Coach part 3: the business side. An intake form each new client fills in
-- (standard questions plus the coach's own), discount codes on coaching
-- packages, how clients pay the coach (shown in renewal reminders), and
-- numbered receipts for payments taken outside the app.

ALTER TABLE coach_profiles
  ADD COLUMN intake_questions     jsonb NOT NULL DEFAULT '[]' CHECK (jsonb_typeof(intake_questions) = 'array'),
  ADD COLUMN payment_instructions text  NOT NULL DEFAULT '' CHECK (char_length(payment_instructions) <= 500),
  ADD COLUMN last_receipt_no      int   NOT NULL DEFAULT 0;

-- One intake per coaching link; the client can update it.
CREATE TABLE coach_intakes (
  coach_client_id  uuid PRIMARY KEY REFERENCES coach_clients(id) ON DELETE CASCADE,
  answers          jsonb NOT NULL CHECK (jsonb_typeof(answers) = 'object'),
  submitted_at     timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER coach_intakes_updated BEFORE UPDATE ON coach_intakes FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE coach_discount_codes (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  coach_user_id  uuid NOT NULL REFERENCES coach_profiles(user_id) ON DELETE CASCADE,
  code           text NOT NULL CHECK (code ~ '^[A-Z0-9]{3,20}$'),
  kind           text NOT NULL CHECK (kind IN ('percent', 'amount')),
  value          numeric(10,2) NOT NULL CHECK (value > 0),
  -- Packages it applies to; empty means all of the coach's packages.
  package_ids    uuid[] NOT NULL DEFAULT '{}',
  ends_on        date,
  max_uses       int CHECK (max_uses > 0),
  uses           int NOT NULL DEFAULT 0,
  status         text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'archived')),
  created_at     timestamptz NOT NULL DEFAULT now(),
  CHECK (kind <> 'percent' OR value <= 90)
);
CREATE UNIQUE INDEX coach_discount_codes_uidx ON coach_discount_codes(coach_user_id, code) WHERE status = 'active';

-- What the buyer would have paid and the code that lowered it.
ALTER TABLE orders
  ADD COLUMN list_amount       numeric(10,2) CHECK (list_amount > 0),
  ADD COLUMN discount_code_id  uuid REFERENCES coach_discount_codes(id) ON DELETE SET NULL;

ALTER TABLE coach_client_payments ADD COLUMN receipt_no int;
CREATE UNIQUE INDEX coach_client_payments_receipt_uidx ON coach_client_payments(coach_user_id, receipt_no) WHERE receipt_no IS NOT NULL;

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['coach_intakes', 'coach_discount_codes'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
