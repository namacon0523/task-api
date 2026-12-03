// toBeInTheDocument() など、画面のテスト用の確かめ方を使えるようにする
import "@testing-library/jest-dom/vitest";
import { cleanup } from "@testing-library/react";
import { afterEach, vi } from "vitest";

afterEach(() => {
  cleanup(); // テストごとに画面を片付ける
  vi.unstubAllGlobals(); // テストで差し替えた fetch を元に戻す
});
