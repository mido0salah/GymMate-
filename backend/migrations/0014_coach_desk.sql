-- Coach part 1: the daily command center.
-- Tags on each client, private notes, payments taken outside the app (cash,
-- InstaPay, wallets) with the period they cover, and the coach's own library
-- of reusable programs.

-- Short labels the coach filters by ("cutting", "VIP", "injury").
ALTER TABLE coach_clients
  ADD COLUMN tags text[] NOT NULL DEFAULT '{}' CHECK (cardinality(tags) <= 10);

-- Notes and payments belong to the coach and the client, not one link, so
-- they survive a pause, an end and a later restart.
CREATE TABLE coach_client_notes (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  coach_user_id   uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  client_user_id  uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  body            text NOT NULL CHECK (char_length(body) BETWEEN 1 AND 4000),
  pinned          boolean NOT NULL DEFAULT false,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX coach_client_notes_idx ON coach_client_notes(coach_user_id, client_user_id, created_at DESC);
CREATE TRIGGER coach_client_notes_updated BEFORE UPDATE ON coach_client_notes FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE coach_client_payments (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  coach_user_id   uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  client_user_id  uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  amount          numeric(10,2) NOT NULL CHECK (amount > 0 AND amount <= 1000000),
  method          text NOT NULL CHECK (method IN ('cash', 'instapay', 'wallet', 'bank_transfer', 'other')),
  paid_on         date NOT NULL,
  covers_from     date NOT NULL,
  covers_to       date NOT NULL,
  note            text NOT NULL DEFAULT '' CHECK (char_length(note) <= 300),
  created_at      timestamptz NOT NULL DEFAULT now(),
  voided_at       timestamptz,
  void_reason     text CHECK (char_length(void_reason) <= 200),
  CHECK (covers_to >= covers_from)
);
CREATE INDEX coach_client_payments_client_idx ON coach_client_payments(coach_user_id, client_user_id, covers_to DESC) WHERE voided_at IS NULL;
CREATE INDEX coach_client_payments_month_idx ON coach_client_payments(coach_user_id, paid_on) WHERE voided_at IS NULL;

-- A program the coach keeps to reuse. `days` has the same shape the program
-- editor sends (exercise ids and targets).
CREATE TABLE coach_library_programs (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  coach_user_id   uuid NOT NULL REFERENCES coach_profiles(user_id) ON DELETE CASCADE,
  title_en        text NOT NULL CHECK (char_length(title_en) BETWEEN 2 AND 80),
  title_ar        text NOT NULL CHECK (char_length(title_ar) BETWEEN 2 AND 80),
  level           text CHECK (level IN ('beginner', 'intermediate', 'advanced')),
  goal            text CHECK (goal IN ('lose_fat', 'build_muscle', 'tone', 'maintain')),
  days            jsonb NOT NULL CHECK (jsonb_typeof(days) = 'array'),
  times_assigned  int NOT NULL DEFAULT 0,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX coach_library_programs_coach_idx ON coach_library_programs(coach_user_id, updated_at DESC);
CREATE TRIGGER coach_library_programs_updated BEFORE UPDATE ON coach_library_programs FOR EACH ROW EXECUTE FUNCTION set_updated_at();

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['coach_client_notes', 'coach_client_payments', 'coach_library_programs'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
