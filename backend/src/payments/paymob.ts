import { createHmac, timingSafeEqual } from "node:crypto";
import type { CheckoutRequest, CheckoutSession, PaymentProvider, PaymentResult } from "./provider.js";

/**
 * Paymob (Egypt), Intention API + Unified Checkout.
 * - Create intention: https://developers.paymob.com/paymob-docs/developers/intention-apis/create-intention
 * - HMAC: https://developers.paymob.com/paymob-docs/developers/webhook-callbacks-and-hmac/hmac/hmac-transaction-callback
 * - Refund: https://developers.paymob.com/paymob-docs/developers/payment-actions/refund
 */
export interface PaymobConfig {
  secretKey: string;
  publicKey: string;
  hmacSecret: string;
  integrationIds: number[];
  notificationUrl: string;
  redirectionUrl: string;
  baseUrl?: string;
  fetch?: typeof fetch;
}

// Field order for the transaction callback HMAC (POST body `obj`).
const HMAC_FIELDS = [
  "amount_cents", "created_at", "currency", "error_occured", "has_parent_transaction", "id", "integration_id", "is_3d_secure",
  "is_auth", "is_capture", "is_refunded", "is_standalone_payment", "is_voided", "order.id", "owner", "pending",
  "source_data.pan", "source_data.sub_type", "source_data.type", "success",
] as const;

// eslint-disable-next-line @typescript-eslint/no-explicit-any
function pick(obj: any, path: string): string {
  const v = path.split(".").reduce((o, k) => (o == null ? undefined : o[k]), obj);
  return v === undefined || v === null ? "" : String(v);
}

export function transactionHmac(obj: unknown, secret: string): string {
  return createHmac("sha512", secret).update(HMAC_FIELDS.map((f) => pick(obj, f)).join("")).digest("hex");
}

function safeEqualHex(a: string, b: string): boolean {
  if (!/^[0-9a-f]+$/i.test(a) || a.length !== b.length) return false;
  return timingSafeEqual(Buffer.from(a.toLowerCase(), "hex"), Buffer.from(b.toLowerCase(), "hex"));
}

const truthy = (v: unknown) => v === true || v === "true";

export class PaymobProvider implements PaymentProvider {
  readonly name = "paymob" as const;
  private readonly base: string;
  private readonly http: typeof fetch;
  constructor(private readonly cfg: PaymobConfig) {
    this.base = cfg.baseUrl ?? "https://accept.paymob.com";
    this.http = cfg.fetch ?? fetch;
  }

  async createCheckout(req: CheckoutRequest): Promise<CheckoutSession> {
    const cents = Math.round(req.amount * 100);
    const [first, ...rest] = req.customer.name.trim().split(/\s+/);
    const res = await this.http(`${this.base}/v1/intention/`, {
      method: "POST",
      headers: { authorization: `Token ${this.cfg.secretKey}`, "content-type": "application/json" },
      body: JSON.stringify({
        amount: cents,
        currency: "EGP",
        payment_methods: this.cfg.integrationIds,
        items: [{ name: req.title.slice(0, 50), amount: cents, quantity: 1 }],
        billing_data: {
          first_name: first || "NA", last_name: rest.join(" ") || "NA", email: req.customer.email || "NA",
          phone_number: req.customer.phone || "NA", country: "EG",
        },
        special_reference: req.orderId,
        extras: { orderId: req.orderId },
        notification_url: this.cfg.notificationUrl,
        redirection_url: this.cfg.redirectionUrl,
      }),
      signal: AbortSignal.timeout(15_000),
    });
    if (!res.ok) throw new Error(`Paymob intention failed (${res.status}): ${(await res.text()).slice(0, 300)}`);
    const data = (await res.json()) as { id?: string | number; client_secret?: string };
    if (!data.client_secret) throw new Error("Paymob intention returned no client_secret");
    return {
      providerRef: String(data.id ?? ""),
      checkoutUrl: `${this.base}/unifiedcheckout/?publicKey=${encodeURIComponent(this.cfg.publicKey)}&clientSecret=${encodeURIComponent(data.client_secret)}`,
    };
  }

  parseCallback(query: Record<string, unknown>, body: unknown): PaymentResult {
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const b = body as any;
    const obj = b?.obj;
    const none: PaymentResult = { verified: false, type: "unknown", orderId: null, txnId: null, success: false, pending: false, amount: null, failureReason: null };
    if (!obj || b?.type !== "TRANSACTION") return none;
    const received = typeof query.hmac === "string" ? query.hmac : "";
    const verified = safeEqualHex(received, transactionHmac(obj, this.cfg.hmacSecret));
    const orderId = obj.order?.merchant_order_id ?? obj.payment_key_claims?.extra?.orderId ?? obj.order?.extras?.orderId ?? null;
    const refunded = truthy(obj.is_refunded) || truthy(obj.is_refund);
    const voided = truthy(obj.is_voided) || truthy(obj.is_void);
    return {
      verified,
      type: refunded ? "refund" : voided ? "void" : "payment",
      orderId: typeof orderId === "string" ? orderId : null,
      txnId: obj.id != null ? String(obj.id) : null,
      success: truthy(obj.success),
      pending: truthy(obj.pending),
      amount: typeof obj.amount_cents === "number" ? obj.amount_cents / 100 : Number(obj.amount_cents) / 100 || null,
      failureReason: truthy(obj.success) ? null : String(obj.data?.message ?? obj.data?.txn_response_code ?? "declined").slice(0, 200),
    };
  }

  async refund(txnId: string, amount: number) {
    const res = await this.http(`${this.base}/api/acceptance/void_refund/refund`, {
      method: "POST",
      headers: { authorization: `Token ${this.cfg.secretKey}`, "content-type": "application/json" },
      body: JSON.stringify({ transaction_id: txnId, amount_cents: Math.round(amount * 100) }),
      signal: AbortSignal.timeout(15_000),
    });
    if (!res.ok) return { ok: false, message: `Paymob refund failed (${res.status}): ${(await res.text()).slice(0, 200)}` };
    const data = (await res.json()) as { success?: boolean; data?: { message?: string } };
    return data.success === false ? { ok: false, message: data.data?.message ?? "Refund declined" } : { ok: true };
  }
}
