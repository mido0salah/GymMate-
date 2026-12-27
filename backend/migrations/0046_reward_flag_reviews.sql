-- Reviews of reward fraud alerts. Alerts are worked out from referrals,
-- points and check-ins each time; a row here only marks one as looked at.
CREATE TABLE reward_flag_reviews (
  gym_id      uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  flag_key    text NOT NULL CHECK (char_length(flag_key) BETWEEN 3 AND 200),
  outcome     text NOT NULL CHECK (outcome IN ('ok', 'fraud')),
  note        text NOT NULL DEFAULT '' CHECK (char_length(note) <= 300),
  reviewed_by uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at  timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (gym_id, flag_key)
);

ALTER TABLE reward_flag_reviews ENABLE ROW LEVEL SECURITY;
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
