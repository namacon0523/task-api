import { useEffect, useState, type FormEvent } from "react";
import { createTask, deleteTask, listTasks, updateTask, type Task } from "./api";

const MAX_TITLE = 200; // API と同じ上限

export function App() {
  const [tasks, setTasks] = useState<Task[]>([]);
  const [title, setTitle] = useState("");
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  // 最初に1回、一覧を読む
  useEffect(() => {
    listTasks()
      .then(setTasks)
      .catch((e: Error) => setError(e.message))
      .finally(() => setLoading(false));
  }, []);

  // 失敗したら、画面の上にエラーの文を出す
  async function run(action: () => Promise<void>) {
    setBusy(true);
    setError("");
    try {
      await action();
    } catch (e) {
      setError((e as Error).message);
    } finally {
      setBusy(false);
    }
  }

  function handleAdd(e: FormEvent) {
    e.preventDefault();
    const t = title.trim();
    if (!t) return;
    run(async () => {
      const created = await createTask(t);
      setTasks((prev) => [...prev, created]);
      setTitle("");
    });
  }

  function handleToggle(task: Task) {
    run(async () => {
      const updated = await updateTask(task.id, !task.done);
      setTasks((prev) => prev.map((x) => (x.id === updated.id ? updated : x)));
    });
  }

  function handleDelete(task: Task) {
    run(async () => {
      await deleteTask(task.id);
      setTasks((prev) => prev.filter((x) => x.id !== task.id));
    });
  }

  const remaining = tasks.filter((t) => !t.done).length;

  return (
    <main>
      <h1>タスク管理</h1>

      <form onSubmit={handleAdd}>
        <label htmlFor="new-title">新しいタスク</label>
        <div className="row">
          <input
            id="new-title"
            value={title}
            maxLength={MAX_TITLE}
            placeholder="例：牛乳を買う"
            onChange={(e) => setTitle(e.target.value)}
          />
          <button type="submit" disabled={busy || !title.trim()}>
            追加
          </button>
        </div>
      </form>

      {error && (
        <p role="alert" className="error">
          {error}
        </p>
      )}

      {loading ? (
        <p>読み込み中…</p>
      ) : tasks.length === 0 ? (
        <p className="empty">タスクはありません</p>
      ) : (
        <>
          <p className="count">
            残り {remaining} 件 ／ 全部で {tasks.length} 件
          </p>
          <ul>
            {tasks.map((task) => (
              <li key={task.id} className={task.done ? "done" : ""}>
                <label>
                  <input
                    type="checkbox"
                    checked={task.done}
                    disabled={busy}
                    onChange={() => handleToggle(task)}
                  />
                  <span>{task.title}</span>
                </label>
                <button
                  type="button"
                  className="delete"
                  disabled={busy}
                  aria-label={`「${task.title}」を削除`}
                  onClick={() => handleDelete(task)}
                >
                  削除
                </button>
              </li>
            ))}
          </ul>
        </>
      )}
    </main>
  );
}
