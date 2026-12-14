-- Reference data for RBAC. Lives in a migration so every environment,
-- production included, has the same roles and permissions.

INSERT INTO roles (code, scope, rank, description) VALUES
  ('super_admin',       'platform', 100, 'GymMate platform administrator'),
  ('support_admin',     'platform',  50, 'GymMate customer support'),
  ('gym_owner',         'gym',        40, 'Owns a gym and all its branches'),
  ('gym_manager',       'gym',        30, 'Manages a gym and all its branches'),
  ('branch_manager',    'branch',     20, 'Manages one branch'),
  ('receptionist',      'branch',     10, 'Front desk: members, renewals, check-in'),
  ('gym_coach',         'branch',     10, 'In-gym coach'),
  ('online_coach',      'self',        0, 'Sells online coaching on the marketplace'),
  ('member',            'self',        0, 'Trainee / gym member'),
  ('supplement_seller', 'self',        0, 'Sells supplements on the marketplace');

INSERT INTO permissions (code, description) VALUES
  ('platform.admin',          'Full platform administration'),
  ('platform.support',        'Read user and gym data to help customers'),
  ('platform.users.suspend',  'Suspend or reactivate accounts'),
  ('platform.audit.read',     'Read the platform-wide audit log'),
  ('feature_flags.manage',    'Create and change feature flags'),
  ('gym.read',                'See the gym and its branches'),
  ('gym.update',              'Edit gym details'),
  ('gym.delete',              'Close the gym'),
  ('branch.manage',           'Create and edit branches'),
  ('staff.read',              'See gym staff'),
  ('staff.manage',            'Add and remove gym staff'),
  ('member.read',             'See members'),
  ('member.write',            'Add and edit members'),
  ('member.delete',           'Remove members'),
  ('membership.write',        'Create, renew, freeze memberships'),
  ('attendance.checkin',      'Check members in'),
  ('attendance.read',         'See attendance'),
  ('payment.record',          'Record payments at the desk'),
  ('revenue.read',            'See revenue and payments'),
  ('plan.manage',             'Manage membership plans'),
  ('reports.read',            'See gym reports'),
  ('gym.audit.read',          'Read the gym audit log');

-- gym_owner: everything at gym level
INSERT INTO role_permissions (role_code, permission_code)
SELECT 'gym_owner', code FROM permissions WHERE code NOT LIKE 'platform.%' AND code <> 'feature_flags.manage';

INSERT INTO role_permissions (role_code, permission_code)
SELECT 'gym_manager', code FROM permissions
WHERE code NOT LIKE 'platform.%' AND code NOT IN ('feature_flags.manage', 'gym.delete');

INSERT INTO role_permissions (role_code, permission_code) VALUES
  ('branch_manager', 'gym.read'), ('branch_manager', 'staff.read'), ('branch_manager', 'member.read'),
  ('branch_manager', 'member.write'), ('branch_manager', 'membership.write'), ('branch_manager', 'attendance.checkin'),
  ('branch_manager', 'attendance.read'), ('branch_manager', 'payment.record'), ('branch_manager', 'revenue.read'),
  ('branch_manager', 'reports.read'),
  ('receptionist', 'gym.read'), ('receptionist', 'member.read'), ('receptionist', 'member.write'),
  ('receptionist', 'membership.write'), ('receptionist', 'attendance.checkin'), ('receptionist', 'attendance.read'),
  ('receptionist', 'payment.record'),
  ('gym_coach', 'gym.read'), ('gym_coach', 'member.read'), ('gym_coach', 'attendance.read');

INSERT INTO role_permissions (role_code, permission_code)
SELECT 'super_admin', code FROM permissions;

INSERT INTO role_permissions (role_code, permission_code) VALUES
  ('support_admin', 'platform.support'), ('support_admin', 'platform.audit.read'), ('support_admin', 'gym.read'),
  ('support_admin', 'staff.read'), ('support_admin', 'member.read'), ('support_admin', 'attendance.read');

-- Flags for the experimental features named in the spec, all off by default.
INSERT INTO feature_flags (key, description, enabled) VALUES
  ('ai.form_correction', 'Camera form correction', true),
  ('ai.rep_counting',    'Camera rep counting', true),
  ('ai.nutrition',       'AI meal plans', true),
  ('community',          'Community feed', false),
  ('marketplace.supplements', 'Supplements store', false);
