import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { sql } from "kysely";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { addDays, localDate } from "../src/services/memberships.js";
import { runMembershipJobs } from "../src/jobs/scheduler.js";
import { newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let owner: TestUser, desk: TestUser, memberUser: TestUser, otherUser: TestUser;
let gymId: string, branchA: string, monthly: string;
const today = localDate();

const call = (method: "GET" | "POST" | "PATCH", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const g = (path: string) => `/api/v1/gyms/${gymId}${path}`;
const inbox = async (u: TestUser) => (await call("GET", "/api/v1/me/notifications?lang=ar", u)).json().items as { type: string; title: string; body: string }[];

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false }));
  [owner, desk, memberUser, otherUser] = (await Promise.all([newUser("owner"), newUser("desk"), newUser("member"), newUser("other")])) as [TestUser, TestUser, TestUser, TestUser];
  for (const u of [owner, desk, memberUser, otherUser]) await call("GET", "/api/v1/me", u);
  gymId = (await call("POST", "/api/v1/gyms", owner, { name: "Iron Temple", city: "Cairo", firstBranch: { name: "Maadi" } })).json().id;
  branchA = (await call("GET", g("/branches"), owner)).json().items[0].id;
  expect((await call("POST", g("/staff"), owner, { email: desk.email, role: "receptionist", branchId: branchA })).statusCode).toBe(201);
  monthly = (await call("POST", g("/plans"), owner, { nameEn: "Monthly", nameAr: "شهري", durationDays: 30, price: 600 })).json().id;
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("leads", () => {
  let leadId: string;
  it("the desk adds a lead, assigned to them in their branch, called back tomorrow", async () => {
    const r = await call("POST", g("/leads"), desk, { fullName: "Youssef", phone: "+201033333333", source: "instagram", interestPlanId: monthly });
    expect(r.statusCode, r.body).toBe(201);
    expect(r.json()).toMatchObject({ status: "new", source: "instagram", assignedTo: desk.id, branchId: branchA, nextFollowUpOn: addDays(today, 1), interestPlanNameAr: "شهري", due: false });
    leadId = r.json().id;
    const dup = await call("POST", g("/leads"), owner, { fullName: "Youssef again", phone: "+201033333333" });
    expect(dup.statusCode).toBe(409);
    expect(dup.json().error.code).toBe("already_lead");
  });

  it("refuses a phone that is already a member", async () => {
    await call("POST", g("/members"), owner, { fullName: "Existing", phone: "+201044444444" });
    const r = await call("POST", g("/leads"), desk, { fullName: "Existing", phone: "+201044444444" });
    expect(r.json().error.code).toBe("already_member");
  });

  it("logging a call moves it to contacted and sets the next follow-up; a trial moves it to trial", async () => {
    let r = await call("POST", g(`/leads/${leadId}/contacts`), desk, { kind: "call", outcome: "interested", note: "Wants evenings", nextFollowUpOn: today });
    expect(r.statusCode, r.body).toBe(201);
    expect(r.json()).toMatchObject({ status: "contacted", nextFollowUpOn: today, due: true });
    expect((await call("GET", g("/leads?due=true"), desk)).json()).toMatchObject({ dueCount: 1 });
    r = await call("POST", g(`/leads/${leadId}/contacts`), desk, { kind: "trial", nextFollowUpOn: addDays(today, 2) });
    expect(r.json()).toMatchObject({ status: "trial", trialOn: today });
    const one = (await call("GET", g(`/leads/${leadId}`), owner)).json();
    expect(one.contacts.map((c: { kind: string }) => c.kind)).toEqual(["trial", "call"]);
    expect((await call("POST", g(`/leads/${leadId}/contacts`), desk, { kind: "call", nextFollowUpOn: addDays(today, -1) })).statusCode).toBe(400);
  });

  it("marks lost with a reason and can reopen", async () => {
    const l = (await call("POST", g("/leads"), desk, { fullName: "Price shopper", source: "facebook" })).json();
    let r = await call("PATCH", g(`/leads/${l.id}`), desk, { status: "lost", lostReason: "Too expensive" });
    expect(r.json()).toMatchObject({ status: "lost", lostReason: "Too expensive", nextFollowUpOn: null });
    expect((await call("POST", g(`/leads/${l.id}/contacts`), desk, { kind: "call" })).statusCode).toBe(409);
    r = await call("PATCH", g(`/leads/${l.id}`), desk, { status: "contacted", nextFollowUpOn: addDays(today, 30) });
    expect(r.json()).toMatchObject({ status: "contacted", lostReason: null });
    await call("PATCH", g(`/leads/${l.id}`), desk, { status: "lost", lostReason: "Too expensive" });
  });

  it("converts a lead into a member once", async () => {
    const r = await call("POST", g(`/leads/${leadId}/convert`), desk);
    expect(r.statusCode, r.body).toBe(200);
    expect(r.json().lead).toMatchObject({ status: "won" });
    const memberId = r.json().memberId;
    const m = (await call("GET", g(`/members/${memberId}`), desk)).json();
    expect(m).toMatchObject({ fullName: "Youssef", phone: "+201033333333", homeBranchId: branchA });
    expect((await call("POST", g(`/leads/${leadId}/convert`), desk)).json().memberId).toBe(memberId);
    expect((await call("PATCH", g(`/leads/${leadId}`), desk, { notes: "x" })).statusCode).toBe(409);
    expect((await call("GET", g("/leads"), desk)).json().items.map((x: { fullName: string }) => x.fullName)).not.toContain("Youssef");
    expect((await call("GET", g("/leads?status=won"), desk)).json().items).toHaveLength(1);
  });

  it("outsiders can't see leads", async () => {
    expect((await call("GET", g("/leads"), otherUser)).statusCode).toBe(403);
  });
});

describe("renewal follow-up", () => {
  let ending: string, lapsed: string;
  it("lists members ending soon or lapsed, and logging a call schedules the next one", async () => {
    ending = (await call("POST", g("/members"), owner, { fullName: "Ending Soon", phone: "+201055555555", membership: { planId: monthly, amountPaid: 600, startsOn: addDays(today, -26) } })).json().id;
    lapsed = (await call("POST", g("/members"), owner, { fullName: "Lapsed", membership: { planId: monthly, amountPaid: 600, startsOn: addDays(today, -7) } })).json().id;
    await db.transaction().execute(async (tx) => {
      await sql`select set_config('gymmate.actor', '', true)`.execute(tx);
      await tx.updateTable("memberships").set({ status: "expired", starts_on: addDays(today, -40), ends_on: addDays(today, -11) }).where("member_id", "=", lapsed).execute();
    });
    let list = (await call("GET", g("/renewals"), desk)).json().items;
    expect(list.map((x: { fullName: string; kind: string }) => [x.fullName, x.kind])).toEqual([["Ending Soon", "ending"], ["Lapsed", "lapsed"]]);
    expect(list[0]).toMatchObject({ daysLeft: 3, due: true });

    const r = await call("POST", g(`/members/${ending}/contacts`), desk, { kind: "whatsapp", outcome: "will_renew", nextFollowUpOn: addDays(today, 2) });
    expect(r.statusCode, r.body).toBe(201);
    expect(r.json().followUpOn).toBe(addDays(today, 2));
    await call("POST", g(`/members/${lapsed}/contacts`), desk, { kind: "call", outcome: "not_renewing", note: "Moved away" });
    list = (await call("GET", g("/renewals"), desk)).json().items;
    expect(list.map((x: { fullName: string }) => x.fullName)).toEqual(["Ending Soon"]);
    expect(list[0]).toMatchObject({ due: false, lastOutcome: "will_renew" });
    expect((await call("GET", g(`/members/${lapsed}/contacts`), desk)).json().items[0]).toMatchObject({ outcome: "not_renewing", note: "Moved away" });
  });
});

describe("messages", () => {
  it("welcomes a member who links the app", async () => {
    const m = (await call("POST", g("/members"), owner, { fullName: "App User", phone: "+201066666666", birthDate: `1995-${today.slice(5)}`, membership: { planId: monthly, amountPaid: 600 } })).json();
    expect((await call("POST", "/api/v1/me/gyms/join", memberUser, { code: m.joinCode })).statusCode).toBe(200);
    expect((await inbox(memberUser)).map((n) => n.type)).toContain("gym.welcome");
  });

  it("sends a birthday greeting once a year", async () => {
    await runMembershipJobs(db, today);
    await runMembershipJobs(db, today);
    const b = (await inbox(memberUser)).filter((n) => n.type === "gym.birthday");
    expect(b).toHaveLength(1);
    expect(b[0]!.title).toContain("Iron Temple");
  });

  it("counts a group, sends to linked members only, and limits messages per day", async () => {
    expect((await call("GET", g("/broadcasts/audience?segment=active"), desk)).statusCode).toBe(403);
    const aud = (await call("GET", g("/broadcasts/audience?segment=active"), owner)).json();
    expect(aud).toMatchObject({ reachable: 1 });
    expect(aud.members).toBeGreaterThan(1);
    expect(aud.phones.map((p: { fullName: string }) => p.fullName)).toContain("Ending Soon");
    const r = await call("POST", g("/broadcasts"), owner, { segment: "active", title: "Closed Friday", body: "The gym is closed this Friday for maintenance." });
    expect(r.statusCode, r.body).toBe(201);
    expect(r.json()).toMatchObject({ delivered: 1 });
    const msg = (await inbox(memberUser)).find((n) => n.type === "gym.message");
    expect(msg).toMatchObject({ title: "Iron Temple: Closed Friday" });
    expect((await call("GET", g("/broadcasts"), owner)).json().items).toHaveLength(1);
    for (let i = 0; i < 4; i++) await call("POST", g("/broadcasts"), owner, { segment: "expired", title: `Hi ${i}`, body: "Come back" });
    expect((await call("POST", g("/broadcasts"), owner, { segment: "all", title: "One more", body: "Too many" })).statusCode).toBe(429);
  });
});

describe("sales report", () => {
  it("counts leads by source, conversion and lost reasons for the owner", async () => {
    expect((await call("GET", g("/sales/report"), desk)).statusCode).toBe(403);
    const r = (await call("GET", g("/sales/report"), owner)).json();
    expect(r).toMatchObject({ leads: 2, won: 1, lost: 1, open: 0, conversionRate: 0.5 });
    expect(r.bySource).toEqual(expect.arrayContaining([{ source: "instagram", leads: 1, won: 1 }, { source: "facebook", leads: 1, won: 0 }]));
    expect(r.byStaff[0]).toMatchObject({ userId: desk.id, won: 1 });
    expect(r.lostReasons).toEqual([{ reason: "Too expensive", count: 1 }]);
  });
});

describe("edits keep fields they don't mention", () => {
  it("changing a plan's price leaves freeze days, visit limit and online selling alone", async () => {
    const p = (await call("POST", g("/plans"), owner, { nameEn: "Ten", nameAr: "عشرة", durationDays: 30, price: 400, maxFreezeDays: 5, visitLimit: 10, sellOnline: true })).json();
    const r = await call("PATCH", g(`/plans/${p.id}`), owner, { price: 450 });
    expect(r.json()).toMatchObject({ price: 450, maxFreezeDays: 5, visitLimit: 10, sellOnline: true });
  });
});
