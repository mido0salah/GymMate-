-- Companies can sponsor wellness challenges for their employees. Employees
-- choose to join; the board shows only the people who joined. Scores can also
-- come from GymMate Pass visits at any partner gym.

ALTER TABLE challenges ADD COLUMN corporate_id uuid REFERENCES corporate_accounts(id) ON DELETE CASCADE;
ALTER TABLE challenges DROP CONSTRAINT challenges_owner_kind_check;
ALTER TABLE challenges ADD CONSTRAINT challenges_owner_kind_check CHECK (owner_kind IN ('coach', 'gym', 'corporate'));
ALTER TABLE challenges ADD CONSTRAINT challenges_corporate_check CHECK ((owner_kind = 'corporate') = (corporate_id IS NOT NULL));
ALTER TABLE challenges DROP CONSTRAINT challenges_metric_check;
ALTER TABLE challenges ADD CONSTRAINT challenges_metric_check CHECK (metric IN ('workouts', 'volume_kg', 'minutes', 'check_ins', 'pass_visits'));
CREATE INDEX challenges_corporate_idx ON challenges(corporate_id, ends_on DESC) WHERE corporate_id IS NOT NULL;
