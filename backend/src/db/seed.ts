import { randomBytes } from "node:crypto";
import { DEV_NS, uuidv5 } from "../lib/uuid.js";
import { joinCode } from "../lib/qr.js";
import { addDays, localDate } from "../services/memberships.js";
import { createDb } from "./database.js";
import { migrate } from "./migrate.js";

/**
 * Demo data for development and staging only: fictional Egyptian gyms, staff
 * and members. Refuses to run against production. Ids are derived from the
 * email, so with DEV_LOGIN=true you can sign in as any demo account by its
 * email (e.g. karim.samir@demo.gymmate.app, a published coach, or
 * ahmed.fathy@demo.gymmate.app, owner of Power Zone).
 */
const url = process.env.DATABASE_URL;
if (!url) throw new Error("DATABASE_URL is required");
if (process.env.NODE_ENV === "production") throw new Error("Refusing to seed production");

const people = [
  ["Ahmed Fathy", "male"], ["Mona Adel", "female"], ["Karim Samir", "male"], ["Nour El-Din Hassan", "male"],
  ["Yasmin Tarek", "female"], ["Omar Khaled", "male"], ["Salma Mostafa", "female"], ["Hossam Ibrahim", "male"],
  ["Rana Magdy", "female"], ["Mahmoud Saeed", "male"], ["Aya Sherif", "female"], ["Youssef Nabil", "male"],
] as const;

const gyms = [
  { name: "Power Zone", slug: "demo-power-zone", city: "Cairo", branches: [["Nasr City", "Abbas El Akkad St."], ["Heliopolis", "El Merghany St."]] },
  { name: "Alex Iron House", slug: "demo-alex-iron-house", city: "Alexandria", branches: [["Smouha", "Victor Emmanuel Sq."]] },
] as const;

await migrate(url);
const db = createDb(url, 2);
const ids: string[] = people.map(([name]) => uuidv5(`${name.toLowerCase().replace(/[^a-z]+/g, ".")}@demo.gymmate.app`, DEV_NS));
await db.transaction().execute(async (tx) => {
  const exists = await tx.selectFrom("gyms").select("id").where("slug", "=", "demo-power-zone").executeTakeFirst();
  if (exists) {
    console.log("demo data already present");
    return;
  }
  for (const [i, [name, sex]] of people.entries()) {
    const email = `${name.toLowerCase().replace(/[^a-z]+/g, ".")}@demo.gymmate.app`;
    const id = ids[i]!;
    await tx.insertInto("users").values({ id, email, phone: `+2010000000${String(i).padStart(2, "0")}`, cohorts: i % 3 === 0 ? ["beta"] : [] }).execute();
    await tx.insertInto("profiles").values({
      user_id: id, display_name: name, sex, height_cm: sex === "male" ? 172 + (i % 10) : 160 + (i % 8),
      weight_kg: sex === "male" ? 78 + i : 60 + i, goal: (["lose_fat", "build_muscle", "tone", "maintain"] as const)[i % 4],
      activity_level: "moderate", experience: (["beginner", "intermediate", "advanced"] as const)[i % 3], language: i % 4 === 0 ? "en" : "ar",
    }).execute();
    await tx.insertInto("user_roles").values({ user_id: id, role_code: "member" }).execute();
  }
  for (const [gi, g] of gyms.entries()) {
    const ownerId = ids[gi]!;
    const gym = await tx.insertInto("gyms").values({ name: g.name, slug: g.slug, city: g.city, owner_user_id: ownerId, verification_status: "verified", verified_at: new Date() }).returning("id").executeTakeFirstOrThrow();
    await tx.insertInto("user_roles").values({ user_id: ownerId, role_code: "gym_owner", gym_id: gym.id, granted_by: ownerId }).execute();
    for (const [bi, [name, address]] of g.branches.entries()) {
      const branch = await tx.insertInto("gym_branches").values({
        gym_id: gym.id, name, city: g.city, address,
        opening_hours: JSON.stringify({ sat: ["06:00-24:00"], sun: ["06:00-24:00"], mon: ["06:00-24:00"], tue: ["06:00-24:00"], wed: ["06:00-24:00"], thu: ["06:00-24:00"], fri: ["14:00-24:00"] }),
      }).returning("id").executeTakeFirstOrThrow();
      const desk = ids[2 + gi * 3 + bi]!;
      await tx.insertInto("user_roles").values({ user_id: desk, role_code: "receptionist", gym_id: gym.id, branch_id: branch.id, granted_by: ownerId }).execute();
    }
  }
  // Two published coaches so members can find and request one.
  const coaches = [
    { i: 2, headline: "Strength & powerlifting coach, Nasr City", bio: "Ten years coaching strength in Cairo. Powerlifting meets, first pull-ups, and beginners who want to train safely.", specialties: ["strength", "powerlifting", "beginners"], modes: ["online", "in_gym"], years: 10, city: "Cairo" },
    { i: 6, headline: "Fat loss and women's training", bio: "Certified nutrition and training coach. Realistic Egyptian meal plans, home or gym workouts, weekly check-ins.", specialties: ["fat_loss", "women", "nutrition"], modes: ["online"], years: 6, city: "Alexandria" },
  ];
  for (const c of coaches) {
    const uid = ids[c.i]!;
    await tx.insertInto("coach_profiles").values({
      user_id: uid, display_name: people[c.i]![0], headline: c.headline, bio: c.bio, specialties: c.specialties, languages: ["ar", "en"], modes: c.modes,
      years_experience: c.years, city: c.city, status: "published", verified_at: new Date(),
    }).execute();
    await tx.insertInto("user_roles").values({ user_id: uid, role_code: "online_coach" }).onConflict((oc) => oc.doNothing()).execute();
  }
  console.log(`seeded ${people.length} people, ${gyms.length} gyms and ${coaches.length} coaches`);
});

// Gym operations demo: plans, members (some linked to the demo accounts),
// memberships in every state, desk payments and a month of check-ins.
await db.transaction().execute(async (tx) => {
  const gymsRows = await tx.selectFrom("gyms").select(["id", "slug", "owner_user_id"]).where("slug", "in", gyms.map((x) => x.slug)).execute();
  const already = await tx.selectFrom("membership_plans").select("id").where("gym_id", "in", gymsRows.map((x) => x.id)).executeTakeFirst();
  if (!gymsRows.length || already) return;
  const rnd = mulberry32(42);
  const today = localDate();
  let members = 0;
  for (const gym of gymsRows) {
    const branches = await tx.selectFrom("gym_branches").select(["id"]).where("gym_id", "=", gym.id).execute();
    const plans = await tx.insertInto("membership_plans").values([
      { gym_id: gym.id, name_en: "Monthly", name_ar: "شهري", duration_days: 30, price: 650, max_freeze_days: 7 },
      { gym_id: gym.id, name_en: "3 months", name_ar: "٣ شهور", duration_days: 90, price: 1700, max_freeze_days: 15 },
      { gym_id: gym.id, name_en: "12 visits", name_ar: "١٢ زيارة", duration_days: 45, price: 450, visit_limit: 12 },
    ]).returning(["id", "duration_days", "price", "visit_limit", "max_freeze_days"]).execute();
    const names = ["Hany Ramzy", "Sara Nabil", "Tamer Hosny", "Dina Fouad", "Khaled Adel", "Nada Samy", "Mostafa Kamal", "Heba Lotfy", "Amr Zaki", "Laila Gamal",
      "Sherif Mounir", "Reem Atef", "Walid Saad", "Mai Hassan", "Islam Fathi", "Yara Emad", "Bassem Youssef", "Noha Ali", "Ramy Said", "Farida Omar"];
    // Two demo accounts are members here too, so they can try the member side.
    const linked = gym.slug === "demo-power-zone" ? [ids[3]!, ids[4]!] : [ids[5]!];
    for (const [i, name] of names.entries()) {
      const userId = linked[i] ?? null;
      const m = await tx.insertInto("gym_members").values({
        gym_id: gym.id, user_id: userId, full_name: userId ? people[ids.indexOf(userId)]![0] : name, phone: `+2011${String(1000000 + members).padStart(8, "0")}`,
        home_branch_id: branches[i % branches.length]!.id, join_code: joinCode(randomBytes), created_by: gym.owner_user_id,
      }).returning("id").executeTakeFirstOrThrow();
      members++;
      const plan = plans[i % 5 === 4 ? 2 : i % 3 === 0 ? 1 : 0]!;
      // Spread start dates so some are mid-way, some ending soon, some expired.
      const startOffset = userId ? -5 : -Math.floor(rnd() * (plan.duration_days + 25));
      const startsOn = addDays(today, startOffset);
      const endsOn = addDays(startsOn, plan.duration_days - 1);
      const status = userId ? "active" : i === 7 ? "frozen" : i === 11 ? "cancelled" : endsOn < today ? "expired" : "active";
      const ms = await tx.insertInto("memberships").values({
        gym_id: gym.id, member_id: m.id, plan_id: plan.id, status, starts_on: startsOn, ends_on: endsOn, price: plan.price, amount_paid: plan.price,
        visit_limit: plan.visit_limit, max_freeze_days: plan.max_freeze_days, created_by: gym.owner_user_id,
        ...(status === "frozen" && { frozen_on: addDays(today, -2), freeze_until: addDays(today, 5) }),
      }).returning("id").executeTakeFirstOrThrow();
      await tx.insertInto("gym_payments").values({
        gym_id: gym.id, branch_id: branches[0]!.id, membership_id: ms.id, member_id: m.id, amount: plan.price, method: i % 4 === 0 ? "card" : "cash",
        received_by: gym.owner_user_id, created_at: new Date(`${startsOn}T10:00:00+02:00`),
      }).execute();
      // Visits: most members come 2–4 times a week in the evening peak; a few stopped coming.
      const perWeek = i % 6 === 5 ? 0 : 2 + (i % 3);
      for (let d = Math.min(-startOffset, 30); d > 0; d--) {
        if (rnd() > perWeek / 7) continue;
        const hour = rnd() < 0.6 ? 18 + Math.floor(rnd() * 4) : 7 + Math.floor(rnd() * 4);
        const at = new Date(`${addDays(today, -d)}T${String(hour).padStart(2, "0")}:${String(Math.floor(rnd() * 60)).padStart(2, "0")}:00+02:00`);
        await tx.insertInto("check_ins").values({
          gym_id: gym.id, branch_id: branches[i % branches.length]!.id, member_id: m.id, membership_id: ms.id, method: "member_qr", result: "ok", device: "{}", created_at: at,
        }).execute();
      }
    }
  }
  console.log(`seeded ${members} gym members with memberships, payments and check-ins`);
});

// Things to buy in the app: coaching packages and gym plans sold online.
await db.transaction().execute(async (tx) => {
  const coachIds = [ids[2]!, ids[6]!];
  const have = await tx.selectFrom("coach_packages").select("id").where("coach_user_id", "in", coachIds).executeTakeFirst();
  if (have) return;
  await tx.insertInto("coach_packages").values([
    { coach_user_id: ids[2]!, title_en: "Monthly strength coaching", title_ar: "متابعة قوة شهرية", description: "A program built for you, updated every week, chat and weekly check-ins.", mode: "online", duration_days: 30, price: 1200 },
    { coach_user_id: ids[2]!, title_en: "3-month powerlifting block", title_ar: "برنامج باورليفتنج ٣ شهور", description: "Peaking block for your first meet, video form reviews.", mode: "online", duration_days: 90, price: 3000 },
    { coach_user_id: ids[6]!, title_en: "Fat loss month", title_ar: "شهر تخسيس", description: "Egyptian meal plan, home or gym workouts, weekly check-in.", mode: "online", duration_days: 30, price: 900 },
  ]).execute();
  const gymIds = (await tx.selectFrom("gyms").select("id").where("slug", "in", gyms.map((x) => x.slug)).execute()).map((g) => g.id);
  if (gymIds.length) await tx.updateTable("membership_plans").set({ sell_online: true }).where("gym_id", "in", gymIds).where("name_en", "in", ["Monthly", "3 months"]).execute();
  console.log("seeded coaching packages and online gym plans");
});
// A demo supplement store (Hossam), and the shop switched on for this dev database.
await db.transaction().execute(async (tx) => {
  const owner = ids[7]!;
  if (await tx.selectFrom("sellers").select("id").where("owner_user_id", "=", owner).executeTakeFirst()) return;
  const seller = await tx.insertInto("sellers").values({
    owner_user_id: owner, name: "Hossam Nutrition", phone: "+201000000007", city: "Cairo", license_no: "CR-DEMO-001", shipping_fee: 50, status: "approved", reviewed_at: new Date(),
  }).returning("id").executeTakeFirstOrThrow();
  await tx.insertInto("user_roles").values({ user_id: owner, role_code: "supplement_seller" }).onConflict((oc) => oc.doNothing()).execute();
  await tx.insertInto("products").values([
    { seller_id: seller.id, title_en: "Whey protein 2 lb, chocolate", title_ar: "واي بروتين ٢ رطل شوكولاتة", category: "protein", brand: "Demo Labs", price: 2400, stock: 12, description: "24 g protein per scoop. Imported, with batch number on the box." },
    { seller_id: seller.id, title_en: "Creatine monohydrate 300 g", title_ar: "كرياتين مونوهيدرات ٣٠٠ جرام", category: "creatine", brand: "Demo Labs", price: 850, stock: 20, description: "5 g a day. Unflavoured." },
    { seller_id: seller.id, title_en: "Multivitamin, 60 tablets", title_ar: "مالتي فيتامين ٦٠ قرص", category: "vitamins", brand: "Demo Labs", price: 420, stock: 30 },
    { seller_id: seller.id, title_en: "Peanut butter 1 kg", title_ar: "زبدة فول سوداني ١ كيلو", category: "snacks", brand: "Local", price: 260, stock: 40 },
    { seller_id: seller.id, title_en: "Lifting belt, leather", title_ar: "حزام رفع أثقال جلد", category: "gear", brand: "Local", price: 950, stock: 6 },
    { seller_id: seller.id, title_en: "Shaker bottle 700 ml", title_ar: "شيكر ٧٠٠ مل", category: "gear", brand: "Local", price: 150, stock: 0 },
  ]).execute();
  await tx.updateTable("feature_flags").set({ enabled: true }).where("key", "=", "marketplace.supplements").execute();
  console.log("seeded a demo shop");
});
await db.transaction().execute(async (tx) => {
  if (await tx.selectFrom("posts").select("id").where("author_user_id", "in", ids).limit(1).executeTakeFirst()) return;
  const pz = await tx.selectFrom("gyms").select("id").where("slug", "=", "demo-power-zone").executeTakeFirstOrThrow();
  const ago = (h: number) => new Date(Date.now() - h * 3600_000);
  const posts = await tx.insertInto("posts").values([
    { author_user_id: ids[2]!, body: "Tip of the week: add 2.5 kg only when you hit the top of your rep range on every set. Slow progress is still progress.", created_at: ago(30) },
    { author_user_id: ids[4]!, kind: "record", body: "Finally! 💪", attachment: JSON.stringify({ title: "Deadlift", exercise: "Deadlift", weightKg: 90, reps: 3 }), created_at: ago(20) },
    { author_user_id: ids[9]!, kind: "workout", body: "Push day done", attachment: JSON.stringify({ title: "Push day", durationMin: 62, exercises: 5, sets: 18, volumeKg: 7420 }), created_at: ago(8) },
    { author_user_id: ids[4]!, gym_id: pz.id, body: "Anyone training legs at Nasr City tomorrow at 7 pm?", created_at: ago(3) },
    { author_user_id: ids[6]!, body: "Ful and eggs are a great high-protein Egyptian breakfast. Go easy on the oil.", created_at: ago(1) },
  ]).returning("id").execute();
  await tx.insertInto("post_likes").values([
    { post_id: posts[1]!.id, user_id: ids[2]! }, { post_id: posts[1]!.id, user_id: ids[5]! }, { post_id: posts[0]!.id, user_id: ids[4]! }, { post_id: posts[2]!.id, user_id: ids[4]! },
  ]).execute();
  await tx.insertInto("post_comments").values([
    { post_id: posts[1]!.id, author_user_id: ids[2]!, body: "Clean form too. Next stop 100 kg!" },
    { post_id: posts[3]!.id, author_user_id: ids[3]!, body: "The squat racks are free after 8." },
  ]).execute();
  for (const [i, likes, comments] of [[0, 1, 0], [1, 2, 1], [2, 1, 0], [3, 0, 1]] as const)
    await tx.updateTable("posts").set({ like_count: likes, comment_count: comments }).where("id", "=", posts[i]!.id).execute();
  await tx.insertInto("follows").values([{ follower_id: ids[4]!, followee_id: ids[2]! }, { follower_id: ids[9]!, followee_id: ids[4]! }]).execute();
  await tx.updateTable("feature_flags").set({ enabled: true }).where("key", "=", "community").execute();
  // Rana Magdy is the demo platform admin (web admin console).
  await tx.insertInto("user_roles").values({ user_id: ids[8]!, role_code: "super_admin" }).onConflict((oc) => oc.doNothing()).execute();
  console.log("seeded the community feed");
});
await db.destroy();

/** Small deterministic PRNG so demo data looks the same on every machine. */
function mulberry32(seed: number) {
  let a = seed;
  return () => {
    a = (a + 0x6d2b79f5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}
