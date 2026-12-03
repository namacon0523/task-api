import express, { type ErrorRequestHandler } from "express";
import { pool } from "./db.js";
import { tasksRouter } from "./tasks.js";
import { rateLimit } from "express-rate-limit";

export const app = express();

app.disable("x-powered-by"); // 使っているソフト（Express）を、外に知らせない

// 前に nginx や OpenShift のルーターがいるときは、本当のアクセス元を X-Forwarded-For から読む
// （読まないと、全員が「nginx から来た」ことになり、下の回数制限を全員で分け合ってしまう）
// TRUST_PROXY_HOPS は、間にいる中継の数（compose は 1、ROSA は 2）。決めていなければ読まない
app.set("trust proxy", Number(process.env.TRUST_PROXY_HOPS) || false);
app.use(express.json()); // 送られてきた JSON を、req.body で読めるようにする

// どの応答にも、ブラウザーを守るためのヘッダーを付ける
app.use((req, res, next) => {
  res.set("X-Content-Type-Options", "nosniff"); // 中身の種類を、ブラウザーに勝手に決めつけさせない
  res.set("Cross-Origin-Resource-Policy", "same-origin"); // ほかのサイトから読み込ませない
  next();
});

// 1つの IP アドレスから、1分間に100回までしかアクセスできないようにする
// （たくさんアクセスして、サーバーやデータベースを止める攻撃を防ぐ）
// CI のセキュリティテスト（ZAP）は短い時間にたくさんアクセスするので、
// そのときだけ環境変数 RATE_LIMIT_PER_MINUTE で回数を増やす（ふだんは設定しない）
app.use(
  rateLimit({
    windowMs: 60 * 1000, // 数える期間：1分
    limit: Number(process.env.RATE_LIMIT_PER_MINUTE) || 100, // その期間に許す回数
    standardHeaders: "draft-8", // 残りの回数などを、応答のヘッダーで知らせる
    legacyHeaders: false,
    message: { error: "アクセスが多すぎます。しばらく待ってから試してください" },
  }),
);

// サーバーとデータベースが動いているか確かめる
app.get("/health", async (req, res) => {
  try {
    await pool.query("SELECT 1");
    res.json({ status: "ok", db: "ok" });
  } catch {
    res.status(503).json({ status: "ng", db: "ng" });
  }
});

// /tasks で始まるアクセスは、tasksRouter に任せる
app.use("/tasks", tasksRouter);

// どこにも当てはまらないアクセス
app.use((req, res) => {
  res.status(404).json({ error: "見つかりません" });
});

// エラーをまとめて受け取る（Express 5 では、async の中のエラーもここに来る）
const errorHandler: ErrorRequestHandler = (err, req, res, next) => {
  if (err.type === "entity.parse.failed") {
    res.status(400).json({ error: "JSON の形が正しくありません" });
    return;
  }
  console.error(err);
  res.status(500).json({ error: "サーバーでエラーが起きました" });
};
app.use(errorHandler);
