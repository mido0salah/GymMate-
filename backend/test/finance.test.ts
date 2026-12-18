import { afterAll, beforeAll, describe, expect, it } from "vitest";
import writeXlsxFile from "write-excel-file/node";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { addDays, localDate } from "../src/services/memberships.js";
import { normalizePhone, parseMemberSheet } from "../src/routes/gym-finance.js";
import { runMembershipJobs } from "../src/jobs/scheduler.js";
import { newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let owner: TestUser, desk: TestUser, memberUser: TestUser;
let gymId: string, branchA: string, monthly: string, yearly: string;
const today = localDate();

const call = (method: "GET" | "POST" | "PATCH", url: string, user: TestUser | null, payload?: unknown) =>
  app.inject({ method, url, headers: user ? user.auth : {}, ...(payload !== undefined ? { payload: payload as object } : {}) });
const g = (path: string) => `/api/v1/gyms/${gymId}${path}`;
const addMember = async (name: string, extra: Record<string, unknown> = {}) => {
  const r = await call("POST", g("/members"), owner, { fullName: name, ...extra });
  expect(r.statusCode, r.body).toBe(201);
  return r.json();
};

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false }));
  [owner, desk, memberUser] = (await Promise.all([newUser("owner"), newUser("desk"), newUser("member")])) as [TestUser, TestUser, TestUser];
  for (const u of [owner, desk, memberUser]) await call("GET", "/api/v1/me", u);
  gymId = (await call("POST", "/api/v1/gyms", owner, { name: "Iron Temple", city: "Cairo", firstBranch: { name: "Maadi" } })).json().id;
  branchA = (await call("GET", g("/branches"), owner)).json().items[0].id;
  expect((await call("POST", g("/staff"), owner, { email: desk.email, role: "receptionist", branchId: branchA })).statusCode).toBe(201);
  monthly = (await call("POST", g("/plans"), owner, { nameEn: "Monthly", nameAr: "شهري", durationDays: 30, price: 600 })).json().id;
  yearly = (await call("POST", g("/plans"), owner, { nameEn: "Yearly", nameAr: "سنوي", durationDays: 365, price: 5000 })).json().id;
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("member details", () => {
  it("keeps gender, birth date, emergency phone and national id", async () => {
    const m = await addMember("Sara Adel", { gender: "female", birthDate: "1998-04-02", emergencyPhone: "+201000000001", nationalId: "29804020100123" });
    expect(m).toMatchObject({ gender: "female", birthDate: "1998-04-02", emergencyPhone: "+201000000001", nationalId: "29804020100123" });
    const p = await call("PATCH", g(`/members/${m.id}`), owner, { nationalId: null, gender: "male" });
    expect(p.json()).toMatchObject({ gender: "male", nationalId: null, birthDate: "1998-04-02" });
    expect((await call("PATCH", g(`/members/${m.id}`), owner, { nationalId: "123" })).statusCode).toBe(400);
  });
});

describe("offers, discounts and installments", () => {
  let offerId: string;
  it("only managers make offers; the desk can see and use them", async () => {
    const body = { name: "Ramadan", code: "ramadan25", kind: "percent", value: 25, planIds: [monthly], maxUses: 2 };
    expect((await call("POST", g("/offers"), desk, body)).statusCode).toBe(403);
    const r = await call("POST", g("/offers"), owner, body);
    expect(r.statusCode, r.body).toBe(201);
    expect(r.json()).toMatchObject({ code: "RAMADAN25", uses: 0 });
    offerId = r.json().id;
    expect((await call("POST", g("/offers"), owner, body)).statusCode).toBe(409);
    expect((await call("POST", g("/offers"), owner, { ...body, code: null, kind: "percent", value: 120 })).statusCode).toBe(400);
    expect((await call("GET", g("/offers"), desk)).json().items).toHaveLength(1);
  });

  it("an offer code takes its discount off the price, counts its uses, and only fits its plans", async () => {
    const m = await addMember("Omar");
    const r = await call("POST", g(`/members/${m.id}/memberships`), desk, { planId: monthly, amountPaid: 450, offerCode: "Ramadan25" });
    expect(r.statusCode, r.body).toBe(201);
    expect(r.json()).toMatchObject({ listPrice: 600, discount: 150, price: 450, balance: 0, status: "active" });
    expect(r.json().paymentId).toBeTruthy();
    const m2 = await addMember("Ali");
    expect((await call("POST", g(`/members/${m2.id}/memberships`), desk, { planId: yearly, amountPaid: 0, offerId })).json().error.message).toMatch(/doesn't apply/);
    expect((await call("POST", g(`/members/${m2.id}/memberships`), owner, { planId: monthly, amountPaid: 0, offerId, discount: 10 })).statusCode).toBe(409);
    expect((await call("POST", g(`/members/${m2.id}/memberships`), desk, { planId: monthly, amountPaid: 450, offerId })).statusCode).toBe(201);
    const m3 = await addMember("Hany");
    expect((await call("POST", g(`/members/${m3.id}/memberships`), desk, { planId: monthly, amountPaid: 450, offerId })).json().error.message).toMatch(/used up/);
    const ended = await call("POST", g(`/offers/${offerId}/end`), owner);
    expect(ended.json().status).toBe("archived");
  });

  it("a discount by hand needs discount.give", async () => {
    const m = await addMember("Mona");
    expect((await call("POST", g(`/members/${m.id}/memberships`), desk, { planId: monthly, amountPaid: 500, discount: 100 })).statusCode).toBe(403);
    const r = await call("POST", g(`/members/${m.id}/memberships`), owner, { planId: monthly, amountPaid: 500, discount: 100, discountReason: "Friend" });
    expect(r.json()).toMatchObject({ price: 500, discount: 100, status: "active" });
    expect((await call("POST", g(`/members/${(await addMember("Big")).id}/memberships`), owner, { planId: monthly, amountPaid: 0, discount: 700 })).statusCode).toBe(409);
  });

  it("an installment starts the membership now and shows the balance with its due date", async () => {
    const m = await addMember("Karim", { phone: "+201011111111" });
    const due = addDays(today, 14);
    const r = await call("POST", g(`/members/${m.id}/memberships`), desk, { planId: yearly, amountPaid: 2000, dueOn: due });
    expect(r.statusCode, r.body).toBe(201);
    expect(r.json()).toMatchObject({ status: "active", balance: 3000, balanceDueOn: due });
    // Without a due date a part payment waits.
    const w = await addMember("Waiting");
    expect((await call("POST", g(`/members/${w.id}/memberships`), desk, { planId: monthly, amountPaid: 100 })).json().status).toBe("pending");

    const bal = (await call("GET", g("/balances"), desk)).json();
    expect(bal.items.map((i: { fullName: string }) => i.fullName)).toEqual(["Karim", "Waiting"]);
    expect(bal.total).toBe(3500);
    expect(bal.overdue).toBe(0);

    const ms = r.json().id;
    const p = await call("POST", g(`/memberships/${ms}/payments`), desk, { amount: 1000, method: "cash", nextDueOn: addDays(today, 40) });
    expect(p.statusCode, p.body).toBe(200);
    expect(p.json()).toMatchObject({ balance: 2000, balanceDueOn: addDays(today, 40) });
    expect(p.json().paymentId).toBeTruthy();
    const done = await call("POST", g(`/memberships/${ms}/payments`), desk, { amount: 2000, method: "card" });
    expect(done.json()).toMatchObject({ balance: 0, balanceDueOn: null });
  });

  it("reminds the member when a balance falls due", async () => {
    const m = await addMember("Linked");
    await db.updateTable("gym_members").set({ user_id: memberUser.id }).where("id", "=", m.id).execute();
    await call("POST", g(`/members/${m.id}/memberships`), owner, { planId: monthly, amountPaid: 200, dueOn: addDays(today, 3) });
    await runMembershipJobs(db, addDays(today, 3));
    const n = await db.selectFrom("notifications").select(["type", "body_ar"]).where("user_id", "=", memberUser.id).where("type", "=", "membership.balance_due").execute();
    expect(n).toHaveLength(1);
    expect(n[0]!.body_ar).toContain("400.00");
  });
});

describe("receipts", () => {
  it("numbers payments per gym and shares a signed receipt link", async () => {
    const m = await addMember("Receipt Guy", { phone: "+201022222222", membership: { planId: monthly, amountPaid: 600, method: "wallet" } });
    expect(m.paymentId).toBeTruthy();
    const r = await call("GET", g(`/payments/${m.paymentId}/receipt`), desk);
    expect(r.statusCode, r.body).toBe(200);
    const { url, receiptNo, whatsappUrl } = r.json();
    expect(receiptNo).toBeGreaterThan(1);
    expect(whatsappUrl).toMatch(/^https:\/\/wa\.me\/201022222222\?text=/);
    const path = new URL(url).pathname;
    const page = await app.inject({ method: "GET", url: path });
    expect(page.statusCode).toBe(200);
    expect(page.body).toContain("Iron Temple");
    expect(page.body).toContain("Receipt Guy");
    expect(page.body).toContain(`إيصال رقم ${receiptNo}`);
    expect((await app.inject({ method: "GET", url: path.slice(0, -3) + "AAA" })).statusCode).toBe(404);
    const nos = (await db.selectFrom("gym_payments").select("receipt_no").where("gym_id", "=", gymId).orderBy("receipt_no").execute()).map((x) => x.receipt_no);
    expect(nos).toEqual(nos.map((_, i) => i + 1));
  });
});

describe("expenses, cash close and P&L", () => {
  it("the desk closes their shift: cash taken minus cash spent, against what they counted", async () => {
    const pre = (await call("GET", g("/cash-close/preview"), desk)).json();
    expect(pre.totals.payments.cash).toBe(450 + 450 + 2000 + 1000 + 100); // offer sales, installments, part payment
    expect((await call("POST", g("/expenses"), desk, { category: "supplies", amount: 50 })).statusCode).toBe(403);
    // Owner records an expense; it isn't from the desk's drawer.
    const e = await call("POST", g("/expenses"), owner, { category: "rent", amount: 10000, method: "bank_transfer", note: "December" });
    expect(e.statusCode, e.body).toBe(201);
    const c = await call("POST", g("/cash-close"), desk, { countedCash: 3990 });
    expect(c.statusCode, c.body).toBe(201);
    expect(c.json()).toMatchObject({ expectedCash: 4000, countedCash: 3990, difference: -10, branchId: branchA });
    // A fresh shift starts empty.
    expect((await call("GET", g("/cash-close/preview"), desk)).json().expectedCash).toBe(0);
    expect((await call("GET", g("/cash-closes"), desk)).json().items).toHaveLength(1);
    expect((await call("GET", g("/cash-closes"), owner)).json().items).toHaveLength(1);
  });

  it("voids an expense and sums the month", async () => {
    const e = (await call("POST", g("/expenses"), owner, { category: "utilities", amount: 300, method: "cash" })).json().id;
    expect((await call("POST", g(`/expenses/${e}/void`), owner, { reason: "Typed twice" })).statusCode).toBe(204);
    expect((await call("POST", g(`/expenses/${e}/void`), owner, { reason: "Typed twice" })).statusCode).toBe(404);
    expect((await call("GET", g("/expenses"), owner)).json().items).toHaveLength(1);
    expect((await call("GET", g("/expenses?includeVoided=true"), owner)).json().items).toHaveLength(2);

    expect((await call("GET", g("/finance/summary"), desk)).statusCode).toBe(403);
    const s = (await call("GET", g("/finance/summary"), owner)).json();
    const income = 450 + 450 + 500 + 2000 + 100 + 1000 + 2000 + 200 + 600;
    expect(s).toMatchObject({ income, expenses: 10000, net: income - 10000, discounts: 150 + 150 + 100 });
    expect(s.expensesByCategory).toEqual([{ category: "rent", amount: 10000 }]);
    expect(s.incomeByPlan[0]).toMatchObject({ nameEn: "Yearly", amount: 5000 });
    expect(s.outstanding).toBe(500 + 400);
  });
});

describe("Excel", () => {
  it("parses Arabic headers, Egyptian phones and day/month/year dates", () => {
    expect(normalizePhone("01012345678")).toBe("+201012345678");
    expect(normalizePhone(1012345678)).toBe("+201012345678");
    expect(normalizePhone("٠١٠١٢٣٤٥٦٧٨")).toBe("+201012345678");
    expect(normalizePhone("12")).toBe(false);
    const plans = [{ id: "p1", name_en: "Monthly", name_ar: "شهري", duration_days: 30, price: "600", visit_limit: null, max_freeze_days: 0 }];
    const out = parseMemberSheet([
      ["قائمة الأعضاء"],
      ["الاسم", "الموبايل", "النوع", "الباقة", "تاريخ الانتهاء"],
      ["أحمد", "01012345678", "ذكر", "شهري", "15/1/2099"],
      ["", "", "", "", ""],
      ["منى", "123", "", "", ""],
      ["X", "", "", "", ""],
      ["Hassan", "", "", "Gold", ""],
    ], plans, "2026-01-01");
    expect(out.rows).toEqual([{ row: 3, fullName: "أحمد", phone: "+201012345678", gender: "male", birthDate: null, nationalId: null, plan: plans[0], endsOn: "2099-01-15", notes: "" }]);
    expect(out.errors.map((e) => e.row)).toEqual([5, 6, 7]);
  });

  it("imports after a dry run and exports through a short-lived link", async () => {
    const end = addDays(today, 10);
    const file = await writeXlsxFile([
      [{ value: "Name" }, { value: "Phone" }, { value: "Plan" }, { value: "Ends on" }, { value: "Notes" }],
      [{ value: "Imported One" }, { value: "01055555555" }, { value: "Monthly" }, { value: end }, { value: "VIP" }],
      [{ value: "Imported Two" }, { value: "01011111111" }, { value: "" }, { value: "" }, { value: "" }],
      [{ value: "Imported Three" }, { value: "" }, { value: "" }, { value: "" }, { value: "" }],
    ] as never).toBuffer();
    const fileBase64 = file.toString("base64");
    expect((await call("POST", g("/members/import"), desk, { fileBase64 })).statusCode).toBe(403);
    const dry = await call("POST", g("/members/import"), owner, { fileBase64 });
    expect(dry.statusCode, dry.body).toBe(200);
    expect(dry.json()).toMatchObject({ total: 3, ready: 2, imported: 0, errors: [{ row: 3, message: "Already a member (same phone)" }] });
    const real = (await call("POST", g("/members/import"), owner, { fileBase64, dryRun: false })).json();
    expect(real.imported).toBe(2);
    const found = (await call("GET", g("/members?q=Imported One"), owner)).json().items[0];
    expect(found.current).toMatchObject({ status: "active", endsOn: end, balance: 0 });
    expect((await call("POST", g("/members/import"), owner, { fileBase64: Buffer.from("not excel at all").toString("base64") })).statusCode).toBe(400);

    const ex = await call("POST", g("/members/export"), owner);
    expect(ex.statusCode, ex.body).toBe(200);
    const path = new URL(ex.json().url).pathname;
    const dl = await app.inject({ method: "GET", url: path });
    expect(dl.statusCode).toBe(200);
    expect(dl.headers["content-type"]).toContain("spreadsheetml");
    expect(dl.rawPayload.subarray(0, 2).toString()).toBe("PK");
    expect((await app.inject({ method: "GET", url: path.replace(/\/[^/]+\/members\.xlsx$/, "/AAAAAAAAAAAAAAAAAAAAAA/members.xlsx") })).statusCode).toBe(404);
  });
});
