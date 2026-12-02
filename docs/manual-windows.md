# タスク管理API（task-api）構築手順書（Windows版）

> Mac の人は [manual-mac.md](manual-mac.md) を見てください。

TypeScript（Node.js）と PostgreSQL で作った小さなタスク管理 API を、**Docker のコンテナで動かし**、GitHub の **Code Scanning（CodeQL）で問題が 0 件のときだけ自動でデプロイする**ところまでを作る手順です。上から順に実行すれば、同じ環境を再現できます。

- 対象：チームのメンバー（Windows）
- 所要時間：約 2〜3 時間（CodeQL の検査待ちを含む）
- 最終確認日：2026-12-02（アプリ v1.2 / CI ツール v0.6）
- 範囲：PC の上で動かすところまで（A・B）。クラウド（AWS / ROSA）に載せる手順（C）は、作業が終わってから書き足します

> ⚠️ **この Windows 版は、Mac 版を元に Windows 用に書き換えたもので、Windows の実機ではまだ試していません。** TypeScript のコード・`Dockerfile`・`compose.yaml` は Mac 版とまったく同じで、Mac では動作を確認済みです。手順どおりに動かなかったところがあれば、手順書を直してください。

> ⚠️ このリポジトリは**公開**です。手順の中の `<GitHubユーザー名>` や `<自分で決めたパスワード>` のような `<...>` は、自分の値に置き換えてください。**本物のパスワードやトークンを、このリポジトリのファイルに書かないでください。**

---

## 目次
0. [完成形](#0-完成形)
1. [前提環境](#1-前提環境)
2. [A1：プロジェクトを作る](#2-a1プロジェクトを作る)
3. [A2：PostgreSQL をコンテナで動かす](#3-a2postgresql-をコンテナで動かす)
4. [A3：タスク管理 API を作る](#4-a3タスク管理-api-を作る)
5. [A4：自動テストを書く](#5-a4自動テストを書く)
6. [A5：アプリもコンテナで動かす](#6-a5アプリもコンテナで動かす)
7. [B1：公開リポジトリを作る](#7-b1公開リポジトリを作る)
8. [B2：Code Scanning と Dependabot を有効にする](#8-b2code-scanning-と-dependabot-を有効にする)
9. [B3：スキャンに通ったときだけデプロイする](#9-b3スキャンに通ったときだけデプロイする)
10. [B4：プルリクエストでテストとイメージスキャン](#10-b4プルリクエストでテストとイメージスキャン)
11. [日常の起動・停止](#11-日常の起動停止)
12. [動作確認チェックリスト](#12-動作確認チェックリスト)
13. [トラブルシューティング](#13-トラブルシューティング)

---

## 0. 完成形

### 全体の流れ
```
開発者: git push
   ↓
GitHub ─┬─ CodeQL（GitHub が自動で、コードの弱点を検査）
        └─ Webhook ──▶ smee.io（中継）──▶ CI ツール（PC の localhost:4000）
                                            │
   ┌────────────────────────────────────────┘
   ↓
① コードを取ってくる（＋ アプリ用の .env を置く）
② テスト用の DB を起動 → npm ci → ビルド → テスト（27件）→ イメージを作る → イメージスキャン（Trivy）
③ コードスキャンの関所：CodeQL の結果を待つ
     ├─ 問題 0 件 → ④ docker compose up -d --wait app（コンテナを入れ替える）→ /health を確認 → ✅
     └─ 問題あり → デプロイしない → ❌

※ B4 から：main へは PR で入れる。PR では ②（テスト・イメージスキャン）までを動かし、
   ✅ のときだけマージできる。マージ（= main への push）で、上の流れが動く
```

### 動いているもの
```
あなたの PC
└── Docker
    ├── app … タスク管理 API（Node.js 24 のコンテナ）  127.0.0.1:3100
    └── db  … PostgreSQL 17 のコンテナ               127.0.0.1:5432
             ├── taskdb       … ふだん用のデータ
             └── taskdb_test  … テスト用（テストのたびに中身を消す）
```

| 番号 | 使うもの |
|---|---|
| 3100 | タスク管理 API |
| 5432 | PostgreSQL |
| 4000 | CI ツール（Webhook を受ける） |

### API の一覧
| メソッドと URL | 内容 | 成功したとき |
|---|---|---|
| `GET /health` | サーバーと DB が動いているか | `200` `{"status":"ok","db":"ok"}` |
| `GET /tasks` | タスクの一覧 | `200` |
| `POST /tasks` | タスクを登録（`{"title":"..."}`） | `201` |
| `GET /tasks/:id` | 1件取得 | `200` |
| `PATCH /tasks/:id` | 更新（`title` と `done` のどちらか、または両方） | `200` |
| `DELETE /tasks/:id` | 削除 | `204` |

### 完成したときのファイル
```
task-api/
├── src/
│   ├── index.ts      … サーバーを起動する
│   ├── app.ts        … アプリ本体（共通の設定、/health、エラーの受け取り）
│   ├── tasks.ts      … /tasks の入口
│   ├── db.ts         … データベースへの接続
│   └── migrate.ts    … テーブルを作る
├── db/schema.sql     … テーブルの設計図
├── test/
│   ├── global-setup.ts … テスト用 DB の準備
│   ├── setup.ts        … テスト用 DB に切り替える
│   └── tasks.test.ts   … テスト本体
├── vitest.config.ts
├── Dockerfile        … アプリのイメージの作り方
├── .dockerignore
├── compose.yaml      … app と db をまとめて動かす
├── pipeline.yaml     … CI ツールへの指示書
├── .env.example      … 設定の見本（公開してよい）
├── .env              … 自分用の設定（パスワード入り・Git に上げない）
├── .gitignore
├── package.json / package-lock.json
└── tsconfig.json
```

---

## 1. 前提環境

| ソフト | 確認したバージョン | 確かめ方 |
|---|---|---|
| Node.js | 24 | `node -v` |
| Docker Desktop | Docker 29 / Compose v5 | `docker compose version` |
| Git | 2.56 | `git --version` |
| GitHub CLI（`gh`） | 2.103 | `gh --version` |
| VS Code（`code` コマンド） | — | `code -v` |
| PowerShell 7 | 7.4 以降 | `$PSVersionTable.PSVersion` |

入っていないものは、winget で入れます。
```powershell
winget install OpenJS.NodeJS.LTS
winget install Git.Git
winget install GitHub.cli
winget install Docker.DockerDesktop
winget install Microsoft.VisualStudioCode
winget install Microsoft.PowerShell
```
- ターミナルは、Windows Terminal で **PowerShell 7**（`pwsh`）を開いて使ってください。古い Windows PowerShell 5.1 だと、日本語を API に送ったときに文字化けすることがあります（[13-17](#13-17-api-に送った日本語が文字化けする)）
- Docker Desktop は、WSL 2 を使う設定（初期設定のまま）で動かします

ほかに、次のものが必要です。
- GitHub のアカウント（`gh auth login` でログイン済み）
- **自作の CI ツール（ci-cd-tool）v0.5**：9章（B3）で使います。チームの `ci-cd-tool` リポジトリ（非公開）の手順書 `docs/manual-windows.md` の 1〜7章のとおりに作っておいてください

> 💡 **Node.js は、開発（`npm run dev`・`npm test`・VS Code の補完）のために PC に入れます。** アプリを**動かす**ときは、コンテナの中の Node.js を使うので、サーバー（後で使う AWS など）には Docker だけあれば動きます。

---

## 2. A1：プロジェクトを作る

ゴール：`/health` にアクセスすると `{"status":"ok"}` が返る、いちばん小さな API を作ります。

### 2-1. フォルダを作って、部品を入れる
1行ずつ実行します。
```powershell
mkdir $HOME\task-api
cd $HOME\task-api
npm init -y
npm pkg set type=module
npm install express pg
npm install -D typescript tsx @types/node @types/express @types/pg
mkdir src
```

| 部品 | 用途 |
|---|---|
| `express` | Web API を作る |
| `pg` | PostgreSQL に接続する（A2 で使う） |
| `typescript` / `tsx` | TypeScript の型チェックと実行 |
| `@types/...` | エディタの補完と型チェック用の情報 |

### 2-2. `tsconfig.json`
```powershell
code $HOME\task-api\tsconfig.json
```
```json
{
  "compilerOptions": {
    "rootDir": "./src",
    "outDir": "./dist",
    "module": "nodenext",
    "target": "es2022",
    "types": ["node"],
    "strict": true,
    "skipLibCheck": true
  },
  "include": ["src"]
}
```

### 2-3. `src/index.ts`（A1 の形）
```powershell
code $HOME\task-api\src\index.ts
```
```ts
import express from "express";

const app = express();
const port = 3100;

// サーバーが動いているか確かめるための入り口
app.get("/health", (req, res) => {
  res.json({ status: "ok" });
});

app.listen(port, () => {
  console.log(`タスク管理API 起動: http://localhost:${port}`);
});
```

| 部分 | 意味 |
|---|---|
| `port = 3100` | ほかのツール（CI ツールの 4000 など）とぶつからない番号にする |
| `/health` | サーバーが元気かを確かめる入口。CI ツールのヘルスチェックや、コンテナのヘルスチェックでも使う |
| `res.json(...)` | **JSON**（プログラム同士がやり取りしやすいデータの形）で返す。API は基本的に JSON で返す |

### 2-4. 実行コマンドを登録する
```powershell
npm pkg set "scripts.dev=tsx watch src/index.ts"
npm pkg set "scripts.build=tsc"
npm pkg set "scripts.start=node dist/index.js"
```

| コマンド | 中身 |
|---|---|
| `npm run dev` | 開発用。**ファイルを保存するたびに、自動で起動し直す**（`watch`） |
| `npm run build` | TypeScript を JavaScript に変換する（`dist` フォルダにできる） |
| `npm start` | 変換したもので起動する |

### 2-5. 動かしてみる
```powershell
npm run dev
```
`タスク管理API 起動: http://localhost:3100` と表示されたら、ブラウザで http://localhost:3100/health を開きます。`{"status":"ok"}` と表示されれば成功です。確認したら `Ctrl + C` で止めます。

> ⚠️ `npm run dev` と `npm start` は、**同じ 3100 番**を使います。前に起動したものを止めずに次を起動すると、新しいコードが動きません（[13-1](#13-1-cannot-post-tasks-の-html-が返る新しいコードが動かない)）。

---

## 3. A2：PostgreSQL をコンテナで動かす

### 3-1. `.gitignore`
最後に GitHub に**公開**するので、先に「上げてはいけないもの」を決めておきます。
```powershell
code $HOME\task-api\.gitignore
```
```
node_modules/
dist/

# パスワードなどの設定（公開リポジトリなので、絶対に上げない）
.env

```

### 3-2. 設定の見本 `.env.example`
```powershell
code $HOME\task-api\.env.example
```
```
# このファイルを .env という名前でコピーして、値を書き換えて使う

# PostgreSQL のユーザー名・パスワード・データベース名
POSTGRES_USER=taskapp
POSTGRES_PASSWORD=<自分で決めたパスワード>
POSTGRES_DB=taskdb

# アプリがデータベースにつなぐための住所（上の3つと同じ値を入れる）
DATABASE_URL=postgres://taskapp:<自分で決めたパスワード>@localhost:5432/taskdb
```

### 3-3. 自分用の `.env`
```powershell
cd $HOME\task-api
Copy-Item .env.example .env
code .env
```
`<自分で決めたパスワード>` を、**2か所とも同じ**パスワードに書き換えて保存します。
- 英数字だけにする（`@` や `:` などの記号は、`DATABASE_URL` の中で特別な意味を持つため）
- PC の中だけで使う練習用なので、ふだん使っているパスワードとは別のものにする
- **`.env.example` の方には、本物のパスワードを書かない**（公開されるファイルです。[13-6](#13-6-envexample-に本物のパスワードを書いてしまった)）

### 3-4. `compose.yaml`（db だけの形）
```powershell
code $HOME\task-api\compose.yaml
```
```yaml
name: task-api

services:
  db:
    image: public.ecr.aws/docker/library/postgres:17-alpine
    environment:
      POSTGRES_USER: ${POSTGRES_USER}
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
      POSTGRES_DB: ${POSTGRES_DB}
    ports:
      - "127.0.0.1:5432:5432"
    volumes:
      - db-data:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U $${POSTGRES_USER} -d $${POSTGRES_DB}"]
      interval: 5s
      timeout: 3s
      retries: 10

volumes:
  db-data:
```

| 部分 | 意味 |
|---|---|
| `compose.yaml` | **Docker Compose** の設定ファイル。複数のコンテナ（今は DB だけ。A5 でアプリも足す）を、まとめて起動・停止できる |
| `name: task-api` | このプロジェクトの名前。ほかのプロジェクトのコンテナと混ざらないようにする |
| `image: public.ecr.aws/...` | PostgreSQL 17 の軽い（alpine）イメージ。**Amazon ECR Public** から取ってくる。中身は Docker Hub の公式イメージと同じで、ログインなしで使え、取ってくる回数の制限も受けにくい |
| `${POSTGRES_USER}` など | `.env` に書いた値が入る（Compose は、同じフォルダの `.env` を自動で読む） |
| `"127.0.0.1:5432:5432"` | PC の 5432 番を、コンテナの 5432 番につなぐ。`127.0.0.1` を付けると、**自分の PC からしかつなげない** |
| `volumes: db-data` | データを保存する場所。コンテナを消しても、データは残る |
| `healthcheck` | `pg_isready` で、DB が使える状態かを 5 秒おきに確かめる |
| `$${...}` | `$` を2つ重ねると、Compose ではなく**コンテナの中で**値が入る |

### 3-5. 起動する
```powershell
docker compose up -d
```
初回はイメージを取ってくるので、少し時間がかかります。10 秒ほど待ってから、状態を確認します。
```powershell
docker compose ps
```
`STATUS` が **`Up ... (healthy)`** になれば成功です。`(health: starting)` なら、少し待ってからもう一度実行します。

### 3-6. テーブルの設計図 `db/schema.sql`
```powershell
mkdir $HOME\task-api\db
code $HOME\task-api\db\schema.sql
```
```sql
-- タスクを保存するテーブル（すでにあれば何もしない）
CREATE TABLE IF NOT EXISTS tasks (
  id         SERIAL PRIMARY KEY,
  title      TEXT NOT NULL,
  done       BOOLEAN NOT NULL DEFAULT FALSE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
```

| 列 | 型 | 意味 |
|---|---|---|
| `id` | `SERIAL PRIMARY KEY` | タスクの番号。1, 2, 3… と自動で増える |
| `title` | `TEXT NOT NULL` | タスクの名前。空っぽは禁止 |
| `done` | `BOOLEAN ... DEFAULT FALSE` | 終わったかどうか。指定しなければ `false` |
| `created_at` / `updated_at` | `TIMESTAMPTZ ... DEFAULT NOW()` | 作った日時・更新した日時（タイムゾーン付き） |

`IF NOT EXISTS` を付けているので、何回実行してもエラーになりません。

### 3-7. データベースにつなぐ部品 `src/db.ts`
```powershell
code $HOME\task-api\src\db.ts
```
```ts
import pg from "pg";

// .env があれば読み込む（コンテナの中では、環境変数で直接渡す）
try {
  process.loadEnvFile(".env");
} catch {
  // .env がなくても続ける
}

if (!process.env.DATABASE_URL) {
  console.error("❌ DATABASE_URL が設定されていません");
  process.exit(1);
}

// データベースへの接続をまとめて管理する「プール」
export const pool = new pg.Pool({
  connectionString: process.env.DATABASE_URL,
});
```

| 部分 | 意味 |
|---|---|
| `try { ... } catch { }` | `.env` がなくても止まらないようにする。コンテナやクラウドでは、`.env` ファイルではなく環境変数で直接渡すため |
| `pg.Pool` | データベースへの接続をいくつか用意して、使い回す仕組み |

### 3-8. テーブルを作るスクリプト `src/migrate.ts`
```powershell
code $HOME\task-api\src\migrate.ts
```
```ts
import { readFileSync } from "node:fs";
import { pool } from "./db.js";

// db/schema.sql を読んで、データベースに実行する（テーブルを作る）
const sql = readFileSync("db/schema.sql", "utf8");
await pool.query(sql);
console.log("✅ テーブルの準備ができました");
await pool.end();
```

データベースの形を作ったり変えたりする作業を**マイグレーション**と呼びます。スクリプトにしておくと、PC でもクラウドの DB でも、同じ方法でテーブルを作れます。

### 3-9. 実行して、テーブルができたか確かめる
```powershell
cd $HOME\task-api
npm pkg set "scripts.db:migrate=tsx src/migrate.ts"
npm run db:migrate
docker compose exec db psql -U taskapp -d taskdb -c '\d tasks'
```
`✅ テーブルの準備ができました` と表示され、`id`・`title`・`done`・`created_at`・`updated_at` の **5 つの列**が表示されれば成功です。

---

## 4. A3：タスク管理 API を作る

### ファイルの分け方
```
src/
├── index.ts    … サーバーを起動するだけ（書き換える）
├── app.ts      … アプリ本体：共通の設定、/health、エラーの受け取り（新しく作る）
├── tasks.ts    … /tasks の入口（新しく作る）
├── db.ts       … データベースへの接続（A2 で作成済み）
└── migrate.ts  … テーブルを作る（A2 で作成済み）
```
「起動する部分（`index.ts`）」と「アプリ本体（`app.ts`）」を分けておくと、A4 の自動テストで、サーバーを起動せずにアプリだけを試せます。

### 4-1. `src/tasks.ts`（一覧と登録）
```powershell
code $HOME\task-api\src\tasks.ts
```
```ts
import { Router } from "express";
import { pool } from "./db.js";

export const tasksRouter = Router();

// ---------- 入力のチェック ----------
// title が「1〜200文字の文字列」か確かめる
function isValidTitle(title: unknown): title is string {
  return (
    typeof title === "string" &&
    title.trim().length > 0 &&
    title.trim().length <= 200
  );
}

// ---------- 一覧：GET /tasks ----------
tasksRouter.get("/", async (req, res) => {
  const result = await pool.query("SELECT * FROM tasks ORDER BY id");
  res.json(result.rows);
});

// ---------- 登録：POST /tasks ----------
tasksRouter.post("/", async (req, res) => {
  const { title } = req.body ?? {};
  if (!isValidTitle(title)) {
    res.status(400).json({ error: "title は1〜200文字で指定してください" });
    return;
  }
  const result = await pool.query(
    "INSERT INTO tasks (title) VALUES ($1) RETURNING *",
    [title.trim()],
  );
  res.status(201).json(result.rows[0]);
});
```

| 部分 | 意味 |
|---|---|
| `Router()` | 入口（ルート）をまとめる入れ物。`app.ts` で `/tasks` につなぐ |
| `title is string` | 「この関数が `true` を返したら、`title` は文字列」と TypeScript に教える書き方 |
| `trim()` | 前後の空白を取る。空白だけのタイトルは「空」として断る |
| `"... VALUES ($1)", [title.trim()]` | **大事なところ**。値は `$1` の場所に、データベース側で安全に入れてもらう（プレースホルダー）。SQL の文字列に直接つなげると、**SQL インジェクション**（入力に SQL を混ぜて、データを消したり盗んだりする攻撃）を受ける。9章で、わざとこれを破って CodeQL に見つけさせる |
| `RETURNING *` | 登録した行（自動で付いた `id` や日時を含む）を、そのまま返してもらう |
| `status(201)` / `status(400)` | `201` は「作成しました」、`400` は「送られてきた内容が正しくない」 |

### 4-2. `src/app.ts`（アプリ本体）
```powershell
code $HOME\task-api\src\app.ts
```
```ts
import express, { type ErrorRequestHandler } from "express";
import { pool } from "./db.js";
import { tasksRouter } from "./tasks.js";

export const app = express();

app.disable("x-powered-by"); // 使っているソフト（Express）を、外に知らせない
app.use(express.json()); // 送られてきた JSON を、req.body で読めるようにする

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
```

| 部分 | 意味 |
|---|---|
| `disable("x-powered-by")` | 応答に「Express で動いています」と書き込まれないようにする（攻撃のヒントにしない） |
| `/health` の `SELECT 1` | DB にも聞いてみて、DB が止まっていたら `503`（今は使えない）を返す |
| `errorHandler` | エラーをまとめて受け取る。利用者には「サーバーでエラーが起きました」とだけ返し、詳しい内容はサーバーのログにだけ出す |

### 4-3. `src/index.ts` を書き換える
中身を全部消して、次の内容にします。
```ts
import { app } from "./app.js";

const port = Number(process.env.PORT || 3100);

app.listen(port, () => {
  console.log(`タスク管理API 起動: http://localhost:${port}`);
});
```
ポート番号を、環境変数 `PORT` で変えられるようにしました（指定がなければ 3100）。

### 4-4. 試す（一覧と登録）
**ターミナル1**（PostgreSQL のコンテナが `healthy` であることを確かめてから）：
```powershell
cd $HOME\task-api
docker compose ps
npm run dev
```
**ターミナル2**：
```powershell
$json = "application/json; charset=utf-8"
Invoke-RestMethod -Method Post -Uri http://localhost:3100/tasks -ContentType $json -Body '{"title":"牛乳を買う"}'
Invoke-RestMethod http://localhost:3100/tasks
Invoke-RestMethod -Method Post -Uri http://localhost:3100/tasks -ContentType $json -Body '{"title":""}' -SkipHttpErrorCheck
```

| 部分 | 意味 |
|---|---|
| `Invoke-RestMethod` | PowerShell で API を呼ぶコマンド。返ってきた JSON を、表の形で表示してくれる |
| `-Method Post` | 登録（POST）のリクエストを送る |
| `-ContentType $json` | 「本文は JSON（UTF-8）です」と伝える。1行目で `$json` に入れておいた |
| `-Body '{...}'` | 送る本文 |
| `-SkipHttpErrorCheck` | `400` などのエラーが返ってきても、赤いエラーにせず、返ってきた中身をそのまま表示する |

> `$json` は、ターミナルを開き直すと消えます。開き直したときは、1行目からやり直してください。

| 何番目 | 期待する結果 |
|---|---|
| 1つ目（登録） | `id` が 1、`title` が `牛乳を買う`、`done` が `false` のタスクが返る |
| 2つ目（一覧） | 登録したタスクの一覧が返る |
| 3つ目（空のタイトル） | `{"error":"title は1〜200文字で指定してください"}` |

### 4-5. 1件取得・更新・削除を足す
`npm run dev` は動かしたままで大丈夫です（保存すると、自動で起動し直します）。

**① `isValidTitle` 関数の上に、次の関数を足します。**
```ts
// id が「1以上の整数」なら数字を、そうでなければ null を返す
function parseId(value: string): number | null {
  const id = Number(value);
  return Number.isInteger(id) && id > 0 ? id : null;
}

```

**② ファイルの一番下に、3つの入口を足します。**
```ts
// ---------- 1件取得：GET /tasks/:id ----------
tasksRouter.get("/:id", async (req, res) => {
  const id = parseId(req.params.id);
  if (id === null) {
    res.status(400).json({ error: "id は1以上の整数で指定してください" });
    return;
  }
  const result = await pool.query("SELECT * FROM tasks WHERE id = $1", [id]);
  if (result.rowCount === 0) {
    res.status(404).json({ error: "タスクが見つかりません" });
    return;
  }
  res.json(result.rows[0]);
});

// ---------- 更新：PATCH /tasks/:id ----------
tasksRouter.patch("/:id", async (req, res) => {
  const id = parseId(req.params.id);
  if (id === null) {
    res.status(400).json({ error: "id は1以上の整数で指定してください" });
    return;
  }
  const { title, done } = req.body ?? {};
  if (title === undefined && done === undefined) {
    res
      .status(400)
      .json({ error: "title か done のどちらかを指定してください" });
    return;
  }
  if (title !== undefined && !isValidTitle(title)) {
    res.status(400).json({ error: "title は1〜200文字で指定してください" });
    return;
  }
  if (done !== undefined && typeof done !== "boolean") {
    res.status(400).json({ error: "done は true か false で指定してください" });
    return;
  }
  // 指定されなかった項目（null）は、今の値のまま（COALESCE）
  const result = await pool.query(
    `UPDATE tasks
        SET title = COALESCE($1, title),
            done = COALESCE($2, done),
            updated_at = NOW()
      WHERE id = $3
      RETURNING *`,
    [title?.trim() ?? null, done ?? null, id],
  );
  if (result.rowCount === 0) {
    res.status(404).json({ error: "タスクが見つかりません" });
    return;
  }
  res.json(result.rows[0]);
});

// ---------- 削除：DELETE /tasks/:id ----------
tasksRouter.delete("/:id", async (req, res) => {
  const id = parseId(req.params.id);
  if (id === null) {
    res.status(400).json({ error: "id は1以上の整数で指定してください" });
    return;
  }
  const result = await pool.query("DELETE FROM tasks WHERE id = $1", [id]);
  if (result.rowCount === 0) {
    res.status(404).json({ error: "タスクが見つかりません" });
    return;
  }
  res.status(204).end();
});
```

| 部分 | 意味 |
|---|---|
| `"/:id"` | URL の一部を変数として受け取る。`/tasks/5` なら `req.params.id` が `"5"`（文字）になる |
| `parseId` | `"5"` → `5` に変える。`"abc"`・`"1.5"`・`"-1"` は `null` にして断る |
| `rowCount === 0` | 該当する行が 0 件 → `404`（見つかりません） |
| `PATCH` | 一部だけを更新するリクエスト。`title` だけ、`done` だけでも送れる |
| `COALESCE($1, title)` | `$1` が `null`（送られてこなかった）なら、今の値のままにする |
| `status(204).end()` | `204` は「成功したけど、返す中身はない」 |

**③ 試します（ターミナル2）。**
```powershell
Invoke-RestMethod http://localhost:3100/tasks/1
Invoke-RestMethod -Method Patch -Uri http://localhost:3100/tasks/1 -ContentType $json -Body '{"done":true}'
Invoke-RestMethod -Method Patch -Uri http://localhost:3100/tasks/1 -ContentType $json -Body '{"title":"牛乳を2本買う"}'
Invoke-RestMethod -Method Post -Uri http://localhost:3100/tasks -ContentType $json -Body '{"title":"消すタスク"}'
Invoke-WebRequest -Method Delete -Uri http://localhost:3100/tasks/2 | Select-Object StatusCode
Invoke-RestMethod http://localhost:3100/tasks
Invoke-RestMethod http://localhost:3100/tasks/999 -SkipHttpErrorCheck
```

| 何番目 | 期待する結果 |
|---|---|
| 1つ目（1件取得） | `id` が 1 のタスクだけが返る |
| 2つ目（完了にする） | `done` が `true` になる |
| 3つ目（名前を変える） | `title` が `牛乳を2本買う` になる。`done` は `true` のまま |
| 4つ目（もう1件登録） | `id` が 2 のタスクが返る |
| 5つ目（削除） | `StatusCode` が `204`（成功したけど、返す中身はない） |
| 6つ目（一覧） | `id` が 1 のタスクだけが残っている |
| 7つ目（ないタスク） | `{"error":"タスクが見つかりません"}` |

> `id` は、登録した順に付きます。4-4 で何回か登録していた場合は、番号がずれるので、一覧（`/tasks`）で確かめてから試してください。

確認したら、ターミナル1の `npm run dev` を `Ctrl + C` で止めます。

---

## 5. A4：自動テストを書く

今まで手で1つずつ確かめていたことを、**コマンド1つで全部確かめられる**ようにします。CI ツールが「テストが通ったときだけデプロイ」するための準備でもあります。

| 道具 | 役割 |
|---|---|
| **Vitest** | テストを実行して、結果を表示する |
| **supertest** | サーバーを起動しなくても、アプリにリクエストを送れる |

> ⚠️ **テスト専用のデータベース `taskdb_test` を使います。** テストでは、毎回テーブルを空にしてから始めます。ふだんのデータベース（`taskdb`）を使うと、登録したデータが消えてしまうためです。`taskdb_test` は、最初のテストのときに自動で作られます。

### 5-1. 道具を入れる
```powershell
cd $HOME\task-api
npm install -D vitest supertest @types/supertest
```

### 5-2. `.env` と `.env.example` に2行足す
両方のファイルの**一番下**に、次の2行を足します。
```
# テスト用のデータベース（テストのたびに中身を消すので、ふだん用とは分ける）
TEST_DATABASE_URL=postgres://taskapp:<自分で決めたパスワード>@localhost:5432/taskdb_test
```
- **`.env`**：`<自分で決めたパスワード>` を、`DATABASE_URL` と同じパスワードに書き換える。いちばん確実なのは、**`DATABASE_URL` の行をコピーして、先頭を `TEST_DATABASE_URL=` に、最後の `/taskdb` を `/taskdb_test` に変える**方法です
- **`.env.example`**：そのままにする（**本物のパスワードを書かない**）

### 5-3. テストの準備ファイルを作る
```powershell
mkdir $HOME\task-api\test
code $HOME\task-api\test\global-setup.ts
```
**`test/global-setup.ts`**（テスト全体の前に1回だけ動く：テスト用 DB とテーブルを用意する）
```ts
import { readFileSync } from "node:fs";
import pg from "pg";

// テスト全体の前に1回だけ動く：テスト用のデータベースとテーブルを用意する
export default async function setup() {
  try {
    process.loadEnvFile(".env");
  } catch {
    // .env がなくても続ける（CI では環境変数で渡す）
  }
  const url = process.env.TEST_DATABASE_URL;
  if (!url) {
    throw new Error("TEST_DATABASE_URL が設定されていません");
  }
  const dbName = new URL(url).pathname.slice(1);
  if (!/^[a-z0-9_]+$/.test(dbName)) {
    throw new Error(
      "テスト用データベースの名前は、英小文字・数字・_ だけにしてください",
    );
  }

  // ① テスト用のデータベースがなければ作る（管理用の postgres データベースにつないで作る）
  const adminUrl = new URL(url);
  adminUrl.pathname = "/postgres";
  const admin = new pg.Client({ connectionString: adminUrl.toString() });
  await admin.connect();
  const exists = await admin.query(
    "SELECT 1 FROM pg_database WHERE datname = $1",
    [dbName],
  );
  if (exists.rowCount === 0) {
    await admin.query(`CREATE DATABASE ${dbName}`);
  }
  await admin.end();

  // ② テスト用のデータベースに、テーブルを作る
  const client = new pg.Client({ connectionString: url });
  await client.connect();
  await client.query(readFileSync("db/schema.sql", "utf8"));
  await client.end();
}
```

```powershell
code $HOME\task-api\test\setup.ts
```
**`test/setup.ts`**（各テストファイルの前に動く：テスト用 DB に切り替える）
```ts
// それぞれのテストファイルの前に動く
try {
  process.loadEnvFile(".env");
} catch {
  // .env がなくても続ける（CI では環境変数で渡す）
}

// テストでは、ふだんのデータとは別の「テスト用データベース」を使う
// （テストのたびにデータを全部消すので、ふだんのデータベースを使うと消えてしまう）
process.env.DATABASE_URL = process.env.TEST_DATABASE_URL;
```

```powershell
code $HOME\task-api\vitest.config.ts
```
**`vitest.config.ts`**（`test` フォルダではなく、`task-api` の直下に作る）
```ts
import { defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    globalSetup: ["./test/global-setup.ts"], // 最初に1回：テスト用DBの準備
    setupFiles: ["./test/setup.ts"], // 各テストファイルの前：テスト用DBに切り替え
    fileParallelism: false, // 同じDBを使うので、テストファイルは1つずつ動かす
  },
});
```

| 部分 | 意味 |
|---|---|
| `CREATE DATABASE` | テスト用 DB がまだないときだけ作る |
| `/^[a-z0-9_]+$/` | DB 名が英小文字・数字・`_` だけか確かめる。`CREATE DATABASE` には `$1` が使えないので、変な文字が入らないよう先に確かめる |
| `process.env.DATABASE_URL = ...TEST_DATABASE_URL` | アプリ（`db.ts`）の接続先を、テスト用 DB に差し替える。`db.ts` の `loadEnvFile` は、すでにある値を上書きしないので、この差し替えが生きる |

### 5-4. テスト本体 `test/tasks.test.ts`
```powershell
code $HOME\task-api\test\tasks.test.ts
```
```ts
import { afterAll, beforeEach, describe, expect, it } from "vitest";
import request from "supertest";
import { app } from "../src/app.js";
import { pool } from "../src/db.js";

// テストのたびに、テーブルを空にして id を 1 から数え直す
beforeEach(async () => {
  await pool.query("TRUNCATE tasks RESTART IDENTITY");
});

// 全部終わったら、データベースとの接続を閉じる
afterAll(async () => {
  await pool.end();
});

// テスト用にタスクを1件登録する
async function createTask(title: string) {
  const res = await request(app).post("/tasks").send({ title });
  return res.body;
}

describe("GET /health", () => {
  it("DB が動いていれば ok を返す", async () => {
    const res = await request(app).get("/health");
    expect(res.status).toBe(200);
    expect(res.body).toEqual({ status: "ok", db: "ok" });
  });
});

describe("POST /tasks（登録）", () => {
  it("タスクを登録できる", async () => {
    const res = await request(app).post("/tasks").send({ title: "牛乳を買う" });
    expect(res.status).toBe(201);
    expect(res.body).toMatchObject({ id: 1, title: "牛乳を買う", done: false });
  });

  it("前後の空白は取り除いて保存する", async () => {
    const res = await request(app)
      .post("/tasks")
      .send({ title: "  レポート  " });
    expect(res.body.title).toBe("レポート");
  });

  it("SQL のような文字列も、ただの文字として保存する", async () => {
    const title = "x'); DROP TABLE tasks;--";
    const res = await request(app).post("/tasks").send({ title });
    expect(res.status).toBe(201);
    expect(res.body.title).toBe(title);
  });

  it.each([
    ["空", ""],
    ["空白だけ", "   "],
    ["201文字", "a".repeat(201)],
    ["数字", 123],
    ["なし", undefined],
  ])("title が「%s」なら 400", async (_label, title) => {
    const res = await request(app).post("/tasks").send({ title });
    expect(res.status).toBe(400);
  });

  it("JSON の形が壊れていたら 400", async () => {
    const res = await request(app)
      .post("/tasks")
      .set("Content-Type", "application/json")
      .send('{"title":');
    expect(res.status).toBe(400);
  });
});

describe("GET /tasks（一覧）", () => {
  it("登録した順に一覧を返す", async () => {
    await createTask("1つ目");
    await createTask("2つ目");
    const res = await request(app).get("/tasks");
    expect(res.status).toBe(200);
    expect(res.body.map((t: { title: string }) => t.title)).toEqual([
      "1つ目",
      "2つ目",
    ]);
  });
});

describe("GET /tasks/:id（1件取得）", () => {
  it("指定したタスクを返す", async () => {
    const task = await createTask("牛乳を買う");
    const res = await request(app).get(`/tasks/${task.id}`);
    expect(res.status).toBe(200);
    expect(res.body.title).toBe("牛乳を買う");
  });

  it("ないタスクなら 404", async () => {
    const res = await request(app).get("/tasks/999");
    expect(res.status).toBe(404);
  });

  it.each(["abc", "1.5", "0", "-1"])("id が「%s」なら 400", async (id) => {
    const res = await request(app).get(`/tasks/${id}`);
    expect(res.status).toBe(400);
  });
});

describe("PATCH /tasks/:id（更新）", () => {
  it("done だけを変えられる", async () => {
    const task = await createTask("牛乳を買う");
    const res = await request(app)
      .patch(`/tasks/${task.id}`)
      .send({ done: true });
    expect(res.status).toBe(200);
    expect(res.body).toMatchObject({ title: "牛乳を買う", done: true });
  });

  it("title だけを変えても、done はそのまま", async () => {
    const task = await createTask("牛乳を買う");
    await request(app).patch(`/tasks/${task.id}`).send({ done: true });
    const res = await request(app)
      .patch(`/tasks/${task.id}`)
      .send({ title: "牛乳を2本買う" });
    expect(res.body).toMatchObject({ title: "牛乳を2本買う", done: true });
  });

  it("何も指定しなければ 400", async () => {
    const task = await createTask("牛乳を買う");
    const res = await request(app).patch(`/tasks/${task.id}`).send({});
    expect(res.status).toBe(400);
  });

  it("done が true / false 以外なら 400", async () => {
    const task = await createTask("牛乳を買う");
    const res = await request(app)
      .patch(`/tasks/${task.id}`)
      .send({ done: "yes" });
    expect(res.status).toBe(400);
  });

  it("ないタスクなら 404", async () => {
    const res = await request(app).patch("/tasks/999").send({ done: true });
    expect(res.status).toBe(404);
  });
});

describe("DELETE /tasks/:id（削除）", () => {
  it("削除すると 204 が返り、その後は見つからない", async () => {
    const task = await createTask("牛乳を買う");
    const res = await request(app).delete(`/tasks/${task.id}`);
    expect(res.status).toBe(204);
    const after = await request(app).get(`/tasks/${task.id}`);
    expect(after.status).toBe(404);
  });

  it("ないタスクなら 404", async () => {
    const res = await request(app).delete("/tasks/999");
    expect(res.status).toBe(404);
  });
});

describe("そのほか", () => {
  it("ない URL なら 404", async () => {
    const res = await request(app).get("/nothing");
    expect(res.status).toBe(404);
  });

  it("使っているソフトの名前（X-Powered-By）を返さない", async () => {
    const res = await request(app).get("/health");
    expect(res.headers["x-powered-by"]).toBeUndefined();
  });
});
```

| 書き方 | 意味 |
|---|---|
| `describe("...", () => { ... })` | テストをまとめるグループ |
| `it("...", async () => { ... })` | テスト1件 |
| `request(app).post("/tasks").send({...})` | サーバーを起動せずに、アプリにリクエストを送る |
| `expect(A).toBe(B)` | 「A は B のはず」と確かめる。違ったら失敗 |
| `toMatchObject` | 指定した項目だけが一致するか確かめる（日時など、毎回変わる項目は見ない） |
| `it.each([...])` | 同じテストを、値を変えて何回も実行する |
| `TRUNCATE tasks RESTART IDENTITY` | テーブルを空にして、`id` を 1 から数え直す |

### 5-5. 実行する
```powershell
npm pkg set "scripts.test=vitest run"
npm test
```
最後に次のように表示されれば成功です。
```
 Test Files  1 passed (1)
      Tests  26 passed (26)
```

### 5-6. テストが「見張り役」になっているか試す
`src/tasks.ts` の `isValidTitle` の `<= 200` を `<= 300` に変えて保存し、もう一度 `npm test` を実行します。
```
 × title が「201文字」なら 400
      Tests  1 failed | 25 passed (26)
```
のように **1 件失敗すれば OK** です。確認したら `<= 200` に戻し、`npm test` で 26 件すべて通ることを確かめます。

---

## 6. A5：アプリもコンテナで動かす

`docker compose up` の1つのコマンドで、**アプリとデータベースが一緒に起動する**ようにします。

> ⚠️ `npm run dev` が動いていたら、`Ctrl + C` で止めてください。アプリのコンテナも 3100 番を使うので、ぶつかります。

### 6-1. `.dockerignore`
**イメージに入れないもの**のリストです（`.gitignore` の Docker 版）。
```powershell
code $HOME\task-api\.dockerignore
```
```
# イメージに入れないもの
node_modules
dist
test
.env
.git
*.log
```
特に `.env` は大事です。書き忘れると、**パスワードがイメージの中に入ってしまいます**。

### 6-2. `Dockerfile`
```powershell
code $HOME\task-api\Dockerfile
```
```dockerfile
# ---------- ① ビルド用の段階：TypeScript を JavaScript に変換する ----------
FROM public.ecr.aws/docker/library/node:24-alpine AS build
WORKDIR /app

# 先に部品の一覧だけコピーしてインストール（コードを変えても、ここは使い回される）
COPY package.json package-lock.json ./
RUN npm ci

# コードをコピーしてビルド
COPY tsconfig.json ./
COPY src ./src
RUN npm run build

# ---------- ② 実行用の段階：動かすのに必要なものだけを入れる ----------
FROM public.ecr.aws/docker/library/node:24-alpine
ENV NODE_ENV=production
WORKDIR /app

# 本番で使う部品だけを入れる（typescript や vitest などの開発用は入れない）
COPY package.json package-lock.json ./
RUN npm ci --omit=dev && npm cache clean --force

# ビルドした結果と、テーブルの設計図だけをコピー
COPY --from=build /app/dist ./dist
COPY db ./db

# 管理者（root）ではなく、権限の少ない node ユーザーで動かす
USER node

EXPOSE 3100
CMD ["node", "dist/index.js"]
```

| 部分 | 意味 |
|---|---|
| `FROM ... AS build` と、2つ目の `FROM` | **マルチステージビルド**。1段目でビルドだけして、2段目には実行に必要なものだけを持っていく。TypeScript などの開発用の道具が最終のイメージに入らないので、小さく安全になる |
| `COPY package.json ...` → `RUN npm ci` を先に | Docker は各行の結果を**キャッシュ**する。部品の一覧が変わらなければ、コードだけ変えたときに `npm ci` をやり直さないので速い |
| `--omit=dev` | 開発用の部品（`devDependencies`）を入れない |
| `COPY --from=build` | 1段目で作った `dist` だけを持ってくる |
| `USER node` | 管理者（root）ではないユーザーで動かす。乗っ取られても、できることを少なくするため |

### 6-3. `compose.yaml` にアプリを足す
`db:` の設定の**下**（`volumes:` より上）に `app:` を足して、次の形にします。
```yaml
name: task-api

services:
  db:
    image: public.ecr.aws/docker/library/postgres:17-alpine
    environment:
      POSTGRES_USER: ${POSTGRES_USER}
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
      POSTGRES_DB: ${POSTGRES_DB}
    ports:
      - "127.0.0.1:5432:5432"
    volumes:
      - db-data:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U $${POSTGRES_USER} -d $${POSTGRES_DB}"]
      interval: 5s
      timeout: 3s
      retries: 10

  app:
    build: .
    init: true
    environment:
      DATABASE_URL: postgres://${POSTGRES_USER}:${POSTGRES_PASSWORD}@db:5432/${POSTGRES_DB}
      PORT: "3100"
    command: ["sh", "-c", "node dist/migrate.js && node dist/index.js"]
    ports:
      - "127.0.0.1:3100:3100"
    depends_on:
      db:
        condition: service_healthy
    healthcheck:
      test:
        [
          "CMD",
          "node",
          "-e",
          "fetch('http://localhost:3100/health').then(r => process.exit(r.ok ? 0 : 1)).catch(() => process.exit(1))",
        ]
      interval: 10s
      timeout: 3s
      retries: 3

volumes:
  db-data:
```

| 部分 | 意味 |
|---|---|
| `build: .` | このフォルダの `Dockerfile` から、イメージを作る |
| `init: true` | 停止の合図を、アプリにきちんと届ける小さな仕組みを入れる。これがないと、止めるのに 10 秒待たされる |
| `DATABASE_URL: ...@db:5432/...` | **大事なところ**。コンテナの中から見ると、DB は `localhost` ではなく**サービス名の `db`** で見える。だから `.env` の `DATABASE_URL`（`localhost`）は使わず、ここで組み立て直す |
| `command: ... migrate.js && ... index.js` | 起動するたびに、まずテーブルを用意して（あれば何もしない）、それからアプリを起動する |
| `depends_on: ... service_healthy` | DB が `healthy` になってから、アプリを起動する |
| `healthcheck` | 10 秒おきに `/health` にアクセスして、アプリが元気か確かめる |

### 6-4. 起動する
```powershell
cd $HOME\task-api
docker compose up -d --build
```
`--build` は「イメージを作り直してから起動する」という意味です。20 秒ほど待ってから確認します。
```powershell
docker compose ps
```
`app` と `db` の両方が **`Up ... (healthy)`** になれば成功です。

### 6-5. 試す
```powershell
$json = "application/json; charset=utf-8"
Invoke-RestMethod http://localhost:3100/health
Invoke-RestMethod -Method Post -Uri http://localhost:3100/tasks -ContentType $json -Body '{"title":"コンテナから登録"}'
Invoke-RestMethod http://localhost:3100/tasks
docker compose logs app
```
- `/health`：`status` と `db` が `ok`
- 登録：登録したタスクが返る
- 一覧：A3 で登録したタスクも一緒に返る（DB は同じものを使っているので、前のデータも残っている）
- ログ：`✅ テーブルの準備ができました` と `タスク管理API 起動` が表示される

これで、**動かすものはすべてコンテナ**になりました。PC に Node.js がなくても、Docker さえあれば動きます。

---

## 7. B1：公開リポジトリを作る

> ⚠️ **公開リポジトリは、世界中の誰でも中身を見られます。** 一度 push したものは、後で消しても、誰かにコピーされているかもしれません。**push の前に、必ず中身を確かめます。**

公開にするのは、GitHub の **Code Scanning（CodeQL）** を無料で使うためです（個人アカウントの非公開リポジトリでは使えません）。

### 7-1. Git を始めて、ブランチ名を `main` にする
```powershell
cd $HOME\task-api
git init
git branch -m main
```
`hint: ...` という表示は、ブランチ名についてのおすすめの案内です。エラーではありません（[13-7](#13-7-git-init-で-hint-や-reinitialized-と表示される)）。

### 7-2. このリポジトリだけ、メールアドレスを GitHub の noreply アドレスにする
コミットには、記録した人のメールアドレスが入ります。**公開リポジトリでは、それを誰でも見られます。**
1. GitHub の [Settings → Emails](https://github.com/settings/emails) を開く
2. 「Keep my email addresses private」の説明にある、`<数字>+<GitHubユーザー名>@users.noreply.github.com` の形のアドレスを確かめる
3. このリポジトリだけ、そのアドレスを使うように設定する
```powershell
git config user.email "<数字>+<GitHubユーザー名>@users.noreply.github.com"
```
`--global` を付けないので、このフォルダだけの設定です。

### 7-3. 上げるファイルを選んで、中身を確かめる
```powershell
git add .
git status --short
```
次の **18 個**だけが表示されることを確かめます。
```
A  .dockerignore
A  .env.example
A  .gitignore
A  Dockerfile
A  compose.yaml
A  db/schema.sql
A  package-lock.json
A  package.json
A  src/app.ts
A  src/db.ts
A  src/index.ts
A  src/migrate.ts
A  src/tasks.ts
A  test/global-setup.ts
A  test/setup.ts
A  test/tasks.test.ts
A  tsconfig.json
A  vitest.config.ts
```
- `.env`・`node_modules`・`dist` が**入っていない**こと
- **パスワードがどのファイルにも書かれていない**こと。特に `.env.example` を開いて、`<自分で決めたパスワード>` のままになっているか確かめる

DB の住所が書かれた行を、上げる予定のファイルの中から探します。
```powershell
git grep --cached -n "postgres://"
```
表示された行のパスワードの部分が、すべて **`<自分で決めたパスワード>`** か **`${POSTGRES_PASSWORD}`** になっていれば OK です。本物のパスワードが見えたら、そのファイルを直して `git add` し直します（[13-6](#13-6-envexample-に本物のパスワードを書いてしまった)）。

### 7-4. コミットして、公開リポジトリを作る
```powershell
git commit -m "タスク管理APIを作成（Express + PostgreSQL + Docker）"
gh repo create task-api --public --source=. --push
```

| 部分 | 意味 |
|---|---|
| `--public` | **公開**リポジトリとして作る |
| `--source=.` | 今のフォルダを、そのままリポジトリにする |
| `--push` | 作ったら、すぐにコミットを上げる |

最後に `https://github.com/<GitHubユーザー名>/task-api` と表示されれば成功です。ブラウザで開いて、`.env` が**ない**ことを確かめます。

公開リポジトリでは、次の2つは最初から有効になっています。

| 機能 | 何をするか |
|---|---|
| **Secret scanning** | トークンなどがコードに入っていないか見張る |
| **Push protection** | トークンなどが入ったコミットの push を、その場で止める |

> ⚠️ Secret scanning が見つけられるのは、GitHub のトークンのような「決まった形」の秘密だけです。自分で決めたパスワードは見つけられないので、7-3 の確認は省略しないでください。

---

## 8. B2：Code Scanning と Dependabot を有効にする

### 8-1. 設定の画面を開く
リポジトリの「**Settings**」→ 左のメニューの「**Advanced Security**」（画面によっては「Code security」）を開きます。

### 8-2. Dependabot を有効にする
「**Dependabot**」の欄で、次の2つの「**Enable**」を押します。
- **Dependabot alerts**：使っている部品（express・pg など）に、知られている弱点がないか見張る
- **Dependabot security updates**：弱点のある部品を直す変更（プルリクエスト）を、自動で作る

### 8-3. Code Scanning（CodeQL）を有効にする
1. 「**Code scanning**」の欄の「**CodeQL analysis**」で、「**Set up**」→「**Default**」を選ぶ
2. Languages が **JavaScript/TypeScript**、Query suite が **Default** になっていることを確かめて、「**Enable CodeQL**」を押す

| 設定 | 意味 |
|---|---|
| **Default**（初期設定） | GitHub がおすすめの設定で、自動で検査する。設定ファイルは不要。push したときと、週に1回動く |
| Advanced | 検査の内容やタイミングを、自分で設定ファイルに書く（今回は使わない） |

### 8-4. 最初の検査の結果を見る
すぐに1回目の検査が始まります（数分かかります）。リポジトリの「**Actions**」タブで「**CodeQL**」が緑の ✅ になったら、「**Security**」タブ →「**Code scanning**」を開きます。

ここまでの手順どおりに作ると、**6 件の指摘**が出ます。

| 指摘 | 意味 |
|---|---|
| **Missing rate limiting**（アクセス回数の制限がない）× 6 | DB を使う入口（`/health` と `/tasks` の 5 つ）に、アクセス回数の制限がない。たくさんアクセスされると、サーバーや DB が止まってしまう |

### 8-5. 指摘を直す（アクセス回数の制限）
**express-rate-limit** という部品で、「1 つの IP アドレスから、1 分間に 100 回まで」という制限をかけます。CodeQL はこの部品を知っているので、使うと指摘が解消されます。

**① 部品を入れる**
```powershell
cd $HOME\task-api
npm install express-rate-limit
```

**② `src/app.ts` を2か所変える**
1か所目：一番上の `import` の並びの一番下に、1行足します。
```ts
import { rateLimit } from "express-rate-limit";
```
2か所目：`app.use(express.json());` の行の**下**（`/health` より上）に足します。
```ts
// 1つの IP アドレスから、1分間に100回までしかアクセスできないようにする
// （たくさんアクセスして、サーバーやデータベースを止める攻撃を防ぐ）
app.use(
  rateLimit({
    windowMs: 60 * 1000, // 数える期間：1分
    limit: 100, // その期間に許す回数
    standardHeaders: "draft-8", // 残りの回数などを、応答のヘッダーで知らせる
    legacyHeaders: false,
    message: { error: "アクセスが多すぎます。しばらく待ってから試してください" },
  }),
);
```

| 部分 | 意味 |
|---|---|
| `app.use(rateLimit(...))` | **すべての入口**の前に、回数を数える仕組みを入れる。`/health` より上に書くので、`/health` も `/tasks` も対象になる |
| `windowMs` / `limit` | 「1 分間に 100 回まで」。超えると `429`（Too Many Requests）を返す |
| `standardHeaders` | 応答に `RateLimit` のヘッダーを付けて、残りの回数を知らせる |

1 分間に 100 回は、ふつうに使う分には十分です。コンテナのヘルスチェック（10 秒に 1 回）も、余裕で収まります。

**③ テストを1件足す**
`test/tasks.test.ts` の一番下の `describe("そのほか", ...)` の中、`it("使っているソフトの名前（X-Powered-By）を返さない", ...)` の**上**に足します。
```ts
  it("アクセス回数の制限がかかっている（RateLimit ヘッダーがある）", async () => {
    const res = await request(app).get("/health");
    expect(res.headers["ratelimit-policy"]).toBeDefined();
  });

```

**④ テストを実行する**
```powershell
npm test
```
`Tests  27 passed (27)` になれば OK です。

**⑤ コンテナを作り直して、確かめる**
```powershell
docker compose up -d --build
```
20 秒ほど待ってから実行します。
```powershell
docker compose ps
(Invoke-WebRequest http://localhost:3100/health).Headers
```
`app` が `healthy` で、ヘッダーに `RateLimit-Policy: "100-in-1min"` があれば OK です。

**⑥ GitHub に上げる**
```powershell
git add .
git status --short
git commit -m "アクセス回数の制限を追加（CodeQL の指摘への対応）"
git push
```
`git status --short` に、`package.json`・`package-lock.json`・`src/app.ts`・`test/tasks.test.ts` の **4 つだけ**が表示されることを確かめてから、コミットします。

push すると、CodeQL が自動でもう一度検査します。「Actions」タブの「CodeQL」が緑になったら、「Security」→「Code scanning」で、6 件の指摘が **Closed（Fixed）** になっていることを確かめます。

```
push → CodeQL が検査 → 6件の指摘 → 直して push → CodeQL が再検査 → 0件、指摘は自動で「解決済み」に
```
ここまでは、**人が結果を見て直す**段階です。次の B3 で、これを**自動の関所**にします。

---

## 9. B3：スキャンに通ったときだけデプロイする

自作の CI ツール（ci-cd-tool v0.5）に、task-api をつなぎます。

| 手順 | 作業する場所 | 内容 |
|---|---|---|
| 9-1 | task-api | CI ツールへの指示書 `pipeline.yaml` を作る |
| 9-2 | ci-cd-tool | 対象を task-api にして、アプリ用の `.env` を渡す |
| 9-3 | GitHub | task-api の Webhook を登録する |
| 9-4 | 両方 | 手動の通知で、デプロイまで通す |
| 9-5 | 両方 | 本物の push で試す。わざと危ないコードを push して、**デプロイされないこと**も確かめる |

> 前提：ci-cd-tool の手順書（`docs/manual-windows.md`）の **1〜7章**が終わっていること。7章で、コードスキャンの関所（`scan.ts`）とコンテナ方式のデプロイ（`deploy.run`）が入ります。

### 9-1. `pipeline.yaml` を作る（task-api）
```powershell
code $HOME\task-api\pipeline.yaml
```
```yaml
name: task-api

steps:
  - name: テスト用のデータベースを起動
    run: docker compose up -d --wait db

  - name: 部品をインストール
    run: npm ci

  - name: 型チェックとビルド
    run: npm run build

  - name: テスト
    run: npm test

  - name: コンテナのイメージを作る
    run: docker compose build app

scan:
  codeql: true

deploy:
  run: docker compose up -d --wait app
  check: http://localhost:3100/health
```

| 部分 | 意味 |
|---|---|
| `docker compose up -d --wait db` | テストで使う PostgreSQL を起動する。`--wait` で、**healthy になるまで待ってから**次へ進む |
| `npm ci` | `package-lock.json` のとおりに部品を入れる |
| `npm run build` | TypeScript を変換する。**型のエラーがあれば、ここで失敗する** |
| `npm test` | 27 件のテスト。1 件でも失敗すれば止まり、デプロイしない |
| `docker compose build app` | デプロイ用のイメージを作る（まだ起動はしない） |
| `scan: codeql: true` | **コードスキャンの関所**を使う。テストが通った後、CodeQL の結果が 0 件のときだけ先へ進む |
| `deploy.run` | コンテナを入れ替えるコマンド。`--wait` で、新しい `app` が healthy になるまで待つ |
| `deploy.check` | 最後に、この URL でヘルスチェックをする |

GitHub に上げます。
```powershell
cd $HOME\task-api
git add pipeline.yaml
git commit -m "CI ツール用の指示書（pipeline.yaml）を追加"
git push
```

### 9-2. CI ツールの設定（ci-cd-tool）
**① アプリ用の `.env` を置く**

GitHub には `.env` がないので、CI の作業場所ではテスト用の DB を起動できません。CI ツールの側に置いておき、実行のたびにコピーしてもらいます。
```powershell
cd $HOME\ci-cd-tool
mkdir secrets
Copy-Item $HOME\task-api\.env secrets\task-api.env
```

**② CI ツールの `.env` を変える**
```powershell
code $HOME\ci-cd-tool\.env
```
次の3つを、task-api 用にします（ほかの行はそのまま）。Windows の CI ツールでは、`REPO_URL` は HTTPS の形にします。
```
REPO_URL=https://github.com/<GitHubユーザー名>/task-api.git
BRANCH=main
APP_ENV_FILE=secrets/task-api.env
```
`GITHUB_TOKEN` が入っていることも確かめます（関所が CodeQL の結果を問い合わせるのに使います。空なら `gh auth token` で表示して入れます）。

### 9-3. task-api の Webhook を登録する（GitHub）
task-api のリポジトリの「**Settings**」→「**Webhooks**」→「**Add webhook**」で、次のように入れて「**Add webhook**」を押します。

| 項目 | 入れるもの |
|---|---|
| Payload URL | `https://smee.io/<チャンネルID>`（CI ツールで使っている smee.io の URL。新しく作ってもよい） |
| Content type | `application/json` |
| Secret | CI ツールの `.env` の `WEBHOOK_SECRET` と同じ値 |
| Which events would you like to trigger this webhook? | **Just the push event.** |

> 💡 ほかのリポジトリ（ci-cd-app など）の Webhook が同じ smee.io の URL を使っている場合は、そちらの Webhook を止めて（Active のチェックを外して）おくと、関係ない通知が届きません。

### 9-4. 手動の通知で、デプロイまで通す
| ターミナル | 実行するもの |
|---|---|
| 1 | CI サーバー：`cd $HOME\ci-cd-tool` → `npm run server` |
| 2 | smee-client：`cd $HOME\ci-cd-tool` → `npx smee -u https://smee.io/<チャンネルID> -t http://localhost:4000/webhook` |
| 3 | 作業用 |

ターミナル1の起動の表示に、`task-api.git（main ブランチ）` と出ていることを確かめます。ターミナル3で、手動の通知を送ります。
```powershell
cd $HOME\ci-cd-tool
npm run trigger
```
> ⚠️ `npm run server` と `npm run trigger` は、**CI ツール（ci-cd-tool）のフォルダ**で実行します。task-api のフォルダで実行すると `Missing script` になります（[13-10](#13-10-npm-error-missing-script-trigger)）。

ターミナル1に、次の順で表示されれば成功です。
```
🔑 secrets/task-api.env を .env として置きました
=== パイプライン開始: task-api ===
...
      Tests  27 passed (27)
...
=== パイプライン完了 ✅ ===

=== コードスキャンの確認（CodeQL） ===
✅ コードスキャン：問題は見つかりませんでした

=== デプロイ開始 ===
🚀 デプロイのコマンドを実行します: docker compose up -d --wait app
🩺 動作確認: http://localhost:3100/health
=== デプロイ完了 ✅ ===
```

> 💡 CI ツールは、開発で動かしている `app` のコンテナを、CI が作ったものに入れ替えます（どちらも `compose.yaml` の名前が `task-api` のため）。DB はそのままなので、登録したタスクは消えません。

### 9-5. 本物の push で試す
**① 安全な変更を push する（デプロイまで進む）**

`src/index.ts` の起動メッセージを変えます。
```ts
  console.log(`タスク管理API 起動: http://localhost:${port}`);
```
↓
```ts
  console.log(`タスク管理API（v1.1）起動: http://localhost:${port}`);
```
ターミナル3で push します。
```powershell
cd $HOME\task-api
git add src/index.ts
git commit -m "起動メッセージにバージョンを追加"
git push
```
ターミナル1に `📩 push を受け取りました` → テスト → `⏳ CodeQL の検査を待っています（in_progress）...`（push の直後は 1〜2 分続く）→ `✅ コードスキャン：問題は見つかりませんでした` → `=== デプロイ完了 ✅ ===` と表示されれば成功です。

`docker compose logs app | Select-Object -Last 2` を実行して、`タスク管理API（v1.1）起動` と出ていれば、**コンテナが入れ替わっています**。GitHub のコミットの一覧でも、そのコミットの横に ✅ が付きます。

**② わざと危ないコードを push する（関所で止まる）**

`src/tasks.ts` の**一番下**に足して保存します。
```ts

// ---------- 検索（※わざと危ない書き方。CodeQL のテスト用）----------
tasksRouter.get("/search/by-title", async (req, res) => {
  const q = String(req.query.q ?? "");
  const result = await pool.query(`SELECT * FROM tasks WHERE title LIKE '%${q}%'`);
  res.json(result.rows);
});
```
**どこが危ないか**：`$1` を使わずに、利用者が送ってきた文字（`q`）を、SQL の中に**直接埋め込んでいます**。`q` に `' OR '1'='1` を送ると、すべてのタスクが返ってきてしまいます（SQL インジェクション）。**テストは 27 件すべて通ってしまいます**（テストは「正しく動くか」を確かめるもので、「危ない書き方か」までは分からないため）。

```powershell
git add src/tasks.ts
git commit -m "検索機能を追加（わざと危ない書き方）"
git push
```
ターミナル1に、次のように表示されれば成功です。
```
      Tests  27 passed (27)            ← テストは通ってしまう
=== パイプライン完了 ✅ ===

=== コードスキャンの確認（CodeQL） ===
⏳ CodeQL の検査を待っています ...
❌ コードスキャンで 1 件の問題が見つかりました     ← 関所で止まる
```
**`=== デプロイ開始 ===` が表示されない**ことを確かめます。動いているアプリには、危ない検索機能が入っていません（`http://localhost:3100/tasks/search/by-title?q=a` を開くと `見つかりません` が返る）。

GitHub でも確かめられます。
- コミットの一覧：そのコミットの横に ❌（「コードスキャンで問題が見つかりました」）
- 「Security」→「Code scanning」：**Database query built from user-controlled sources**（SQL インジェクション）の指摘

**③ 元に戻す**
```powershell
git revert --no-edit HEAD
git push
```
`git revert` は、「直前のコミットを打ち消すコミット」を新しく作るコマンドです。push すると、もう一度 CI が動き、CodeQL の指摘が「解決済み」になって、デプロイまで進みます。

---

## 10. B4：プルリクエストでテストとイメージスキャン

`main` に入れる**前に**、プルリクエスト（PR）で **テスト（Vitest）** と **コンテナのイメージスキャン（Trivy）** を動かします。✅ が付かない PR はマージできないようにします。

```
開発者: ブランチを push → main 向けの PR を作る
   ↓
CI ツール：テスト（27件）→ イメージを作る → イメージスキャン（Trivy）
   ├─ 全部通った → PR に ✅ → マージできる → マージ（= main への push）→ 今までどおりデプロイ
   └─ どれか失敗 → PR に ❌ → マージできない
```

| 手順 | 作業する場所 | 内容 |
|---|---|---|
| 10-1 | ci-cd-tool | CI ツールを v0.6 にする（PR を受け取れるようにする） |
| 10-2 | GitHub | Webhook に「Pull requests」を足し、`main` を守るルールを作る |
| 10-3 | task-api | 今のイメージをスキャンして、弱点を見てみる |
| 10-4 | task-api | ブランチで直して PR を作る → ✅ → マージ → デプロイ |
| 10-5 | task-api | わざと失敗する PR で、マージできないことを確かめる |

> 💡 **イメージスキャンとは**：コンテナのイメージに入っている部品（OS の部品や npm の部品）に、知られている弱点（CVE）がないかを調べることです。CodeQL は「自分で書いたコード」を調べ、イメージスキャンは「元にしたイメージや部品」を調べます。役割が違うので、両方使います。
>
> 💡 **Trivy を使う理由**：無料で、アカウントも要らないためです。有料のスキャナー（Sysdig CLI Scanner など）を使う場合も、10-4 の `pipeline.yaml` の1行を替えるだけです。

### 10-1. CI ツールを v0.6 にする（ci-cd-tool）
ci-cd-tool の手順書（`docs/manual-windows.md`）の **8章（8-1・8-2）** のとおりに `src/server.ts` を変えて、CI サーバーを起動し直します。

> ⚠️ **フォーク（他人のコピー）からの PR は、CI ツールが動かしません。** このリポジトリは公開なので、誰でも PR を作れます。CI ツールは自分の PC で、パスワードの入った `.env` を置いて動くため、知らない人のコードを動かすと危ないからです。チームのメンバーには、リポジトリの「Settings」→「Collaborators」で書き込み権限を付け、**同じリポジトリにブランチを push して** PR を作ってもらいます。

### 10-2. GitHub の設定
**① Webhook に「Pull requests」を足す**

task-api の「**Settings**」→「**Webhooks**」→ 9-3 で作った Webhook の「**Edit**」を開き、「**Let me select individual events.**」を選んで、**Pushes** と **Pull requests** の両方にチェックを入れ、「**Update webhook**」を押します。

**② `main` を守るルール（ルールセット）を作る**

「**Settings**」→「**Rules**」→「**Rulesets**」→「**New ruleset**」→「**New branch ruleset**」で、次のように設定して「**Create**」を押します。

| 項目 | 設定 |
|---|---|
| Ruleset Name | `main を守る` |
| Enforcement status | **Active** |
| Target branches | 「**Add target**」→「**Include default branch**」 |
| Restrict deletions | ✅（最初から付いている） |
| Block force pushes | ✅（最初から付いている） |
| Require a pull request before merging | ✅。Required approvals は **0**（1人のときは、自分の PR を自分で承認できないため。メンバーが増えたら 1 にする） |
| Require status checks to pass | ✅。「**Add checks**」で `ci-cd-tool` を選ぶ |

この後は、`main` に直接 push できなくなります（`GH013: Repository rule violations` で断られる）。**この手順書の直しも含めて、変更はいつも「ブランチ → PR → ✅ → マージ」で入れます。**

### 10-3. 今のイメージをスキャンしてみる
6章で作ったイメージ（`task-api-app`）を、Trivy で調べます。Trivy は PC に入れず、コンテナで動かします。
```powershell
cd $HOME\task-api
docker compose build app
docker run --rm -v /var/run/docker.sock:/var/run/docker.sock -v trivy-cache:/root/.cache/ public.ecr.aws/aquasecurity/trivy:0.77.0 image --quiet --exit-code 1 --severity HIGH,CRITICAL --ignore-unfixed task-api-app
```
初回は、弱点のデータベースを取ってくるので 3 分ほどかかります（2 回目からは `trivy-cache` に取っておいたものを使うので速い）。

最初に、調べたもの全部の一覧（Report Summary）が出て、その後に見つかった弱点の表が出ます。2026-12-02 に試したときは、次の **5 件**が見つかりました（弱点は毎日新しく見つかるので、件数や中身は日によって変わります）。
```
task-api-app (alpine 3.24.4)
Total: 4 (HIGH: 4, CRITICAL: 0)
│  Library   │  Vulnerability  │ Severity │ Status │ Installed Version │ Fixed Version │
│ libcrypto3 │ CVE-2026-107494 │ HIGH     │ fixed  │ 3.5.9-r0          │ 3.5.10-r0     │
│ ...（libssl3 も同じ）

Node.js (node-pkg)
Total: 1 (HIGH: 1, CRITICAL: 0)
│ tar (package.json) │ CVE-2026-140252 │ HIGH │ fixed │ 7.5.22 │ 8.0.0 │
```

| 見つかったもの | どこにあるか | 直し方 |
|---|---|---|
| `libcrypto3` / `libssl3`（OpenSSL） | 元にしたイメージ（Node.js 24 の Alpine）の OS の部品 | `apk upgrade` で最新にする |
| `tar` | イメージに最初から入っている **npm の中**の部品（`/usr/local/lib/node_modules/npm/...`） | アプリを動かすのに npm は使わないので、npm ごと消す |

**自分で書いたコードや、`package.json` に書いた部品（express など）には、弱点はありません。** 見つかったのは、元にしたイメージの部品です。

| 部分 | 意味 |
|---|---|
| `-v /var/run/docker.sock:...` | PC の Docker にあるイメージを、Trivy から見えるようにする |
| `-v trivy-cache:/root/.cache/` | 弱点のデータベースを取っておく |
| `--severity HIGH,CRITICAL` | 深刻度が高いものだけを数える |
| `--ignore-unfixed` | 直った版がまだないものは数えない（直せないもので止まらないように） |
| `--exit-code 1` | 1 件でも見つかったら、終了コード 1（失敗）にする |

最後に `echo $LASTEXITCODE` を実行すると `1` と表示されます。パイプラインに入れると、ここで止まるということです。

### 10-4. ブランチで直して PR を作る
**① ブランチを作る**
```powershell
cd $HOME\task-api
git switch main
git pull
git switch -c image-scan
```

**② `Dockerfile` を直す**
```powershell
code $HOME\task-api\Dockerfile
```
後半（2段目）の `RUN npm ci --omit=dev && npm cache clean --force` の行の**下**に足します。
```dockerfile

# OS の部品を最新にして、動かすのに使わない npm を消す（イメージスキャンで見つかる弱点を減らす）
RUN apk upgrade --no-cache \
 && rm -rf /usr/local/lib/node_modules/npm /usr/local/bin/npm /usr/local/bin/npx
```
> ⚠️ 必ず `npm ci --omit=dev` の**後**に置きます。先に npm を消すと、部品を入れられなくなります。アプリは `node dist/index.js` で動くので、npm がなくても動きます。

作り直して、もう一度スキャンします（10-3 の `docker compose build app` と `docker run ...` をもう一度実行）。一覧（Report Summary）の Vulnerabilities がすべて `0` で、`Total:` の行が出ずに終わり、`echo $LASTEXITCODE` が `0` なら OK です。

**③ `pipeline.yaml` にイメージスキャンを足す**
```powershell
code $HOME\task-api\pipeline.yaml
```
`docker compose build app` のステップの**下**に足します。
```yaml

  - name: イメージスキャン（Trivy）
    run: docker run --rm -v /var/run/docker.sock:/var/run/docker.sock -v trivy-cache:/root/.cache/ public.ecr.aws/aquasecurity/trivy:0.77.0 image --quiet --exit-code 1 --severity HIGH,CRITICAL --ignore-unfixed task-api-app
```
テスト（`npm test`）は、9-1 で入れてあるステップがそのまま PR でも動きます。

**④ push して PR を作る**
```powershell
git add Dockerfile pipeline.yaml
git commit -m "イメージスキャン（Trivy）を追加し、イメージの弱点を直す"
git push -u origin image-scan
gh pr create --base main --title "イメージスキャン（Trivy）を追加" --body "Dockerfile の弱点を直し、pipeline に Trivy を追加"
```
> 💡 `gh` を使わない場合は、push の後に GitHub のリポジトリの画面に出る「**Compare & pull request**」を押して、PR を作ります。

CI ツールのターミナル1に、次のように表示されます。**コードスキャンの関所とデプロイは動きません**（PR はマージする前の確認だけ）。
```
📩 PR #1 を受け取りました: 1a2b3c4
🚀 CI 開始: 1a2b3c4 PR #1 イメージスキャン（Trivy）を追加
...
      Tests  27 passed (27)
...
=== パイプライン完了 ✅ ===
```
PR の画面に `ci-cd-tool` ✅「テスト・イメージスキャン成功（PR）」が付き、「**Merge pull request**」が押せるようになります。

**⑤ マージする**
```powershell
gh pr merge 1 --merge --delete-branch
git switch main
git pull
```
（PR の画面で「**Merge pull request**」→「**Confirm merge**」を押しても同じです。）

マージは `main` への push として届くので、今までどおり テスト → イメージスキャン → コードスキャンの関所 → デプロイ と進み、`main` のコミットに ✅「ビルド・デプロイ成功」が付きます。新しいイメージに npm が残っていないことも確かめます。
```powershell
docker compose exec app sh -c "command -v npm || echo no-npm"
```
`no-npm` と表示されれば OK です。

### 10-5. わざと失敗する PR で、マージできないことを確かめる
2つ試します。どちらも、確かめたら**マージせずに閉じます**。

**① テストが失敗する PR**
```powershell
git switch -c try-fail-test
```
`test/tasks.test.ts` の、最初の `expect(res.status).toBe(200);` を `toBe(418)` に変えて保存し、push して PR を作ります。
```powershell
git add test/tasks.test.ts
git commit -m "確認用：わざとテストを失敗させる（マージしない）"
git push -u origin try-fail-test
gh pr create --base main --title "【確認用・マージしない】テストが失敗する PR" --body "確認後に閉じます"
git switch main
```

**② イメージスキャンで止まる PR**
```powershell
git switch -c try-fail-scan
```
`Dockerfile` から、10-4 ②で足した4行（コメント・`RUN apk upgrade ...`・`&& rm -rf ...`・空行）を消して保存し、push して PR を作ります。
```powershell
git add Dockerfile
git commit -m "確認用：イメージの弱点の直しを外す（マージしない）"
git push -u origin try-fail-scan
gh pr create --base main --title "【確認用・マージしない】イメージスキャンで止まる PR" --body "確認後に閉じます"
git switch main
```

**結果を確かめる**

| PR | CI の結果 | マージ |
|---|---|---|
| ① テストが失敗する | ❌「パイプラインが失敗」（`npm test` で止まる） | ボタンが押せない |
| ② イメージスキャンで止まる | ❌「パイプラインが失敗」（Trivy で弱点が見つかって止まる） | ボタンが押せない |

`gh pr merge <PR の番号> --merge` を実行しても、`the base branch policy prohibits the merge` と断られます。

**後片付け**
```powershell
gh pr close <①の番号> --delete-branch
gh pr close <②の番号> --delete-branch
git branch -D try-fail-test try-fail-scan
docker compose build app
```
最後の `docker compose build app` は、②の CI で手元の `task-api-app` のイメージが**弱点のある版で上書きされている**ので、`main` の内容で作り直すためです（動いているコンテナは入れ替わっていないので、アプリはそのまま動いています）。

---

## 11. 日常の起動・停止

### アプリ（task-api）
| やりたいこと | コマンド（`$HOME\task-api` で実行） |
|---|---|
| 起動する | `docker compose up -d` |
| コードを変えて、作り直して起動する | `docker compose up -d --build` |
| 状態を見る | `docker compose ps` |
| ログを見る | `docker compose logs app`（`-f` を付けると流し続ける） |
| 止める（データは残る） | `docker compose stop` |
| 消す（データは残る） | `docker compose down` |
| **データも全部消す** | `docker compose down -v`（⚠️ `taskdb` のタスクも消える） |
| 開発用に起動する | `docker compose up -d db` → `npm run dev`（先に `docker compose stop app` で 3100 番を空ける） |
| テスト | `npm test`（`db` が動いていること） |

### CI（push で自動デプロイしたいとき）
| ターミナル | コマンド |
|---|---|
| 1 | `cd $HOME\ci-cd-tool` → `npm run server` |
| 2 | `cd $HOME\ci-cd-tool` → `npx smee -u https://smee.io/<チャンネルID> -t http://localhost:4000/webhook` |

PR のチェックにも、この2つが必要です。止めるときは、どちらも `Ctrl + C` です。止めている間に push したものは、後で GitHub の Webhook の「Recent Deliveries」→「Redeliver」で送り直せます。

---

## 12. 動作確認チェックリスト
- [ ] `docker compose ps` で、`app` と `db` が `Up ... (healthy)`
- [ ] `/health` が `{"status":"ok","db":"ok"}` を返す
- [ ] タスクの登録・一覧・1件取得・更新・削除ができる
- [ ] 空のタイトル・ない `id`・`abc` のような `id` で、`400` / `404` が返る
- [ ] `npm test` で 27 件すべて通る。テストを実行しても、`taskdb` のデータは消えない
- [ ] `/health` の応答に `RateLimit-Policy` のヘッダーがある
- [ ] GitHub に `.env` がなく、`.env.example` にパスワードが書かれていない
- [ ] コミットのメールアドレスが noreply アドレスになっている
- [ ] 「Security」→「Code scanning」の、開いている指摘が 0 件
- [ ] Dependabot alerts と security updates が有効
- [ ] 安全な変更を push すると、テスト → スキャンの確認 → デプロイまで進み、コミットに ✅ が付く
- [ ] 危ないコードを push すると、テストは通るのに関所で止まり、デプロイされず、コミットに ❌ が付く
- [ ] （B4）Trivy のスキャンで、弱点が 0 件（終了コード 0）。イメージに npm が入っていない
- [ ] （B4）`main` 向けの PR に ✅「テスト・イメージスキャン成功（PR）」が付き、PR ではデプロイされない
- [ ] （B4）テストが失敗する PR・イメージに弱点がある PR は ❌ になり、マージできない
- [ ] （B4）PR をマージすると、デプロイまで進み、`main` のコミットに ✅ が付く
- [ ] （B4）`main` に直接 push すると `GH013` で断られる

---

## 13. トラブルシューティング
13-1〜13-13 は、構築中に実際に起きた問題とその対処です。13-14〜13-20 は、起きやすい問題です。13-21 以降は、B4（プルリクエスト・イメージスキャン）に関する問題です。

### 13-1. `Cannot POST /tasks` の HTML が返る（新しいコードが動かない）
- 症状：`curl` などで `/tasks` を呼ぶと、JSON ではなく `<pre>Cannot POST /tasks</pre>` という HTML が返る。`npm run dev` のターミナルに `EADDRINUSE` と出ている
- 原因：前に起動した古いサーバー（A1 の `npm start` など）が、3100 番を使ったまま残っている。新しいコードは起動に失敗していて、通知は古いサーバーに届いている
- 対処：古いサーバーを `Ctrl + C` で止める。どこで動いているか分からないときは、次のように探して止める
  ```powershell
  Get-NetTCPConnection -LocalPort 3100 -State Listen | Select-Object OwningProcess
  Stop-Process -Id <OwningProcess の番号>
  ```
  A5 の後は、`app` のコンテナが 3100 番を使っていることもある（`docker compose stop app` で止める）

### 13-2. `unauthorized: incorrect username or password`（イメージが取ってこられない）
- 原因：Docker に、古い Docker Hub のログイン情報が残っている
- 対処：この手順書は Amazon ECR Public（`public.ecr.aws/...`）のイメージを使うので、ふつうは起きない。`image:` を `postgres:17-alpine` のように Docker Hub の書き方に変えた場合は、`docker logout` を実行する

### 13-3. `unauthorized: email must be verified before using account`
- 原因：Docker Hub のアカウントの、メールアドレスの確認が終わっていない。確認した後も、PC の Docker が確認前のログイン情報を持っていると、同じエラーになる
- 対処：確認メールのリンクを押してから、`docker logout` → `docker login` でログインし直す。または ECR Public のイメージを使う（この手順書のまま）

### 13-4. `npm test` で `28P01`（`auth_failed`）になる
- 症状：`Serialized Error: { ... code: '28P01', ... routine: 'auth_failed' }`、`Tests  no tests`
- 原因：`.env` の `TEST_DATABASE_URL` のパスワードが違う。よくあるのは、`<自分で決めたパスワード>` のまま、または消しただけで**空っぽ**（`taskapp:@localhost`）
- 対処：`TEST_DATABASE_URL` の行を消し、`DATABASE_URL` の行をコピーして、先頭を `TEST_DATABASE_URL=` に、最後の `/taskdb` を `/taskdb_test` に変える

### 13-5. 送ったリクエストが、思ったのと違う結果になる
- 原因：VS Code でファイルを**保存していない**（タブに `●` が付いている）。または、別のフォルダの同じ名前のファイル（ci-cd-tool の `tsconfig.json` など）を開いて書き換えている
- 対処：タブの `●` が消えるまで保存する。タブにマウスを乗せて、どのフォルダのファイルか確かめる

### 13-6. `.env.example` に本物のパスワードを書いてしまった
- 原因：`.env` を直すときに、`.env.example` にも同じように本物のパスワードを入れてしまった
- 対処（**push する前に気づいた場合**）：`.env.example` を `<自分で決めたパスワード>` に戻して保存し、`git add .env.example` でもう一度選び直す（`git add` は、実行したときの中身を記録するため）
- 対処（**push した後に気づいた場合**）：もう公開されたものとして扱う。ファイルを直して push するだけでは、**履歴に残る**。そのパスワードは二度と使わず、`.env` と DB のパスワードを変える（DB のデータを消してよければ、`docker compose down -v` で作り直すのが簡単）

### 13-7. `git init` で hint や Reinitialized と表示される
- `hint: ...`：最初のブランチ名についての案内。エラーではない。`git branch -m main` で `main` にする
- `Reinitialized existing Git repository`：`git init` を2回実行した。コミット前なら問題ない

### 13-8. `push declined due to email privacy restrictions`（`GH007`）
- 原因：GitHub でメールアドレスを非公開にしているのに、コミットに本物のアドレスが入っている
- 対処：7-2 のとおり noreply アドレスを設定し、`git commit --amend --reset-author --no-edit` で直前のコミットのアドレスを直してから、もう一度 push する

### 13-9. CodeQL で `Missing rate limiting` が出る
- 原因：DB を使う入口に、アクセス回数の制限がない
- 対処：8-5 のとおり、`express-rate-limit` を入れる。push して再検査が終わると、指摘は自動で Closed になる

### 13-10. `npm error Missing script: "trigger"`
- 原因：task-api のフォルダで `npm run trigger`（または `npm run server`）を実行した。これらは CI ツールのコマンド
- 対処：`cd $HOME\ci-cd-tool` してから実行する。アプリの作業（`npm test`・`docker compose`・`git push`）は task-api のフォルダで行う

### 13-11. push しても CI が動かない
- 原因：smee-client（または CI サーバー）が止まっている。GitHub の Webhook の「Recent Deliveries」では `200` でも、smee.io から先に届いていない
- 対処：ターミナル1・2を起動してから、Webhook の「Recent Deliveries」で、その配信の「**Redeliver**」を押す

### 13-12. CI の「テスト用のデータベースを起動」で失敗する
- 症状：`POSTGRES_PASSWORD` などが空だという表示（`The "POSTGRES_PASSWORD" variable is not set`）が出て、DB が起動しない
- 原因：CI の作業場所に `.env` がない（GitHub には `.env` を上げていないため）
- 対処：9-2 のとおり、`secrets/task-api.env` を置いて、CI ツールの `.env` に `APP_ENV_FILE=secrets/task-api.env` を書き、CI サーバーを起動し直す

### 13-13. 関所で `⏳ CodeQL の検査を待っています` が長く続く
- 原因：push の直後は、CodeQL の検査が終わるまで 1〜3 分かかる。これはふつうの動き
- 対処：待つ。15 分（`SCAN_TIMEOUT_SEC`）を過ぎると、確かめられなかったものとして止まる。「Actions」タブで「CodeQL」が動いているかも確かめる

### 13-14. `docker compose up` で `port is already allocated`（5432 番）
- 原因：PC に、別の PostgreSQL（Homebrew などで入れたものや、ほかのプロジェクトのコンテナ）が動いていて、5432 番を使っている
- 対処：そちらを止める。止められない場合は、`compose.yaml` の `"127.0.0.1:5432:5432"` を `"127.0.0.1:5433:5432"` に変え、`.env` の `DATABASE_URL` と `TEST_DATABASE_URL` の `localhost:5432` を `localhost:5433` に変える

### 13-15. `app` が `unhealthy` になる・すぐ止まる
- 対処：`docker compose logs app` でログを見る
  - `❌ DATABASE_URL が設定されていません` / `password authentication failed`：`.env` の `POSTGRES_*` の値を確かめる
  - `ECONNREFUSED 127.0.0.1:5432`：コンテナの中から `localhost` につなごうとしている。`compose.yaml` の `app` の `DATABASE_URL` が `@db:5432` になっているか確かめる
  - DB のパスワードを後から変えた場合：PostgreSQL は、**最初に起動したときの**パスワードを覚えている。データを消してよければ `docker compose down -v` で作り直す

### 13-16. `docker compose exec db psql ...` で `service "db" is not running`
- 原因：DB のコンテナが止まっている、または task-api 以外のフォルダで実行している
- 対処：`cd $HOME\task-api` → `docker compose up -d db` してから実行する

### 13-17. API に送った日本語が文字化けする
- 原因：Windows PowerShell 5.1 の `Invoke-RestMethod` は、本文を UTF-8 で送らないことがある
- 対処：PowerShell 7（`pwsh`）を使う。`-ContentType "application/json; charset=utf-8"` を付ける

### 13-18. `curl -X POST ...` で `パラメーター名 'X' に一致するパラメーターが見つかりません`
- 原因：PowerShell では、`curl` が `Invoke-WebRequest` の別名になっている
- 対処：この手順書のとおり `Invoke-RestMethod` を使う。`curl.exe` を使うこともできるが、JSON の `"` の書き方が PowerShell の版によって変わるので、おすすめしない

### 13-19. `npm` で「このシステムではスクリプトの実行が無効になっている」と出る
- 原因：PowerShell の実行ポリシーで、`npm.ps1` が止められている
- 対処：`Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` を1回実行する

### 13-20. `docker` で `error during connect` / `The system cannot find the file specified`
- 原因：Docker Desktop が起動していない
- 対処：Docker Desktop を起動し、左下が「Engine running」になってから実行する

### 13-21. `git push` が `GH013: Repository rule violations found for refs/heads/main` で断られる
- 原因：10-2 のルールで、`main` への直接の push を禁止しているため（正しい動き）
- 対処：ブランチを作って push し、PR を作る。間違えて `main` でコミットしてしまった場合は、`git switch -c <ブランチ名>` でそのままブランチを作って push し、`main` は `git switch main` → `git reset --hard origin/main` で元に戻す

### 13-22. PR を作っても CI が動かない / PR の ✅ が付かずマージできない
- 原因：Webhook で「Pull requests」を選んでいない。CI ツールが v0.6 になっていない（ターミナル1に `⏭ pull_request イベントなので無視します` と出る）。CI サーバーか smee-client が止まっていた
- 対処：10-1・10-2 を見直す。直したら、PR に新しいコミットを push するか、PR を「Close pull request」→「Reopen pull request」で開き直すと、もう一度通知が届く

### 13-23. ターミナル1に `🚫 フォークからの PR #N は、安全のため実行しません`
- 原因：フォーク（他人のコピー）から作られた PR。安全のため、わざと動かさない
- 対処：メンバーには書き込み権限を付け、同じリポジトリのブランチから PR を作ってもらう（10-1）

### 13-24. イメージスキャン（Trivy）のステップで失敗する
- 原因：イメージに、深刻度が高く、直った版がある弱点が見つかった。`Dockerfile` を変えていなくても、**新しい弱点が見つかると、ある日から失敗する**ことがある
- 対処：ターミナル1の表で、`Library`（部品）と `Fixed Version`（直った版）を見る。OS の部品なら `apk upgrade` が入っているか、npm の部品なら npm を消しているか確かめる（10-4 ②）。元にしたイメージ（`node:24-alpine`）が新しくなっていれば、`docker compose build --pull app` で取り直す

### 13-25. イメージスキャンのステップが、なかなか終わらない
- 原因：初回は弱点のデータベースを取ってくるので、3 分ほどかかる（正常）
- 対処：待つ。毎回遅い場合は、`-v trivy-cache:/root/.cache/` を書き忘れていないか確かめる
