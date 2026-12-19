-- Coach part 2: nutrition. A coach writes a meal plan for a client (daily
-- targets, meals with foods and grams, water, notes); the client ticks off
-- each meal they ate, which gives the coach a nutrition adherence number.
-- Coaches keep reusable meal plans in their library too.

-- `meals` is an array of {name, time, note, items: [{foodId, nameEn, nameAr,
-- grams, kcal, protein, carbs, fat}]}. Item macros are stored as sent, so a
-- plan never changes when the app's food list does.
CREATE TABLE coach_meal_plans (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  coach_client_id  uuid NOT NULL REFERENCES coach_clients(id) ON DELETE CASCADE,
  coach_user_id    uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  client_user_id   uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  title            text NOT NULL CHECK (char_length(title) BETWEEN 2 AND 80),
  kcal             int  NOT NULL CHECK (kcal BETWEEN 800 AND 8000),
  protein_g        int  NOT NULL CHECK (protein_g BETWEEN 0 AND 600),
  carbs_g          int  NOT NULL CHECK (carbs_g BETWEEN 0 AND 1200),
  fat_g            int  NOT NULL CHECK (fat_g BETWEEN 0 AND 400),
  water_l          numeric(3,1) CHECK (water_l BETWEEN 0 AND 10),
  notes            text NOT NULL DEFAULT '' CHECK (char_length(notes) <= 2000),
  meals            jsonb NOT NULL CHECK (jsonb_typeof(meals) = 'array'),
  is_active        boolean NOT NULL DEFAULT true,
  version          int NOT NULL DEFAULT 1,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX coach_meal_plans_one_active ON coach_meal_plans(client_user_id) WHERE is_active;
CREATE INDEX coach_meal_plans_link_idx ON coach_meal_plans(coach_client_id, updated_at DESC);
CREATE TRIGGER coach_meal_plans_updated BEFORE UPDATE ON coach_meal_plans FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- A meal the client ate on a day (Cairo date).
CREATE TABLE meal_plan_checks (
  plan_id     uuid NOT NULL REFERENCES coach_meal_plans(id) ON DELETE CASCADE,
  on_date     date NOT NULL,
  meal_index  int  NOT NULL CHECK (meal_index BETWEEN 0 AND 11),
  created_at  timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (plan_id, on_date, meal_index)
);

CREATE TABLE coach_library_meal_plans (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  coach_user_id   uuid NOT NULL REFERENCES coach_profiles(user_id) ON DELETE CASCADE,
  title           text NOT NULL CHECK (char_length(title) BETWEEN 2 AND 80),
  kcal            int  NOT NULL CHECK (kcal BETWEEN 800 AND 8000),
  protein_g       int  NOT NULL CHECK (protein_g BETWEEN 0 AND 600),
  carbs_g         int  NOT NULL CHECK (carbs_g BETWEEN 0 AND 1200),
  fat_g           int  NOT NULL CHECK (fat_g BETWEEN 0 AND 400),
  water_l         numeric(3,1) CHECK (water_l BETWEEN 0 AND 10),
  notes           text NOT NULL DEFAULT '' CHECK (char_length(notes) <= 2000),
  meals           jsonb NOT NULL CHECK (jsonb_typeof(meals) = 'array'),
  times_assigned  int NOT NULL DEFAULT 0,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX coach_library_meal_plans_coach_idx ON coach_library_meal_plans(coach_user_id, updated_at DESC);
CREATE TRIGGER coach_library_meal_plans_updated BEFORE UPDATE ON coach_library_meal_plans FOR EACH ROW EXECUTE FUNCTION set_updated_at();

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['coach_meal_plans', 'meal_plan_checks', 'coach_library_meal_plans'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
