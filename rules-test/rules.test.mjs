import { readFileSync } from "node:fs";
import { initializeTestEnvironment, assertSucceeds, assertFails } from "@firebase/rules-unit-testing";
import { query, where, or, getDocs, doc, getDoc, setDoc, updateDoc, addDoc, collection, deleteDoc, Timestamp } from "firebase/firestore";
import { afterAll, beforeAll, beforeEach, describe, it } from "vitest";

let env;
beforeAll(async () => {
  env = await initializeTestEnvironment({
    projectId: "gymmate-rules-test",
    firestore: { rules: readFileSync("../firestore.rules", "utf8"), host: "127.0.0.1", port: 8080 },
  });
});
afterAll(() => env.cleanup());
beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (ctx) => {
    const db = ctx.firestore();
    await setDoc(doc(db, "gyms/g1"), { name: "Gym", ownerUid: "owner", staffUids: ["desk"], staffNames: { desk: "Desk" } });
    await setDoc(doc(db, "gyms/g1/private/staffInvite"), { token: "secret" });
    await setDoc(doc(db, "gyms/g1/payments/pay0"), { amount: 100 });
    await setDoc(doc(db, "gyms/g1/members/m1"), { name: "Ali", uid: "trainee", qrToken: "t", endDate: Timestamp.now() });
    await setDoc(doc(db, "gyms/g1/members/m2"), { name: "Omar", uid: null, qrToken: "t" });
    await setDoc(doc(db, "users/trainee"), { name: "Ali", role: "trainee", activeCoaches: ["coach"], coachHistory: ["coach"] });
    await setDoc(doc(db, "users/trainee/sessions/s1"), { sets: [], date: Timestamp.now() });
    await setDoc(doc(db, "coaches/coach"), { displayName: "Coach", published: true, ratingAvg: 4.5, ratingCount: 2 });
    await setDoc(doc(db, "coaches/hidden"), { displayName: "Hidden", published: false });
    await setDoc(doc(db, "subscriptions/sub1"), { coachId: "coach", clientUid: "trainee", status: "active" });
    await setDoc(doc(db, "chats/coach_trainee"), { participants: ["coach", "trainee"] });
  });
});

const as = (uid) => env.authenticatedContext(uid).firestore();
const anon = () => env.unauthenticatedContext().firestore();

describe("users", () => {
  it("owner reads/updates own profile", async () => {
    await assertSucceeds(getDoc(doc(as("trainee"), "users/trainee")));
    await assertSucceeds(updateDoc(doc(as("trainee"), "users/trainee"), { weightKg: 80 }));
  });
  it("cannot read others or escalate role", async () => {
    await assertFails(getDoc(doc(as("x"), "users/trainee")));
    await assertFails(updateDoc(doc(as("trainee"), "users/trainee"), { role: "gymOwner" }));
    await assertFails(setDoc(doc(as("new"), "users/new"), { name: "n", role: "coach" }));
    await assertSucceeds(setDoc(doc(as("new"), "users/new"), { fcmFids: ["f"] }));
  });
  it("meal plans and memberships are server-written only", async () => {
    await assertFails(addDoc(collection(as("trainee"), "users/trainee/mealPlans"), { a: 1 }));
    await assertFails(setDoc(doc(as("trainee"), "users/trainee/memberships/g1"), { gymId: "g1" }));
  });
  it("sessions: create own, no edits", async () => {
    const ref = await assertSucceeds(addDoc(collection(as("trainee"), "users/trainee/sessions"), { sets: [], date: Timestamp.now() }));
    await assertFails(updateDoc(ref, { sets: [1] }));
    await assertFails(addDoc(collection(as("x"), "users/trainee/sessions"), { sets: [], date: Timestamp.now() }));
  });
});

describe("gyms", () => {
  it("anyone signed in can register a gym for themselves only", async () => {
    await assertSucceeds(setDoc(doc(as("u2"), "gyms/g2"), { name: "Mine", ownerUid: "u2" }));
    await assertFails(setDoc(doc(as("u2"), "gyms/g3"), { name: "Theirs", ownerUid: "owner" }));
    await assertFails(setDoc(doc(anon(), "gyms/g4"), { name: "x", ownerUid: "x" }));
  });
  it("owner cannot transfer ownership; others cannot read", async () => {
    await assertFails(updateDoc(doc(as("owner"), "gyms/g1"), { ownerUid: "x" }));
    await assertFails(getDoc(doc(as("x"), "gyms/g1")));
  });
  it("owner manages members, plans, payments, checkins", async () => {
    const db = as("owner");
    await assertSucceeds(getDoc(doc(db, "gyms/g1/members/m1")));
    await assertSucceeds(updateDoc(doc(db, "gyms/g1/members/m1"), { lastCheckIn: Timestamp.now() }));
    await assertSucceeds(setDoc(doc(db, "gyms/g1/plans/p1"), { name: "Month", durationDays: 30, price: 500 }));
    const pay = await assertSucceeds(addDoc(collection(db, "gyms/g1/payments"), { amount: 500 }));
    await assertFails(updateDoc(pay, { amount: 1 }));
    await assertFails(deleteDoc(pay));
    await assertSucceeds(addDoc(collection(db, "gyms/g1/checkins"), { memberId: "m1" }));
  });
  it("owner cannot re-link a membership to another account", async () => {
    await assertFails(updateDoc(doc(as("owner"), "gyms/g1/members/m1"), { uid: "someone" }));
    await assertFails(updateDoc(doc(as("owner"), "gyms/g1/members/m2"), { uid: "someone" }));
  });
  it("staff work the desk but cannot see revenue, edit plans or delete", async () => {
    const db = as("desk");
    await assertSucceeds(getDoc(doc(db, "gyms/g1")));
    await assertSucceeds(getDoc(doc(db, "gyms/g1/members/m1")));
    await assertSucceeds(setDoc(doc(db, "gyms/g1/members/m3"), { name: "New", qrToken: "x" }));
    await assertSucceeds(updateDoc(doc(db, "gyms/g1/members/m1"), { lastCheckIn: Timestamp.now() }));
    await assertFails(updateDoc(doc(db, "gyms/g1/members/m1"), { uid: "someone" }));
    await assertFails(deleteDoc(doc(db, "gyms/g1/members/m1")));
    await assertSucceeds(addDoc(collection(db, "gyms/g1/payments"), { amount: 500 }));
    await assertFails(getDoc(doc(db, "gyms/g1/payments/pay0")));
    await assertSucceeds(addDoc(collection(db, "gyms/g1/checkins"), { memberId: "m1" }));
    await assertFails(setDoc(doc(db, "gyms/g1/plans/p1"), { name: "Free", durationDays: 999, price: 0 }));
    await assertFails(getDoc(doc(db, "gyms/g1/private/staffInvite")));
    await assertFails(updateDoc(doc(db, "gyms/g1"), { name: "Mine now" }));
  });
  it("my-gyms query (owner OR staff) is allowed", async () => {
    for (const uid of ["owner", "desk", "nobody"]) {
      const q = query(collection(as(uid), "gyms"), or(where("ownerUid", "==", uid), where("staffUids", "array-contains", uid)));
      await assertSucceeds(getDocs(q));
    }
  });
  it("staff join only via the backend; owner can remove but not add staff", async () => {
    await assertFails(updateDoc(doc(as("x"), "gyms/g1"), { staffUids: ["desk", "x"] }));
    await assertFails(updateDoc(doc(as("owner"), "gyms/g1"), { staffUids: ["desk", "x"] }));
    await assertSucceeds(updateDoc(doc(as("owner"), "gyms/g1"), { staffUids: [], staffNames: {} }));
    await assertFails(setDoc(doc(as("u3"), "gyms/g5"), { name: "G", ownerUid: "u3", staffUids: ["x"] }));
    await assertSucceeds(getDoc(doc(as("owner"), "gyms/g1/private/staffInvite")));
  });
  it("linked trainee reads only their own membership", async () => {
    await assertSucceeds(getDoc(doc(as("trainee"), "gyms/g1/members/m1")));
    await assertFails(getDoc(doc(as("trainee"), "gyms/g1/members/m2")));
    await assertFails(updateDoc(doc(as("trainee"), "gyms/g1/members/m1"), { endDate: Timestamp.now() }));
    await assertFails(getDoc(doc(as("trainee"), "gyms/g1/plans/p1")));
    await assertFails(addDoc(collection(as("trainee"), "gyms/g1/checkins"), { memberId: "m1" }));
  });
});

describe("coach app", () => {
  it("published coaches are public; unpublished only to themselves", async () => {
    await assertSucceeds(getDoc(doc(as("x"), "coaches/coach")));
    await assertFails(getDoc(doc(as("x"), "coaches/hidden")));
    await assertSucceeds(getDoc(doc(as("hidden"), "coaches/hidden")));
  });
  it("coach edits own profile but not rating or counts", async () => {
    await assertSucceeds(updateDoc(doc(as("coach"), "coaches/coach"), { bio: "hi" }));
    await assertFails(updateDoc(doc(as("coach"), "coaches/coach"), { ratingAvg: 5 }));
    await assertFails(updateDoc(doc(as("x"), "coaches/coach"), { bio: "hacked" }));
    await assertFails(setDoc(doc(as("newcoach"), "coaches/newcoach"), { displayName: "n", ratingAvg: 5 }));
    await assertSucceeds(setDoc(doc(as("newcoach"), "coaches/newcoach"), { displayName: "n", published: false }));
  });
  it("packages: coach only, valid price and type", async () => {
    await assertSucceeds(setDoc(doc(as("coach"), "coaches/coach/packages/p1"), { name: "M", type: "monthly", price: 500 }));
    await assertFails(setDoc(doc(as("coach"), "coaches/coach/packages/p2"), { name: "M", type: "monthly", price: 1 }));
    await assertFails(setDoc(doc(as("x"), "coaches/coach/packages/p3"), { name: "M", type: "monthly", price: 500 }));
  });
  it("only paying clients can review, once, with a valid rating", async () => {
    await assertSucceeds(setDoc(doc(as("trainee"), "coaches/coach/reviews/trainee"), { rating: 5, text: "great", clientName: "Ali" }));
    await assertFails(setDoc(doc(as("trainee"), "coaches/coach/reviews/trainee"), { rating: 9, text: "", clientName: "Ali" }));
    await assertFails(setDoc(doc(as("x"), "coaches/coach/reviews/x"), { rating: 5, text: "", clientName: "X" }));
    await assertFails(setDoc(doc(as("trainee"), "coaches/coach/reviews/other"), { rating: 5, text: "", clientName: "X" }));
  });
  it("clients cannot grant coaches access or fake history", async () => {
    await assertFails(updateDoc(doc(as("trainee"), "users/trainee"), { activeCoaches: ["coach", "evil"] }));
    await assertFails(updateDoc(doc(as("trainee"), "users/trainee"), { coachHistory: ["coach", "other"] }));
    await assertFails(setDoc(doc(as("n2"), "users/n2"), { name: "n", coachHistory: ["coach"] }));
  });
  it("active coach reads client sessions; others cannot", async () => {
    await assertSucceeds(getDoc(doc(as("coach"), "users/trainee/sessions/s1")));
    await assertFails(getDoc(doc(as("hidden"), "users/trainee/sessions/s1")));
  });
  it("subscriptions are readable by the two parties and written by the backend only", async () => {
    await assertSucceeds(getDoc(doc(as("trainee"), "subscriptions/sub1")));
    await assertSucceeds(getDoc(doc(as("coach"), "subscriptions/sub1")));
    await assertFails(getDoc(doc(as("x"), "subscriptions/sub1")));
    await assertFails(updateDoc(doc(as("trainee"), "subscriptions/sub1"), { status: "active" }));
    await assertFails(setDoc(doc(as("trainee"), "subscriptions/fake"), { coachId: "coach", clientUid: "trainee", status: "active" }));
  });
  it("chat: participants only, sender must be self", async () => {
    const msgs = (uid) => collection(as(uid), "chats/coach_trainee/messages");
    await assertSucceeds(addDoc(msgs("trainee"), { senderUid: "trainee", text: "hi", createdAt: Timestamp.now() }));
    await assertSucceeds(addDoc(msgs("coach"), { senderUid: "coach", text: "hello", createdAt: Timestamp.now() }));
    await assertFails(addDoc(msgs("trainee"), { senderUid: "coach", text: "spoof", createdAt: Timestamp.now() }));
    await assertFails(addDoc(msgs("x"), { senderUid: "x", text: "hi", createdAt: Timestamp.now() }));
    await assertFails(getDoc(doc(as("x"), "chats/coach_trainee")));
    await assertSucceeds(updateDoc(doc(as("trainee"), "chats/coach_trainee"), { lastMessage: "hi", lastSenderUid: "trainee" }));
    await assertFails(updateDoc(doc(as("trainee"), "chats/coach_trainee"), { participants: ["trainee", "x"] }));
    await assertFails(setDoc(doc(as("x"), "chats/x_y"), { participants: ["x", "y"] }));
  });
});
