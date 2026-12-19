-- Gym management, part 3a: group classes.
-- A weekly schedule per branch, member booking with a waitlist that moves up
-- automatically, cancelled dates, and attendance at the desk.

CREATE TABLE gym_classes (
  id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id              uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  branch_id           uuid NOT NULL,
  name                text NOT NULL CHECK (char_length(name) BETWEEN 2 AND 60),
  description         text NOT NULL DEFAULT '' CHECK (char_length(description) <= 500),
  coach_user_id       uuid REFERENCES users(id) ON DELETE SET NULL,
  -- Shown to members; filled from the coach's profile or typed in.
  coach_name          text CHECK (char_length(coach_name) <= 60),
  -- 0 = Sunday ... 6 = Saturday (like extract(dow)).
  weekday             int NOT NULL CHECK (weekday BETWEEN 0 AND 6),
  starts_at           time NOT NULL,
  duration_min        int NOT NULL DEFAULT 60 CHECK (duration_min BETWEEN 15 AND 240),
  capacity            int NOT NULL CHECK (capacity BETWEEN 1 AND 500),
  book_ahead_days     int NOT NULL DEFAULT 7 CHECK (book_ahead_days BETWEEN 0 AND 30),
  -- Cancelling later than this before the start counts as a late cancel.
  cancel_cutoff_min   int NOT NULL DEFAULT 120 CHECK (cancel_cutoff_min BETWEEN 0 AND 2880),
  gender              text CHECK (gender IN ('male', 'female')),
  status              text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'archived')),
  created_at          timestamptz NOT NULL DEFAULT now(),
  FOREIGN KEY (gym_id, branch_id) REFERENCES gym_branches(gym_id, id)
);
CREATE INDEX gym_classes_gym_idx ON gym_classes(gym_id, status, weekday, starts_at);

CREATE TABLE gym_class_bookings (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id        uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  class_id      uuid NOT NULL REFERENCES gym_classes(id) ON DELETE CASCADE,
  class_date    date NOT NULL,
  member_id     uuid NOT NULL,
  status        text NOT NULL CHECK (status IN ('booked', 'waitlist', 'cancelled', 'attended', 'no_show')),
  late_cancel   boolean NOT NULL DEFAULT false,
  booked_by     uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at    timestamptz NOT NULL DEFAULT now(),
  -- When they joined the waitlist / got a spot / cancelled.
  waitlisted_at timestamptz,
  promoted_at   timestamptz,
  cancelled_at  timestamptz,
  marked_by     uuid REFERENCES users(id) ON DELETE SET NULL,
  FOREIGN KEY (gym_id, member_id) REFERENCES gym_members(gym_id, id) ON DELETE CASCADE
);
CREATE UNIQUE INDEX gym_class_bookings_once_uidx ON gym_class_bookings(class_id, class_date, member_id) WHERE status <> 'cancelled';
CREATE INDEX gym_class_bookings_class_idx ON gym_class_bookings(class_id, class_date, status, created_at);
CREATE INDEX gym_class_bookings_member_idx ON gym_class_bookings(member_id, class_date DESC);

-- A single date a class doesn't run (holiday, coach away).
CREATE TABLE gym_class_cancellations (
  class_id    uuid NOT NULL REFERENCES gym_classes(id) ON DELETE CASCADE,
  class_date  date NOT NULL,
  reason      text NOT NULL DEFAULT '' CHECK (char_length(reason) <= 200),
  created_by  uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at  timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (class_id, class_date)
);

INSERT INTO permissions (code, description) VALUES
  ('class.manage', 'Create and change the class schedule'),
  ('class.roster', 'See class rosters, book members and mark attendance');
INSERT INTO role_permissions (role_code, permission_code) VALUES
  ('gym_owner', 'class.manage'), ('gym_owner', 'class.roster'),
  ('gym_manager', 'class.manage'), ('gym_manager', 'class.roster'),
  ('branch_manager', 'class.manage'), ('branch_manager', 'class.roster'),
  ('receptionist', 'class.roster'),
  ('gym_coach', 'class.roster'),
  ('super_admin', 'class.manage'), ('super_admin', 'class.roster');

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['gym_classes', 'gym_class_bookings', 'gym_class_cancellations'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
