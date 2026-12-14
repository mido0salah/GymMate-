-- Phase 2: member core. Exercise library, workout programs, logged sessions
-- and sets (offline-safe), personal records, body measurements, progress
-- photos. All training data hangs off users.id, so it survives any change of
-- gym or coach.

CREATE TABLE exercises (
  id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  slug              text NOT NULL UNIQUE CHECK (slug ~ '^[a-z0-9_]+$'),
  name_en           text NOT NULL CHECK (char_length(name_en) BETWEEN 2 AND 80),
  name_ar           text NOT NULL CHECK (char_length(name_ar) BETWEEN 2 AND 80),
  primary_muscle    text NOT NULL CHECK (primary_muscle IN ('chest','back','shoulders','biceps','triceps','forearms','traps','abs','glutes','quads','hamstrings','calves','legs','full_body','cardio')),
  secondary_muscles text[] NOT NULL DEFAULT '{}',
  equipment         text NOT NULL CHECK (equipment IN ('barbell','dumbbell','machine','cable','bodyweight','kettlebell','band','smith','other')),
  mechanic          text NOT NULL DEFAULT 'compound' CHECK (mechanic IN ('compound','isolation','cardio')),
  -- Name of the on-device camera tracker spec, when the exercise supports
  -- AI rep counting / form correction.
  tracked_movement  text,
  camera_view       text CHECK (camera_view IN ('front','side')),
  instructions_en   text NOT NULL DEFAULT '',
  instructions_ar   text NOT NULL DEFAULT '',
  created_by        uuid REFERENCES users(id) ON DELETE CASCADE,  -- NULL = GymMate library
  created_at        timestamptz NOT NULL DEFAULT now(),
  CHECK ((tracked_movement IS NULL) = (camera_view IS NULL))
);
CREATE INDEX exercises_custom_idx ON exercises(created_by) WHERE created_by IS NOT NULL;
CREATE INDEX exercises_search_idx ON exercises USING gin (to_tsvector('simple', name_en || ' ' || name_ar));

CREATE TABLE workout_programs (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_user_id   uuid REFERENCES users(id) ON DELETE CASCADE,   -- NULL for templates
  created_by      uuid REFERENCES users(id) ON DELETE SET NULL,
  source          text NOT NULL CHECK (source IN ('template','self','coach','ai')),
  template_id     uuid REFERENCES workout_programs(id) ON DELETE SET NULL,
  title_en        text NOT NULL CHECK (char_length(title_en) BETWEEN 2 AND 80),
  title_ar        text NOT NULL CHECK (char_length(title_ar) BETWEEN 2 AND 80),
  level           text CHECK (level IN ('beginner','intermediate','advanced')),
  goal            text CHECK (goal IN ('lose_fat','build_muscle','tone','maintain')),
  is_active       boolean NOT NULL DEFAULT false,
  version         int NOT NULL DEFAULT 1,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  CHECK ((source = 'template') = (owner_user_id IS NULL))
);
CREATE INDEX workout_programs_owner_idx ON workout_programs(owner_user_id) WHERE owner_user_id IS NOT NULL;
CREATE UNIQUE INDEX workout_programs_one_active ON workout_programs(owner_user_id) WHERE is_active;
CREATE TRIGGER workout_programs_updated BEFORE UPDATE ON workout_programs FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE workout_days (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  program_id  uuid NOT NULL REFERENCES workout_programs(id) ON DELETE CASCADE,
  day_index   int  NOT NULL CHECK (day_index BETWEEN 0 AND 13),
  title_en    text NOT NULL,
  title_ar    text NOT NULL,
  UNIQUE (program_id, day_index)
);

CREATE TABLE workout_exercises (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  day_id           uuid NOT NULL REFERENCES workout_days(id) ON DELETE CASCADE,
  exercise_id      uuid NOT NULL REFERENCES exercises(id),
  position         int  NOT NULL CHECK (position >= 0),
  target_sets      int  NOT NULL CHECK (target_sets BETWEEN 1 AND 20),
  target_reps_min  int  NOT NULL CHECK (target_reps_min BETWEEN 1 AND 100),
  target_reps_max  int  NOT NULL CHECK (target_reps_max BETWEEN 1 AND 100),
  target_weight_kg numeric(6,2) CHECK (target_weight_kg BETWEEN 0 AND 1000),
  rest_seconds     int  CHECK (rest_seconds BETWEEN 0 AND 900),
  notes            text NOT NULL DEFAULT '',
  UNIQUE (day_id, position),
  CHECK (target_reps_max >= target_reps_min)
);
CREATE INDEX workout_exercises_exercise_idx ON workout_exercises(exercise_id);

CREATE TABLE workout_sessions (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id          uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  -- Generated on the phone when the workout starts; re-sending the same
  -- session after a flaky connection updates it instead of duplicating it.
  client_id        uuid NOT NULL,
  program_id       uuid REFERENCES workout_programs(id) ON DELETE SET NULL,
  day_id           uuid REFERENCES workout_days(id) ON DELETE SET NULL,
  gym_id           uuid REFERENCES gyms(id) ON DELETE SET NULL,
  started_at       timestamptz NOT NULL,
  ended_at         timestamptz,
  perceived_effort int CHECK (perceived_effort BETWEEN 1 AND 10),
  notes            text NOT NULL DEFAULT '' CHECK (char_length(notes) <= 2000),
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, client_id),
  CHECK (ended_at IS NULL OR ended_at >= started_at),
  CHECK (started_at < now() + interval '1 day')
);
CREATE INDEX workout_sessions_user_idx ON workout_sessions(user_id, started_at DESC);
CREATE TRIGGER workout_sessions_updated BEFORE UPDATE ON workout_sessions FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE workout_sets (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  session_id     uuid NOT NULL REFERENCES workout_sessions(id) ON DELETE CASCADE,
  exercise_id    uuid NOT NULL REFERENCES exercises(id),
  set_index      int  NOT NULL CHECK (set_index BETWEEN 0 AND 99),
  reps           int  CHECK (reps BETWEEN 0 AND 500),
  weight_kg      numeric(6,2) CHECK (weight_kg BETWEEN 0 AND 1000),
  duration_s     int  CHECK (duration_s BETWEEN 0 AND 36000),
  rpe            numeric(3,1) CHECK (rpe BETWEEN 1 AND 10),
  is_warmup      boolean NOT NULL DEFAULT false,
  -- Filled when the set was tracked by the camera.
  ai_reps        int  CHECK (ai_reps BETWEEN 0 AND 500),
  ai_bad_reps    int  CHECK (ai_bad_reps BETWEEN 0 AND 500),
  ai_form_score  int  CHECK (ai_form_score BETWEEN 0 AND 100),
  ai_confidence  numeric(4,3) CHECK (ai_confidence BETWEEN 0 AND 1),
  ai_model       text,
  completed_at   timestamptz,
  UNIQUE (session_id, exercise_id, set_index),
  CHECK (reps IS NOT NULL OR duration_s IS NOT NULL)
);
CREATE INDEX workout_sets_exercise_idx ON workout_sets(exercise_id, session_id);

-- Every PR the user has set (history); the current best is the latest row
-- per (user, exercise, kind).
CREATE TABLE personal_records (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id      uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  exercise_id  uuid NOT NULL REFERENCES exercises(id),
  kind         text NOT NULL CHECK (kind IN ('estimated_1rm','max_weight','max_reps','max_volume')),
  value        numeric(10,2) NOT NULL CHECK (value > 0),
  session_id   uuid REFERENCES workout_sessions(id) ON DELETE CASCADE,
  achieved_at  timestamptz NOT NULL,
  created_at   timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX personal_records_user_idx ON personal_records(user_id, exercise_id, kind, value DESC);

CREATE VIEW current_personal_records AS
  SELECT DISTINCT ON (user_id, exercise_id, kind) *
  FROM personal_records
  ORDER BY user_id, exercise_id, kind, value DESC, achieved_at ASC;

CREATE TABLE measurements (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id       uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  measured_on   date NOT NULL,
  weight_kg     numeric(5,1) CHECK (weight_kg BETWEEN 25 AND 350),
  body_fat_pct  numeric(4,1) CHECK (body_fat_pct BETWEEN 2 AND 70),
  waist_cm      numeric(5,1) CHECK (waist_cm BETWEEN 30 AND 250),
  chest_cm      numeric(5,1) CHECK (chest_cm BETWEEN 30 AND 250),
  hips_cm       numeric(5,1) CHECK (hips_cm BETWEEN 30 AND 250),
  arm_cm        numeric(5,1) CHECK (arm_cm BETWEEN 10 AND 100),
  thigh_cm      numeric(5,1) CHECK (thigh_cm BETWEEN 20 AND 150),
  notes         text NOT NULL DEFAULT '' CHECK (char_length(notes) <= 500),
  created_at    timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, measured_on),
  CHECK (COALESCE(weight_kg, body_fat_pct, waist_cm, chest_cm, hips_cm, arm_cm, thigh_cm) IS NOT NULL)
);

-- Progress photos are private by default; the owner chooses who else sees
-- each one. Files live in the private "progress-photos" storage bucket.
CREATE TABLE progress_photos (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id       uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  storage_path  text NOT NULL UNIQUE,
  content_type  text NOT NULL CHECK (content_type IN ('image/jpeg','image/png','image/webp','image/heic')),
  bytes         int  NOT NULL CHECK (bytes BETWEEN 1 AND 10485760),
  pose          text NOT NULL DEFAULT 'front' CHECK (pose IN ('front','side','back','other')),
  taken_on      date NOT NULL,
  visibility    text NOT NULL DEFAULT 'private' CHECK (visibility IN ('private','coaches','gym_coaches','public')),
  status        text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','ready')),
  created_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX progress_photos_user_idx ON progress_photos(user_id, taken_on DESC);

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['exercises','workout_programs','workout_days','workout_exercises','workout_sessions','workout_sets','personal_records','measurements','progress_photos'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    EXECUTE 'REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated';
  END IF;
END $$;
