-- Phase 4: gym system. Members, plans, memberships with a status machine,
-- desk payments, QR check-in with anti-abuse, scheduled status jobs, and
-- in-app notifications.

CREATE EXTENSION IF NOT EXISTS pg_trgm;

-- Append-only tables: no edits or deletes, except during an explicit purge
-- (gym closure or legal erasure), which sets gymmate.purge = 'on' in its
-- transaction.
CREATE OR REPLACE FUNCTION forbid_change() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF current_setting('gymmate.purge', true) = 'on' THEN
    RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
  END IF;
  RAISE EXCEPTION '% is append-only', TG_TABLE_NAME USING ERRCODE = 'insufficient_privilege';
END $$;

CREATE TABLE membership_plans (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id          uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  name_en         text NOT NULL CHECK (char_length(name_en) BETWEEN 2 AND 80),
  name_ar         text NOT NULL CHECK (char_length(name_ar) BETWEEN 2 AND 80),
  duration_days   int  NOT NULL CHECK (duration_days BETWEEN 1 AND 731),
  price           numeric(10,2) NOT NULL CHECK (price >= 0),
  max_freeze_days int  NOT NULL DEFAULT 0 CHECK (max_freeze_days BETWEEN 0 AND 180),
  visit_limit     int  CHECK (visit_limit IS NULL OR visit_limit > 0),
  status          text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'archived')),
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  UNIQUE (gym_id, id)
);
CREATE TRIGGER membership_plans_updated BEFORE UPDATE ON membership_plans FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- A person at a gym. Walk-ins exist before they install the app; `user_id`
-- links them to their single GymMate identity once they join with the code.
CREATE TABLE gym_members (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id          uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  user_id         uuid REFERENCES users(id) ON DELETE SET NULL,
  home_branch_id  uuid,
  full_name       text NOT NULL CHECK (char_length(full_name) BETWEEN 2 AND 80),
  phone           text CHECK (phone IS NULL OR phone ~ '^\+\d{8,15}$'),
  join_code       text NOT NULL UNIQUE CHECK (join_code ~ '^[A-Z2-9]{8}$'),
  notes           text NOT NULL DEFAULT '' CHECK (char_length(notes) <= 1000),
  status          text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'banned', 'removed')),
  created_by      uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  UNIQUE (gym_id, id),
  FOREIGN KEY (gym_id, home_branch_id) REFERENCES gym_branches(gym_id, id)
);
CREATE UNIQUE INDEX gym_members_user_uidx ON gym_members(gym_id, user_id) WHERE user_id IS NOT NULL;
CREATE UNIQUE INDEX gym_members_phone_uidx ON gym_members(gym_id, phone) WHERE phone IS NOT NULL AND status <> 'removed';
CREATE INDEX gym_members_name_idx ON gym_members USING gin (full_name gin_trgm_ops);
CREATE TRIGGER gym_members_updated BEFORE UPDATE ON gym_members FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE memberships (
  id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id            uuid NOT NULL,
  member_id         uuid NOT NULL,
  plan_id           uuid NOT NULL,
  status            text NOT NULL DEFAULT 'pending'
                    CHECK (status IN ('pending', 'active', 'frozen', 'expired', 'cancelled', 'suspended')),
  starts_on         date NOT NULL,
  ends_on           date NOT NULL,
  price             numeric(10,2) NOT NULL CHECK (price >= 0),
  amount_paid       numeric(10,2) NOT NULL DEFAULT 0 CHECK (amount_paid >= 0),
  visits_used       int  NOT NULL DEFAULT 0,
  visit_limit       int,
  max_freeze_days   int  NOT NULL DEFAULT 0,
  freeze_days_used  int  NOT NULL DEFAULT 0,
  frozen_on         date,
  freeze_until      date,
  status_reason     text,
  created_by        uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_on >= starts_on),
  CHECK ((status = 'frozen') = (frozen_on IS NOT NULL)),
  FOREIGN KEY (gym_id, member_id) REFERENCES gym_members(gym_id, id) ON DELETE CASCADE,
  FOREIGN KEY (gym_id, plan_id) REFERENCES membership_plans(gym_id, id)
);
-- At most one running membership per member; a renewal queues as `pending`
-- with a later start, so only one pending one is allowed as well.
CREATE UNIQUE INDEX memberships_running_uidx ON memberships(member_id) WHERE status IN ('active', 'frozen');
CREATE UNIQUE INDEX memberships_pending_uidx ON memberships(member_id) WHERE status = 'pending';
CREATE INDEX memberships_gym_status_idx ON memberships(gym_id, status, ends_on);
CREATE TRIGGER memberships_updated BEFORE UPDATE ON memberships FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- Every status change, with who and why (jobs write actor NULL).
CREATE TABLE membership_events (
  id             bigserial PRIMARY KEY,
  membership_id  uuid NOT NULL REFERENCES memberships(id) ON DELETE CASCADE,
  from_status    text,
  to_status      text NOT NULL,
  reason         text,
  actor_user_id  uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX membership_events_m_idx ON membership_events(membership_id, created_at);

CREATE OR REPLACE FUNCTION log_membership_status() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'INSERT' OR NEW.status IS DISTINCT FROM OLD.status THEN
    INSERT INTO membership_events (membership_id, from_status, to_status, reason, actor_user_id)
    VALUES (NEW.id, CASE WHEN TG_OP = 'UPDATE' THEN OLD.status END, NEW.status, NEW.status_reason,
            nullif(current_setting('gymmate.actor', true), '')::uuid);
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER memberships_status_log AFTER INSERT OR UPDATE OF status ON memberships
  FOR EACH ROW EXECUTE FUNCTION log_membership_status();

-- Money taken at the desk (online payments arrive in phase 5). Append-only.
CREATE TABLE gym_payments (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id         uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  branch_id      uuid,
  membership_id  uuid REFERENCES memberships(id) ON DELETE SET NULL,
  member_id      uuid,
  amount         numeric(10,2) NOT NULL CHECK (amount > 0),
  method         text NOT NULL CHECK (method IN ('cash', 'card', 'wallet', 'bank_transfer', 'online')),
  note           text NOT NULL DEFAULT '' CHECK (char_length(note) <= 300),
  received_by    uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  FOREIGN KEY (gym_id, branch_id) REFERENCES gym_branches(gym_id, id),
  FOREIGN KEY (gym_id, member_id) REFERENCES gym_members(gym_id, id) ON DELETE SET NULL (member_id)
);
CREATE INDEX gym_payments_gym_idx ON gym_payments(gym_id, created_at DESC);
CREATE TRIGGER gym_payments_immutable BEFORE UPDATE OR DELETE ON gym_payments
  FOR EACH ROW EXECUTE FUNCTION forbid_change();

-- Each branch has a secret for its printed QR (members scan it). Rotate to
-- invalidate a leaked poster.
ALTER TABLE gym_branches ADD COLUMN qr_secret text NOT NULL DEFAULT encode(gen_random_bytes(16), 'hex');
ALTER TABLE gym_branches ADD COLUMN checkin_radius_m int NOT NULL DEFAULT 150 CHECK (checkin_radius_m BETWEEN 30 AND 2000);

-- Every attempt is stored, including refusals, so abuse is visible.
CREATE TABLE check_ins (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id         uuid NOT NULL,
  branch_id      uuid NOT NULL,
  member_id      uuid,
  membership_id  uuid REFERENCES memberships(id) ON DELETE SET NULL,
  method         text NOT NULL CHECK (method IN ('member_qr', 'branch_qr', 'manual')),
  result         text NOT NULL CHECK (result IN ('ok', 'duplicate', 'no_membership', 'expired', 'frozen', 'suspended', 'not_started',
                                                 'visit_limit', 'invalid_code', 'too_far', 'banned')),
  device         jsonb NOT NULL DEFAULT '{}',
  staff_user_id  uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  FOREIGN KEY (gym_id, branch_id) REFERENCES gym_branches(gym_id, id),
  FOREIGN KEY (gym_id, member_id) REFERENCES gym_members(gym_id, id) ON DELETE CASCADE
);
CREATE INDEX check_ins_gym_time_idx ON check_ins(gym_id, created_at DESC);
CREATE INDEX check_ins_member_idx ON check_ins(member_id, created_at DESC) WHERE result = 'ok';
CREATE TRIGGER check_ins_immutable BEFORE UPDATE OR DELETE ON check_ins
  FOR EACH ROW EXECUTE FUNCTION forbid_change();

-- In-app notifications (push delivery is a separate channel).
CREATE TABLE notifications (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id     uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  type        text NOT NULL,
  title_en    text NOT NULL,
  title_ar    text NOT NULL,
  body_en     text NOT NULL DEFAULT '',
  body_ar     text NOT NULL DEFAULT '',
  data        jsonb NOT NULL DEFAULT '{}',
  dedupe_key  text,
  read_at     timestamptz,
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX notifications_user_idx ON notifications(user_id, created_at DESC);
CREATE UNIQUE INDEX notifications_dedupe_uidx ON notifications(user_id, dedupe_key) WHERE dedupe_key IS NOT NULL;

CREATE OR REPLACE FUNCTION notify_notification() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_notify('gymmate_events', json_build_object('type', 'notification.created', 'notificationId', NEW.id,
    'userIds', json_build_array(NEW.user_id))::text);
  RETURN NEW;
END $$;
CREATE TRIGGER notifications_notify AFTER INSERT ON notifications FOR EACH ROW EXECUTE FUNCTION notify_notification();

-- Scheduled status changes, safe to run often and from several instances.
-- `today` is the gym's local date (Egypt).
CREATE OR REPLACE FUNCTION run_membership_jobs(today date DEFAULT (now() AT TIME ZONE 'Africa/Cairo')::date)
RETURNS TABLE (activated int, expired int, unfrozen int, reminded int) LANGUAGE plpgsql AS $$
DECLARE a int; e int; u int; r int;
BEGIN
  PERFORM set_config('gymmate.actor', '', true);
  -- Frozen past their freeze end: resume and push the end date by the days frozen.
  WITH thawed AS (
    UPDATE memberships m
       SET status = 'active', status_reason = 'freeze_ended',
           ends_on = m.ends_on + (today - m.frozen_on),
           freeze_days_used = m.freeze_days_used + (today - m.frozen_on),
           frozen_on = NULL, freeze_until = NULL
     WHERE m.status = 'frozen' AND m.freeze_until <= today
    RETURNING 1)
  SELECT count(*) INTO u FROM thawed;

  WITH done AS (
    UPDATE memberships SET status = 'expired', status_reason = 'ended'
     WHERE status = 'active' AND ends_on < today
    RETURNING 1)
  SELECT count(*) INTO e FROM done;

  -- Queued renewals start once nothing else is running for that member.
  WITH started AS (
    UPDATE memberships p SET status = 'active', status_reason = 'started'
     WHERE p.status = 'pending' AND p.starts_on <= today AND p.amount_paid >= p.price
       AND NOT EXISTS (SELECT 1 FROM memberships x WHERE x.member_id = p.member_id AND x.status IN ('active', 'frozen'))
    RETURNING 1)
  SELECT count(*) INTO a FROM started;

  -- One reminder per membership, 3 days before it ends, to linked app users.
  WITH ins AS (
    INSERT INTO notifications (user_id, type, title_en, title_ar, body_en, body_ar, data, dedupe_key)
    SELECT gm.user_id, 'membership.expiring',
           'Your membership ends soon', 'اشتراكك قرب يخلص',
           format('Your %s membership at %s ends on %s.', p.name_en, g.name, m.ends_on),
           format('اشتراك %s في %s بيخلص يوم %s.', p.name_ar, g.name, m.ends_on),
           json_build_object('membershipId', m.id, 'gymId', m.gym_id, 'endsOn', m.ends_on),
           'membership.expiring:' || m.id
      FROM memberships m
      JOIN gym_members gm ON gm.id = m.member_id
      JOIN membership_plans p ON p.id = m.plan_id
      JOIN gyms g ON g.id = m.gym_id
     WHERE m.status = 'active' AND gm.user_id IS NOT NULL AND m.ends_on BETWEEN today AND today + 3
       AND NOT EXISTS (SELECT 1 FROM memberships n WHERE n.member_id = m.member_id AND n.status = 'pending')
    ON CONFLICT DO NOTHING
    RETURNING 1)
  SELECT count(*) INTO r FROM ins;

  RETURN QUERY SELECT a, e, u, r;
END $$;

-- Locked down like every other table: the API is the only client.
DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['membership_plans','gym_members','memberships','membership_events','gym_payments','check_ins','notifications'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
