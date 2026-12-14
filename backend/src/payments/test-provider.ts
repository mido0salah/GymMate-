import { createHmac, randomBytes, randomUUID, timingSafeEqual } from "node:crypto";
import type { CheckoutRequest, CheckoutSession, PaymentProvider, PaymentResult } from "./provider.js";

/**
 * Test checkout for development and automated tests only (the config refuses
 * it in staging and production). It serves its own pay/decline page and
 * signs its callbacks, so the rest of the flow (callback → order → fulfilment
 * → ledger) is exactly the one Paymob uses. No money moves.
 */
export class TestProvider implements PaymentProvider {
  readonly name = "test" as const;
  readonly secret: string;
  constructor(secret?: string) {
    this.secret = secret ?? randomBytes(32).toString("hex");
  }

  sign(orderId: string): string {
    return createHmac("sha256", this.secret).update(orderId).digest("hex");
  }

  checkSig(orderId: string, sig: string): boolean {
    const want = this.sign(orderId);
    return sig.length === want.length && timingSafeEqual(Buffer.from(sig), Buffer.from(want));
  }

  async createCheckout(req: CheckoutRequest): Promise<CheckoutSession> {
    return {
      providerRef: `test_${randomUUID()}`,
      checkoutUrl: `${req.publicBaseUrl}/api/v1/payments/test/checkout/${req.orderId}?sig=${this.sign(req.orderId)}`,
    };
  }

  /** The body is what the test page posts: { orderId, outcome, sig, amount }. */
  parseCallback(_query: Record<string, unknown>, body: unknown): PaymentResult {
    const b = (body ?? {}) as { orderId?: string; outcome?: string; sig?: string; amount?: number };
    const verified = !!b.orderId && !!b.sig && this.checkSig(b.orderId, b.sig);
    const success = b.outcome === "pay";
    return {
      verified,
      type: "payment",
      orderId: b.orderId ?? null,
      txnId: `test_txn_${randomUUID()}`,
      success,
      pending: false,
      amount: typeof b.amount === "number" ? b.amount : null,
      failureReason: success ? null : "Declined on the test checkout",
    };
  }

  async refund() {
    return { ok: true };
  }
}
