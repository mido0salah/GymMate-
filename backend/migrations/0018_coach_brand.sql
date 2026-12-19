-- Coach part 5: the coach's brand. A public profile page with a short link
-- to share on social media, reviews from real clients, and before/after
-- transformations that the client approved.

ALTER TABLE coach_profiles
  ADD COLUMN slug       text CHECK (slug ~ '^[a-z0-9][a-z0-9-]{2,29}$'),
  ADD COLUMN instagram  text NOT NULL DEFAULT '' CHECK (instagram ~ '^[A-Za-z0-9._]{0,30}$'),
  ADD COLUMN whatsapp   text NOT NULL DEFAULT '' CHECK (whatsapp ~ '^(\+[0-9]{8,15})?$');
CREATE UNIQUE INDEX coach_profiles_slug_uidx ON coach_profiles(slug) WHERE slug IS NOT NULL;

-- One review per client per coach; the client can change it. Only clients who
-- trained with the coach for two weeks can write one.
CREATE TABLE coach_reviews (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  coach_user_id    uuid NOT NULL REFERENCES coach_profiles(user_id) ON DELETE CASCADE,
  client_user_id   uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  coach_client_id  uuid REFERENCES coach_clients(id) ON DELETE SET NULL,
  rating           int  NOT NULL CHECK (rating BETWEEN 1 AND 5),
  body             text NOT NULL DEFAULT '' CHECK (char_length(body) <= 1000),
  coach_reply      text CHECK (char_length(coach_reply) <= 500),
  replied_at       timestamptz,
  -- Hidden by the platform (abuse); it no longer counts toward the rating.
  hidden_at        timestamptz,
  hidden_by        uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now(),
  UNIQUE (coach_user_id, client_user_id)
);
CREATE INDEX coach_reviews_coach_idx ON coach_reviews(coach_user_id, created_at DESC);
CREATE TRIGGER coach_reviews_updated BEFORE UPDATE ON coach_reviews FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- Before/after photos. Public only once the client approves; the client can
-- take it back at any time.
CREATE TABLE coach_transformations (
  id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  coach_user_id     uuid NOT NULL REFERENCES coach_profiles(user_id) ON DELETE CASCADE,
  client_user_id    uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  title             text NOT NULL CHECK (char_length(title) BETWEEN 2 AND 80),
  story             text NOT NULL DEFAULT '' CHECK (char_length(story) <= 600),
  weeks             int CHECK (weeks BETWEEN 1 AND 260),
  weight_change_kg  numeric(5,1) CHECK (weight_change_kg BETWEEN -150 AND 150),
  before_path       text NOT NULL,
  after_path        text NOT NULL,
  status            text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'pending_consent', 'published', 'declined', 'withdrawn', 'removed')),
  show_name         boolean NOT NULL DEFAULT false,
  consented_at      timestamptz,
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX coach_transformations_coach_idx ON coach_transformations(coach_user_id, status);
CREATE INDEX coach_transformations_client_idx ON coach_transformations(client_user_id, status);
CREATE TRIGGER coach_transformations_updated BEFORE UPDATE ON coach_transformations FOR EACH ROW EXECUTE FUNCTION set_updated_at();

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['coach_reviews', 'coach_transformations'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
