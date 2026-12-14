import { DEV_NS, uuidv5 } from "../lib/uuid.js";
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
await db.transaction().execute(async (tx) => {
  const exists = await tx.selectFrom("gyms").select("id").where("slug", "=", "demo-power-zone").executeTakeFirst();
  if (exists) {
    console.log("demo data already present");
    return;
  }
  const ids: string[] = [];
  for (const [i, [name, sex]] of people.entries()) {
    const email = `${name.toLowerCase().replace(/[^a-z]+/g, ".")}@demo.gymmate.app`;
    const id = uuidv5(email, DEV_NS);
    ids.push(id);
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
    const gym = await tx.insertInto("gyms").values({ name: g.name, slug: g.slug, city: g.city, owner_user_id: ownerId }).returning("id").executeTakeFirstOrThrow();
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
await db.destroy();
