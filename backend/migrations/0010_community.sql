-- Phase 8: community. Members share workouts, records and progress, follow
-- each other, like and comment. Posts can be public or for one gym's members.
-- Reports go to a moderation queue; enough reports hide a post until reviewed.

CREATE TABLE posts (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  author_user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  -- NULL: everyone can see it. Set: only that gym's members and staff.
  gym_id         uuid REFERENCES gyms(id) ON DELETE CASCADE,
  kind           text NOT NULL DEFAULT 'text' CHECK (kind IN ('text', 'workout', 'record', 'progress')),
  body           text NOT NULL DEFAULT '' CHECK (char_length(body) <= 2000),
  -- A summary of the shared workout or record (never raw health data).
  attachment     jsonb,
  like_count     int NOT NULL DEFAULT 0 CHECK (like_count >= 0),
  comment_count  int NOT NULL DEFAULT 0 CHECK (comment_count >= 0),
  status         text NOT NULL DEFAULT 'visible' CHECK (status IN ('visible', 'hidden', 'removed')),
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  CHECK (char_length(body) > 0 OR attachment IS NOT NULL)
);
CREATE TRIGGER posts_updated BEFORE UPDATE ON posts FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE INDEX posts_feed_idx ON posts(created_at DESC, id DESC) WHERE status = 'visible';
CREATE INDEX posts_author_idx ON posts(author_user_id, created_at DESC);
CREATE INDEX posts_gym_idx ON posts(gym_id, created_at DESC) WHERE gym_id IS NOT NULL;

CREATE TABLE post_likes (
  post_id    uuid NOT NULL REFERENCES posts(id) ON DELETE CASCADE,
  user_id    uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (post_id, user_id)
);

CREATE TABLE post_comments (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  post_id        uuid NOT NULL REFERENCES posts(id) ON DELETE CASCADE,
  author_user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  body           text NOT NULL CHECK (char_length(body) BETWEEN 1 AND 500),
  status         text NOT NULL DEFAULT 'visible' CHECK (status IN ('visible', 'hidden', 'removed')),
  created_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX post_comments_post_idx ON post_comments(post_id, created_at);

CREATE TABLE follows (
  follower_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  followee_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  created_at  timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (follower_id, followee_id),
  CHECK (follower_id <> followee_id)
);
CREATE INDEX follows_followee_idx ON follows(followee_id);

CREATE TABLE user_blocks (
  blocker_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  blocked_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (blocker_id, blocked_id),
  CHECK (blocker_id <> blocked_id)
);
CREATE INDEX user_blocks_blocked_idx ON user_blocks(blocked_id);

CREATE TABLE content_reports (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  reporter_id  uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  target_type  text NOT NULL CHECK (target_type IN ('post', 'comment', 'user')),
  target_id    uuid NOT NULL,
  reason       text NOT NULL CHECK (reason IN ('spam', 'harassment', 'nudity', 'hate', 'dangerous_advice', 'selling', 'other')),
  note         text NOT NULL DEFAULT '' CHECK (char_length(note) <= 500),
  status       text NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'actioned', 'dismissed')),
  reviewed_by  uuid REFERENCES users(id) ON DELETE SET NULL,
  reviewed_at  timestamptz,
  created_at   timestamptz NOT NULL DEFAULT now(),
  UNIQUE (reporter_id, target_type, target_id)
);
CREATE INDEX content_reports_open_idx ON content_reports(created_at) WHERE status = 'open';
CREATE INDEX content_reports_target_idx ON content_reports(target_type, target_id);

INSERT INTO permissions (code, description) VALUES ('platform.moderate', 'Review reported posts, comments and users')
ON CONFLICT DO NOTHING;
INSERT INTO role_permissions (role_code, permission_code) VALUES ('super_admin', 'platform.moderate'), ('support_admin', 'platform.moderate')
ON CONFLICT DO NOTHING;

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['posts','post_likes','post_comments','follows','user_blocks','content_reports'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
