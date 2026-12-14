-- Gym discovery: members find nearby gyms with photos, prices and how busy
-- they are right now. Owners set a branch's capacity and photo links.

ALTER TABLE gym_branches
  ADD COLUMN capacity   int CHECK (capacity IS NULL OR capacity BETWEEN 1 AND 5000),
  ADD COLUMN photo_urls text[] NOT NULL DEFAULT '{}' CHECK (cardinality(photo_urls) <= 8);

-- Owners can hide a gym from the public list (it stays usable for its members).
ALTER TABLE gyms ADD COLUMN listed boolean NOT NULL DEFAULT true;

-- "How many people are inside now" reads recent successful check-ins per branch.
CREATE INDEX check_ins_branch_recent_idx ON check_ins(branch_id, created_at DESC) WHERE result = 'ok';
