-- Digital PT client file: assessments (initial and follow-up measurements,
-- InBody numbers, goals and injuries) next to the PT packages, sessions and
-- payments that already exist; and the coach's share of each package.

-- Percent of a PT package's price that goes to the coach, earned session by
-- session. Copied to each sale so later changes don't rewrite old pay.
ALTER TABLE gym_pt_packages ADD COLUMN coach_share_pct numeric(5,2) NOT NULL DEFAULT 0 CHECK (coach_share_pct BETWEEN 0 AND 100);
ALTER TABLE gym_pt_subscriptions ADD COLUMN coach_share_pct numeric(5,2) NOT NULL DEFAULT 0 CHECK (coach_share_pct BETWEEN 0 AND 100);

CREATE TABLE gym_pt_assessments (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id         uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  member_id      uuid NOT NULL,
  coach_user_id  uuid REFERENCES users(id) ON DELETE SET NULL,
  kind           text NOT NULL DEFAULT 'check' CHECK (kind IN ('initial', 'check')),
  taken_on       date NOT NULL,
  weight_kg      numeric(5,1) CHECK (weight_kg BETWEEN 20 AND 400),
  body_fat_pct   numeric(4,1) CHECK (body_fat_pct BETWEEN 2 AND 75),
  muscle_kg      numeric(5,1) CHECK (muscle_kg BETWEEN 5 AND 200),
  waist_cm       numeric(5,1) CHECK (waist_cm BETWEEN 30 AND 250),
  chest_cm       numeric(5,1) CHECK (chest_cm BETWEEN 30 AND 250),
  hips_cm        numeric(5,1) CHECK (hips_cm BETWEEN 30 AND 250),
  arm_cm         numeric(5,1) CHECK (arm_cm BETWEEN 10 AND 100),
  thigh_cm       numeric(5,1) CHECK (thigh_cm BETWEEN 20 AND 150),
  resting_hr     int CHECK (resting_hr BETWEEN 30 AND 220),
  goals          text NOT NULL DEFAULT '' CHECK (char_length(goals) <= 500),
  injuries       text NOT NULL DEFAULT '' CHECK (char_length(injuries) <= 500),
  notes          text NOT NULL DEFAULT '' CHECK (char_length(notes) <= 1000),
  created_by     uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  FOREIGN KEY (gym_id, member_id) REFERENCES gym_members(gym_id, id) ON DELETE CASCADE
);
CREATE INDEX gym_pt_assessments_member_idx ON gym_pt_assessments(member_id, taken_on DESC);

-- Managers can open any member's training file; a coach opens the files of
-- members they train (checked in the API).
INSERT INTO permissions (code, description) VALUES
  ('pt.files', 'Open every member''s personal-training file');
INSERT INTO role_permissions (role_code, permission_code) VALUES
  ('gym_owner', 'pt.files'), ('gym_manager', 'pt.files'), ('branch_manager', 'pt.files'), ('super_admin', 'pt.files');

DO $$
BEGIN
  ALTER TABLE public.gym_pt_assessments ENABLE ROW LEVEL SECURITY;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
