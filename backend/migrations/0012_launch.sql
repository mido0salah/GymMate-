-- Launch readiness: push delivery for notifications, and gym verification.

-- Push: each notification is pushed to the user's phones once. Rows from
-- before this migration count as already pushed.
ALTER TABLE notifications ADD COLUMN pushed_at timestamptz;
UPDATE notifications SET pushed_at = created_at;
CREATE INDEX notifications_unpushed_idx ON notifications(created_at) WHERE pushed_at IS NULL;

-- Gyms: anyone can register a gym and run it privately, but it shows up in
-- "gyms near you" and sells plans online only after GymMate verifies it.
-- Gyms that exist today are already trusted.
ALTER TABLE gyms
  ADD COLUMN verification_status text NOT NULL DEFAULT 'pending'
    CHECK (verification_status IN ('pending', 'verified', 'rejected')),
  ADD COLUMN verification_note text,
  ADD COLUMN verified_at timestamptz,
  ADD COLUMN verified_by uuid REFERENCES users(id) ON DELETE SET NULL;
UPDATE gyms SET verification_status = 'verified', verified_at = now();
CREATE INDEX gyms_pending_idx ON gyms(created_at) WHERE verification_status = 'pending';

INSERT INTO permissions (code, description) VALUES ('platform.gyms.verify', 'Verify or reject gyms');
INSERT INTO role_permissions (role_code, permission_code)
SELECT r.code, 'platform.gyms.verify' FROM roles r WHERE r.code IN ('super_admin', 'support_admin');
