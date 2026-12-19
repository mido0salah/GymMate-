-- Gym management, part 3b: personal training (PT).
-- Packages of sessions, sold to a member with a gym coach; sessions are
-- scheduled and marked done / no-show by the coach or the desk.

CREATE TABLE gym_pt_packages (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id      uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  name_en     text NOT NULL CHECK (char_length(name_en) BETWEEN 2 AND 80),
  name_ar     text NOT NULL CHECK (char_length(name_ar) BETWEEN 2 AND 80),
  sessions    int NOT NULL CHECK (sessions BETWEEN 1 AND 200),
  price       numeric(10,2) NOT NULL CHECK (price >= 0),
  valid_days  int NOT NULL CHECK (valid_days BETWEEN 1 AND 730),
  status      text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'archived')),
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX gym_pt_packages_gym_idx ON gym_pt_packages(gym_id, status);

CREATE TABLE gym_pt_subscriptions (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id          uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  branch_id       uuid,
  member_id       uuid NOT NULL,
  package_id      uuid REFERENCES gym_pt_packages(id) ON DELETE SET NULL,
  name_en         text NOT NULL,
  name_ar         text NOT NULL,
  coach_user_id   uuid REFERENCES users(id) ON DELETE SET NULL,
  sessions_total  int NOT NULL CHECK (sessions_total > 0),
  sessions_used   int NOT NULL DEFAULT 0,
  price           numeric(10,2) NOT NULL CHECK (price >= 0),
  amount_paid     numeric(10,2) NOT NULL DEFAULT 0 CHECK (amount_paid >= 0),
  starts_on       date NOT NULL,
  ends_on         date NOT NULL,
  status          text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'finished', 'expired', 'cancelled')),
  cancel_reason   text,
  created_by      uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at      timestamptz NOT NULL DEFAULT now(),
  CHECK (sessions_used BETWEEN 0 AND sessions_total),
  CHECK (amount_paid <= price),
  CHECK (ends_on >= starts_on),
  FOREIGN KEY (gym_id, branch_id) REFERENCES gym_branches(gym_id, id),
  FOREIGN KEY (gym_id, member_id) REFERENCES gym_members(gym_id, id) ON DELETE CASCADE
);
CREATE INDEX gym_pt_subs_member_idx ON gym_pt_subscriptions(member_id, created_at DESC);
CREATE INDEX gym_pt_subs_coach_idx ON gym_pt_subscriptions(gym_id, coach_user_id, status);

CREATE TABLE gym_pt_sessions (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id           uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  subscription_id  uuid NOT NULL REFERENCES gym_pt_subscriptions(id) ON DELETE CASCADE,
  coach_user_id    uuid REFERENCES users(id) ON DELETE SET NULL,
  scheduled_at     timestamptz NOT NULL,
  duration_min     int NOT NULL DEFAULT 60 CHECK (duration_min BETWEEN 15 AND 240),
  -- done and no_show use up a session; cancelled gives it back.
  status           text NOT NULL DEFAULT 'scheduled' CHECK (status IN ('scheduled', 'done', 'no_show', 'cancelled')),
  note             text NOT NULL DEFAULT '' CHECK (char_length(note) <= 500),
  marked_by        uuid REFERENCES users(id) ON DELETE SET NULL,
  marked_at        timestamptz,
  created_by       uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at       timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX gym_pt_sessions_sub_idx ON gym_pt_sessions(subscription_id, scheduled_at);
CREATE INDEX gym_pt_sessions_day_idx ON gym_pt_sessions(gym_id, scheduled_at);
CREATE INDEX gym_pt_sessions_coach_idx ON gym_pt_sessions(coach_user_id, scheduled_at);

-- Payments for PT go in the same gym payments (and get receipt numbers).
ALTER TABLE gym_payments ADD COLUMN pt_subscription_id uuid REFERENCES gym_pt_subscriptions(id) ON DELETE SET NULL;

INSERT INTO permissions (code, description) VALUES
  ('pt.manage',   'Create and change personal-training packages'),
  ('pt.sell',     'Sell personal training and schedule sessions for any coach'),
  ('pt.session',  'Run and mark your own personal-training sessions');
INSERT INTO role_permissions (role_code, permission_code) VALUES
  ('gym_owner', 'pt.manage'), ('gym_owner', 'pt.sell'), ('gym_owner', 'pt.session'),
  ('gym_manager', 'pt.manage'), ('gym_manager', 'pt.sell'), ('gym_manager', 'pt.session'),
  ('branch_manager', 'pt.sell'), ('branch_manager', 'pt.session'),
  ('receptionist', 'pt.sell'),
  ('gym_coach', 'pt.session'),
  ('super_admin', 'pt.manage'), ('super_admin', 'pt.sell'), ('super_admin', 'pt.session');

-- Daily: end PT that ran out of time, and remind members of tomorrow's sessions.
CREATE OR REPLACE FUNCTION run_pt_jobs(today date DEFAULT (now() AT TIME ZONE 'Africa/Cairo')::date)
RETURNS TABLE (expired int, reminded int) LANGUAGE plpgsql AS $$
DECLARE e int; r int;
BEGIN
  WITH x AS (UPDATE gym_pt_subscriptions SET status = 'expired' WHERE status = 'active' AND ends_on < today RETURNING 1)
  SELECT count(*) INTO e FROM x;

  WITH ins AS (
    INSERT INTO notifications (user_id, type, title_en, title_ar, body_en, body_ar, data, dedupe_key)
    SELECT gm.user_id, 'pt.session_tomorrow',
           'Training session tomorrow', 'عندك سيشن بكرة',
           format('Your session at %s is tomorrow at %s.', g.name, to_char(s.scheduled_at AT TIME ZONE 'Africa/Cairo', 'HH24:MI')),
           format('السيشن بتاعتك في %s بكرة الساعة %s.', g.name, to_char(s.scheduled_at AT TIME ZONE 'Africa/Cairo', 'HH24:MI')),
           json_build_object('gymId', g.id, 'sessionId', s.id),
           'pt.session_tomorrow:' || s.id
      FROM gym_pt_sessions s
      JOIN gym_pt_subscriptions sub ON sub.id = s.subscription_id
      JOIN gym_members gm ON gm.id = sub.member_id
      JOIN gyms g ON g.id = s.gym_id
     WHERE s.status = 'scheduled' AND gm.user_id IS NOT NULL
       AND (s.scheduled_at AT TIME ZONE 'Africa/Cairo')::date = today + 1
    ON CONFLICT DO NOTHING
    RETURNING 1)
  SELECT count(*) INTO r FROM ins;
  RETURN QUERY SELECT e, r;
END $$;

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['gym_pt_packages', 'gym_pt_subscriptions', 'gym_pt_sessions'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
