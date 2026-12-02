// ---------- 入力のチェック（データベースを使わないので、単体テストができる） ----------

// id が「1以上の整数」なら数字を、そうでなければ null を返す
export function parseId(value: string): number | null {
  const id = Number(value);
  return Number.isInteger(id) && id > 0 ? id : null;
}

// title が「1〜200文字の文字列」か確かめる
export function isValidTitle(title: unknown): title is string {
  return (
    typeof title === "string" &&
    title.trim().length > 0 &&
    title.trim().length <= 200
  );
}
