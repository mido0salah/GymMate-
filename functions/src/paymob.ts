import { createHmac, timingSafeEqual } from "node:crypto";

/**
 * Paymob (Egypt) helpers. Docs:
 * - Create intention: https://developers.paymob.com/paymob-docs/developers/intention-apis/create-intention
 * - Unified checkout: https://developers.paymob.com/paymob-docs/developers/checkout-experiences/unified-checkout-redirection
 * - HMAC: https://developers.paymob.com/paymob-docs/developers/webhook-callbacks-and-hmac/hmac/hmac-transaction-callback
 */

// Field order for the "transaction processed" (POST) callback HMAC.
const HMAC_FIELDS = [
  "amount_cents",
  "created_at",
  "currency",
  "error_occured",
  "has_parent_transaction",
  "id",
  "integration_id",
  "is_3d_secure",
  "is_auth",
  "is_capture",
  "is_refunded",
  "is_standalone_payment",
  "is_voided",
  "order.id",
  "owner",
  "pending",
  "source_data.pan",
  "source_data.sub_type",
  "source_data.type",
  "success",
] as const;

// eslint-disable-next-line @typescript-eslint/no-explicit-any
function pick(obj: any, path: string): string {
  const v = path.split(".").reduce((o, k) => (o == null ? undefined : o[k]), obj);
  return v === undefined || v === null ? "" : String(v);
}

/** HMAC-SHA512 over the concatenated transaction fields. */
export function computeTransactionHmac(obj: unknown, secret: string): string {
  const data = HMAC_FIELDS.map((f) => pick(obj, f)).join("");
  return createHmac("sha512", secret).update(data).digest("hex");
}

export function verifyTransactionHmac(obj: unknown, received: string | undefined, secret: string): boolean {
  if (!received) return false;
  const expected = Buffer.from(computeTransactionHmac(obj, secret), "hex");
  let got: Buffer;
  try {
    got = Buffer.from(received.toLowerCase(), "hex");
  } catch {
    return false;
  }
  return got.length === expected.length && timingSafeEqual(got, expected);
}

/** Splits a price between the platform and the coach (2-decimal rounding). */
export function splitCommission(price: number, rate: number) {
  const commission = Math.round(price * rate * 100) / 100;
  return { commission, coachEarnings: Math.round((price - commission) * 100) / 100 };
}

export type IntentionInput = {
  amountEgp: number;
  integrationIds: number[];
  itemName: string;
  subscriptionId: string;
  customer: { firstName: string; lastName: string; email: string; phone: string };
  notificationUrl: string;
  redirectionUrl?: string;
};

export function buildIntentionBody(i: IntentionInput) {
  const amount = Math.round(i.amountEgp * 100);
  return {
    amount,
    currency: "EGP",
    payment_methods: i.integrationIds,
    items: [{ name: i.itemName.slice(0, 50), amount, quantity: 1 }],
    billing_data: {
      first_name: i.customer.firstName || "NA",
      last_name: i.customer.lastName || "NA",
      email: i.customer.email || "NA",
      phone_number: i.customer.phone || "NA",
      country: "EG",
    },
    special_reference: i.subscriptionId,
    extras: { subscriptionId: i.subscriptionId },
    notification_url: i.notificationUrl,
    ...(i.redirectionUrl ? { redirection_url: i.redirectionUrl } : {}),
  };
}

/** Finds our subscription id in a transaction callback object. */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
export function subscriptionIdFromTransaction(obj: any): string | undefined {
  return (
    obj?.order?.merchant_order_id ||
    obj?.payment_key_claims?.extra?.subscriptionId ||
    obj?.order?.extras?.subscriptionId ||
    undefined
  );
}
