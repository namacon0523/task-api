// API（task-api）を呼ぶ部品。URL は「/api/…」だけを書く
// （画面と同じ場所に送り、nginx が API に回す。だから CORS の設定がいらない）

export type Task = {
  id: number;
  title: string;
  done: boolean;
  created_at: string;
  updated_at: string;
};

const BASE = "/api";

async function request<T>(path: string, init?: RequestInit): Promise<T> {
  let res: Response;
  try {
    res = await fetch(BASE + path, {
      ...init,
      headers: { "Content-Type": "application/json", ...init?.headers },
    });
  } catch {
    throw new Error("サーバーにつながりません");
  }
  if (!res.ok) {
    // API が返したエラーの文（{"error": "…"}）があれば、それを出す
    let message = `エラーが起きました（${res.status}）`;
    try {
      const body = await res.json();
      if (typeof body?.error === "string") message = body.error;
    } catch {
      // JSON でなければ、上の文のまま
    }
    throw new Error(message);
  }
  if (res.status === 204) return undefined as T; // 削除のときは、中身がない
  return (await res.json()) as T;
}

export const listTasks = () => request<Task[]>("/tasks");

export const createTask = (title: string) =>
  request<Task>("/tasks", { method: "POST", body: JSON.stringify({ title }) });

export const updateTask = (id: number, done: boolean) =>
  request<Task>(`/tasks/${id}`, { method: "PATCH", body: JSON.stringify({ done }) });

export const deleteTask = (id: number) =>
  request<void>(`/tasks/${id}`, { method: "DELETE" });
