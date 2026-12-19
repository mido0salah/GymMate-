import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import { sql } from "kysely";
import type { Db } from "../src/db/database.js";
import { MemoryStorage } from "../src/lib/storage.js";
import { localDate } from "../src/services/memberships.js";
import { runReviewPrompts } from "../src/routes/coach-brand.js";
import { newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let storage: MemoryStorage;
let coach: TestUser, other: TestUser, sara: TestUser, omar: TestUser, stranger: TestUser;
let saraLink: string, omarLink: string;

const call = (method: "GET" | "POST" | "PATCH" | "PUT" | "DELETE", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url: `/api/v1${url}`, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const notes = async (u: TestUser) => (await call("GET", "/me/notifications", u)).json().items as { type: string }[];
const backdate = (linkId: string, days: number) => sql`UPDATE coach_clients SET started_at = now() - make_interval(days => ${days}) WHERE id = ${linkId}`.execute(db);

beforeAll(async () => {
  storage = new MemoryStorage();
  ({ app, db } = await setup({ jobs: false, storage }));
  [coach, other, sara, omar, stranger] = (await Promise.all([newUser("coach"), newUser("other"), newUser("sara"), newUser("omar"), newUser("stranger")])) as TestUser[] as [TestUser, TestUser, TestUser, TestUser, TestUser];
  for (const u of [coach, other, sara, omar, stranger]) await call("GET", "/me", u);
  await call("PATCH", "/me/profile", sara, { displayName: "Sara Adel" });
  await call("PATCH", "/me/profile", omar, { displayName: "Omar" });
  for (const [u, name] of [[coach, "Mona Hassan"], [other, "Other Coach"]] as const) {
    await call("PUT", "/coach/profile", u, { displayName: name, headline: "Fat loss for busy women", bio: "Ten years of coaching women in Cairo, fat loss and strength, online and in the gym.", specialties: ["women"], modes: ["online"] });
    await call("POST", "/coach/profile/publish", u, { published: true });
  }
  saraLink = (await call("POST", "/coach/clients/invite", coach, { email: sara.email, mode: "online" })).json().id;
  await call("POST", `/me/coaches/${saraLink}/respond`, sara, { accept: true });
  omarLink = (await call("POST", "/coach/clients/invite", coach, { email: omar.email, mode: "online" })).json().id;
  await call("POST", `/me/coaches/${omarLink}/respond`, omar, { accept: true });
  await call("POST", "/coach/packages", coach, { titleEn: "Monthly", titleAr: "شهري", durationDays: 30, price: 1500 });
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("public page link", () => {
  it("suggests, saves and protects the link", async () => {
    const b = (await call("GET", "/coach/brand", coach)).json();
    expect(b).toMatchObject({ slug: null, url: null, suggestedSlug: "mona-hassan" });
    const r = await call("PUT", "/coach/brand", coach, { slug: "Coach-Mona", instagram: "@mona.fit", whatsapp: "+201001234567" });
    expect(r.statusCode).toBe(200);
    expect(r.json()).toMatchObject({ slug: "coach-mona", instagram: "mona.fit", whatsapp: "+201001234567" });
    expect(r.json().url).toMatch(/\/c\/coach-mona$/);
    expect((await call("PUT", "/coach/brand", other, { slug: "coach-mona" })).statusCode).toBe(409);
    expect((await call("PUT", "/coach/brand", other, { slug: "admin" })).statusCode).toBe(409);
    expect((await call("PUT", "/coach/brand", other, { slug: "a b" })).statusCode).toBe(400);
    expect((await call("PUT", "/coach/brand", other, { slug: "other", whatsapp: "0100" })).statusCode).toBe(400);
    expect((await call("PUT", "/coach/brand", sara, { slug: "sara-coach" })).statusCode).toBe(404);
  });
});

describe("reviews", () => {
  it("only after two weeks of coaching", async () => {
    const r = (await call("GET", `/me/coaches/${saraLink}/review`, sara)).json();
    expect(r).toMatchObject({ canReview: false, review: null });
    expect(r.daysLeft).toBeGreaterThan(10);
    expect((await call("PUT", `/me/coaches/${saraLink}/review`, sara, { rating: 5 })).json().error.code).toBe("too_early");
    expect((await call("PUT", `/me/coaches/${saraLink}/review`, stranger, { rating: 1 })).statusCode).toBe(404);
  });

  it("clients rate, the coach answers, the rating follows", async () => {
    await backdate(saraLink, 20);
    await backdate(omarLink, 20);
    const r = await call("PUT", `/me/coaches/${saraLink}/review`, sara, { rating: 5, body: "Lost 8 kg, she follows up every day" });
    expect(r.statusCode).toBe(200);
    expect(r.json()).toMatchObject({ rating: 5, clientName: "Sara A.", coachReply: null });
    expect((await notes(coach)).map((n) => n.type)).toContain("coach.review_new");
    await call("PUT", `/me/coaches/${omarLink}/review`, omar, { rating: 3 });
    expect((await call("GET", `/coaches/${coach.id}`, stranger)).json()).toMatchObject({ ratingAvg: 4, ratingCount: 2 });
    // Changing it updates, not duplicates.
    await call("PUT", `/me/coaches/${omarLink}/review`, omar, { rating: 4, body: "Good" });
    const mine = (await call("GET", "/coach/reviews", coach)).json();
    expect(mine).toMatchObject({ ratingAvg: 4.5, ratingCount: 2 });
    const saraReview = mine.items.find((x: { clientName: string }) => x.clientName === "Sara A.");
    expect((await call("PUT", `/coach/reviews/${saraReview.id}/reply`, coach, { reply: "Proud of you!" })).statusCode).toBe(204);
    expect((await call("PUT", `/coach/reviews/${saraReview.id}/reply`, other, { reply: "x" })).statusCode).toBe(404);
    expect((await notes(sara)).map((n) => n.type)).toContain("coach.review_reply");
    const pub = (await call("GET", `/coaches/${coach.id}/reviews`, stranger)).json();
    expect(pub.reviews.find((x: { clientName: string }) => x.clientName === "Sara A.").coachReply).toBe("Proud of you!");
    // Deleting brings the rating back.
    expect((await call("DELETE", `/me/coaches/${omarLink}/review`, omar)).statusCode).toBe(204);
    expect((await call("GET", `/coaches/${coach.id}`, stranger)).json()).toMatchObject({ ratingAvg: 5, ratingCount: 1 });
  });

  it("asks for a review a month in, once", async () => {
    await backdate(omarLink, 30);
    expect((await runReviewPrompts(db, localDate())).prompted).toBe(1); // Omar deleted his; Sara already reviewed
    await runReviewPrompts(db, localDate());
    expect((await notes(omar)).filter((n) => n.type === "coach.review_prompt")).toHaveLength(1);
  });
});

describe("transformations", () => {
  let tid: string;
  const body = { clientId: "", title: "-12 kg in 3 months", story: "Three gym days and a simple meal plan.", weeks: 12, weightChangeKg: -12, beforeType: "image/jpeg", beforeBytes: 1000, afterType: "image/jpeg", afterBytes: 1000 };

  it("the coach uploads two photos and sends them for approval", async () => {
    expect((await call("POST", "/coach/transformations", other, { ...body, clientId: sara.id })).statusCode).toBe(404);
    const r = await call("POST", "/coach/transformations", coach, { ...body, clientId: sara.id });
    expect(r.statusCode).toBe(201);
    tid = r.json().id;
    expect((await call("POST", `/coach/transformations/${tid}/submit`, coach)).json().error.code).toBe("upload_missing");
    storage.objects.add(`coach-brand/${coach.id}/${tid}/before.jpg`);
    storage.objects.add(`coach-brand/${coach.id}/${tid}/after.jpg`);
    const s = await call("POST", `/coach/transformations/${tid}/submit`, coach);
    expect(s.json()).toMatchObject({ status: "pending_consent", clientName: "Sara A." });
    expect((await notes(sara)).map((n) => n.type)).toContain("coach.transformation_consent");
    // Not public yet.
    expect((await call("GET", `/coaches/${coach.id}/reviews`, stranger)).json().transformations).toHaveLength(0);
  });

  it("public only once the client approves; name only if they choose", async () => {
    const mine = (await call("GET", "/me/transformations", sara)).json().items;
    expect(mine[0]).toMatchObject({ id: tid, status: "pending_consent", coachName: "Mona Hassan" });
    expect(mine[0].beforeUrl).toContain("coach-brand/");
    expect((await call("POST", `/me/transformations/${tid}/consent`, omar, { approve: true })).statusCode).toBe(404);
    expect((await call("POST", `/me/transformations/${tid}/consent`, sara, { approve: true, showName: false })).statusCode).toBe(204);
    const pub = (await call("GET", `/coaches/${coach.id}/reviews`, stranger)).json().transformations;
    expect(pub[0]).toMatchObject({ title: "-12 kg in 3 months", weightChangeKg: -12, clientName: null });
    expect((await notes(coach)).map((n) => n.type)).toContain("coach.transformation_answer");
  });

  it("the public page shows the coach, packages, reviews and the transformation", async () => {
    const r = await app.inject({ method: "GET", url: "/c/COACH-MONA" });
    expect(r.statusCode).toBe(200);
    expect(r.headers["content-type"]).toContain("text/html");
    for (const text of ["الكوتش Mona Hassan", "Fat loss for busy women", "شهري", "-12 kg in 3 months", "Lost 8 kg", "Proud of you!", "wa.me/201001234567", "instagram.com/mona.fit"]) {
      expect(r.body).toContain(text);
    }
    expect(r.body).toContain("Sara A."); // reviewer, short name only
    expect(r.body).not.toContain("Sara Adel");
    expect((await app.inject({ method: "GET", url: "/c/nobody-here" })).statusCode).toBe(404);
    expect((await app.inject({ method: "GET", url: "/c/<script>" })).statusCode).toBe(404);
  });

  it("the client can take it back and the coach can remove it", async () => {
    expect((await call("POST", `/me/transformations/${tid}/withdraw`, sara)).statusCode).toBe(204);
    expect((await call("GET", `/coaches/${coach.id}/reviews`, stranger)).json().transformations).toHaveLength(0);
    expect((await call("POST", `/coach/transformations/${tid}/remove`, coach)).statusCode).toBe(204);
    expect(storage.objects.has(`coach-brand/${coach.id}/${tid}/before.jpg`)).toBe(false);
    expect((await call("GET", "/coach/transformations", coach)).json().items).toHaveLength(0);
  });
});
