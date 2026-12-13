import { test } from "node:test";
import assert from "node:assert/strict";
import { createHmac } from "node:crypto";
import {
  buildIntentionBody,
  computeTransactionHmac,
  splitCommission,
  subscriptionIdFromTransaction,
  verifyTransactionHmac,
} from "../lib/paymob.js";

const tx = {
  id: 192036465,
  pending: false,
  amount_cents: 50000,
  success: true,
  is_auth: false,
  is_capture: false,
  is_standalone_payment: true,
  is_voided: false,
  is_refunded: false,
  is_3d_secure: true,
  integration_id: 4097558,
  has_parent_transaction: false,
  order: { id: 217503754, merchant_order_id: "sub123" },
  created_at: "2024-06-13T11:33:44.592345",
  currency: "EGP",
  source_data: { pan: "2346", type: "card", sub_type: "MasterCard" },
  error_occured: false,
  owner: 302852,
};

test("HMAC concatenates the documented fields in order", () => {
  const concat =
    "50000" + "2024-06-13T11:33:44.592345" + "EGP" + "false" + "false" + "192036465" + "4097558" +
    "true" + "false" + "false" + "false" + "true" + "false" + "217503754" + "302852" + "false" +
    "2346" + "MasterCard" + "card" + "true";
  const expected = createHmac("sha512", "secret").update(concat).digest("hex");
  assert.equal(computeTransactionHmac(tx, "secret"), expected);
});

test("verify accepts a valid HMAC and rejects tampering", () => {
  const good = computeTransactionHmac(tx, "secret");
  assert.equal(verifyTransactionHmac(tx, good, "secret"), true);
  assert.equal(verifyTransactionHmac(tx, good.toUpperCase(), "secret"), true);
  assert.equal(verifyTransactionHmac({ ...tx, amount_cents: 1 }, good, "secret"), false);
  assert.equal(verifyTransactionHmac(tx, good, "other"), false);
  assert.equal(verifyTransactionHmac(tx, undefined, "secret"), false);
  assert.equal(verifyTransactionHmac(tx, "zz", "secret"), false);
});

test("commission split", () => {
  assert.deepEqual(splitCommission(500, 0.15), { commission: 75, coachEarnings: 425 });
  assert.deepEqual(splitCommission(333, 0.15), { commission: 49.95, coachEarnings: 283.05 });
});

test("intention body uses cents and carries the subscription reference", () => {
  const b = buildIntentionBody({
    amountEgp: 499.5,
    integrationIds: [1, 2],
    itemName: "Monthly coaching",
    subscriptionId: "sub123",
    customer: { firstName: "Ali", lastName: "", email: "a@b.c", phone: "" },
    notificationUrl: "https://example.com/hook",
  });
  assert.equal(b.amount, 49950);
  assert.equal(b.items[0].amount, 49950);
  assert.equal(b.special_reference, "sub123");
  assert.equal(b.billing_data.last_name, "NA");
  assert.deepEqual(b.payment_methods, [1, 2]);
});

test("subscription id is read from merchant_order_id or extras", () => {
  assert.equal(subscriptionIdFromTransaction(tx), "sub123");
  assert.equal(subscriptionIdFromTransaction({ payment_key_claims: { extra: { subscriptionId: "x" } } }), "x");
  assert.equal(subscriptionIdFromTransaction({}), undefined);
});
