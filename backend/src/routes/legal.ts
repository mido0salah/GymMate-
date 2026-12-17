import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import type { FastifyPluginAsync } from "fastify";

// Public pages the stores and the app link to: privacy policy and terms.
// Served from backend/public so they live at the API's own address.
const dir = fileURLToPath(new URL("../../public/", import.meta.url));
const page = (name: string) => readFileSync(dir + name, "utf8");

export const legalRoutes: FastifyPluginAsync = async (app) => {
  const files = { index: page("index.html"), privacy: page("privacy.html"), terms: page("terms.html"), css: page("style.css") };
  const html = (body: string) => async (_req: unknown, reply: import("fastify").FastifyReply) =>
    reply.type("text/html; charset=utf-8").header("cache-control", "public, max-age=3600").send(body);
  for (const [path, body] of [["/", files.index], ["/privacy", files.privacy], ["/privacy.html", files.privacy], ["/terms", files.terms], ["/terms.html", files.terms]] as const) {
    app.get(path, { schema: { hide: true } }, html(body));
  }
  app.get("/style.css", { schema: { hide: true } }, async (_req, reply) =>
    reply.type("text/css; charset=utf-8").header("cache-control", "public, max-age=3600").send(files.css));
};
