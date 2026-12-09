import { configDefaults, defineConfig } from "vitest/config";

// Unit tests only. Integration tests (*.int.test.ts) need a database and the GraphQL
// server: they run through scripts/integration-test.sh with vitest.integration.config.mts.
export default defineConfig({
  test: {
    exclude: [...configDefaults.exclude, "**/*.int.test.ts"],
  },
});
