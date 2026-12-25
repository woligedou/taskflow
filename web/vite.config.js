import { defineConfig } from "vite";
import vue from "@vitejs/plugin-vue";

export default defineConfig({
  plugins: [vue()],
  server: {
    host: "127.0.0.1",
    port: 5173,
    strictPort: true,
    proxy: {
      "/api": {
        target: process.env.TASKFLOW_BACKEND_URL || "http://127.0.0.1:8082",
        changeOrigin: true,
      },
      "/ws": {
        target: (process.env.TASKFLOW_BACKEND_URL || "http://127.0.0.1:8082").replace(/^http/u, "ws"),
        ws: true,
      },
    },
  },
  build: {
    outDir: "dist",
    emptyOutDir: true,
  },
});
