-- Gap found in the competitor review (Everfit, Trainerize, Jefit, Hevy):
-- challenges with a leaderboard. A coach runs one for their clients, a gym
-- for its members; people join, and their score comes from what they already
-- log (workouts, training volume, minutes, gym visits).

CREATE TABLE challenges (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_kind     text NOT NULL CHECK (owner_kind IN ('coach', 'gym')),
  coach_user_id  uuid REFERENCES users(id) ON DELETE CASCADE,
  gym_id         uuid REFERENCES gyms(id) ON DELETE CASCADE,
  title          text NOT NULL CHECK (char_length(title) BETWEEN 2 AND 80),
  description    text NOT NULL DEFAULT '' CHECK (char_length(description) <= 500),
  metric         text NOT NULL CHECK (metric IN ('workouts', 'volume_kg', 'minutes', 'check_ins')),
  -- Optional finish line (e.g. 20 workouts); the leaderboard works without it.
  goal           numeric(12,1) CHECK (goal IS NULL OR goal > 0),
  prize          text NOT NULL DEFAULT '' CHECK (char_length(prize) <= 120),
  starts_on      date NOT NULL,
  ends_on        date NOT NULL,
  status         text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'cancelled')),
  created_by     uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_on >= starts_on AND ends_on <= starts_on + 92),
  CHECK ((owner_kind = 'coach') = (coach_user_id IS NOT NULL)),
  CHECK ((owner_kind = 'gym') = (gym_id IS NOT NULL))
);
CREATE INDEX challenges_coach_idx ON challenges(coach_user_id, ends_on DESC) WHERE coach_user_id IS NOT NULL;
CREATE INDEX challenges_gym_idx ON challenges(gym_id, ends_on DESC) WHERE gym_id IS NOT NULL;

CREATE TABLE challenge_participants (
  challenge_id  uuid NOT NULL REFERENCES challenges(id) ON DELETE CASCADE,
  user_id       uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  joined_at     timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (challenge_id, user_id)
);
CREATE INDEX challenge_participants_user_idx ON challenge_participants(user_id);

INSERT INTO permissions (code, description) VALUES ('challenge.manage', 'Run challenges for members');
INSERT INTO role_permissions (role_code, permission_code) VALUES
  ('gym_owner', 'challenge.manage'), ('gym_manager', 'challenge.manage'), ('branch_manager', 'challenge.manage'), ('super_admin', 'challenge.manage');

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['challenges', 'challenge_participants'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
