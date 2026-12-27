-- Featured (sponsored) coach listings, sold by GymMate and always labelled as
-- ads in the app. They never change the order of search results or matches.
CREATE TABLE featured_coaches (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  coach_user_id  uuid NOT NULL REFERENCES coach_profiles(user_id) ON DELETE CASCADE,
  starts_on      date NOT NULL,
  ends_on        date NOT NULL,
  amount         numeric(10,2) NOT NULL DEFAULT 0 CHECK (amount >= 0),
  note           text NOT NULL DEFAULT '' CHECK (char_length(note) <= 300),
  status         text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'ended')),
  created_by     uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_on >= starts_on AND ends_on <= starts_on + 366)
);
CREATE INDEX featured_coaches_live_idx ON featured_coaches(status, starts_on, ends_on);

ALTER TABLE featured_coaches ENABLE ROW LEVEL SECURITY;
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
