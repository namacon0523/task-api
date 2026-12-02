import { defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    projects: [
      {
        // 単体テスト：データベースを使わない。すぐ終わる
        test: {
          name: "unit",
          include: ["test/unit/**/*.test.ts"],
        },
      },
      {
        // 機能テスト：本物のデータベースを使って、API を通しで確かめる
        test: {
          name: "functional",
          include: ["test/functional/**/*.test.ts"],
          globalSetup: ["./test/functional/global-setup.ts"], // 最初に1回：テスト用DBの準備
          setupFiles: ["./test/functional/setup.ts"], // 各テストファイルの前：テスト用DBに切り替え
          fileParallelism: false, // 同じDBを使うので、テストファイルは1つずつ動かす
        },
      },
    ],
  },
});
