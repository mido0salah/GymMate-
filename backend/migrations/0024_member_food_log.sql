-- Gap found in the competitor review (MyFitnessPal, Cal AI): the member's
-- food diary and water, so what they actually ate is tracked against their
-- targets, and their coach can read it.

-- ---------------------------------------------------------- food diary
CREATE TABLE food_logs (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id     uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  -- Made on the phone, so a retry after a bad connection doesn't add it twice.
  client_id   uuid NOT NULL,
  logged_on   date NOT NULL,
  meal        text NOT NULL CHECK (meal IN ('breakfast', 'lunch', 'dinner', 'snack')),
  name        text NOT NULL CHECK (char_length(name) BETWEEN 1 AND 120),
  food_id     text CHECK (char_length(food_id) <= 40),
  grams       numeric(7,1) CHECK (grams > 0 AND grams <= 5000),
  calories    numeric(7,1) NOT NULL CHECK (calories BETWEEN 0 AND 10000),
  protein_g   numeric(6,1) NOT NULL DEFAULT 0 CHECK (protein_g BETWEEN 0 AND 1000),
  carbs_g     numeric(6,1) NOT NULL DEFAULT 0 CHECK (carbs_g BETWEEN 0 AND 1500),
  fat_g       numeric(6,1) NOT NULL DEFAULT 0 CHECK (fat_g BETWEEN 0 AND 1000),
  source      text NOT NULL DEFAULT 'manual' CHECK (source IN ('list', 'ai', 'manual')),
  created_at  timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, client_id)
);
CREATE INDEX food_logs_user_day_idx ON food_logs(user_id, logged_on, created_at);

CREATE TABLE water_logs (
  user_id     uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  logged_on   date NOT NULL,
  ml          int  NOT NULL CHECK (ml BETWEEN 0 AND 15000),
  updated_at  timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, logged_on)
);

-- AI estimate of a meal described in words.
ALTER TABLE ai_requests DROP CONSTRAINT IF EXISTS ai_requests_feature_check;
ALTER TABLE ai_requests ADD CONSTRAINT ai_requests_feature_check CHECK (feature IN ('meal_plan', 'program', 'ask', 'food_estimate'));

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['food_logs', 'water_logs'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
