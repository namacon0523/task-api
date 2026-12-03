import { describe, expect, it } from "vitest";
import { isValidTitle, parseId } from "../../src/validate.js";

describe("parseId（id のチェック）", () => {
  it("1以上の整数なら、その数を返す", () => {
    expect(parseId("1")).toBe(1);
    expect(parseId("42")).toBe(42);
  });

  it("0 や マイナスなら null", () => {
    expect(parseId("0")).toBeNull();
    expect(parseId("-3")).toBeNull();
  });

  it("小数なら null", () => {
    expect(parseId("1.5")).toBeNull();
  });

  it("数字でなければ null", () => {
    expect(parseId("abc")).toBeNull();
    expect(parseId("")).toBeNull();
  });

  it("データベースに入る一番大きい数（2147483647）までなら、その数を返す", () => {
    expect(parseId("2147483647")).toBe(2147483647);
  });

  it("データベースに入らないほど大きければ null", () => {
    expect(parseId("2147483648")).toBeNull();
    expect(parseId("470288847678943623")).toBeNull();
  });
});

describe("isValidTitle（title のチェック）", () => {
  it("1〜200文字の文字列なら true", () => {
    expect(isValidTitle("牛乳を買う")).toBe(true);
    expect(isValidTitle("a".repeat(200))).toBe(true);
  });

  it("空、または空白だけなら false", () => {
    expect(isValidTitle("")).toBe(false);
    expect(isValidTitle("   ")).toBe(false);
  });

  it("201文字以上なら false", () => {
    expect(isValidTitle("a".repeat(201))).toBe(false);
  });

  it("前後の空白は数えない", () => {
    expect(isValidTitle(`  ${"a".repeat(200)}  `)).toBe(true);
  });

  it("見えない文字の NUL（\\u0000）が入っていたら false", () => {
    expect(isValidTitle("牛乳\u0000を買う")).toBe(false);
  });

  it("文字列でなければ false", () => {
    expect(isValidTitle(123)).toBe(false);
    expect(isValidTitle(null)).toBe(false);
    expect(isValidTitle(undefined)).toBe(false);
  });
});
