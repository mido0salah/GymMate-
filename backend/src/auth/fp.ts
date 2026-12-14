import type { FastifyInstance, FastifyPluginAsync } from "fastify";

/** Minimal fastify-plugin: skips encapsulation so decorators are shared. */
export default function fp<T>(fn: (app: FastifyInstance, opts: T) => Promise<void>): FastifyPluginAsync<T & object> {
  const plugin = fn as unknown as FastifyPluginAsync<T & object>;
  (plugin as unknown as Record<symbol, boolean>)[Symbol.for("skip-override")] = true;
  return plugin;
}
