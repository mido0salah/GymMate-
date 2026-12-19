-- Gym management, part 2: sales, follow-up and messaging.
-- People interested in joining (leads) and their follow-ups, a log of every
-- call / WhatsApp / visit with leads and members, renewal follow-up, messages
-- to groups of members, and birthday greetings.

-- --------------------------------------------------------------- leads
CREATE TABLE gym_leads (
  id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id             uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  branch_id          uuid,
  full_name          text NOT NULL CHECK (char_length(full_name) BETWEEN 2 AND 80),
  phone              text CHECK (phone IS NULL OR phone ~ '^\+\d{8,15}$'),
  source             text NOT NULL DEFAULT 'walk_in'
                       CHECK (source IN ('walk_in', 'facebook', 'instagram', 'tiktok', 'whatsapp', 'referral', 'website', 'app', 'other')),
  interest_plan_id   uuid REFERENCES membership_plans(id) ON DELETE SET NULL,
  status             text NOT NULL DEFAULT 'new' CHECK (status IN ('new', 'contacted', 'trial', 'won', 'lost')),
  lost_reason        text CHECK (char_length(lost_reason) <= 200),
  assigned_to        uuid REFERENCES users(id) ON DELETE SET NULL,
  next_follow_up_on  date,
  trial_on           date,
  notes              text NOT NULL DEFAULT '' CHECK (char_length(notes) <= 1000),
  -- Set when the lead joins.
  member_id          uuid,
  won_at             timestamptz,
  created_by         uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now(),
  FOREIGN KEY (gym_id, branch_id) REFERENCES gym_branches(gym_id, id),
  FOREIGN KEY (gym_id, member_id) REFERENCES gym_members(gym_id, id) ON DELETE SET NULL (member_id)
);
CREATE INDEX gym_leads_gym_idx ON gym_leads(gym_id, status, created_at DESC);
CREATE INDEX gym_leads_follow_idx ON gym_leads(gym_id, next_follow_up_on) WHERE status IN ('new', 'contacted', 'trial');
CREATE INDEX gym_leads_phone_idx ON gym_leads(gym_id, phone) WHERE phone IS NOT NULL;
CREATE TRIGGER gym_leads_touch BEFORE UPDATE ON gym_leads FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- ------------------------------------------------------------ contacts
-- Every touch with a lead or a member: calls, WhatsApp, visits, trials, notes.
CREATE TABLE gym_contacts (
  id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id             uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  lead_id            uuid REFERENCES gym_leads(id) ON DELETE CASCADE,
  member_id          uuid,
  kind               text NOT NULL CHECK (kind IN ('call', 'whatsapp', 'visit', 'trial', 'note')),
  outcome            text CHECK (outcome IN ('reached', 'no_answer', 'interested', 'not_interested', 'will_join', 'will_renew', 'not_renewing')),
  note               text NOT NULL DEFAULT '' CHECK (char_length(note) <= 500),
  next_follow_up_on  date,
  created_by         uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at         timestamptz NOT NULL DEFAULT now(),
  CHECK ((lead_id IS NULL) <> (member_id IS NULL)),
  FOREIGN KEY (gym_id, member_id) REFERENCES gym_members(gym_id, id) ON DELETE CASCADE
);
CREATE INDEX gym_contacts_lead_idx ON gym_contacts(lead_id, created_at DESC) WHERE lead_id IS NOT NULL;
CREATE INDEX gym_contacts_member_idx ON gym_contacts(member_id, created_at DESC) WHERE member_id IS NOT NULL;
CREATE INDEX gym_contacts_gym_idx ON gym_contacts(gym_id, created_at DESC);

-- When the desk should call a member again (renewals).
ALTER TABLE gym_members ADD COLUMN follow_up_on date;

-- ---------------------------------------------------------- broadcasts
-- A message to a group of members, delivered as an in-app notification
-- (and a push) to everyone in the group who linked the app.
CREATE TABLE gym_broadcasts (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id      uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  segment     text NOT NULL CHECK (segment IN ('all', 'active', 'expiring', 'expired', 'frozen', 'owing', 'no_visit_14')),
  title       text NOT NULL CHECK (char_length(title) BETWEEN 2 AND 80),
  body        text NOT NULL CHECK (char_length(body) BETWEEN 2 AND 600),
  audience    int NOT NULL,
  delivered   int NOT NULL,
  created_by  uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX gym_broadcasts_gym_idx ON gym_broadcasts(gym_id, created_at DESC);

-- --------------------------------------------------------- permissions
INSERT INTO permissions (code, description) VALUES
  ('lead.manage',    'Add and follow up people interested in joining'),
  ('broadcast.send', 'Send a message to a group of members');
INSERT INTO role_permissions (role_code, permission_code) VALUES
  ('gym_owner', 'lead.manage'), ('gym_owner', 'broadcast.send'),
  ('gym_manager', 'lead.manage'), ('gym_manager', 'broadcast.send'),
  ('branch_manager', 'lead.manage'),
  ('receptionist', 'lead.manage'),
  ('super_admin', 'lead.manage'), ('super_admin', 'broadcast.send');

-- ---------------------------------------------------------------- jobs
-- Same jobs as before, plus a birthday greeting from the gym to linked members.
CREATE OR REPLACE FUNCTION run_membership_jobs(today date DEFAULT (now() AT TIME ZONE 'Africa/Cairo')::date)
RETURNS TABLE (activated int, expired int, unfrozen int, reminded int) LANGUAGE plpgsql AS $$
DECLARE a int; e int; u int; r int; r2 int; r3 int;
BEGIN
  PERFORM set_config('gymmate.actor', '', true);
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

  WITH started AS (
    UPDATE memberships p SET status = 'active', status_reason = 'started'
     WHERE p.status = 'pending' AND p.starts_on <= today
       AND (p.amount_paid >= p.price OR p.balance_due_on IS NOT NULL)
       AND NOT EXISTS (SELECT 1 FROM memberships x WHERE x.member_id = p.member_id AND x.status IN ('active', 'frozen'))
    RETURNING 1)
  SELECT count(*) INTO a FROM started;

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

  WITH ins AS (
    INSERT INTO notifications (user_id, type, title_en, title_ar, body_en, body_ar, data, dedupe_key)
    SELECT gm.user_id, 'membership.balance_due',
           'A payment is due', 'عليك قسط مستحق',
           format('%s EGP is due on your %s membership at %s.', to_char(m.price - m.amount_paid, 'FM999999990.00'), p.name_en, g.name),
           format('عليك %s جنيه لاشتراك %s في %s.', to_char(m.price - m.amount_paid, 'FM999999990.00'), p.name_ar, g.name),
           json_build_object('membershipId', m.id, 'gymId', m.gym_id, 'dueOn', m.balance_due_on),
           'membership.balance_due:' || m.id || ':' || m.balance_due_on
      FROM memberships m
      JOIN gym_members gm ON gm.id = m.member_id
      JOIN membership_plans p ON p.id = m.plan_id
      JOIN gyms g ON g.id = m.gym_id
     WHERE m.status IN ('active', 'frozen', 'pending') AND gm.user_id IS NOT NULL
       AND m.amount_paid < m.price AND m.balance_due_on <= today
    ON CONFLICT DO NOTHING
    RETURNING 1)
  SELECT count(*) INTO r2 FROM ins;

  -- Birthdays (29 Feb celebrates on 28 Feb in other years).
  WITH ins AS (
    INSERT INTO notifications (user_id, type, title_en, title_ar, body_en, body_ar, data, dedupe_key)
    SELECT gm.user_id, 'gym.birthday',
           format('Happy birthday from %s 🎉', g.name), format('كل سنة وانت طيب من %s 🎉', g.name),
           format('Everyone at %s wishes you a great year and strong training!', g.name),
           format('كل فريق %s بيتمنالك سنة حلوة وتمرين أقوى!', g.name),
           json_build_object('gymId', g.id),
           'gym.birthday:' || gm.id || ':' || extract(year FROM today)
      FROM gym_members gm
      JOIN gyms g ON g.id = gm.gym_id
     WHERE gm.user_id IS NOT NULL AND gm.status = 'active' AND g.status = 'active' AND gm.birth_date IS NOT NULL
       AND (to_char(gm.birth_date, 'MM-DD') = to_char(today, 'MM-DD')
            OR (to_char(gm.birth_date, 'MM-DD') = '02-29' AND to_char(today, 'MM-DD') = '02-28'
                AND NOT (extract(year FROM today)::int % 4 = 0 AND (extract(year FROM today)::int % 100 <> 0 OR extract(year FROM today)::int % 400 = 0))))
       AND EXISTS (SELECT 1 FROM memberships m WHERE m.member_id = gm.id AND m.status IN ('active', 'frozen'))
    ON CONFLICT DO NOTHING
    RETURNING 1)
  SELECT count(*) INTO r3 FROM ins;

  RETURN QUERY SELECT a, e, u, r + r2 + r3;
END $$;

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['gym_leads', 'gym_contacts', 'gym_broadcasts'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
