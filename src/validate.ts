// ---------- 入力のチェック（データベースを使わないので、単体テストができる） ----------

// データベースの id（PostgreSQL の integer）に入る、一番大きい数
// これより大きい id をそのままデータベースに渡すと、エラー（500）になる
export const MAX_ID = 2147483647;

// id が「1〜MAX_ID の整数」なら数字を、そうでなければ null を返す
export function parseId(value: string): number | null {
  const id = Number(value);
  return Number.isInteger(id) && id > 0 && id <= MAX_ID ? id : null;
}

// title が「1〜200文字の文字列」か確かめる
// 見えない文字の NUL（\u0000）は、データベースに保存できない（エラー 500 になる）ので断る
export function isValidTitle(title: unknown): title is string {
  return (
    typeof title === "string" &&
    title.trim().length > 0 &&
    title.trim().length <= 200 &&
    !title.includes("\u0000")
  );
}
