-- Phase 3: coach system. Coach profiles and certifications, coach–client
-- relationships (online and in-gym), weekly check-ins, and chat.

CREATE TABLE coach_profiles (
  user_id           uuid PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
  display_name      text NOT NULL CHECK (char_length(display_name) BETWEEN 2 AND 80),
  headline          text NOT NULL DEFAULT '' CHECK (char_length(headline) <= 120),
  bio               text NOT NULL DEFAULT '' CHECK (char_length(bio) <= 2000),
  specialties       text[] NOT NULL DEFAULT '{}' CHECK (specialties <@ ARRAY['fat_loss','muscle_gain','strength','powerlifting','bodybuilding','women','nutrition','rehab','calisthenics','endurance','beginners','seniors']::text[]),
  languages         text[] NOT NULL DEFAULT '{ar}' CHECK (languages <@ ARRAY['ar','en','fr','de']::text[] AND cardinality(languages) > 0),
  modes             text[] NOT NULL DEFAULT '{online}' CHECK (modes <@ ARRAY['online','in_gym']::text[] AND cardinality(modes) > 0),
  years_experience  int  NOT NULL DEFAULT 0 CHECK (years_experience BETWEEN 0 AND 60),
  city              text NOT NULL DEFAULT '',
  avatar_path       text,
  status            text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','published','suspended')),
  verified_at       timestamptz,
  verified_by       uuid REFERENCES users(id) ON DELETE SET NULL,
  max_clients       int  NOT NULL DEFAULT 50 CHECK (max_clients BETWEEN 1 AND 1000),
  rating_avg        numeric(3,2) NOT NULL DEFAULT 0,
  rating_count      int  NOT NULL DEFAULT 0,
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX coach_profiles_published_idx ON coach_profiles(status, rating_avg DESC) WHERE status = 'published';
CREATE TRIGGER coach_profiles_updated BEFORE UPDATE ON coach_profiles FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE coach_certifications (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  coach_user_id  uuid NOT NULL REFERENCES coach_profiles(user_id) ON DELETE CASCADE,
  title          text NOT NULL CHECK (char_length(title) BETWEEN 2 AND 120),
  issuer         text NOT NULL CHECK (char_length(issuer) BETWEEN 2 AND 120),
  issued_on      date,
  storage_path   text,
  status         text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','approved','rejected')),
  review_note    text,
  reviewed_by    uuid REFERENCES users(id) ON DELETE SET NULL,
  reviewed_at    timestamptz,
  created_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX coach_certifications_coach_idx ON coach_certifications(coach_user_id);
CREATE INDEX coach_certifications_pending_idx ON coach_certifications(created_at) WHERE status = 'pending';

-- A coach working with a client. The member's data stays theirs; an active
-- link only grants the coach read access (and program assignment).
CREATE TABLE coach_clients (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  coach_user_id   uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  client_user_id  uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  mode            text NOT NULL CHECK (mode IN ('online','in_gym')),
  status          text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','active','paused','ended','declined')),
  source          text NOT NULL CHECK (source IN ('invite','request','marketplace','gym')),
  gym_id          uuid REFERENCES gyms(id) ON DELETE SET NULL,
  started_at      timestamptz,
  ended_at        timestamptz,
  ended_by        uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  CHECK (coach_user_id <> client_user_id),
  CHECK ((status = 'active') <= (started_at IS NOT NULL))
);
CREATE UNIQUE INDEX coach_clients_open_unique ON coach_clients(coach_user_id, client_user_id) WHERE status IN ('pending','active','paused');
CREATE INDEX coach_clients_client_idx ON coach_clients(client_user_id, status);
CREATE INDEX coach_clients_coach_idx ON coach_clients(coach_user_id, status);
CREATE TRIGGER coach_clients_updated BEFORE UPDATE ON coach_clients FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE coach_checkins (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  coach_client_id uuid NOT NULL REFERENCES coach_clients(id) ON DELETE CASCADE,
  week_start      date NOT NULL CHECK (extract(isodow from week_start) = 6),  -- weeks start Saturday (Egypt)
  weight_kg       numeric(5,1) CHECK (weight_kg BETWEEN 25 AND 350),
  adherence_pct   int CHECK (adherence_pct BETWEEN 0 AND 100),
  energy          int CHECK (energy BETWEEN 1 AND 5),
  sleep_hours     numeric(3,1) CHECK (sleep_hours BETWEEN 0 AND 24),
  notes           text NOT NULL DEFAULT '' CHECK (char_length(notes) <= 2000),
  coach_reply     text CHECK (char_length(coach_reply) <= 2000),
  replied_at      timestamptz,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  UNIQUE (coach_client_id, week_start)
);
CREATE TRIGGER coach_checkins_updated BEFORE UPDATE ON coach_checkins FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- ------------------------------------------------------------------ chat
CREATE TABLE conversations (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  kind             text NOT NULL DEFAULT 'coach_client' CHECK (kind IN ('coach_client','gym_member','support')),
  coach_client_id  uuid UNIQUE REFERENCES coach_clients(id) ON DELETE SET NULL,
  last_message_at  timestamptz,
  created_at       timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE conversation_members (
  conversation_id  uuid NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
  user_id          uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  can_write        boolean NOT NULL DEFAULT true,
  last_read_at     timestamptz NOT NULL DEFAULT 'epoch',
  PRIMARY KEY (conversation_id, user_id)
);
CREATE INDEX conversation_members_user_idx ON conversation_members(user_id);

CREATE TABLE messages (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  conversation_id  uuid NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
  sender_id        uuid REFERENCES users(id) ON DELETE SET NULL,
  client_id        uuid NOT NULL,  -- idempotent send from flaky connections
  body             text NOT NULL CHECK (char_length(body) BETWEEN 1 AND 4000),
  created_at       timestamptz NOT NULL DEFAULT now(),
  UNIQUE (conversation_id, sender_id, client_id)
);
CREATE INDEX messages_conversation_idx ON messages(conversation_id, created_at DESC, id DESC);

-- Real-time fan-out: the API LISTENs on this channel and pushes to connected
-- clients over server-sent events.
CREATE OR REPLACE FUNCTION notify_message() RETURNS trigger AS $$
BEGIN
  UPDATE conversations SET last_message_at = NEW.created_at WHERE id = NEW.conversation_id;
  PERFORM pg_notify('gymmate_events', json_build_object(
    'type', 'message.created',
    'conversationId', NEW.conversation_id,
    'messageId', NEW.id,
    'senderId', NEW.sender_id,
    'userIds', (SELECT json_agg(user_id) FROM conversation_members WHERE conversation_id = NEW.conversation_id)
  )::text);
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER messages_notify AFTER INSERT ON messages FOR EACH ROW EXECUTE FUNCTION notify_message();

-- Coach-assigned programs can only be changed by that coach.
ALTER TABLE workout_programs ADD COLUMN coach_client_id uuid REFERENCES coach_clients(id) ON DELETE SET NULL;
ALTER TABLE workout_programs ADD CONSTRAINT coach_program_link CHECK ((source = 'coach') = (coach_client_id IS NOT NULL) OR (source = 'coach' AND coach_client_id IS NULL));

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['coach_profiles','coach_certifications','coach_clients','coach_checkins','conversations','conversation_members','messages'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    EXECUTE 'REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated';
  END IF;
END $$;

INSERT INTO permissions (code, description) VALUES
  ('platform.coaches.verify', 'Approve coach profiles and certifications');
INSERT INTO role_permissions (role_code, permission_code) VALUES
  ('super_admin', 'platform.coaches.verify'), ('support_admin', 'platform.coaches.verify');
