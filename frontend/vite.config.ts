import { defineConfig, loadEnv } from "vite";
import react from "@vitejs/plugin-react";

export default defineConfig(({ mode }) => {
  const env = loadEnv(mode, process.cwd(), "");
  return {
    plugins: [react()],
    build: {
      sourcemap: false,
      // Content-hashed file names under /assets/ let CI cache them as immutable for a year.
      assetsDir: "assets",
    },
    server: {
      // Local dev: proxy /graphql to a deployed environment (same-origin, just like CloudFront).
      proxy: env.DEV_API_TARGET
        ? { "/graphql": { target: env.DEV_API_TARGET, changeOrigin: true, secure: true } }
        : undefined,
    },
  };
});
