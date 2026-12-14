/**
 * The payment provider boundary. Orders, fulfilment and the ledger don't know
 * which provider took the money; a provider only creates a checkout, turns a
 * callback into a verified result, and refunds.
 */
export interface CheckoutRequest {
  orderId: string;
  amount: number; // EGP, 2 decimals
  title: string;
  customer: { name: string; email: string | null; phone: string | null };
  /** Where this API is reachable from the payer's phone (test checkout page). */
  publicBaseUrl: string;
}

export interface CheckoutSession {
  providerRef: string;
  checkoutUrl: string;
}

/** A provider callback after signature checks. */
export interface PaymentResult {
  verified: boolean;
  type: "payment" | "refund" | "void" | "unknown";
  orderId: string | null;
  txnId: string | null;
  success: boolean;
  pending: boolean;
  amount: number | null; // EGP
  failureReason: string | null;
}

export interface PaymentProvider {
  readonly name: "paymob" | "test";
  createCheckout(req: CheckoutRequest): Promise<CheckoutSession>;
  /** `query` and `body` exactly as received. */
  parseCallback(query: Record<string, unknown>, body: unknown): PaymentResult;
  refund(txnId: string, amount: number): Promise<{ ok: boolean; message?: string }>;
}

export class PaymentsUnavailable extends Error {}
