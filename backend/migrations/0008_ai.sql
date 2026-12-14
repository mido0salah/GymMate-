-- Phase 6: AI features. Server-side Claude calls (meal plans, programs, Q&A)
-- with per-user daily limits and a usage log, and the results of on-device
-- camera form analysis.

CREATE TABLE ai_requests (
  id             bigserial PRIMARY KEY,
  user_id        uuid REFERENCES users(id) ON DELETE SET NULL,
  feature        text NOT NULL CHECK (feature IN ('meal_plan', 'program', 'ask')),
  model          text,
  status         text NOT NULL CHECK (status IN ('ok', 'refused', 'invalid', 'error', 'limited')),
  input_tokens   int NOT NULL DEFAULT 0,
  output_tokens  int NOT NULL DEFAULT 0,
  latency_ms     int NOT NULL DEFAULT 0,
  created_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ai_requests_user_idx ON ai_requests(user_id, feature, created_at DESC);
CREATE INDEX ai_requests_created_idx ON ai_requests(created_at);

CREATE TABLE ai_meal_plans (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id     uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  request     jsonb NOT NULL,
  plan        jsonb NOT NULL,
  model       text NOT NULL,
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ai_meal_plans_user_idx ON ai_meal_plans(user_id, created_at DESC);

-- Camera form analysis runs on the phone; only the summary is uploaded.
CREATE TABLE form_sessions (
  id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id             uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  client_id           uuid NOT NULL,
  workout_session_id  uuid REFERENCES workout_sessions(id) ON DELETE SET NULL,
  exercise_id         uuid REFERENCES exercises(id) ON DELETE SET NULL,
  movement            text NOT NULL CHECK (char_length(movement) BETWEEN 2 AND 40),
  reps                int  NOT NULL CHECK (reps BETWEEN 0 AND 500),
  bad_reps            int  NOT NULL CHECK (bad_reps BETWEEN 0 AND 500),
  avg_confidence      numeric(4,3) CHECK (avg_confidence BETWEEN 0 AND 1),
  duration_s          int  NOT NULL DEFAULT 0 CHECK (duration_s BETWEEN 0 AND 7200),
  issues              jsonb NOT NULL DEFAULT '[]',
  model               text NOT NULL CHECK (char_length(model) BETWEEN 2 AND 60),
  created_at          timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, client_id),
  CHECK (bad_reps <= reps)
);
CREATE INDEX form_sessions_user_idx ON form_sessions(user_id, created_at DESC);

INSERT INTO feature_flags (key, description, enabled) VALUES
  ('ai.program',   'AI workout programs', true),
  ('ai.assistant', 'AI fitness questions', true)
ON CONFLICT (key) DO NOTHING;

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['ai_requests','ai_meal_plans','form_sessions'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
