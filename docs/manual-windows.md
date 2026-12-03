# タスク管理API（task-api）構築手順書（Windows版）

> Mac の人は [manual-mac.md](manual-mac.md) を見てください。

TypeScript（Node.js）と PostgreSQL で作った小さなタスク管理 API を、**Docker のコンテナで動かし**、**GitHub Actions** で単体テスト・機能テスト・コードスキャン（CodeQL）・イメージスキャン（Trivy）を自動で動かすところまでを作る手順です。上から順に実行すれば、同じ環境を再現できます。

- 対象：チームのメンバー（Windows）
- 所要時間：約 2〜3 時間（CodeQL の検査待ちを含む）
- 最終確認日：2026-12-02（アプリ v1.2 / CI は GitHub Actions）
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
9. [B3：テストを分けて、GitHub Actions で動かす（CI）](#9-b3テストを分けてgithub-actions-で動かすci)
10. [B4：CodeQL とタグ付け（リリース）](#10-b4codeql-とタグ付けリリース)
11. [日常の作業](#11-日常の作業)
12. [動作確認チェックリスト](#12-動作確認チェックリスト)
13. [トラブルシューティング](#13-トラブルシューティング)

---

## 0. 完成形

### 全体の流れ
```
① ローカル：feature ブランチで直す → npm run test:unit（単体テスト）
   ↓ git push
② GitHub Actions：単体テスト・機能テスト（テスト用 DB つき）＋ CodeQL
   ↓ gh pr create
③ GitHub Actions：main に仮マージした状態で、単体テスト・機能テスト ＋ CodeQL ＋ セキュリティテスト（ZAP）
     ├─ 全部 ✅ → マージできる
     ├─ どれか ❌ → マージできない（main を守るルール）
     └─ ZAP で弱点が見つかっても止めない（⚠ の知らせ。人が必ず確かめる）
   ↓ マージ
④ main：テストは動かさない（CodeQL だけ）
   ↓ git tag v1.0.0 → git push origin v1.0.0
⑤ GitHub Actions（Release）：タグの確認 → テスト ＋ CodeQL → イメージ作成 → イメージスキャン（Trivy）
     └─ 結果を Summary と Security タブに出す（弱点があっても止めない。人が必ず確かめる）
   ↓（C 章で足す）ECR に登録 → ROSA にデプロイ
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
│   ├── validate.ts   … 入力のチェック（単体テストの対象）
│   ├── db.ts         … データベースへの接続
│   └── migrate.ts    … テーブルを作る
├── db/schema.sql     … テーブルの設計図
├── test/
│   ├── unit/validate.test.ts … 単体テスト（DB を使わない）
│   └── functional/
│       ├── global-setup.ts … テスト用 DB の準備
│       ├── setup.ts        … テスト用 DB に切り替える
│       └── tasks.test.ts   … 機能テスト（API を通しで確かめる）
├── .github/workflows/
│   ├── ci.yml        … 単体テスト・機能テスト（② push / ③ PR）、セキュリティテスト（③ PR のみ）
│   ├── codeql.yml    … コードスキャン（CodeQL）
│   └── release.yml   … タグ付け（⑤ テスト・CodeQL → イメージ → Trivy）
├── openapi.yaml      … API の説明書（セキュリティテストの ZAP が読む）
├── vitest.config.ts
├── Dockerfile        … アプリのイメージの作り方
├── .dockerignore
├── compose.yaml      … app と db をまとめて動かす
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
- ターミナルは、Windows Terminal で **PowerShell 7**（`pwsh`）を開いて使ってください。古い Windows PowerShell 5.1 だと、日本語を API に送ったときに文字化けすることがあります（[13-13](#13-13-api-に送った日本語が文字化けする)）
- Docker Desktop は、WSL 2 を使う設定（初期設定のまま）で動かします

ほかに、次のものが必要です。
- GitHub のアカウント（`gh auth login` でログイン済み）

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
| `port = 3100` | ほかのツール（Docker Desktop がよく使う 3000 など）とぶつからない番号にする |
| `/health` | サーバーが元気かを確かめる入口。コンテナのヘルスチェックでも使う |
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

今まで手で1つずつ確かめていたことを、**コマンド1つで全部確かめられる**ようにします。GitHub Actions で「テストが通ったときだけマージできる」ようにするための準備でもあります（9章）。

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
ここまでは、**人が結果を見て直す**段階です。次の B3・B4 で、テストとコードスキャンを GitHub Actions で自動にし、問題があればマージできないようにします。

---

## 9. B3：テストを分けて、GitHub Actions で動かす（CI）

テストとコードスキャンを、**GitHub Actions**（GitHub のサーバーで動く CI）で自動にします。PC を閉じていても動き、結果は PR の画面に ✅ / ❌ で出ます。

### テストを動かすタイミング（この章と 10章で作るもの）
| # | タイミング | 動くもの | 失敗したとき |
|---|---|---|---|
| ① | ローカル（feature ブランチで作業中） | **単体テスト**（`npm run test:unit`） | 止めない。直すまで作業を続けてよい |
| ② | feature ブランチへの push | **単体テスト・機能テスト**（GitHub Actions）、CodeQL | そのジョブの残りのステップは動かない。push そのものは完了する |
| ③ | main 向けのプルリクエスト（PR） | **単体テスト・機能テスト**（main に仮マージした状態で）、CodeQL、セキュリティテスト（ZAP、10-5 で追加） | ❌ があると**マージできない**（ZAP は止めない。⚠ の知らせを出す） |
| ④ | マージ（main への push） | テストは動かさない（③と同じ中身のため）。CodeQL だけ動く | — |
| ⑤ | タグ付け（`v1.0.0` など） | タグの確認 → テスト ＋ CodeQL → イメージ作成 → **イメージスキャン**（Trivy） | テストが失敗したらイメージを作らない。スキャンで弱点が見つかっても**止めない**（結果を必ず人が見る） |

| テストの種類 | 中身 | データベース |
|---|---|---|
| **単体テスト**（`test/unit/`） | 1つの関数だけを確かめる（例：id や title のチェック） | 使わない。数秒で終わる |
| **機能テスト**（`test/functional/`） | API を通しで呼んで確かめる（5章で作った 27件） | テスト用の DB を使う |

### 9-1. テストを単体テストと機能テストに分ける
**① ブランチを作る**
```powershell
cd $HOME\task-api
git switch main
git pull
git switch -c split-tests
```

**② 入力のチェックを、別のファイルに分ける**（データベースを使わない部分だけを取り出すと、単体テストができる）
```powershell
code src/validate.ts
```
```ts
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
```

**③ `src/tasks.ts` を直す**
```powershell
code src/tasks.ts
```
- `import { pool } from "./db.js";` の行の**下**に1行足す
  ```ts
  import { parseId, isValidTitle } from "./validate.js";
  ```
- `// id が「1以上の整数」なら…` から、`isValidTitle` の関数の終わりの `}` までを**消す**（`// ---------- 一覧：GET /tasks ----------` の行は残す）

**④ 今のテストを「機能テスト」のフォルダに移す**
```powershell
New-Item -ItemType Directory -Force test\unit, test\functional | Out-Null
git mv test/tasks.test.ts test/global-setup.ts test/setup.ts test/functional/
code test/functional/tasks.test.ts
```
上の方の2行を、フォルダが1段深くなった分だけ直します（`../` → `../../`）。
```ts
import { app } from "../../src/app.js";
import { pool } from "../../src/db.js";
```

**⑤ 単体テストを書く**
```powershell
code test/unit/validate.test.ts
```
```ts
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

  it("文字列でなければ false", () => {
    expect(isValidTitle(123)).toBe(false);
    expect(isValidTitle(null)).toBe(false);
    expect(isValidTitle(undefined)).toBe(false);
  });
});
```

**⑥ `vitest.config.ts` を書き換える**（中身を全部置き換え）
```ts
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
```

**⑦ `package.json` にコマンドを2つ足す**（`"test": "vitest run",` の行の**下**）
```json
    "test:unit": "vitest run --project unit",
    "test:functional": "vitest run --project functional",
```

**⑧ 確かめる**
```powershell
npx tsc --noEmit
npm run test:unit
npm test
```
| コマンド | 期待する表示 |
|---|---|
| `npx tsc --noEmit` | 何も出ない |
| `npm run test:unit` | `Tests  9 passed (9)`（DB が止まっていても動く） |
| `npm test` | `Tests  36 passed (36)`（単体 9 ＋ 機能 27。`db` コンテナが動いていること） |

### 9-2. CI のワークフロー `.github/workflows/ci.yml` を作る
```powershell
New-Item -ItemType Directory -Force .github\workflows | Out-Null
code .github/workflows/ci.yml
```
```yaml
# ② feature ブランチへの push と、③ main 向けのプルリクエストで動く CI
# （⑤ タグ付けのときも、release.yml から呼ばれて同じテストが動く）
# 失敗したら ❌ になり、そのジョブの残りのステップは動かない（push や PR そのものは完了する）
name: CI

on:
  push:
    branches-ignore: [main] # main への push（マージ）では動かさない（③と同じ中身のため）
  pull_request:
    branches: [main] # main に仮マージした状態でテストする
  workflow_call: # release.yml から呼び出せるようにする

# このワークフローには、コードを読む権限だけを渡す
permissions:
  contents: read

jobs:
  unit-test:
    name: 単体テスト
    runs-on: ubuntu-24.04
    steps:
      - name: コードを取ってくる
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1

      - name: Node.js を用意する
        uses: actions/setup-node@8fccf151e3ba8038c300f83b40c8fd1e94f9c5ce # v7.2.0
        with:
          node-version: 24
          cache: npm

      - name: 部品をインストール
        run: npm ci

      - name: 単体テスト
        run: npm run test:unit

  functional-test:
    name: 機能テスト
    runs-on: ubuntu-24.04
    # テスト用の PostgreSQL を、このジョブの間だけ動かす（終わったら消える）
    services:
      db:
        image: public.ecr.aws/docker/library/postgres:17-alpine
        env:
          POSTGRES_USER: taskapp
          # CI の中だけで使い捨てる DB のパスワード（外からはつながらないので、本物の秘密ではない）
          POSTGRES_PASSWORD: ci-only-password
          POSTGRES_DB: taskdb
        ports:
          - 5432:5432
        # healthy になるまで待ってから、ステップを始める
        options: >-
          --health-cmd "pg_isready -U taskapp -d taskdb"
          --health-interval 5s
          --health-timeout 3s
          --health-retries 10
    env:
      TEST_DATABASE_URL: postgres://taskapp:ci-only-password@localhost:5432/taskdb_test
    steps:
      - name: コードを取ってくる
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1

      - name: Node.js を用意する
        uses: actions/setup-node@8fccf151e3ba8038c300f83b40c8fd1e94f9c5ce # v7.2.0
        with:
          node-version: 24
          cache: npm

      - name: 部品をインストール
        run: npm ci

      - name: 型チェックとビルド
        run: npm run build

      - name: 機能テスト
        run: npm run test:functional
```

| 部分 | 意味 |
|---|---|
| `push: branches-ignore: [main]` | ② feature ブランチへの push で動く。main への push（④）では動かない |
| `pull_request: branches: [main]` | ③ main 向けの PR で動く。GitHub は、**main に仮マージした状態**のコードでテストする |
| `workflow_call` | ⑤ のタグ付け（10章の `release.yml`）から、同じテストを呼び出せるようにする |
| `permissions: contents: read` | ワークフローには、コードを読む権限だけを渡す |
| `uses: ...@3d3c42e...` | 部品（アクション）を、バージョン名ではなく**コミット番号で固定**する。あとで誰かがバージョン名の付け先を差し替えても、書き換えられたものを取り込まない |
| `services: db` | このジョブの間だけ動く、使い捨ての PostgreSQL。`.env` がなくても機能テストが動く |
| `POSTGRES_PASSWORD: ci-only-password` | CI の中だけの使い捨てのパスワード。外からはつながらないので、本物の秘密ではない（**自分の `.env` のパスワードは書かない**） |
| ジョブが2つ | 「単体テスト」と「機能テスト」は**同時に**動く。どちらかが ❌ なら、PR はマージできない（9-4） |

> 💡 9-1 で作った `test/functional/global-setup.ts` と `setup.ts` は、`.env` がなければ環境変数（`TEST_DATABASE_URL`）を使う作りになっているので、そのまま CI で動きます。

### 9-3. push して PR を作り、結果を見る
```powershell
git add -A .github src test vitest.config.ts package.json
git commit -m "単体テストと機能テストを分け、GitHub Actions の CI を追加"
git push -u origin split-tests
gh pr create --base main --title "単体テストと機能テストを分け、CI を追加" --body "単体テストと機能テストを GitHub Actions で動かす"
```

push（②）と PR（③）の両方で CI が動きます。ターミナルで見るときは、次のコマンドを使います。
| やりたいこと | コマンド（task-api のフォルダで実行） |
|---|---|
| 今動いているものを、終わるまで見張る | `gh run watch`（いくつかあるときは、矢印キーで選んで Enter） |
| 最近の実行の一覧 | `gh run list` |
| 結果（ジョブとステップの ✅ / ❌） | `gh run view` |
| ログ全部 | `gh run view --log` |
| 失敗したステップのログだけ | `gh run view --log-failed` |
| ブラウザで開く | `gh run view --web` |

PR の画面に「CI / 単体テスト」「CI / 機能テスト」の ✅ が付けば OK です（1分ほど）。

### 9-4. main を守るルール（ルールセット）を作る
task-api の「**Settings**」→「**Rules**」→「**Rulesets**」→「**New ruleset**」→「**New branch ruleset**」で、次のように設定して「**Create**」を押します。

| 項目 | 設定 |
|---|---|
| Ruleset Name | `main を守る` |
| Enforcement status | **Active** |
| Target branches | 「**Add target**」→「**Include default branch**」 |
| Restrict deletions | ✅（最初から付いている） |
| Block force pushes | ✅（最初から付いている） |
| Require a pull request before merging | ✅。Required approvals は **0**（1人のときは、自分の PR を自分で承認できないため。メンバーが増えたら 1 にする） |
| Require status checks to pass | ✅。「**Require branches to be up to date before merging**」にも ✅。「**Add checks**」で `単体テスト` と `機能テスト` を選ぶ（どちらも **GitHub Actions** のもの） |

| 設定 | 理由 |
|---|---|
| main への直接の push を禁止 | 変更は必ず PR を通し、③のテストを受けてから入れるため |
| up to date（main の最新を取り込む）を必須 | ④でテストを動かさないため。別の PR が先にマージされたら、その変更を取り込んで③をもう一度動かさないとマージできない（PR の画面の「**Update branch**」を押す） |

> 💡 `単体テスト` と `機能テスト` は、一度でもその名前のジョブが動いた後でないと、候補に出ません（9-3 で動かしてから設定する）。
>
> 💡 ルールセットは、公開リポジトリなら無料で使えます。

この後は、`main` に直接 push すると `GH013: Repository rule violations` で断られます。**この手順書の直しも含めて、変更はいつも「ブランチ → PR → ✅ → マージ」で入れます。**

9-3 の PR に ✅ が付いていれば、マージします。
```powershell
gh pr merge --merge --delete-branch
git switch main
git pull
```

### 9-5. わざと失敗する PR で、マージできないことを確かめる
```powershell
git switch -c try-fail-test
```
`test/functional/tasks.test.ts` の、最初の `expect(res.status).toBe(200);` を `toBe(418)` に変えて保存し、push して PR を作ります。
```powershell
git add test/functional/tasks.test.ts
git commit -m "確認用：わざとテストを失敗させる（マージしない）"
git push -u origin try-fail-test
gh pr create --base main --title "【確認用・マージしない】テストが失敗する PR" --body "確認後に閉じます"
```
「機能テスト」が ❌ になり、マージボタンが押せないことを確かめます（`gh pr merge` を実行しても `the base branch policy prohibits the merge` と断られます）。確かめたら、マージせずに閉じます。PR の番号の代わりに、ブランチ名を指定します。
```powershell
gh pr close try-fail-test --delete-branch
```
PR を閉じてブランチを消し、自動で `main` に戻ります（`✓ Deleted branch try-fail-test and switched to branch main`）。

---

## 10. B4：CodeQL とタグ付け（リリース）

| 手順 | 内容 |
|---|---|
| 10-1 | CodeQL を「高度な設定」に切り替え、② の feature ブランチへの push でも動かす。問題があればマージできないようにする |
| 10-2 | イメージの弱点を Trivy で調べて、`Dockerfile` を直す |
| 10-3 | ⑤ タグ付けのワークフロー `release.yml` を作る |
| 10-4 | タグを付けて確かめる |
| 10-5 | ③ の PR で、セキュリティテスト（OWASP ZAP）を動かす |
| 10-6 | ZAP が見つけた弱点を直す |

### 10-1. CodeQL を「高度な設定」に切り替える
8章で有効にした CodeQL の「初期設定（Default）」は、**main への push と main 向けの PR でしか動きません**。② の feature ブランチへの push でも動かすために、ワークフローのファイルで動かす「高度な設定（Advanced）」に切り替えます。

**① ブランチを作り、`codeql.yml` を作る**
```powershell
git switch main
git pull
git switch -c codeql-and-release
code .github/workflows/codeql.yml
```
```yaml
# コードスキャン（CodeQL）
# ② すべてのブランチへの push、③ main 向けのプルリクエスト、毎週1回の定期検査で動く
# （main への push でも動かす。main の結果が「比べる元」になり、Security タブの一覧が正しくなるため）
# ⑤ タグ付けのときも、release.yml から呼ばれて同じ検査が動く
name: CodeQL

on:
  push:
    branches: ["**"]
  pull_request:
    branches: [main]
  schedule:
    - cron: "0 18 * * 0" # 毎週月曜 3:00（日本時間）
  workflow_call: # release.yml から呼び出せるようにする

permissions:
  contents: read

jobs:
  analyze:
    name: Analyze (javascript-typescript)
    runs-on: ubuntu-24.04
    permissions:
      contents: read
      security-events: write # 検査結果を GitHub に登録するため
    steps:
      - name: コードを取ってくる
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1

      - name: CodeQL を準備する
        uses: github/codeql-action/init@915412ff23e8b7659517e607487dbeae018f2934 # v4.39.5
        with:
          languages: javascript-typescript
          build-mode: none # JavaScript / TypeScript はビルドしなくても検査できる

      - name: CodeQL で検査する
        uses: github/codeql-action/analyze@915412ff23e8b7659517e607487dbeae018f2934 # v4.39.5
        with:
          category: "/language:javascript-typescript"
```

**② 初期設定を止める**（先に止めないと、`codeql.yml` の結果を GitHub が受け付けません）

「**Settings**」→「**Advanced Security**」→「**CodeQL analysis**」の「**…**」→「**Disable CodeQL**」を押します。

**③ 問題があればマージできないようにする**

「**Settings**」→「**Rules**」→「**Rulesets**」→ 9-4 の「`main を守る`」を開き、「**Require code scanning results**」に ✅ を入れて、「**Add tool**」で `CodeQL` を選びます。

| 項目 | 設定 |
|---|---|
| Security alerts | **All**（深刻度に関係なく、1件でも見つかったら止める） |
| Alerts | **All** |

「**Save changes**」を押します。

### 10-2. イメージの弱点を調べて、`Dockerfile` を直す
6章で作ったイメージ（`task-api-app`）を、**Trivy**（無料のイメージスキャナー）で調べます。Trivy は PC に入れず、コンテナで動かします。
```powershell
docker compose build app
docker run --rm -v /var/run/docker.sock:/var/run/docker.sock -v trivy-cache:/root/.cache/ public.ecr.aws/aquasecurity/trivy:0.77.0 image --quiet --scanners vuln --table-mode detailed --exit-code 1 --severity HIGH,CRITICAL --ignore-unfixed task-api-app
```
初回は、弱点のデータベースを取ってくるので 3 分ほどかかります（2 回目からは `trivy-cache` に取っておいたものを使うので速い）。

2026-12-02 に試したときは、次の **5 件**が見つかりました（弱点は毎日新しく見つかるので、件数や中身は日によって変わります）。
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
| `tar` | イメージに最初から入っている **npm の中**の部品 | アプリを動かすのに npm は使わないので、npm ごと消す |

**自分で書いたコードや、`package.json` に書いた部品（express など）には、弱点はありません。** 見つかったのは、元にしたイメージの部品です。

| 部分 | 意味 |
|---|---|
| `-v /var/run/docker.sock:...` | PC の Docker にあるイメージを、Trivy から見えるようにする |
| `--scanners vuln` / `--table-mode detailed` | 部品の弱点だけを調べ、見つかったものの表だけを出す |
| `--severity HIGH,CRITICAL` | 深刻度が高いものだけを数える |
| `--ignore-unfixed` | 直った版がまだないものは数えない |
| `--exit-code 1` | 1 件でも見つかったら、終了コード 1 にする |

`Dockerfile` を直します。
```powershell
code Dockerfile
```
後半（2段目）の `RUN npm ci --omit=dev && npm cache clean --force` の行の**下**に足します。
```dockerfile

# OS の部品を最新にして、動かすのに使わない npm を消す（イメージスキャンで見つかる弱点を減らす）
RUN apk upgrade --no-cache \
 && rm -rf /usr/local/lib/node_modules/npm /usr/local/bin/npm /usr/local/bin/npx
```
> ⚠️ 必ず `npm ci --omit=dev` の**後**に置きます。先に npm を消すと、部品を入れられなくなります。アプリは `node dist/index.js` で動くので、npm がなくても動きます。

作り直して、もう一度調べます（上の `docker compose build app` と `docker run ...` をもう一度実行）。表が出ずに終わり、`echo $LASTEXITCODE` が `0` なら OK です。

### 10-3. タグ付けのワークフロー `release.yml` を作る
```powershell
code .github/workflows/release.yml
```
```yaml
# ⑤ タグ（v1.0.0 など）を付けたときに動く
# タグの確認 → テスト・コードスキャン（同時に動く）→ イメージを作る → イメージスキャン →（E4 で）ECR に登録
# タグが main のコミットに付いていなければ、何もしないで止める
# コードスキャン（CodeQL）の結果は Security タブに出る（イメージを作るかどうかには使わない）
# テストが失敗したら、イメージは作らない（登録もしない）
# イメージスキャンで弱点が見つかっても止めない。結果は必ず人が確認する
name: Release

on:
  push:
    tags: ["v*"]

permissions:
  contents: read

jobs:
  check-tag:
    name: タグの確認
    runs-on: ubuntu-24.04
    steps:
      - name: コードを取ってくる（main の履歴も）
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          fetch-depth: 0 # 履歴を全部取ってくる（main のコミットの一覧を作るため）

      - name: タグが main のコミットに付いているか確かめる
        run: |
          # main の「本線」のコミット（マージのコミットなど）の一覧を作り、その中にタグのコミットがあるか探す
          git rev-list --first-parent origin/main > main-commits.txt
          if grep -qx "$GITHUB_SHA" main-commits.txt; then
            echo "✅ $GITHUB_REF_NAME は main のコミット（${GITHUB_SHA:0:7}）に付いています"
          else
            echo "::error title=タグの確認::$GITHUB_REF_NAME が main のコミットに付いていません。main にマージした後のコミットにタグを付けてください"
            exit 1
          fi

  tests:
    name: テスト
    needs: check-tag # タグが main のコミットに付いているときだけ動く
    uses: ./.github/workflows/ci.yml # 単体テストと機能テスト（ci.yml と同じもの）

  codeql:
    name: コードスキャン
    needs: check-tag # タグが main のコミットに付いているときだけ動く
    permissions:
      contents: read
      security-events: write # 検査結果を Security タブに登録するため
    uses: ./.github/workflows/codeql.yml # CodeQL（codeql.yml と同じもの）

  image:
    name: イメージ作成とスキャン
    needs: tests # テストがすべて成功したときだけ動く
    runs-on: ubuntu-24.04
    permissions:
      contents: read
      security-events: write # スキャン結果を Security タブに登録するため
    env:
      IMAGE: task-api-app:${{ github.ref_name }} # 例: task-api-app:v1.0.0
    steps:
      - name: コードを取ってくる
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1

      - name: コンテナのイメージを作る
        run: docker build -t "$IMAGE" .

      - name: イメージスキャン（Trivy）
        id: scan
        continue-on-error: true # 弱点が見つかっても、次のステップへ進む
        run: |
          status=0
          {
            echo "## イメージスキャン（Trivy）の結果：$IMAGE"
            echo '```'
            docker run --rm \
              -v /var/run/docker.sock:/var/run/docker.sock \
              -v "$RUNNER_TEMP/trivy-cache:/root/.cache/" \
              public.ecr.aws/aquasecurity/trivy:0.77.0 \
              image --quiet --scanners vuln --table-mode detailed \
              --exit-code 1 --severity HIGH,CRITICAL --ignore-unfixed \
              "$IMAGE" || status=$? # 弱点があると 1 になる（ここでは止めずに覚えておく）
            echo '```'
          } > scan-result.md
          cat scan-result.md >> "$GITHUB_STEP_SUMMARY" # 実行結果のページに表を出す
          cat scan-result.md
          exit $status

      - name: 弱点が見つかったことを知らせる
        if: steps.scan.outcome == 'failure'
        run: echo "::warning title=イメージスキャン::深刻度の高い弱点が見つかりました。実行結果のページ（Summary）と Security タブを必ず確認してください"

      - name: スキャン結果を SARIF 形式で作る
        run: |
          docker run --rm \
            -v /var/run/docker.sock:/var/run/docker.sock \
            -v "$RUNNER_TEMP/trivy-cache:/root/.cache/" \
            -v "$PWD:/work" \
            public.ecr.aws/aquasecurity/trivy:0.77.0 \
            image --quiet --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed \
            --format sarif --output /work/trivy.sarif \
            "$IMAGE"

      - name: スキャン結果を Security タブに登録する
        uses: github/codeql-action/upload-sarif@915412ff23e8b7659517e607487dbeae018f2934 # v4.39.5
        with:
          sarif_file: trivy.sarif
          category: trivy-image

      # E4 で、ここに「ECR にログイン → イメージを登録」のステップを足す
```

| ジョブ | 内容 |
|---|---|
| タグの確認 | タグが **main の本線のコミット**（マージのコミットなど）に付いているか確かめる。PR のブランチのコミットに付けたタグなら、ここで止める |
| テスト | `ci.yml` を呼び出して、単体テストと機能テストを動かす。失敗したら、次のジョブは動かない |
| コードスキャン | `codeql.yml` を呼び出して、タグのコミットを CodeQL で検査する。「テスト」と同時に動く。結果は Security タブに出る（イメージを作るかどうかには使わない） |
| イメージ作成とスキャン | イメージを作り、Trivy で調べる。弱点が見つかっても**止めない**。結果は、実行結果のページ（Summary）の表と、「**Security**」→「**Code scanning**」に出る（`trivy-image` の印つき）。見つかったときは ⚠ の知らせも出る |

| 書き方 | 理由 |
|---|---|
| `status=0` ／ `\|\| status=$?` | GitHub のシェルは、1つのコマンドが失敗した時点でステップを止める。弱点があっても表を Summary に書き出せるように、終了コードをいったん覚えておく |
| `> main-commits.txt` してから `grep` | `git rev-list ... \| grep -q` とパイプでつなぐと、GitHub のシェルの設定（`pipefail`）で、見つかっても「失敗」扱いになることがある |
| `security-events: write` | スキャンの結果を Security タブに登録するための権限。このジョブ（と「コードスキャン」）だけに渡す |
| `workflow_call`（`codeql.yml`） | `release.yml` から、同じ CodeQL の検査を呼び出せるようにする |

> 💡 ここで作ったイメージは、まだどこにも登録しません。クラウド（ECR）への登録と、ROSA へのデプロイ（人の承認つき）は、C 章で足します。

push して PR を作り、✅ を確かめてからマージします。
```powershell
git add .github/workflows/codeql.yml .github/workflows/release.yml Dockerfile
git commit -m "CodeQL を高度な設定にし、タグ付けのワークフローを追加"
git push -u origin codeql-and-release
gh pr create --base main --title "CodeQL とタグ付けのワークフロー" --body "CodeQL を高度な設定にし、タグ付けでテストとイメージスキャンを動かす"
```
PR の画面に「CI / 単体テスト」「CI / 機能テスト」「CodeQL / Analyze (javascript-typescript)」の ✅ が付き、「Code scanning results / CodeQL」でも問題 0 件と出れば OK です。
```powershell
gh pr merge --merge --delete-branch
git switch main
git pull
```

### 10-4. タグを付けて確かめる
**マージした後の main で**タグを付けます。
```powershell
git switch main
git pull
git tag -a v1.0.0 -m "v1.0.0"
git push origin v1.0.0
```
`gh run watch` で「Release」を選ぶと、「タグの確認」→「テスト / 単体テスト」「テスト / 機能テスト」「コードスキャン / Analyze (javascript-typescript)」（同時に動く）→「イメージ作成とスキャン」の順に動くのが見えます。「テスト / セキュリティテスト（ZAP）」は、10-5 で足した後も、タグのときは動きません（skipped）。

| 確かめる場所 | 期待する結果 |
|---|---|
| 「Actions」→ Release の実行 → Summary | 「イメージスキャン（Trivy）の結果」の表（10-2 で直していれば、表は空） |
| 「Security」→「Code scanning」 | Tool で `Trivy` を選ぶと、`refs/tags/v1.0.0` の結果が出る（弱点がなければ 0 件） |
| 「Security」→「Code scanning」 | Tool で `CodeQL` を選ぶと、`refs/tags/v1.0.0` の検査結果が出る（問題がなければ 0 件） |

> ⚠️ PR のブランチにいるままタグを付けると、「タグの確認」で ❌ になって止まります。タグは必ず `git switch main` → `git pull` の後に付けます。一度 push したタグは、付け直さずに次の番号（`v1.0.1` など）を使います。

### 10-5. ③ の PR で、セキュリティテスト（OWASP ZAP）を動かす
**OWASP ZAP**（無料のセキュリティテストツール）で、**動いているアプリを外から攻撃して**弱点を探します（DAST）。CodeQL が「コードを読んで」探すのに対して、ZAP は「実際にリクエストを送って」応答を調べるので、見つかる弱点の種類が違います。

| 決めごと | 内容 |
|---|---|
| いつ動くか | ③ main 向けの PR のときだけ（② の push、⑤ のタグでは動かない） |
| 何を調べるか | `openapi.yaml`（API の説明書）に書いた URL すべて。SQL インジェクション、サーバーエラー、足りないヘッダーなど |
| 見つかったら | **止めない**。⚠ の知らせを出し、結果を Summary とレポート（zap-report）に出す。**人が必ず確認する** |
| マージの判定 | 使わない（ルールセットの必須チェックには入れない） |

**① ブランチを作る**
```powershell
git switch main
git pull
git switch -c security-test
```

**② API の説明書 `openapi.yaml` を作る**（ZAP は、これを読んでどこを攻撃するかを決めます）
```powershell
code openapi.yaml
```
```yaml
# task-api の API の説明書（OpenAPI 形式）
# セキュリティテスト（OWASP ZAP）が、どの URL にどんなデータを送ればよいかを、ここから読み取る
# API を増やしたり変えたりしたら、ここも直す
openapi: 3.0.3
info:
  title: task-api
  version: "1.2"
servers:
  - url: http://localhost:3100 # CI の中で起動したアプリ
paths:
  /health:
    get:
      summary: サーバーとデータベースが動いているか確かめる
      responses:
        "200":
          description: 動いている
        "503":
          description: データベースにつながらない
  /tasks:
    get:
      summary: タスクの一覧
      responses:
        "200":
          description: タスクの一覧
          content:
            application/json:
              schema:
                type: array
                items:
                  $ref: "#/components/schemas/Task"
    post:
      summary: タスクを登録する
      requestBody:
        required: true
        content:
          application/json:
            schema:
              type: object
              required: [title]
              properties:
                title:
                  type: string
                  minLength: 1
                  maxLength: 200
                  example: 牛乳を買う
      responses:
        "201":
          description: 登録した
          content:
            application/json:
              schema:
                $ref: "#/components/schemas/Task"
        "400":
          description: 入力が正しくない
  /tasks/{id}:
    parameters:
      - name: id
        in: path
        required: true
        schema:
          type: integer
          minimum: 1
          example: 1
    get:
      summary: タスクを1件取得する
      responses:
        "200":
          description: タスク
          content:
            application/json:
              schema:
                $ref: "#/components/schemas/Task"
        "400":
          description: id が正しくない
        "404":
          description: 見つからない
    patch:
      summary: タスクを更新する
      requestBody:
        required: true
        content:
          application/json:
            schema:
              type: object
              properties:
                title:
                  type: string
                  minLength: 1
                  maxLength: 200
                  example: 牛乳を2本買う
                done:
                  type: boolean
                  example: true
      responses:
        "200":
          description: 更新した
          content:
            application/json:
              schema:
                $ref: "#/components/schemas/Task"
        "400":
          description: 入力が正しくない
        "404":
          description: 見つからない
    delete:
      summary: タスクを削除する
      responses:
        "204":
          description: 削除した
        "400":
          description: id が正しくない
        "404":
          description: 見つからない
components:
  schemas:
    Task:
      type: object
      properties:
        id:
          type: integer
        title:
          type: string
        done:
          type: boolean
        created_at:
          type: string
          format: date-time
        updated_at:
          type: string
          format: date-time
```
> 💡 API を増やしたり変えたりしたら、`openapi.yaml` も直します。書いていない URL は ZAP に調べてもらえません。

**③ アクセス回数の上限を、CI の中だけ変えられるようにする**

ZAP は短い時間に数百回アクセスするので、5章で入れた「1分間に100回まで」の制限にすぐ引っかかり、ほとんど調べられません。`src/app.ts` の `rateLimit` の部分を、次のように直します。
```powershell
code src/app.ts
```
直す前：
```typescript
// （たくさんアクセスして、サーバーやデータベースを止める攻撃を防ぐ）
app.use(
  rateLimit({
    windowMs: 60 * 1000, // 数える期間：1分
    limit: 100, // その期間に許す回数
```
直した後：
```typescript
// （たくさんアクセスして、サーバーやデータベースを止める攻撃を防ぐ）
// CI のセキュリティテスト（ZAP）は短い時間にたくさんアクセスするので、
// そのときだけ環境変数 RATE_LIMIT_PER_MINUTE で回数を増やす（ふだんは設定しない）
app.use(
  rateLimit({
    windowMs: 60 * 1000, // 数える期間：1分
    limit: Number(process.env.RATE_LIMIT_PER_MINUTE) || 100, // その期間に許す回数
```
> 💡 `RATE_LIMIT_PER_MINUTE` を設定しなければ、今までどおり 100回です。`.env` や `compose.yaml` には書きません。

**④ `ci.yml` にジョブを足す**
```powershell
code .github/workflows/ci.yml
```
先頭のコメントの3行目の下に、1行足します。
```yaml
# 失敗したら ❌ になり、そのジョブの残りのステップは動かない（push や PR そのものは完了する）
# ③ のプルリクエストのときだけ、セキュリティテスト（OWASP ZAP）も動く
```
ファイルのいちばん下（「機能テスト」のステップの後）に、次のジョブを足します。字下げ（`security-test:` の前の空白2つ）を、`unit-test:` と `functional-test:` にそろえます。
```yaml
  # ③ main 向けのプルリクエストのときだけ動く（②の push や、⑤のタグのときは動かない）
  # アプリを起動して、OWASP ZAP で外から攻撃してみる（DAST）
  # 弱点が見つかっても止めない（⚠ の知らせを出す）。結果は必ず人が確認する
  security-test:
    name: セキュリティテスト（ZAP）
    if: github.event_name == 'pull_request'
    runs-on: ubuntu-24.04
    # アプリが使う PostgreSQL を、このジョブの間だけ動かす（終わったら消える）
    services:
      db:
        image: public.ecr.aws/docker/library/postgres:17-alpine
        env:
          POSTGRES_USER: taskapp
          # CI の中だけで使い捨てる DB のパスワード（外からはつながらないので、本物の秘密ではない）
          POSTGRES_PASSWORD: ci-only-password
          POSTGRES_DB: taskdb
        ports:
          - 5432:5432
        options: >-
          --health-cmd "pg_isready -U taskapp -d taskdb"
          --health-interval 5s
          --health-timeout 3s
          --health-retries 10
    env:
      DATABASE_URL: postgres://taskapp:ci-only-password@localhost:5432/taskdb
      PORT: "3100"
      RATE_LIMIT_PER_MINUTE: "100000" # ZAP はたくさんアクセスするので、このジョブの中だけ回数を増やす
      ZAP_IMAGE: ghcr.io/zaproxy/zaproxy:2.17.0@sha256:9624669db72f54d86c4b46a7064518bd9bf79d8c61a4c31befa9923489f328af
    steps:
      - name: コードを取ってくる
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1

      - name: Node.js を用意する
        uses: actions/setup-node@8fccf151e3ba8038c300f83b40c8fd1e94f9c5ce # v7.2.0
        with:
          node-version: 24
          cache: npm

      - name: 部品をインストール
        run: npm ci

      - name: ビルド
        run: npm run build

      - name: アプリを起動する
        run: |
          node dist/migrate.js # テーブルを作る
          nohup node dist/index.js > app.log 2>&1 &
          # /health が答えるまで待つ（最大30秒）
          for i in $(seq 1 30); do
            if curl -fsS http://localhost:3100/health; then echo; echo "✅ アプリが起動しました"; exit 0; fi
            sleep 1
          done
          echo "::error title=アプリの起動::30秒たってもアプリが起動しませんでした"
          cat app.log
          exit 1

      - name: セキュリティテスト（OWASP ZAP の API スキャン）
        id: zap
        continue-on-error: true # 弱点が見つかっても、次のステップへ進む
        run: |
          # ZAP のコンテナが結果を書き込めるフォルダを作り、API の説明書（openapi.yaml）を入れる
          mkdir -p zap && chmod 777 zap
          cp openapi.yaml zap/
          status=0
          docker run --rm --network host -v "$PWD/zap:/zap/wrk:rw" "$ZAP_IMAGE" \
            zap-api-scan.py -t /zap/wrk/openapi.yaml -f openapi \
            -r zap-report.html -w zap-report.md || status=$?
          # 終わりの番号の意味：0 = 問題なし、1 = FAIL あり、2 = WARN あり、3 = ZAP 自体のエラー
          {
            echo "## セキュリティテスト（OWASP ZAP）の結果"
            if [ -f zap/zap-report.md ]; then cat zap/zap-report.md; else echo "レポートが作られませんでした（終わりの番号：$status）"; fi
          } >> "$GITHUB_STEP_SUMMARY" # 実行結果のページに出す
          echo "status=$status" >> "$GITHUB_OUTPUT"
          exit $status

      - name: 弱点が見つかったことを知らせる
        if: steps.zap.outcome == 'failure'
        run: |
          if [ "${{ steps.zap.outputs.status }}" = "3" ]; then
            echo "::warning title=セキュリティテスト::ZAP がうまく動きませんでした。ログを確認してください"
          else
            echo "::warning title=セキュリティテスト::弱点（FAIL か WARN）が見つかりました。実行結果のページ（Summary）と、レポート（zap-report）を必ず確認してください"
          fi

      - name: レポートを保存する
        if: always()
        uses: actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7.0.2
        with:
          name: zap-report
          path: |
            zap/zap-report.html
            zap/zap-report.md
            app.log
          if-no-files-found: warn
```

| 書き方 | 理由 |
|---|---|
| `if: github.event_name == 'pull_request'` | ③ の PR のときだけ動かす。⑤ で `release.yml` から呼ばれたときも、PR ではないので動かない |
| `ghcr.io/zaproxy/zaproxy:2.17.0@sha256:…` | ZAP のバージョンを、中身の指紋（ダイジェスト）で固定する。同じ番号のまま中身を差し替えられても気づける |
| `zap-api-scan.py -f openapi` | API 用のスキャン。`openapi.yaml` に書いた URL に、攻撃のリクエストを送る |
| `--network host` | ZAP のコンテナから、ランナーで動いているアプリ（`localhost:3100`）に届くようにする |
| `mkdir -p zap && chmod 777 zap` | ZAP のコンテナは別のユーザーで動くので、結果を書き込めるフォルダを用意する |
| 終わりの番号 0〜3 | 0 = 問題なし、1 = FAIL あり、2 = WARN あり、3 = ZAP 自体のエラー。3 のときは「ZAP がうまく動かなかった」と知らせる |
| `actions/upload-artifact` | HTML のレポートとアプリのログを、実行結果に保存する（あとでダウンロードできる） |

**⑤ push して PR を作り、結果を見る**
```powershell
npm run build
git add openapi.yaml src/app.ts .github/workflows/ci.yml
git commit -m "③ の PR でセキュリティテスト（OWASP ZAP）を動かす"
git push -u origin security-test
gh pr create --base main --title "セキュリティテスト（OWASP ZAP）を追加" --body "③ の PR で ZAP の API スキャンを動かす"
```
PR の画面に「CI / セキュリティテスト（ZAP）」が増えます（push のほうの実行では `skipping` と出ます）。終わったら、次を確かめます。

| 確かめる場所 | 期待する結果 |
|---|---|
| 「CI / セキュリティテスト（ZAP）」 | ✅（弱点が見つかっても ✅ のまま。⚠ の知らせが付く） |
| PR の実行の Summary | 「セキュリティテスト（OWASP ZAP）の結果」の表 |
| ログの最後 | この時点では `FAIL-NEW: 0 … WARN-NEW: 3 … PASS: 117` のように、⚠ が 3件出る（次の 10-6 で直す） |

レポート（HTML）は、PR の実行の画面の下の「Artifacts」の `zap-report`、またはコマンドでダウンロードできます。
```powershell
gh run list --workflow ci.yml --event pull_request --limit 1
gh run download <実行の番号> -n zap-report -D zap-report
```
`zap-report/zap/zap-report.html` をブラウザーで開くと、指摘ごとに URL・送った攻撃・応答が見られます。`zap-report/app.log` は、そのときのアプリのログです。

✅ を確かめてからマージします。
```powershell
gh pr merge --merge --delete-branch
git switch main
git pull
```

### 10-6. ZAP が見つけた弱点を直す
10-5 の時点で、ZAP は次の 3件を見つけます。

| ZAP の指摘 | 原因（`app.log` と レポートでわかる） | 直し方 |
|---|---|---|
| A Server Error response code was returned by the server（2件） | ① `/tasks/470288847678943623` のように、**データベースの integer に入らない大きな id** を送ると、PostgreSQL が `out of range for type integer` のエラーを出し、500 になる<br>② title に **見えない文字の NUL（`\u0000`）** が入っていると、PostgreSQL が `invalid byte sequence` のエラーを出し、500 になる | 入力のチェックで、どちらも 400 で断る |
| X-Content-Type-Options Header Missing | 応答に、ブラウザーの「中身の決めつけ」を防ぐヘッダーがない | `nosniff` を付ける |
| Cross-Origin-Resource-Policy Header Missing or Invalid | ほかのサイトから読み込まれるのを制限するヘッダーがない | `same-origin` を付ける |

> 💡 500 の2件は、単体テストでも機能テストでも見つかっていなかった、**本当のバグ**です。

**① ブランチを作る**
```powershell
git switch main
git pull
git switch -c fix-zap-findings
```

**② `src/validate.ts` を直す**（全体を置き換えます）
```powershell
code src/validate.ts
```
```typescript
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
```

**③ `src/app.ts` にヘッダーを付ける**

`app.use(express.json());` の行の下に足します。
```typescript
// どの応答にも、ブラウザーを守るためのヘッダーを付ける
app.use((req, res, next) => {
  res.set("X-Content-Type-Options", "nosniff"); // 中身の種類を、ブラウザーに勝手に決めつけさせない
  res.set("Cross-Origin-Resource-Policy", "same-origin"); // ほかのサイトから読み込ませない
  next();
});
```

**④ テストを足す**

単体テスト `test/unit/validate.test.ts` は、全体を置き換えます。
```powershell
code test/unit/validate.test.ts
```
```typescript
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
```

機能テスト `test/functional/tasks.test.ts` は、3か所を直します。
```powershell
code test/functional/tasks.test.ts
```
1つ目：「POST /tasks（登録）」の `it.each` の表に、1行足します。
```typescript
    ["201文字", "a".repeat(201)],
    ["NUL 文字入り", "a\u0000b"],
```
2つ目：「GET /tasks/:id（1件取得）」の `it.each` に、`"2147483648"` を足します。
```typescript
  it.each(["abc", "1.5", "0", "-1", "2147483648"])("id が「%s」なら 400", async (id) => {
```
3つ目：「そのほか」の最後（`X-Powered-By` のテストの下）に足します。
```typescript
  it("ブラウザーを守るヘッダーを付けている", async () => {
    const res = await request(app).get("/health");
    expect(res.headers["x-content-type-options"]).toBe("nosniff");
    expect(res.headers["cross-origin-resource-policy"]).toBe("same-origin");
  });
```

**⑤ 手元で確かめる**
```powershell
npm run build
npm run test:unit
docker compose up -d db
npm test
```

| コマンド | 期待する結果 |
|---|---|
| `npm run test:unit` | `Tests  12 passed (12)` |
| `npm test` | `Tests  42 passed (42)`（単体 12 ＋ 機能 30） |

**⑥ push して PR を作り、マージする**
```powershell
git add src test
git commit -m "ZAP が見つけた弱点を直す（500 エラー・ヘッダー不足）"
git push -u origin fix-zap-findings
gh pr create --base main --title "ZAP が見つけた弱点を直す" --body "大きすぎる id・NUL 文字を 400 で断り、ヘッダーを2つ付ける"
```
「CI / セキュリティテスト（ZAP）」のログの最後が `FAIL-NEW: 0 … WARN-NEW: 0 … PASS: 119` になり、⚠ の知らせが出なければ OK です。✅ を確かめてからマージします。
```powershell
gh pr merge --merge --delete-branch
git switch main
git pull
```
> 💡 直したものをリリースするときは、10-4 と同じ手順で、次の番号のタグ（`v1.0.1` など）を付けます。

---

## 11. 日常の作業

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

### 変更を入れる流れ
| # | やること | コマンド |
|---|---|---|
| ① | ブランチを作って直し、単体テストを動かす | `git switch -c <ブランチ名>` → `npm run test:unit`（機能テストも見るなら `npm test`） |
| ② | push する（GitHub Actions が動く） | `git push -u origin <ブランチ名>` → `gh run watch` |
| ③ | PR を作る | `gh pr create --base main` → PR の画面で ✅ を確かめる。セキュリティテスト（ZAP）に ⚠ があれば、Summary とレポートを確かめる |
| ④ | マージする | `gh pr merge --merge --delete-branch` → `git switch main` → `git pull` |
| ⑤ | リリースするときだけ、タグを付ける | `git tag -a v1.0.1 -m "v1.0.1"` → `git push origin v1.0.1` → Summary と Security タブを確かめる |

---

## 12. 動作確認チェックリスト
- [ ] `docker compose ps` で、`app` と `db` が `Up ... (healthy)`
- [ ] `/health` が `{"status":"ok","db":"ok"}` を返す
- [ ] タスクの登録・一覧・1件取得・更新・削除ができる
- [ ] 空のタイトル・ない `id`・`abc` のような `id` で、`400` / `404` が返る
- [ ] `npm run test:unit` で 12件、`npm test` で 42件すべて通る（10-6 の後）。テストを実行しても、`taskdb` のデータは消えない
- [ ] `/health` の応答に `RateLimit-Policy` のヘッダーがある
- [ ] GitHub に `.env` がなく、`.env.example` にパスワードが書かれていない
- [ ] コミットのメールアドレスが noreply アドレスになっている
- [ ] 「Security」→「Code scanning」の、開いている指摘が 0 件
- [ ] Dependabot alerts と security updates が有効
- [ ] （B3）feature ブランチに push すると、「CI / 単体テスト」「CI / 機能テスト」「CodeQL」が動く
- [ ] （B3）テストが失敗する PR は ❌ になり、マージできない
- [ ] （B3）`main` に直接 push すると `GH013` で断られる
- [ ] （B3）マージ（main への push）では CI が動かず、CodeQL だけが動く
- [ ] （B4）Trivy のスキャンで、弱点が 0 件。イメージに npm が入っていない（`docker compose exec app sh -c "command -v npm || echo no-npm"` が `no-npm`）
- [ ] （B4）main のコミットにタグを付けると、Release が「タグの確認 → テスト・コードスキャン → イメージ作成とスキャン」まで動き、Summary と Security タブに結果が出る
- [ ] （B4）PR のブランチのコミットに付けたタグは、「タグの確認」で止まる
- [ ] （B4）タグの Release で「コードスキャン」も動き、Security タブに `refs/tags/…` の CodeQL の結果が出る
- [ ] （B4）main 向けの PR で「セキュリティテスト（ZAP）」が動き、`WARN-NEW: 0`（⚠ なし）。push のときは `skipping`
- [ ] （B4）`/tasks/2147483648` と、NUL 文字入りの title で、500 ではなく 400 が返る

---

## 13. トラブルシューティング
13-1〜13-9 は、構築中に実際に起きた問題とその対処です。13-10〜13-12 は起きやすい問題、13-13〜13-16 は Windows で起きやすい問題、13-17 以降は GitHub Actions（B3・B4）に関する問題です。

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

### 13-10. `docker compose up` で `port is already allocated`（5432 番）
- 原因：PC に、別の PostgreSQL（Homebrew などで入れたものや、ほかのプロジェクトのコンテナ）が動いていて、5432 番を使っている
- 対処：そちらを止める。止められない場合は、`compose.yaml` の `"127.0.0.1:5432:5432"` を `"127.0.0.1:5433:5432"` に変え、`.env` の `DATABASE_URL` と `TEST_DATABASE_URL` の `localhost:5432` を `localhost:5433` に変える

### 13-11. `app` が `unhealthy` になる・すぐ止まる
- 対処：`docker compose logs app` でログを見る
  - `❌ DATABASE_URL が設定されていません` / `password authentication failed`：`.env` の `POSTGRES_*` の値を確かめる
  - `ECONNREFUSED 127.0.0.1:5432`：コンテナの中から `localhost` につなごうとしている。`compose.yaml` の `app` の `DATABASE_URL` が `@db:5432` になっているか確かめる
  - DB のパスワードを後から変えた場合：PostgreSQL は、**最初に起動したときの**パスワードを覚えている。データを消してよければ `docker compose down -v` で作り直す

### 13-12. `docker compose exec db psql ...` で `service "db" is not running`
- 原因：DB のコンテナが止まっている、または task-api 以外のフォルダで実行している
- 対処：`cd $HOME\task-api` → `docker compose up -d db` してから実行する

### 13-13. API に送った日本語が文字化けする
- 原因：Windows PowerShell 5.1 の `Invoke-RestMethod` は、本文を UTF-8 で送らないことがある
- 対処：PowerShell 7（`pwsh`）を使う。`-ContentType "application/json; charset=utf-8"` を付ける

### 13-14. `curl -X POST ...` で `パラメーター名 'X' に一致するパラメーターが見つかりません`
- 原因：PowerShell では、`curl` が `Invoke-WebRequest` の別名になっている
- 対処：この手順書のとおり `Invoke-RestMethod` を使う。`curl.exe` を使うこともできるが、JSON の `"` の書き方が PowerShell の版によって変わるので、おすすめしない

### 13-15. `npm` で「このシステムではスクリプトの実行が無効になっている」と出る
- 原因：PowerShell の実行ポリシーで、`npm.ps1` が止められている
- 対処：`Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` を1回実行する

### 13-16. `docker` で `error during connect` / `The system cannot find the file specified`
- 原因：Docker Desktop が起動していない
- 対処：Docker Desktop を起動し、左下が「Engine running」になってから実行する

### 13-17. `git push` が `GH013: Repository rule violations found for refs/heads/main` で断られる
- 原因：9-4 のルールで、`main` への直接の push を禁止しているため（正しい動き）
- 対処：ブランチを作って push し、PR を作る。間違えて `main` でコミットしてしまった場合は、`git switch -c <ブランチ名>` でそのままブランチを作って push し、`main` は `git switch main` → `git reset --hard origin/main` で元に戻す

### 13-18. PR のマージボタンが押せない（`This branch is out-of-date with the base branch`）
- 原因：PR を作った後で、別の PR が main にマージされた。9-4 で「main の最新を取り込む」ことを必須にしているため
- 対処：PR の画面の「**Update branch**」を押す（または `gh pr update-branch`）。main の最新を取り込んだ状態で、③のテストがもう一度動き、✅ になればマージできる

### 13-19. PR のマージボタンが押せない（`Required status checks are expected` / `Waiting for status to be reported`）
- 原因：ルールセットの必須チェックの名前が、ジョブの名前（`name:`）と一致していない。またはワークフローが動いていない
- 対処：`ci.yml` の `name: 単体テスト` / `name: 機能テスト` と、ルールセットの「Require status checks to pass」の名前が同じか確かめる。「Actions」タブで CI が動いたかも確かめる

### 13-20. CI の機能テストで `ECONNREFUSED 127.0.0.1:5432` / `TEST_DATABASE_URL が設定されていません`
- 原因：`ci.yml` の `services: db` の `ports`、または `env: TEST_DATABASE_URL` を書き忘れた・間違えた
- 対処：9-2 の `ci.yml` と見比べる。ユーザー名・パスワード・ポートが、`services` と `TEST_DATABASE_URL` で同じになっているか確かめる

### 13-21. CodeQL のジョブが `CodeQL analyses from advanced configurations cannot be processed when the default setup is enabled` で失敗する
- 原因：CodeQL の「初期設定」が有効なまま、`codeql.yml`（高度な設定）を動かした
- 対処：10-1 ②のとおり、初期設定を止めてから、PR に新しいコミットを push する（または「Re-run jobs」）

### 13-22. タグを付けたのに、Release が「タグの確認」で止まる
- 原因：タグが、main の本線ではないコミット（PR のブランチのコミットなど）に付いている
- 対処：`git switch main` → `git pull` の後でタグを付ける。push 済みのタグは付け直さず、次の番号（`v1.0.1` など）を使う

### 13-23. Release の「イメージスキャン（Trivy）」に ⚠ が付く
- 原因：イメージに、深刻度が高く、直った版がある弱点が見つかった（止めない作りなので、Release そのものは成功する）。`Dockerfile` を変えていなくても、**新しい弱点が見つかると、ある日から出る**ことがある
- 対処：Summary の表の `Library`（部品）と `Fixed Version`（直った版）を見る。OS の部品なら `apk upgrade` が入っているか、npm の部品なら npm を消しているか確かめる（10-2）。元にしたイメージ（`node:24-alpine`）が新しくなっていれば、`docker compose build --pull app` で取り直す

### 13-24. `npm test` が機能テストで失敗する（`ECONNREFUSED` / `28P01`）
- 原因：手元の `db` コンテナが動いていない、または `.env` の `TEST_DATABASE_URL` が違う
- 対処：`docker compose up -d db` を実行してから、もう一度 `npm test`。単体テストだけなら、DB なしで `npm run test:unit` が使える

### 13-25. `gh run watch` で `no runs found` と出る / 何も表示されない
- 原因：task-api 以外のフォルダで実行した、または動いている実行がない
- 対処：`cd $HOME\task-api` してから実行する。終わった実行は `gh run list` → `gh run view <番号>` で見る

### 13-26. 「セキュリティテスト（ZAP）」に ⚠ が付く
- 原因：ZAP が弱点（FAIL か WARN）を見つけた（止めない作りなので、ジョブそのものは ✅ になる）。アプリを変えていなくても、**ZAP の検査項目が増えると、ある日から出る**ことがある
- 対処：Summary の表で指摘の名前を見て、レポート（`zap-report`）の HTML で URL と応答を確かめる。500 が返っているなら、`app.log` にアプリのエラーが出ているので、原因を直す（10-6）。誤検知（本当は問題ないもの）なら、チームで確認したうえで記録しておく

### 13-27. 「セキュリティテスト（ZAP）」が「ZAP がうまく動きませんでした」になる / `PASS` がほとんどない
- 原因：アプリが起動していない、`openapi.yaml` の書き方が間違っている、または `RATE_LIMIT_PER_MINUTE` を書き忘れて、ほとんどの応答が 429（アクセスが多すぎる）になった
- 対処：ログの「アプリを起動する」で `✅ アプリが起動しました` が出ているか確かめる。`openapi.yaml` は 10-5 ② と見比べる。`ci.yml` の `security-test` の `env` に `RATE_LIMIT_PER_MINUTE: "100000"` があるか確かめる
