-- Coach part 4: keeping clients engaged. Daily habits the coach sets and the
-- client ticks, messages the coach writes once and the app sends on time,
-- and voice notes, photos and form videos in the chat.

CREATE TABLE coach_habits (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  coach_client_id  uuid NOT NULL REFERENCES coach_clients(id) ON DELETE CASCADE,
  coach_user_id    uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  client_user_id   uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  title            text NOT NULL CHECK (char_length(title) BETWEEN 2 AND 60),
  -- check: done or not; count: done once the value reaches the target.
  kind             text NOT NULL CHECK (kind IN ('check', 'count')),
  target           numeric(10,1) NOT NULL DEFAULT 1 CHECK (target > 0 AND target <= 100000),
  unit             text NOT NULL DEFAULT '' CHECK (char_length(unit) <= 20),
  status           text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'archived')),
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX coach_habits_client_idx ON coach_habits(client_user_id, status);
CREATE INDEX coach_habits_link_idx ON coach_habits(coach_client_id);
CREATE TRIGGER coach_habits_updated BEFORE UPDATE ON coach_habits FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE habit_checks (
  habit_id  uuid NOT NULL REFERENCES coach_habits(id) ON DELETE CASCADE,
  on_date   date NOT NULL,
  value     numeric(10,1) NOT NULL CHECK (value > 0),
  PRIMARY KEY (habit_id, on_date)
);

-- One rule per kind per coach. {name} in the body becomes the client's first name.
CREATE TABLE coach_automations (
  coach_user_id  uuid NOT NULL REFERENCES coach_profiles(user_id) ON DELETE CASCADE,
  kind           text NOT NULL CHECK (kind IN ('welcome', 'inactive', 'checkin_day', 'milestone')),
  enabled        boolean NOT NULL DEFAULT false,
  -- inactive: days without a workout; checkin_day: weekday (0 = Sunday); milestone: every N workouts.
  param          int NOT NULL DEFAULT 0 CHECK (param BETWEEN 0 AND 100),
  body           text NOT NULL CHECK (char_length(body) BETWEEN 1 AND 1000),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (coach_user_id, kind)
);
CREATE TRIGGER coach_automations_updated BEFORE UPDATE ON coach_automations FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- What was sent, so each message goes once per period.
CREATE TABLE coach_automation_sends (
  coach_client_id  uuid NOT NULL REFERENCES coach_clients(id) ON DELETE CASCADE,
  kind             text NOT NULL,
  period_key       text NOT NULL,
  sent_at          timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (coach_client_id, kind, period_key)
);

-- Voice notes, photos and videos in the chat. The file lives in private storage.
ALTER TABLE messages DROP CONSTRAINT IF EXISTS messages_body_check;
ALTER TABLE messages
  ADD COLUMN attachment_kind   text CHECK (attachment_kind IN ('voice', 'image', 'video')),
  ADD COLUMN attachment_path   text,
  ADD COLUMN attachment_mime   text,
  ADD COLUMN attachment_bytes  int CHECK (attachment_bytes > 0),
  ADD COLUMN duration_s        int CHECK (duration_s BETWEEN 0 AND 600),
  ADD CONSTRAINT messages_body_check CHECK (char_length(body) <= 4000 AND (char_length(body) >= 1 OR attachment_path IS NOT NULL)),
  ADD CONSTRAINT messages_attachment_check CHECK ((attachment_path IS NULL) = (attachment_kind IS NULL));

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['coach_habits', 'habit_checks', 'coach_automations', 'coach_automation_sends'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
