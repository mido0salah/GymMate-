-- Online coaches a gym recommends to its members. When a member of the gym
-- buys a package from one of them, the gym gets a share of the platform's
-- commission (the coach's payout doesn't change).
CREATE TABLE gym_coach_partners (
  gym_id        uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  coach_user_id uuid NOT NULL REFERENCES coach_profiles(user_id) ON DELETE CASCADE,
  note          text NOT NULL DEFAULT '' CHECK (char_length(note) <= 200),
  status        text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'ended')),
  ended_by      text CHECK (ended_by IN ('gym', 'coach')),
  created_by    uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (gym_id, coach_user_id)
);
CREATE TRIGGER gym_coach_partners_updated BEFORE UPDATE ON gym_coach_partners FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE INDEX gym_coach_partners_coach_idx ON gym_coach_partners (coach_user_id) WHERE status = 'active';

DO $$
BEGIN
  ALTER TABLE public.gym_coach_partners ENABLE ROW LEVEL SECURITY;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
