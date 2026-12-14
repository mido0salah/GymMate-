import { defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    // API tests share one Postgres database; run files one after another.
    fileParallelism: false,
    testTimeout: 20_000,
  },
});
