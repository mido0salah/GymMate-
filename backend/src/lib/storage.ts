import { ApiError } from "./errors.js";

/**
 * Headers for server calls to Supabase. New `sb_secret_...` keys go only on the
 * `apikey` header (they aren't JWTs); legacy `service_role` JWTs go on both.
 */
export function supabaseKeyHeaders(key: string): Record<string, string> {
  return key.startsWith("sb_") ? { apikey: key } : { apikey: key, authorization: `Bearer ${key}` };
}

/** Object storage behind an interface so it can be swapped or faked in tests. */
export interface ObjectStorage {
  /** A URL the client PUTs the file to directly (no file bytes pass through the API). */
  createUploadUrl(bucket: string, path: string): Promise<string>;
  /** Short-lived download URL, or null if the object doesn't exist. */
  createDownloadUrl(bucket: string, path: string, expiresIn: number, transform?: { width: number; height: number }): Promise<string | null>;
  remove(bucket: string, paths: string[]): Promise<void>;
}

export const BUCKETS = {
  progressPhotos: { id: "progress-photos", maxBytes: 10 * 1024 * 1024, mime: ["image/jpeg", "image/png", "image/webp", "image/heic"] },
  certifications: { id: "coach-certifications", maxBytes: 10 * 1024 * 1024, mime: ["application/pdf", "image/jpeg", "image/png"] },
  memberPhotos: { id: "member-photos", maxBytes: 5 * 1024 * 1024, mime: ["image/jpeg", "image/png", "image/webp"] },
  coachBrand: { id: "coach-brand", maxBytes: 10 * 1024 * 1024, mime: ["image/jpeg", "image/png", "image/webp"] },
  chatMedia: {
    id: "chat-media",
    maxBytes: 50 * 1024 * 1024,
    mime: ["audio/mp4", "audio/aac", "audio/mpeg", "audio/ogg", "audio/webm", "audio/wav", "image/jpeg", "image/png", "image/webp", "image/heic", "video/mp4", "video/quicktime", "video/webm"],
  },
} as const;

/** Supabase Storage (private buckets, signed URLs, image transformations for thumbnails). */
export class SupabaseStorage implements ObjectStorage {
  constructor(
    private readonly baseUrl: string,
    private readonly serviceKey: string,
  ) {}

  private async call(method: string, path: string, body?: unknown): Promise<Response> {
    return fetch(`${this.baseUrl.replace(/\/$/, "")}/storage/v1${path}`, {
      method,
      headers: { ...supabaseKeyHeaders(this.serviceKey), "content-type": "application/json" },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
  }

  private abs(rel: string): string {
    return `${this.baseUrl.replace(/\/$/, "")}/storage/v1${rel.startsWith("/") ? rel : `/${rel}`}`;
  }

  async createUploadUrl(bucket: string, path: string): Promise<string> {
    const r = await this.call("POST", `/object/upload/sign/${bucket}/${path}`);
    if (!r.ok) throw new ApiError(502, "storage_error", "Couldn't prepare the upload. Try again.");
    const { url } = (await r.json()) as { url: string };
    return this.abs(url);
  }

  async createDownloadUrl(bucket: string, path: string, expiresIn: number, transform?: { width: number; height: number }) {
    const r = await this.call("POST", `/object/sign/${bucket}/${path}`, { expiresIn, ...(transform && { transform: { ...transform, resize: "cover" } }) });
    if (r.status === 400 || r.status === 404) return null;
    if (!r.ok) throw new ApiError(502, "storage_error", "Storage is unavailable. Try again.");
    const { signedURL } = (await r.json()) as { signedURL: string };
    return this.abs(signedURL);
  }

  async remove(bucket: string, paths: string[]): Promise<void> {
    if (!paths.length) return;
    const r = await this.call("DELETE", `/object/${bucket}`, { prefixes: paths });
    if (!r.ok) throw new ApiError(502, "storage_error", "Couldn't delete the file. Try again.");
  }

  /** Creates the private buckets with size and type limits (run once per environment). */
  async ensureBuckets(): Promise<void> {
    for (const b of Object.values(BUCKETS)) {
      const r = await this.call("POST", "/bucket", { id: b.id, name: b.id, public: false, file_size_limit: b.maxBytes, allowed_mime_types: b.mime });
      if (!r.ok && r.status !== 409 && !(await r.text()).includes("already exists")) throw new Error(`bucket ${b.id}: HTTP ${r.status}`);
    }
  }
}

/** In-memory storage for tests and local development without Supabase. */
export class MemoryStorage implements ObjectStorage {
  readonly objects = new Set<string>();
  async createUploadUrl(bucket: string, path: string) {
    return `memory://upload/${bucket}/${path}`;
  }
  async createDownloadUrl(bucket: string, path: string, expiresIn: number, transform?: { width: number; height: number }) {
    if (!this.objects.has(`${bucket}/${path}`)) return null;
    return `memory://${bucket}/${path}?expires=${expiresIn}${transform ? `&w=${transform.width}` : ""}`;
  }
  async remove(bucket: string, paths: string[]) {
    for (const p of paths) this.objects.delete(`${bucket}/${p}`);
  }
}
