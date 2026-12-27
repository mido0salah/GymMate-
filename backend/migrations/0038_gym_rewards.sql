-- Member rewards: points for visits and for bringing a friend, spent as a
-- discount on the next membership. Each gym sets its own values (off until
-- the gym turns it on).
CREATE TABLE gym_reward_settings (
  gym_id           uuid PRIMARY KEY REFERENCES gyms(id) ON DELETE CASCADE,
  enabled          boolean NOT NULL DEFAULT false,
  points_per_visit int NOT NULL DEFAULT 10 CHECK (points_per_visit BETWEEN 0 AND 1000),
  referrer_points  int NOT NULL DEFAULT 300 CHECK (referrer_points BETWEEN 0 AND 100000),
  friend_points    int NOT NULL DEFAULT 100 CHECK (friend_points BETWEEN 0 AND 100000),
  point_value      numeric(8,3) NOT NULL DEFAULT 0.1 CHECK (point_value > 0 AND point_value <= 100),
  max_redeem_pct   int NOT NULL DEFAULT 20 CHECK (max_redeem_pct BETWEEN 1 AND 100),
  min_redeem       int NOT NULL DEFAULT 100 CHECK (min_redeem BETWEEN 1 AND 100000),
  updated_by       uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER gym_reward_settings_updated BEFORE UPDATE ON gym_reward_settings FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- The code a member shares with friends (made the first time they open rewards).
ALTER TABLE gym_members ADD COLUMN referral_code text CHECK (referral_code ~ '^[A-Z2-9]{6}$');
CREATE UNIQUE INDEX gym_members_referral_code_idx ON gym_members (gym_id, referral_code) WHERE referral_code IS NOT NULL;

CREATE TABLE gym_referrals (
  id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id             uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  referrer_member_id uuid NOT NULL REFERENCES gym_members(id) ON DELETE CASCADE,
  friend_member_id   uuid NOT NULL UNIQUE REFERENCES gym_members(id) ON DELETE CASCADE,
  status             text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'rewarded')),
  created_by         uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at         timestamptz NOT NULL DEFAULT now(),
  rewarded_at        timestamptz,
  CHECK (referrer_member_id <> friend_member_id)
);
CREATE INDEX gym_referrals_referrer_idx ON gym_referrals (referrer_member_id);

-- Points are a ledger: the balance is the sum. ref_key makes each award happen once.
CREATE TABLE gym_points (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id     uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  member_id  uuid NOT NULL REFERENCES gym_members(id) ON DELETE CASCADE,
  kind       text NOT NULL CHECK (kind IN ('visit', 'referral', 'friend_bonus', 'redeem', 'adjust')),
  points     int NOT NULL CHECK (points <> 0),
  ref_key    text,
  note       text NOT NULL DEFAULT '' CHECK (char_length(note) <= 200),
  created_by uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX gym_points_once_idx ON gym_points (member_id, ref_key) WHERE ref_key IS NOT NULL;
CREATE INDEX gym_points_member_idx ON gym_points (member_id, created_at DESC);

-- What points took off a membership (on top of any offer or discount).
ALTER TABLE memberships ADD COLUMN points_discount numeric(10,2) NOT NULL DEFAULT 0 CHECK (points_discount >= 0);

INSERT INTO permissions (code, description) VALUES
  ('rewards.manage', 'Set the gym''s points and referral rewards, and adjust a member''s points');
INSERT INTO role_permissions (role_code, permission_code) VALUES
  ('gym_owner', 'rewards.manage'), ('gym_manager', 'rewards.manage'), ('super_admin', 'rewards.manage');

DO $$
BEGIN
  ALTER TABLE public.gym_reward_settings ENABLE ROW LEVEL SECURITY;
  ALTER TABLE public.gym_referrals ENABLE ROW LEVEL SECURITY;
  ALTER TABLE public.gym_points ENABLE ROW LEVEL SECURITY;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
