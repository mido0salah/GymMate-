import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { MemoryStorage } from "../src/lib/storage.js";
import { newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let storage: MemoryStorage;
let owner: TestUser, desk: TestUser, u1: TestUser, outsider: TestUser;
let gymId: string, branchA: string, memberId: string;

const call = (method: "GET" | "POST" | "DELETE", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const g = (path: string) => `/api/v1/gyms/${gymId}${path}`;
/** Stands in for the client's PUT to the signed upload URL. */
const putTo = (uploadUrl: string) => storage.objects.add(uploadUrl.replace("memory://upload/", ""));

beforeAll(async () => {
  storage = new MemoryStorage();
  ({ app, db } = await setup({ jobs: false, storage }));
  [owner, desk, u1, outsider] = (await Promise.all(["owner", "desk", "u1", "outsider"].map(newUser))) as TestUser[] as [TestUser, TestUser, TestUser, TestUser];
  for (const u of [owner, desk, u1, outsider]) await call("GET", "/api/v1/me", u);
  gymId = (await call("POST", "/api/v1/gyms", owner, { name: "Photo Gym", city: "Cairo", firstBranch: { name: "Dokki" } })).json().id;
  branchA = (await call("GET", g("/branches"), owner)).json().items[0].id;
  await call("POST", g("/staff"), owner, { email: desk.email, role: "receptionist", branchId: branchA });
  const plan = (await call("POST", g("/plans"), owner, { nameEn: "Monthly", nameAr: "شهري", durationDays: 30, price: 500 })).json().id;
  const m = (await call("POST", g("/members"), desk, { fullName: "Mona", membership: { planId: plan, amountPaid: 500 } })).json();
  memberId = m.id;
  await call("POST", "/api/v1/me/gyms/join", u1, { code: m.joinCode });
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("member photo", () => {
  it("the desk uploads a photo; it shows on the member and on their check-in", async () => {
    expect((await call("GET", g(`/members/${memberId}`), desk)).json().photoUrl).toBeNull();
    expect((await call("POST", g(`/members/${memberId}/photo`), outsider, { contentType: "image/jpeg", bytes: 1000 })).statusCode).toBe(403);
    expect((await call("POST", g(`/members/${memberId}/photo`), desk, { contentType: "image/gif", bytes: 1000 })).statusCode).toBe(400);
    const start = await call("POST", g(`/members/${memberId}/photo`), desk, { contentType: "image/jpeg", bytes: 1000 });
    expect(start.statusCode, start.body).toBe(201);
    const { uploadUrl, path } = start.json();
    expect(path.startsWith(`${gymId}/${memberId}/`)).toBe(true);
    // Not uploaded yet, or a path for someone else.
    expect((await call("POST", g(`/members/${memberId}/photo/complete`), desk, { path })).statusCode).toBe(409);
    expect((await call("POST", g(`/members/${memberId}/photo/complete`), desk, { path: `${gymId}/other/x.jpg` })).statusCode).toBe(400);
    putTo(uploadUrl);
    const done = await call("POST", g(`/members/${memberId}/photo/complete`), desk, { path });
    expect(done.statusCode, done.body).toBe(200);
    expect(done.json().photoUrl).toContain(path);
    expect((await call("GET", g(`/members/${memberId}`), desk)).json().photoUrl).toContain(path);

    const qr = (await call("GET", `/api/v1/me/gyms/${memberId}/qr`, u1)).json().token;
    const scan = await call("POST", g("/check-ins"), desk, { branchId: branchA, code: qr });
    expect(scan.statusCode, scan.body).toBe(200);
    expect(scan.json()).toMatchObject({ result: "ok", memberId });
    expect(scan.json().photoUrl).toContain(path);
  });

  it("a new photo replaces the old file, and it can be removed", async () => {
    const old = (await db.selectFrom("gym_members").select("photo_path").where("id", "=", memberId).executeTakeFirstOrThrow()).photo_path!;
    const { uploadUrl, path } = (await call("POST", g(`/members/${memberId}/photo`), desk, { contentType: "image/png", bytes: 2000 })).json();
    putTo(uploadUrl);
    expect((await call("POST", g(`/members/${memberId}/photo/complete`), desk, { path })).statusCode).toBe(200);
    expect(storage.objects.has(`member-photos/${old}`)).toBe(false);
    expect((await call("DELETE", g(`/members/${memberId}/photo`), desk)).statusCode).toBe(204);
    expect(storage.objects.has(`member-photos/${path}`)).toBe(false);
    expect((await call("GET", g(`/members/${memberId}`), desk)).json().photoUrl).toBeNull();
  });
});
