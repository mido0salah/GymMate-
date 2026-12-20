-- The gym's equipment: what each branch has, what's out of order, and when it
-- is due for service. The AI program builder uses it to plan with what the
-- member's gym really has.
CREATE TABLE gym_equipment (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id          uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  branch_id       uuid REFERENCES gym_branches(id) ON DELETE CASCADE,
  name            text NOT NULL CHECK (char_length(name) BETWEEN 2 AND 80),
  kind            text NOT NULL CHECK (kind IN ('barbell', 'dumbbell', 'machine', 'cable', 'bodyweight', 'kettlebell', 'band', 'smith', 'cardio', 'other')),
  quantity        int NOT NULL DEFAULT 1 CHECK (quantity BETWEEN 1 AND 500),
  status          text NOT NULL DEFAULT 'working' CHECK (status IN ('working', 'out_of_order', 'retired')),
  issue           text NOT NULL DEFAULT '' CHECK (char_length(issue) <= 300),
  reported_by     uuid REFERENCES users(id) ON DELETE SET NULL,
  reported_at     timestamptz,
  service_every_days int CHECK (service_every_days BETWEEN 7 AND 730),
  last_serviced_on date,
  note            text NOT NULL DEFAULT '' CHECK (char_length(note) <= 300),
  created_by      uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX gym_equipment_gym_idx ON gym_equipment (gym_id, status);
CREATE TRIGGER gym_equipment_updated BEFORE UPDATE ON gym_equipment FOR EACH ROW EXECUTE FUNCTION set_updated_at();

INSERT INTO permissions (code, description) VALUES
  ('equipment.manage', 'Add, edit and service the gym''s equipment'),
  ('equipment.report', 'Report broken equipment');
INSERT INTO role_permissions (role_code, permission_code) VALUES
  ('gym_owner', 'equipment.manage'), ('gym_manager', 'equipment.manage'), ('branch_manager', 'equipment.manage'), ('super_admin', 'equipment.manage'),
  ('gym_owner', 'equipment.report'), ('gym_manager', 'equipment.report'), ('branch_manager', 'equipment.report'), ('receptionist', 'equipment.report'),
  ('gym_coach', 'equipment.report'), ('super_admin', 'equipment.report');

DO $$
BEGIN
  ALTER TABLE public.gym_equipment ENABLE ROW LEVEL SECURITY;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
