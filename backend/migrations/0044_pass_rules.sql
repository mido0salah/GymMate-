-- GymMate Pass access rules a partner gym sets for itself: the hours pass
-- members may come (e.g. off-peak only), how many pass visits a day it takes,
-- and closed days. Plans can now be as short as one day and cost from 10 EGP (a day pass).

ALTER TABLE pass_partners ADD COLUMN access_from time;
ALTER TABLE pass_partners ADD COLUMN access_to time;
ALTER TABLE pass_partners ADD COLUMN daily_capacity int CHECK (daily_capacity BETWEEN 1 AND 10000);
-- Both or neither. access_from later than access_to means the window runs past midnight.
ALTER TABLE pass_partners ADD CONSTRAINT pass_partners_hours_check CHECK ((access_from IS NULL) = (access_to IS NULL) AND (access_from IS NULL OR access_from <> access_to));

CREATE TABLE pass_blackouts (
  gym_id      uuid NOT NULL REFERENCES pass_partners(gym_id) ON DELETE CASCADE,
  on_date     date NOT NULL,
  reason      text NOT NULL DEFAULT '' CHECK (char_length(reason) <= 120),
  created_by  uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at  timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (gym_id, on_date)
);

ALTER TABLE pass_plans DROP CONSTRAINT pass_plans_duration_days_check;
ALTER TABLE pass_plans ADD CONSTRAINT pass_plans_duration_days_check CHECK (duration_days BETWEEN 1 AND 90);
ALTER TABLE pass_plans DROP CONSTRAINT pass_plans_price_check;
ALTER TABLE pass_plans ADD CONSTRAINT pass_plans_price_check CHECK (price >= 10 AND price <= 100000);

ALTER TABLE pass_blackouts ENABLE ROW LEVEL SECURITY;
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
