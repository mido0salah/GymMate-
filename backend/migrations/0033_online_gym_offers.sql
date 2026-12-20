-- Gym offers online: an open offer (one with no code) is shown to members
-- browsing gyms and taken off the price when they buy the plan in the app.
ALTER TABLE orders
  ADD COLUMN gym_offer_id uuid REFERENCES gym_offers(id) ON DELETE SET NULL;
