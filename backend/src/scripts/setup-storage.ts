import { SupabaseStorage } from "../lib/storage.js";

/** Creates the private storage buckets with size/type limits. Run once per environment. */
const { SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY } = process.env;
if (!SUPABASE_URL || !SUPABASE_SERVICE_ROLE_KEY) throw new Error("SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are required");
await new SupabaseStorage(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY).ensureBuckets();
console.log("storage buckets ready");
