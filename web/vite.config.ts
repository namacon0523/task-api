import { defineConfig } from "vitest/config";
import react from "@vitejs/plugin-react";

export default defineConfig({
  plugins: [react()],
  server: {
    port: 5173,
    // 手元で開発するとき（npm run dev）：/api/… を、手元の API（3100番）に回す
    // 本番では、同じことを nginx がする（nginx/default.conf.template）
    proxy: {
      "/api": {
        target: "http://localhost:3100",
        rewrite: (path) => path.replace(/^\/api/, ""),
      },
    },
  },
  test: {
    environment: "jsdom", // ブラウザーのまねをする部品の上で、画面を動かす
    setupFiles: ["./src/test-setup.ts"],
    include: ["src/**/*.test.{ts,tsx}"],
  },
});
