-- Gym management, part 4: staff shifts, clocking in and out, pay settings,
-- and the monthly payroll (salary, hours, PT commission, classes taught,
-- bonuses, deductions and advances), paid out as a salaries expense.

CREATE TABLE gym_staff_pay (
  gym_id             uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  user_id            uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  monthly_salary     numeric(10,2) NOT NULL DEFAULT 0 CHECK (monthly_salary >= 0),
  hourly_rate        numeric(10,2) NOT NULL DEFAULT 0 CHECK (hourly_rate >= 0),
  -- Share of each PT session's value (package price / sessions) the coach earns.
  pt_commission_pct  numeric(5,2) NOT NULL DEFAULT 0 CHECK (pt_commission_pct BETWEEN 0 AND 100),
  -- Paid per class run the person coached.
  class_rate         numeric(10,2) NOT NULL DEFAULT 0 CHECK (class_rate >= 0),
  updated_by         uuid REFERENCES users(id) ON DELETE SET NULL,
  updated_at         timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (gym_id, user_id)
);

CREATE TABLE gym_shifts (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id      uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  branch_id   uuid,
  user_id     uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  starts_at   timestamptz NOT NULL,
  ends_at     timestamptz NOT NULL,
  note        text NOT NULL DEFAULT '' CHECK (char_length(note) <= 200),
  created_by  uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at  timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_at > starts_at AND ends_at - starts_at <= interval '16 hours'),
  FOREIGN KEY (gym_id, branch_id) REFERENCES gym_branches(gym_id, id)
);
CREATE INDEX gym_shifts_day_idx ON gym_shifts(gym_id, starts_at);
CREATE INDEX gym_shifts_user_idx ON gym_shifts(user_id, starts_at);

CREATE TABLE gym_staff_attendance (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id      uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  branch_id   uuid,
  user_id     uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  shift_id    uuid REFERENCES gym_shifts(id) ON DELETE SET NULL,
  clock_in    timestamptz NOT NULL,
  clock_out   timestamptz,
  late_min    int NOT NULL DEFAULT 0 CHECK (late_min >= 0),
  method      text NOT NULL DEFAULT 'app' CHECK (method IN ('app', 'manual')),
  note        text NOT NULL DEFAULT '' CHECK (char_length(note) <= 200),
  edited_by   uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at  timestamptz NOT NULL DEFAULT now(),
  CHECK (clock_out IS NULL OR (clock_out > clock_in AND clock_out - clock_in <= interval '20 hours')),
  FOREIGN KEY (gym_id, branch_id) REFERENCES gym_branches(gym_id, id)
);
-- One open clock-in per person per gym.
CREATE UNIQUE INDEX gym_staff_attendance_open_idx ON gym_staff_attendance(gym_id, user_id) WHERE clock_out IS NULL;
CREATE INDEX gym_staff_attendance_day_idx ON gym_staff_attendance(gym_id, clock_in);
CREATE INDEX gym_staff_attendance_user_idx ON gym_staff_attendance(user_id, clock_in);

CREATE TABLE gym_payroll_adjustments (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id      uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  user_id     uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  month       text NOT NULL CHECK (month ~ '^\d{4}-(0[1-9]|1[0-2])$'),
  kind        text NOT NULL CHECK (kind IN ('bonus', 'deduction', 'advance')),
  amount      numeric(10,2) NOT NULL CHECK (amount > 0),
  note        text NOT NULL DEFAULT '' CHECK (char_length(note) <= 200),
  -- An advance is cash out now, recorded as a salaries expense.
  expense_id  uuid REFERENCES gym_expenses(id) ON DELETE SET NULL,
  created_by  uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX gym_payroll_adjustments_idx ON gym_payroll_adjustments(gym_id, month, user_id);

CREATE TABLE gym_payroll_payments (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gym_id      uuid NOT NULL REFERENCES gyms(id) ON DELETE CASCADE,
  user_id     uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  month       text NOT NULL CHECK (month ~ '^\d{4}-(0[1-9]|1[0-2])$'),
  amount      numeric(10,2) NOT NULL CHECK (amount >= 0),
  breakdown   jsonb NOT NULL DEFAULT '{}',
  method      text NOT NULL CHECK (method IN ('cash', 'card', 'wallet', 'bank_transfer')),
  expense_id  uuid REFERENCES gym_expenses(id) ON DELETE SET NULL,
  created_by  uuid REFERENCES users(id) ON DELETE SET NULL,
  created_at  timestamptz NOT NULL DEFAULT now(),
  UNIQUE (gym_id, user_id, month)
);

INSERT INTO permissions (code, description) VALUES
  ('staff.schedule', 'Plan staff shifts and fix their attendance'),
  ('payroll.manage', 'Set staff pay and pay salaries');
INSERT INTO role_permissions (role_code, permission_code) VALUES
  ('gym_owner', 'staff.schedule'), ('gym_owner', 'payroll.manage'),
  ('gym_manager', 'staff.schedule'), ('gym_manager', 'payroll.manage'),
  ('branch_manager', 'staff.schedule'),
  ('super_admin', 'staff.schedule'), ('super_admin', 'payroll.manage');

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['gym_staff_pay', 'gym_shifts', 'gym_staff_attendance', 'gym_payroll_adjustments', 'gym_payroll_payments'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, authenticated;
  END IF;
END $$;
