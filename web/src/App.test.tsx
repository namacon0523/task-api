// 画面のテスト：本物の API の代わりに、テストの中で fetch の答えを決めておく
import { render, screen, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { describe, expect, it, vi } from "vitest";
import { App } from "./App";
import type { Task } from "./api";

const task = (id: number, title: string, done = false): Task => ({
  id,
  title,
  done,
  created_at: "2026-01-01T00:00:00Z",
  updated_at: "2026-01-01T00:00:00Z",
});

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });

// 呼ばれた順に、決めておいた答えを返す fetch
function mockFetch(...responses: Response[]) {
  const fn = vi.fn();
  for (const r of responses) fn.mockResolvedValueOnce(r);
  vi.stubGlobal("fetch", fn);
  return fn;
}

describe("タスク管理の画面", () => {
  it("最初に一覧を読み込んで表示する", async () => {
    const fetch = mockFetch(json([task(1, "牛乳を買う"), task(2, "本を返す", true)]));
    render(<App />);

    expect(await screen.findByText("牛乳を買う")).toBeInTheDocument();
    expect(screen.getByText("本を返す")).toBeInTheDocument();
    expect(screen.getByText("残り 1 件 ／ 全部で 2 件")).toBeInTheDocument();
    expect(fetch).toHaveBeenCalledWith("/api/tasks", expect.anything());
  });

  it("タスクがないときは、そのことを表示する", async () => {
    mockFetch(json([]));
    render(<App />);
    expect(await screen.findByText("タスクはありません")).toBeInTheDocument();
  });

  it("タスクを追加できる", async () => {
    const fetch = mockFetch(json([]), json(task(5, "掃除をする"), 201));
    const user = userEvent.setup();
    render(<App />);
    await screen.findByText("タスクはありません");

    await user.type(screen.getByLabelText("新しいタスク"), "  掃除をする  ");
    await user.click(screen.getByRole("button", { name: "追加" }));

    expect(await screen.findByText("掃除をする")).toBeInTheDocument();
    expect(screen.getByLabelText("新しいタスク")).toHaveValue("");
    expect(fetch).toHaveBeenLastCalledWith(
      "/api/tasks",
      expect.objectContaining({ method: "POST", body: JSON.stringify({ title: "掃除をする" }) }),
    );
  });

  it("空白だけのときは、追加ボタンを押せない", async () => {
    mockFetch(json([]));
    const user = userEvent.setup();
    render(<App />);
    await screen.findByText("タスクはありません");

    await user.type(screen.getByLabelText("新しいタスク"), "   ");
    expect(screen.getByRole("button", { name: "追加" })).toBeDisabled();
  });

  it("チェックで、完了と未完了を切り替えられる", async () => {
    const fetch = mockFetch(json([task(1, "牛乳を買う")]), json(task(1, "牛乳を買う", true)));
    const user = userEvent.setup();
    render(<App />);

    const box = await screen.findByRole("checkbox", { name: "牛乳を買う" });
    expect(box).not.toBeChecked();
    await user.click(box);

    expect(await screen.findByText("残り 0 件 ／ 全部で 1 件")).toBeInTheDocument();
    expect(screen.getByRole("checkbox", { name: "牛乳を買う" })).toBeChecked();
    expect(fetch).toHaveBeenLastCalledWith(
      "/api/tasks/1",
      expect.objectContaining({ method: "PATCH", body: JSON.stringify({ done: true }) }),
    );
  });

  it("タスクを削除できる", async () => {
    const fetch = mockFetch(
      json([task(1, "牛乳を買う"), task(2, "本を返す")]),
      new Response(null, { status: 204 }),
    );
    const user = userEvent.setup();
    render(<App />);

    await user.click(await screen.findByRole("button", { name: "「牛乳を買う」を削除" }));

    expect(await screen.findByText("残り 1 件 ／ 全部で 1 件")).toBeInTheDocument();
    const list = screen.getByRole("list");
    expect(within(list).queryByText("牛乳を買う")).not.toBeInTheDocument();
    expect(fetch).toHaveBeenLastCalledWith(
      "/api/tasks/1",
      expect.objectContaining({ method: "DELETE" }),
    );
  });

  it("API がエラーを返したら、その文を表示する", async () => {
    mockFetch(json([]), json({ error: "title は1〜200文字で指定してください" }, 400));
    const user = userEvent.setup();
    render(<App />);
    await screen.findByText("タスクはありません");

    await user.type(screen.getByLabelText("新しいタスク"), "x");
    await user.click(screen.getByRole("button", { name: "追加" }));

    expect(await screen.findByRole("alert")).toHaveTextContent(
      "title は1〜200文字で指定してください",
    );
  });

  it("サーバーにつながらないときは、そのことを表示する", async () => {
    vi.stubGlobal("fetch", vi.fn().mockRejectedValue(new TypeError("Failed to fetch")));
    render(<App />);
    expect(await screen.findByRole("alert")).toHaveTextContent("サーバーにつながりません");
  });

  it("タイトルは画面のまま表示し、HTML として動かさない", async () => {
    mockFetch(json([task(1, "<img src=x onerror=alert(1)>")]));
    const { container } = render(<App />);
    expect(await screen.findByText("<img src=x onerror=alert(1)>")).toBeInTheDocument();
    expect(container.querySelector("img")).toBeNull();
  });
});
