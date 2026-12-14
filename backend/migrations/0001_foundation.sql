-- GymMate foundation schema: identity, RBAC, gyms and branches, audit log,
-- feature flags, push devices. Later phases add their own migrations.

CREATE EXTENSION IF NOT EXISTS pgcrypto;
CREATE EXTENSION IF NOT EXISTS citext;

CREATE OR REPLACE FUNCTION set_updated_at() RETURNS trigger AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- ---------------------------------------------------------------- identity
-- One persistent identity per person. id = the auth provider's user id
-- (Supabase auth.users.id), so history survives gym or coach changes.
CREATE TABLE users (
  id          uuid PRIMARY KEY,
  email       citext UNIQUE,
  phone       text UNIQUE,
  status      text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'suspended', 'deleted')),
  cohorts     text[] NOT NULL DEFAULT '{}',
  country     char(2) NOT NULL DEFAULT 'EG',
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now(),
  deleted_at  timestamptz
);
CREATE TRIGGER users_updated BEFORE UPDATE ON users FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE profiles (
  user_id         uuid PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
  display_name    text NOT NULL DEFAULT '' CHECK (char_length(display_name) <= 80),
  avatar_path     text,
  birth_date      date CHECK (birth_date > '1900-01-01'),
  sex             text CHECK (sex IN ('male', 'female')),
  height_cm       numeric(5,1) CHECK (height_cm BETWEEN 80 AND 260),
  weight_kg       numeric(5,1) CHECK (weight_kg BETWEEN 25 AND 350),
  goal            text CHECK (goal IN ('lose_fat', 'build_muscle', 'tone', 'maintain')),
  activity_level  text CHECK (activity_level IN ('sedentary', 'light', 'moderate', 'active', 'very_active')),
  experience      text CHECK (experience IN ('beginner', 'intermediate', 'advanced')),
  language        text NOT NULL DEFAULT 'ar' CHECK (language IN ('ar', 'en')),
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER profiles_updated BEFORE UPDATE ON profiles FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- ------------------------------------------------------------------- gyms
CREATE TABLE gyms (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name           text NOT NULL CHECK (char_length(name) BETWEEN 2 AND 80),
  slug           citext NOT NULL UNIQUE CHECK (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),
  owner_user_id  uuid NOT NULL REFERENCES users(id),
  city           text NOT NULL DEFAULT '',
  currency       char(3) NOT NULL DEFAULT 'EGP',
  status         text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'suspended', 'closed')),
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX gyms_owner_idx ON gyms(owner_user_id);
CREATE TRIGGER gyms_updated BEFORE UPDATE ON gyms FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE gym_branches (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id         uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  name           text NOT NULL CHECK (char_length(name) BETWEEN 2 AND 80),
  city           text NOT NULL DEFAULT '',
  address        text NOT NULL DEFAULT '',
  latitude       double precision CHECK (latitude BETWEEN -90 AND 90),
  longitude      double precision CHECK (longitude BETWEEN -180 AND 180),
  timezone       text NOT NULL DEFAULT 'Africa/Cairo',
  opening_hours  jsonb NOT NULL DEFAULT '{}',
  status         text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'closed')),
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  UNIQUE (gym_id, name),
  UNIQUE (gym_id, id)  -- lets other tables require branch ∈ gym with a composite FK
);
CREATE TRIGGER gym_branches_updated BEFORE UPDATE ON gym_branches FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- ------------------------------------------------------------------- RBAC
CREATE TABLE roles (
  code        text PRIMARY KEY,
  scope       text NOT NULL CHECK (scope IN ('platform', 'gym', 'branch', 'self')),
  rank        int  NOT NULL DEFAULT 0,  -- staff can only grant roles of lower rank
  description text NOT NULL
);

CREATE TABLE permissions (
  code        text PRIMARY KEY,
  description text NOT NULL
);

CREATE TABLE role_permissions (
  role_code       text NOT NULL REFERENCES roles(code) ON DELETE CASCADE,
  permission_code text NOT NULL REFERENCES permissions(code) ON DELETE CASCADE,
  PRIMARY KEY (role_code, permission_code)
);

-- A role held by a user, optionally scoped to a gym (and a branch of it).
CREATE TABLE user_roles (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id     uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  role_code   text NOT NULL REFERENCES roles(code),
  gym_id      uuid REFERENCES gyms(id) ON DELETE CASCADE,
  branch_id   uuid,
  granted_by  uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at  timestamptz NOT NULL DEFAULT now(),
  FOREIGN KEY (gym_id, branch_id) REFERENCES gym_branches(gym_id, id) ON DELETE CASCADE,
  CHECK (branch_id IS NULL OR gym_id IS NOT NULL)
);
CREATE UNIQUE INDEX user_roles_unique ON user_roles (user_id, role_code, gym_id, branch_id) NULLS NOT DISTINCT;
CREATE INDEX user_roles_user_idx ON user_roles(user_id);
CREATE INDEX user_roles_gym_idx ON user_roles(gym_id) WHERE gym_id IS NOT NULL;

-- Roles must be used at their declared scope.
CREATE OR REPLACE FUNCTION check_user_role_scope() RETURNS trigger AS $$
DECLARE s text;
BEGIN
  SELECT scope INTO s FROM roles WHERE code = NEW.role_code;
  IF s IN ('platform', 'self') AND NEW.gym_id IS NOT NULL THEN
    RAISE EXCEPTION 'role % cannot be scoped to a gym', NEW.role_code USING ERRCODE = 'check_violation';
  ELSIF s = 'gym' AND (NEW.gym_id IS NULL OR NEW.branch_id IS NOT NULL) THEN
    RAISE EXCEPTION 'role % needs a gym and no branch', NEW.role_code USING ERRCODE = 'check_violation';
  ELSIF s = 'branch' AND NEW.branch_id IS NULL THEN
    RAISE EXCEPTION 'role % needs a branch', NEW.role_code USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER user_roles_scope BEFORE INSERT OR UPDATE ON user_roles FOR EACH ROW EXECUTE FUNCTION check_user_role_scope();

-- Spec entity "GymStaff": everyone holding a gym or branch role.
CREATE VIEW gym_staff AS
  SELECT ur.id, ur.gym_id, ur.branch_id, ur.user_id, ur.role_code, ur.created_at
  FROM user_roles ur JOIN roles r ON r.code = ur.role_code
  WHERE r.scope IN ('gym', 'branch');

-- -------------------------------------------------------------- audit log
CREATE TABLE audit_logs (
  id             bigserial PRIMARY KEY,
  actor_user_id  uuid REFERENCES users(id) ON DELETE SET NULL,
  action         text NOT NULL,
  entity_type    text NOT NULL,
  entity_id      text,
  gym_id         uuid REFERENCES gyms(id) ON DELETE SET NULL,
  before         jsonb,
  after          jsonb,
  ip             inet,
  user_agent     text,
  request_id     text,
  created_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX audit_logs_gym_idx ON audit_logs(gym_id, created_at DESC) WHERE gym_id IS NOT NULL;
CREATE INDEX audit_logs_entity_idx ON audit_logs(entity_type, entity_id);
CREATE INDEX audit_logs_created_idx ON audit_logs(created_at DESC);

-- Audit rows are append-only, even for the API's own database role.
CREATE OR REPLACE FUNCTION audit_logs_immutable() RETURNS trigger AS $$
BEGIN
  RAISE EXCEPTION 'audit_logs is append-only' USING ERRCODE = 'insufficient_privilege';
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER audit_logs_no_update BEFORE UPDATE OR DELETE ON audit_logs FOR EACH ROW EXECUTE FUNCTION audit_logs_immutable();

-- ---------------------------------------------------------- feature flags
CREATE TABLE feature_flags (
  key          text PRIMARY KEY CHECK (key ~ '^[a-z0-9_.]+$'),
  description  text NOT NULL DEFAULT '',
  enabled      boolean NOT NULL DEFAULT false,  -- default when no rule matches
  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER feature_flags_updated BEFORE UPDATE ON feature_flags FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- First matching rule (highest priority) wins. NULL condition = any.
CREATE TABLE feature_flag_rules (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  flag_key         text NOT NULL REFERENCES feature_flags(key) ON DELETE CASCADE,
  priority         int  NOT NULL DEFAULT 0,
  country          char(2),
  gym_id           uuid REFERENCES gyms(id) ON DELETE CASCADE,
  cohort           text,
  min_app_version  text CHECK (min_app_version ~ '^\d+\.\d+\.\d+$'),
  max_app_version  text CHECK (max_app_version ~ '^\d+\.\d+\.\d+$'),
  percentage       int CHECK (percentage BETWEEN 0 AND 100),
  enabled          boolean NOT NULL,
  created_at       timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX feature_flag_rules_flag_idx ON feature_flag_rules(flag_key, priority DESC);

-- ----------------------------------------------------------- push devices
CREATE TABLE push_devices (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id      uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  token        text NOT NULL UNIQUE,
  platform     text NOT NULL CHECK (platform IN ('android', 'ios', 'web')),
  app_version  text,
  last_seen_at timestamptz NOT NULL DEFAULT now(),
  created_at   timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX push_devices_user_idx ON push_devices(user_id);

-- ------------------------------------------------------------- lock down
-- Only the API (table owner) reads and writes. On Supabase this blocks the
-- auto-generated PostgREST API for the anon/authenticated roles.
DO $$
DECLARE t record;
BEGIN
  FOR t IN SELECT tablename FROM pg_tables WHERE schemaname = 'public' AND tablename <> 'schema_migrations' LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t.tablename);
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    EXECUTE 'REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated';
  END IF;
END $$;
