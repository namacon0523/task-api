# タスク管理API（task-api）構築手順書（Windows版）

> Mac の人は [manual-mac.md](manual-mac.md) を見てください。

TypeScript（Node.js）と PostgreSQL で作った小さなタスク管理 API と、ブラウザで使う画面（React）を、**Docker のコンテナで動かし**、**GitHub Actions** で単体テスト・機能テスト・コードスキャン（CodeQL）・イメージスキャン（Trivy）を自動で動かし、AWS の ROSA（OpenShift）と RDS に、承認つきでデプロイするところまでを作る手順です。上から順に実行すれば、同じ環境を再現できます。

- 対象：チームのメンバー（Windows）
- 所要時間：約 2〜3 時間（CodeQL の検査待ちを含む）
- 最終確認日：2026-12-04（API v1.0.4 ・ 画面 web-v1.0.0 / CI は GitHub Actions / デプロイ先は ROSA ＋ RDS）
- 範囲：PC の上で作る（A）→ GitHub で自動のテストとスキャン（B）→ クラウドに載せる（C）→ 画面を作って載せる（D）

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
11. [C：クラウドに乗せる（ECR ・ RDS ・ ROSA）](#11-cクラウドに乗せるecr--rds--rosa)
12. [D：画面を作って載せる（React ・ nginx）](#12-d画面を作って載せるreact--nginx)
13. [日常の作業](#13-日常の作業)
14. [動作確認チェックリスト](#14-動作確認チェックリスト)
15. [トラブルシューティング](#15-トラブルシューティング)

---

## 0. 完成形

### 全体の流れ
```
① ローカル：feature ブランチで直す → npm run test:unit（単体テスト）／ 画面は web/ で npm test
   ↓ git push
② GitHub Actions：変わった場所を調べる → 単体テスト・機能テスト（テスト用 DB つき）／ 画面のテスト ＋ CodeQL
   ↓ gh pr create
③ GitHub Actions：main に仮マージした状態で、②と同じテスト ＋ CodeQL ＋ セキュリティテスト（ZAP。API と画面）
     ├─ 全部 ✅ → マージできる
     ├─ どれか ❌ → マージできない（main を守るルール）
     └─ ZAP で弱点が見つかっても止めない（⚠ の知らせ。人が必ず確かめる）
   ↓ マージ
④ main：テストは動かさない（CodeQL だけ）
   ↓ git tag v1.0.0（API）／ web-v1.0.0（画面）→ git push origin <タグ>
⑤ GitHub Actions（Release ／ Release（画面））：タグの確認 → テスト ＋ CodeQL → イメージ作成 → イメージスキャン（Trivy）
     └─ 結果を Summary と Security タブに出す（弱点があっても止めない。人が必ず確かめる）
     → ⑤-5 ECR に登録
   ↓
⑥ 人が承認（GitHub の Environment「production」）
   ↓
⑦ ROSA にデプロイ：入れ替え → 完了を待つ → 画面の URL の /api/health を確かめる（データは RDS）
```

### 動いているもの
```
あなたの PC
└── Docker
    ├── web … 画面（nginx のコンテナ）                  127.0.0.1:8080
    ├── app … タスク管理 API（Node.js 24 のコンテナ）  127.0.0.1:3100
    └── db  … PostgreSQL 17 のコンテナ               127.0.0.1:5432
             ├── taskdb       … ふだん用のデータ
             └── taskdb_test  … テスト用（テストのたびに中身を消す）
```

| 番号 | 使うもの |
|---|---|
| 8080 | 画面（nginx。`/api/…` を API に回す） |
| 5173 | 画面の開発用サーバー（`npm run dev` のときだけ） |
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

> 💡 画面（nginx）を通すときは、先頭に `/api` を付けます（例：`http://localhost:8080/api/tasks`）。ROSA には API の Route がなく、画面の URL の `/api/…` だけが入口です（12章）。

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
├── web/              … 画面（12章 D。API とは別のアプリ）
│   ├── src/          … 画面のコード（App.tsx ・ api.ts）とテスト（App.test.tsx）
│   ├── nginx/default.conf.template … nginx の設定（/api/… を API に回す）
│   ├── Dockerfile    … 画面のイメージの作り方（nginx）
│   ├── zap-baseline.conf … 画面の ZAP で「問題なし」とした項目
│   └── package.json / vite.config.ts / tsconfig.json / index.html
├── .github/workflows/
│   ├── ci.yml        … 変わった場所を調べて、API と画面のテスト（② push / ③ PR）、セキュリティテスト（③ PR のみ）
│   ├── codeql.yml    … コードスキャン（CodeQL）
│   ├── release.yml   … API のタグ付け（⑤ テスト・CodeQL → イメージ → Trivy → ECR）→ ⑥ 承認 → ⑦ デプロイ
│   └── release-web.yml … 画面のタグ付け（web-v*。release.yml と同じ流れ）
├── deploy/openshift/
│   ├── app/          … API の Deployment ・ Service ・ RDS の証明書
│   ├── web/          … 画面の Deployment ・ Service ・ Route（ただ 1 つの入口）
│   └── admin/        … ⑦ 用のアカウントと権限、DB ユーザーを作るスクリプト
├── openapi.yaml      … API の説明書（セキュリティテストの ZAP が読む）
├── vitest.config.ts
├── Dockerfile        … アプリのイメージの作り方
├── .dockerignore
├── compose.yaml      … web と app と db をまとめて動かす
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
- ターミナルは、Windows Terminal で **PowerShell 7**（`pwsh`）を開いて使ってください。古い Windows PowerShell 5.1 だと、日本語を API に送ったときに文字化けすることがあります（[15-13](#15-13-api-に送った日本語が文字化けする)）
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

> ⚠️ `npm run dev` と `npm start` は、**同じ 3100 番**を使います。前に起動したものを止めずに次を起動すると、新しいコードが動きません（[15-1](#15-1-cannot-post-tasks-の-html-が返る新しいコードが動かない)）。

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
- **`.env.example` の方には、本物のパスワードを書かない**（公開されるファイルです。[15-6](#15-6-envexample-に本物のパスワードを書いてしまった)）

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
`hint: ...` という表示は、ブランチ名についてのおすすめの案内です。エラーではありません（[15-7](#15-7-git-init-で-hint-や-reinitialized-と表示される)）。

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
表示された行のパスワードの部分が、すべて **`<自分で決めたパスワード>`** か **`${POSTGRES_PASSWORD}`** になっていれば OK です。本物のパスワードが見えたら、そのファイルを直して `git add` し直します（[15-6](#15-6-envexample-に本物のパスワードを書いてしまった)）。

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

> 💡 ここで作ったイメージは、まだどこにも登録しません。クラウド（ECR）への登録と、ROSA へのデプロイ（人の承認つき）は、11 章（C）で足します。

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

## 11. C：クラウドに乗せる（ECR ・ RDS ・ ROSA）

タグを付けると、イメージを **Amazon ECR** に登録し（⑤-5）、人が承認してから（⑥）、**ROSA（Red Hat OpenShift Service on AWS）** のアプリを入れ替えます（⑦）。データは **Amazon RDS for PostgreSQL** に保存します。

> 💡 **Windows では、この章のコマンドは Git Bash（Git for Windows に付いてくる）で実行します。** PowerShell とは書き方が違うコマンド（`$(...)`、`<<EOF` など）が多いためです。スタートメニューから「Git Bash」を開き、`cd ~/task-api` してから実行します。

| 手順 | 内容 | 作るもの（月額の目安） |
|---|---|---|
| 11-1 | 道具と、AWS ・ クラスターへのログイン | — |
| 11-2 | ECR のリポジトリを作る | ECR（1 ドル未満） |
| 11-3 | GitHub の OIDC と IAM ロールを作る（鍵を置かない） | IAM（無料） |
| 11-4 | GitHub の Environment と Secret を作る | Environment ×2（無料） |
| 11-5 | RDS 用の VPC を作り、ROSA の VPC とつなぐ | VPC ・ ピアリング（無料） |
| 11-6 | RDS を作る | RDS（約 21 ドル）・ Secrets Manager（約 0.4 ドル） |
| 11-7 | ROSA のマニフェストと、`release.yml` の ⑤-5 ・ ⑥ ・ ⑦ を書く | — |
| 11-8 | クラスターを作るたびにやること | — |
| 11-9 | タグを付けて、デプロイまで通す | — |
| 11-10 | 片付けるとき | — |

新しく作るものは、合計で**約 22 ドル / 月**です（料金は 2026-12-01 時点の東京リージョン・オンデマンド料金。通信料は含まない）。

```
GitHub Actions（AWS の外）
  ├─ ⑤-5 OIDC で一時的な権限 → ECR に push（443）
  └─ ⑥ 承認 → ⑦ oc で ROSA の API へ（443）
ROSA の VPC（10.0.0.0/16）                    RDS 用の VPC（10.1.0.0/16）
  └─ ワーカー（10.0.1.0/24）── ピアリング ──→ RDS（5432、証明書を確かめる）
       └─ ECR からイメージを取得
```

> ⚠️ この章では AWS にお金のかかるものを作ります。共有のアカウントなら、作る前にチームの了解を取ります。本物の秘密（パスワード、トークン、アカウント番号）は、チャットや Git に貼らないでください。

### 11-1. 道具と、AWS ・ クラスターへのログイン

PowerShell で入れます。

```powershell
winget install Amazon.AWSCLI
```

`oc` は、[mirror.openshift.com](https://mirror.openshift.com/pub/openshift-v4/clients/ocp/4.22.22/) から `openshift-client-windows-4.22.22.zip` をダウンロードし、中の `oc.exe` を `C:\Program Files\oc\` に置いて、そのフォルダを環境変数 PATH に足します。入れた後は、Git Bash を開き直します。

| 道具 | 確かめるコマンド | この手順書で試した版 |
|---|---|---|
| AWS CLI | `aws --version` | 2 |
| OpenShift CLI（oc） | `oc version --client` | 4.22.22（クラスターと同じ版） |
| GitHub CLI | `gh --version` | 2.103 |

AWS にログインします（ブラウザが開きます）。この章では、プロファイル名を `<AWS のプロファイル>`、リージョンを東京（`ap-northeast-1`）とします。

```bash
aws login --profile <AWS のプロファイル>
export AWS_PROFILE=<AWS のプロファイル>
export AWS_REGION=ap-northeast-1
aws sts get-caller-identity --query Arn --output text
```

クラスターを作った人から、API の URL と cluster-admin のパスワードを受け取り、**自分のターミナルで**ログインします（パスワードは聞かれたときに入力します）。

```bash
oc login <API の URL> -u cluster-admin
oc get nodes
```

ワーカーが `Ready` なら OK です。この章のコマンドは、`cd ~/task-api` してから実行します。

### 11-2. ECR のリポジトリを作る
```bash
aws ecr create-repository --repository-name task-api \
  --image-tag-mutability IMMUTABLE \
  --image-scanning-configuration scanOnPush=true \
  --encryption-configuration encryptionType=AES256 \
  --tags Key=Project,Value=task-api
aws ecr put-lifecycle-policy --repository-name task-api --lifecycle-policy-text \
  '{"rules":[{"rulePriority":1,"description":"untagged 7 days","selection":{"tagStatus":"untagged","countType":"sinceImagePushed","countUnit":"days","countNumber":7},"action":{"type":"expire"}}]}'
```

| 設定 | 理由 |
|---|---|
| `IMMUTABLE` | 同じタグ（`v1.0.3` など）で、中身の違うイメージを登録できないようにする |
| `scanOnPush=true` | Trivy に加えて、AWS 側でも弱点を調べる |
| ライフサイクル | タグのないイメージを 7 日で消して、保管料を増やさない |

ROSA のワーカーが、このリポジトリからイメージを取れるようにします。

```bash
ACCT=$(aws sts get-caller-identity --query Account --output text)
POLICY=$(cat <<EOF
{
  "Version": "2012-10-17",
  "Statement": [{
    "Sid": "RosaWorkersPull",
    "Effect": "Allow",
    "Principal": { "AWS": "arn:aws:iam::${ACCT}:role/ManagedOpenShift-HCP-ROSA-Worker-Role" },
    "Action": ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability"]
  }]
}
EOF
)
aws ecr set-repository-policy --repository-name task-api --policy-text "$POLICY"
```

> 💡 JSON はファイルにせず、変数に入れて直接渡します。Windows の `aws.exe` は、Git Bash の `/tmp` のファイルを読めない（`Unable to load paramfile`）ためです。

> 💡 ROSA のワーカーの標準の権限（`ROSAWorkerInstancePolicy`）は、`red-hat-managed=true` の印が付いたリポジトリしか読めません。この設定がないと、⑦ で `ImagePullBackOff` になります（[15-29](#15-29-⑦-で-pod-が-imagepullbackoff-になるnot-authorized-to-perform-ecrbatchgetimage)）。ワーカーのロールの名前は、クラスターを作り直しても変わりません。

### 11-3. GitHub の OIDC と IAM ロールを作る
GitHub Actions が、**鍵を置かずに**、その場かぎりの権限で AWS に入れるようにします（OIDC）。

**① GitHub が身分証明に使う名前（sub）を確かめる**
```bash
gh api repos/<GitHub のユーザー名>/task-api/actions/oidc/customization/sub
```
`"use_immutable_subject":true` と出たら、sub は `repo:<ユーザー名>@<ユーザー ID>/task-api@<リポジトリ ID>:…` の形です。表示された `sub_claim_prefix` の値を、次の `PREFIX` に入れます。

```bash
PREFIX='<表示された sub_claim_prefix の値>'   # 例：repo:yourname@12345678/task-api@987654321
```
`use_immutable_subject` がない（古い形）なら、`PREFIX='repo:<ユーザー名>/task-api'` にします。

**② OIDC プロバイダーとロールを作る**
```bash
ACCT=$(aws sts get-caller-identity --query Account --output text)
aws iam create-open-id-connect-provider \
  --url https://token.actions.githubusercontent.com \
  --client-id-list sts.amazonaws.com
TRUST=$(cat <<EOF
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": { "Federated": "arn:aws:iam::${ACCT}:oidc-provider/token.actions.githubusercontent.com" },
    "Action": "sts:AssumeRoleWithWebIdentity",
    "Condition": {
      "StringEquals": {
        "token.actions.githubusercontent.com:aud": "sts.amazonaws.com",
        "token.actions.githubusercontent.com:sub": "${PREFIX}:environment:registry"
      }
    }
  }]
}
EOF
)
PERM=$(cat <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    { "Sid": "EcrLogin", "Effect": "Allow", "Action": "ecr:GetAuthorizationToken", "Resource": "*" },
    { "Sid": "PushTaskApiOnly", "Effect": "Allow",
      "Action": ["ecr:BatchCheckLayerAvailability","ecr:InitiateLayerUpload","ecr:UploadLayerPart","ecr:CompleteLayerUpload","ecr:PutImage","ecr:BatchGetImage","ecr:DescribeImages"],
      "Resource": "arn:aws:ecr:ap-northeast-1:${ACCT}:repository/task-api" }
  ]
}
EOF
)
aws iam create-role --role-name task-api-github-ecr-push \
  --assume-role-policy-document "$TRUST" --max-session-duration 3600
aws iam put-role-policy --role-name task-api-github-ecr-push \
  --policy-name ecr-push-task-api --policy-document "$PERM"
```
OIDC プロバイダーがすでにあると `EntityAlreadyExists` と出ます。アカウントに1つあればよいので、そのまま次に進みます。

| 決めごと | 理由 |
|---|---|
| 使えるのは Environment `registry` のジョブだけ | `registry` は `v*` のタグからしか動かない（11-4）。ブランチや PR からは AWS に入れない |
| できるのは ECR の `task-api` への push だけ | ほかのリポジトリの消去や、ほかのサービスには触れない |

### 11-4. GitHub の Environment と Secret を作る
| Environment | 承認 | 動ける場所 | 使うジョブ |
|---|---|---|---|
| `registry` | なし | `v*` のタグだけ | イメージ作成とスキャン（⑤-5 ECR に登録） |
| `production` | **あり（承認者が Approve するまで止まる）** | `v*` のタグだけ | ROSA にデプロイ（⑦） |

```bash
REPO=<GitHub のユーザー名>/task-api
MY_ID=$(gh api user --jq .id)
echo '{"deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}}' \
  | gh api -X PUT repos/$REPO/environments/registry --input -
echo "{\"prevent_self_review\":false,\"reviewers\":[{\"type\":\"User\",\"id\":$MY_ID}],\"deployment_branch_policy\":{\"protected_branches\":false,\"custom_branch_policies\":true}}" \
  | gh api -X PUT repos/$REPO/environments/production --input -
gh api -X POST repos/$REPO/environments/registry/deployment-branch-policies -f name='v*' -f type=tag
gh api -X POST repos/$REPO/environments/production/deployment-branch-policies -f name='v*' -f type=tag
```
`prevent_self_review: false` は、1人で試すとき、自分のタグを自分で承認できるようにするためです。チームで使うときは、承認者を足して `true` にします。

アカウント番号を含む値は、Git に書かずに Secret に入れます（画面に出さずに、そのまま渡します）。

```bash
ACCT=$(aws sts get-caller-identity --query Account --output text)
printf '%s' "arn:aws:iam::${ACCT}:role/task-api-github-ecr-push" | gh secret set AWS_ROLE_ARN --env registry -R $REPO
printf '%s' "${ACCT}.dkr.ecr.ap-northeast-1.amazonaws.com" | gh secret set ECR_REGISTRY -R $REPO
```

### 11-5. RDS 用の VPC を作り、ROSA の VPC とつなぐ
RDS は、ROSA とは**別の VPC** に置きます。クラスターや ROSA の VPC を作り直しても、データが残るようにするためです。2つの VPC は **VPC ピアリング**（インターネットを通らない、VPC どうしの専用の道）でつなぎます。

**① ROSA の VPC を調べる**
```bash
aws ec2 describe-vpcs --query 'Vpcs[].[VpcId,CidrBlock,Tags[?Key==`Name`]|[0].Value]' --output text
aws service-quotas get-service-quota --service-code vpc --quota-code L-F678F1CE --query 'Quota.Value'
```
VPC の数が上限（ふつう 5）に届いていたら、新しい VPC は作れません（[15-34](#15-34-vpc-を作れないvpclimitexceeded)）。ROSA の VPC の ID と、ワーカーのサブネット（プライベート）のルートテーブルを調べます。

```bash
ROSA_VPC=<ROSA の VPC の ID>
aws ec2 describe-subnets --filters Name=vpc-id,Values=$ROSA_VPC \
  --query 'Subnets[].[SubnetId,CidrBlock,AvailabilityZone,Tags[?Key==`Name`]|[0].Value]' --output text
ROSA_RT=$(aws ec2 describe-route-tables --filters Name=association.subnet-id,Values=<ワーカーのサブネットの ID> \
  --query 'RouteTables[0].RouteTableId' --output text)
WORKER_CIDR=<ワーカーのサブネットの CIDR>   # 例：10.0.1.0/24
```
新しい VPC の CIDR（ここでは `10.1.0.0/16`）は、ROSA の VPC やほかの VPC と重ならないものにします。

**② VPC ・ サブネット ・ ピアリング ・ 道順を作る**
```bash
T='{Key=Project,Value=task-api}'
VPC=$(aws ec2 create-vpc --cidr-block 10.1.0.0/16 \
  --tag-specifications "ResourceType=vpc,Tags=[{Key=Name,Value=task-api-db-vpc},${T}]" --query Vpc.VpcId --output text)
aws ec2 modify-vpc-attribute --vpc-id "$VPC" --enable-dns-support '{"Value":true}'
aws ec2 modify-vpc-attribute --vpc-id "$VPC" --enable-dns-hostnames '{"Value":true}'
SA=$(aws ec2 create-subnet --vpc-id "$VPC" --cidr-block 10.1.1.0/24 --availability-zone ap-northeast-1a \
  --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=task-api-db-private-1a},${T}]" --query Subnet.SubnetId --output text)
SC=$(aws ec2 create-subnet --vpc-id "$VPC" --cidr-block 10.1.2.0/24 --availability-zone ap-northeast-1c \
  --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=task-api-db-private-1c},${T}]" --query Subnet.SubnetId --output text)
PCX=$(aws ec2 create-vpc-peering-connection --vpc-id "$VPC" --peer-vpc-id "$ROSA_VPC" \
  --tag-specifications "ResourceType=vpc-peering-connection,Tags=[{Key=Name,Value=task-api-db-to-rosa},${T}]" \
  --query VpcPeeringConnection.VpcPeeringConnectionId --output text)
aws ec2 accept-vpc-peering-connection --vpc-peering-connection-id "$PCX"
RT=$(aws ec2 describe-route-tables --filters Name=vpc-id,Values="$VPC" Name=association.main,Values=true \
  --query 'RouteTables[0].RouteTableId' --output text)
aws ec2 create-route --route-table-id "$RT" --destination-cidr-block "$WORKER_CIDR" --vpc-peering-connection-id "$PCX"
aws ec2 create-route --route-table-id "$ROSA_RT" --destination-cidr-block 10.1.0.0/16 --vpc-peering-connection-id "$PCX"
```

| 作るもの | 内容 |
|---|---|
| VPC `task-api-db-vpc` | インターネットへの出口（IGW ・ NAT）は作らない |
| サブネット 1a ・ 1c | RDS の DB サブネットグループは、2つ以上の AZ が条件 |
| 道順（ルート） | 新しい VPC：ワーカーのサブネットへはピアリング。ROSA の VPC：`10.1.0.0/16` へはピアリング（ROSA の VPC を変えるのは、この1行だけ） |

### 11-6. RDS を作る
```bash
SG=$(aws ec2 create-security-group --group-name task-api-rds --vpc-id "$VPC" \
  --description "task-api RDS: 5432 from ROSA worker subnet only" --query GroupId --output text)
aws ec2 authorize-security-group-ingress --group-id "$SG" \
  --ip-permissions "IpProtocol=tcp,FromPort=5432,ToPort=5432,IpRanges=[{CidrIp=${WORKER_CIDR},Description=ROSA workers}]"
aws ec2 revoke-security-group-egress --group-id "$SG" --ip-permissions 'IpProtocol=-1,IpRanges=[{CidrIp=0.0.0.0/0}]'
aws rds create-db-subnet-group --db-subnet-group-name task-api-db-subnets \
  --db-subnet-group-description "task-api RDS (1a + 1c)" --subnet-ids "$SA" "$SC"
aws rds create-db-instance --db-instance-identifier task-api-db \
  --engine postgres --engine-version 17.12 --db-instance-class db.t4g.micro \
  --allocated-storage 20 --storage-type gp3 --storage-encrypted \
  --master-username taskapp --manage-master-user-password --db-name taskdb \
  --db-subnet-group-name task-api-db-subnets --vpc-security-group-ids "$SG" \
  --availability-zone ap-northeast-1a --no-multi-az --no-publicly-accessible \
  --backup-retention-period 7 --deletion-protection --copy-tags-to-snapshot \
  --tags Key=Project,Value=task-api
aws rds wait db-instance-available --db-instance-identifier task-api-db
```
使えるようになるまで、10〜15 分かかります。`--engine-version` は、次のコマンドで使える版を確かめてから選びます。

```bash
aws rds describe-db-engine-versions --engine postgres --query 'DBEngineVersions[].EngineVersion' --output text | tr '\t' '\n' | grep '^17\.'
```

| 設定 | 理由 |
|---|---|
| `--manage-master-user-password` | 管理者のパスワードを、AWS Secrets Manager が作って保管する（7 日ごとに自動で変わる）。アプリには使わせない（11-8） |
| `--no-publicly-accessible` ・ SG | インターネットからは見えず、ワーカーのサブネットからの 5432 番だけを受け付ける |
| `--deletion-protection` | うっかり消せないようにする |
| `--availability-zone ap-northeast-1a` | ワーカーと同じ AZ に置き、AZ をまたぐ通信料をかけない |

### 11-7. ROSA のマニフェストと、`release.yml` の ⑤-5 ・ ⑥ ・ ⑦ を書く
```bash
git switch main
git pull
git switch -c e4-deploy
mkdir -p deploy/openshift/admin deploy/openshift/app
```

**① アプリ（`deploy/openshift/app/`）**：タグのたびに `release.yml` が `IMAGE_PLACEHOLDER` を ECR のイメージ名に置き換えて、`oc apply` します。

```bash
code deploy/openshift/app/deployment.yaml
```
```yaml
# アプリ本体（⑦ のデプロイのたびに、release.yml が IMAGE_PLACEHOLDER を
# ECR のイメージ（例：<レジストリ>/task-api:v1.0.2）に置き換えて oc apply する）
apiVersion: apps/v1
kind: Deployment
metadata:
  name: task-api
  labels:
    app: task-api
spec:
  replicas: 1
  revisionHistoryLimit: 3
  selector:
    matchLabels:
      app: task-api
  strategy:
    type: RollingUpdate
    rollingUpdate:
      maxUnavailable: 0 # 新しい Pod が準備できるまで、古い Pod を止めない
      maxSurge: 1
  template:
    metadata:
      labels:
        app: task-api
    spec:
      securityContext:
        runAsNonRoot: true # ユーザー番号は OpenShift が決める（restricted-v2）
        seccompProfile:
          type: RuntimeDefault
      volumes:
        - name: rds-ca
          configMap:
            name: task-api-rds-ca # RDS の証明書（rds-ca.yaml）
      # アプリを起動する前に、テーブルを作る（db/schema.sql は「すでにあれば何もしない」作り）
      initContainers:
        - name: migrate
          image: IMAGE_PLACEHOLDER
          command: ["node", "dist/migrate.js"]
          env:
            - name: DATABASE_URL
              valueFrom:
                secretKeyRef:
                  name: task-api-db # RDS の接続情報（Git には置かない。手で作る）
                  key: DATABASE_URL
            - name: NODE_EXTRA_CA_CERTS # Node.js に RDS の証明書を信頼させる（sslmode=verify-full のため）
              value: /etc/rds-ca/rds-ca.pem
          volumeMounts:
            - name: rds-ca
              mountPath: /etc/rds-ca
              readOnly: true
          securityContext:
            allowPrivilegeEscalation: false
            capabilities:
              drop: ["ALL"]
          resources:
            requests:
              cpu: 50m
              memory: 64Mi
            limits:
              memory: 128Mi
      containers:
        - name: app
          image: IMAGE_PLACEHOLDER
          ports:
            - name: http
              containerPort: 3100
          env:
            - name: PORT
              value: "3100"
            - name: DATABASE_URL
              valueFrom:
                secretKeyRef:
                  name: task-api-db
                  key: DATABASE_URL
            - name: NODE_EXTRA_CA_CERTS
              value: /etc/rds-ca/rds-ca.pem
          volumeMounts:
            - name: rds-ca
              mountPath: /etc/rds-ca
              readOnly: true
          # 準備ができたか：/health（DB にもつながるか）で確かめる
          readinessProbe:
            httpGet:
              path: /health
              port: http
            periodSeconds: 10
            failureThreshold: 3
          # 生きているか：ポートが開いているかだけ確かめる（DB が止まっても、アプリを再起動させない）
          livenessProbe:
            tcpSocket:
              port: http
            initialDelaySeconds: 10
            periodSeconds: 20
          securityContext:
            allowPrivilegeEscalation: false
            capabilities:
              drop: ["ALL"]
          resources:
            requests:
              cpu: 50m
              memory: 128Mi
            limits:
              memory: 256Mi
```
```bash
code deploy/openshift/app/service.yaml
```
```yaml
# Pod への入口（クラスターの中だけで使う）
apiVersion: v1
kind: Service
metadata:
  name: task-api
  labels:
    app: task-api
spec:
  selector:
    app: task-api
  ports:
    - name: http
      port: 3100
      targetPort: http
```
```bash
code deploy/openshift/app/route.yaml
```
```yaml
# 利用者からの入口（HTTPS）。名前（ホスト名）は ROSA が自動で付ける
apiVersion: route.openshift.io/v1
kind: Route
metadata:
  name: task-api
  labels:
    app: task-api
spec:
  to:
    kind: Service
    name: task-api
  port:
    targetPort: http
  tls:
    termination: edge # HTTPS はルーターで受けて、Pod へはクラスターの中で渡す
    insecureEdgeTerminationPolicy: Redirect # http で来たら https に移す
```

RDS の証明書は、AWS が公開しているものを ConfigMap にします（中身が長いので、コマンドで作ります）。

```bash
curl -fsSLo /tmp/rds-ca.pem https://truststore.pki.rds.amazonaws.com/ap-northeast-1/ap-northeast-1-bundle.pem
{ echo "# RDS（東京リージョン）の証明書。アプリが「相手が本物の RDS か」を確かめるために使う"
  echo "# 公開されている情報（https://truststore.pki.rds.amazonaws.com/ap-northeast-1/ap-northeast-1-bundle.pem）"
  oc create configmap task-api-rds-ca --from-file=rds-ca.pem=/tmp/rds-ca.pem --dry-run=client -o yaml | grep -v creationTimestamp
} > deploy/openshift/app/rds-ca.yaml
```

| 書き方 | 理由 |
|---|---|
| `initContainers`（migrate） | Pod の起動の前に、テーブルを作る（すでにあれば何もしない） |
| `runAsNonRoot` ・ `drop: ["ALL"]` | OpenShift の標準の決まり（restricted-v2）に合わせる。ユーザー番号は OpenShift が決める |
| `readinessProbe` は `/health`、`livenessProbe` はポートだけ | DB が止まったときに、アプリを再起動させ続けないため |
| `NODE_EXTRA_CA_CERTS` | Node.js に RDS の証明書を信頼させる（接続文字列の `sslmode=verify-full` のため） |
| `maxUnavailable: 0` | 新しい Pod の準備ができるまで、古い Pod を止めない |

**② ⑦ 用のアカウントと権限（`deploy/openshift/admin/`）**：クラスターを作るたびに、cluster-admin で1回だけ使います。

```bash
code deploy/openshift/admin/deployer.yaml
```
```yaml
# ⑦ のデプロイで GitHub Actions が使うアカウント（ServiceAccount）と、その権限
# クラスターを作るたびに、cluster-admin で1回だけ oc apply する（手順は deploy/openshift/README.md）
# できるのは、プロジェクト task-api の中の Deployment ・ Service ・ Route ・ ConfigMap を作る・変えることと、様子を見ることだけ
apiVersion: v1
kind: ServiceAccount
metadata:
  name: task-api-deployer
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: task-api-deployer
rules:
  - apiGroups: ["apps"]
    resources: ["deployments"]
    verbs: ["get", "list", "watch", "create", "patch", "update"]
  - apiGroups: ["apps"]
    resources: ["replicasets"]
    verbs: ["get", "list", "watch"]
  - apiGroups: [""]
    resources: ["services", "configmaps"] # configmaps は RDS の証明書（rds-ca.yaml）のため
    verbs: ["get", "list", "create", "patch", "update"]
  - apiGroups: ["route.openshift.io"]
    resources: ["routes", "routes/custom-host"]
    verbs: ["get", "list", "create", "patch", "update"]
  - apiGroups: [""]
    resources: ["pods", "pods/log", "events"]
    verbs: ["get", "list", "watch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: task-api-deployer
subjects:
  - kind: ServiceAccount
    name: task-api-deployer
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: task-api-deployer
---
# GitHub の Environment「production」の Secret（OC_TOKEN）に入れるトークン
apiVersion: v1
kind: Secret
metadata:
  name: task-api-deployer-token
  annotations:
    kubernetes.io/service-account.name: task-api-deployer
type: kubernetes.io/service-account-token
```

アプリ用の DB ユーザーを作るスクリプトです（11-8 で使います）。

```bash
code deploy/openshift/admin/setup-db-user.sh
```
```bash
#!/bin/bash
# RDS にアプリ用のユーザー taskapp_app を作り（あれば、パスワードを入れ直し）、
# OpenShift の Secret task-api-db（DATABASE_URL）を作る。クラスターを作るたびに1回動かす。
#
# 使い方（task-api のフォルダで、aws login と cluster-admin での oc login を済ませてから）：
#   AWS_PROFILE=<プロファイル> bash deploy/openshift/admin/setup-db-user.sh
#
# ・RDS の管理者パスワードは、Secrets Manager が 7 日ごとに自動で変える。アプリには使わせない
# ・アプリ用のパスワードは、ここで新しく作り、Secret task-api-db にだけ入れる（画面にもファイルにも出さない）
# ・RDS は VPC の中にしかないので、クラスターの中に使い捨ての Pod を作って psql を動かし、終わったら消す
set -euo pipefail
export AWS_REGION="${AWS_REGION:-ap-northeast-1}"
NS=task-api
DB_ID="${DB_ID:-task-api-db}"
DIR="$(cd "$(dirname "$0")/.." && pwd)" # deploy/openshift

EP=$(aws rds describe-db-instances --db-instance-identifier "$DB_ID" --query 'DBInstances[0].Endpoint.Address' --output text)
ARN=$(aws rds describe-db-instances --db-instance-identifier "$DB_ID" --query 'DBInstances[0].MasterUserSecret.SecretArn' --output text)
MASTER_USER=$(aws rds describe-db-instances --db-instance-identifier "$DB_ID" --query 'DBInstances[0].MasterUsername' --output text)
DB_NAME=$(aws rds describe-db-instances --db-instance-identifier "$DB_ID" --query 'DBInstances[0].DBName' --output text)
# JSON の読み取りと乱数づくりは node で行う（Windows の Git Bash にも python3 がないことが多いため）
MASTER_PW=$(aws secretsmanager get-secret-value --secret-id "$ARN" --query SecretString --output text \
  | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>process.stdout.write(JSON.parse(s).password))')
APP_PW=$(node -e 'process.stdout.write(require("crypto").randomBytes(32).toString("base64url"))')

# RDS の証明書（psql でも、相手が本物の RDS かを確かめる）
oc apply -n "$NS" -f "$DIR/app/rds-ca.yaml" >/dev/null

# 作業用の一時 Secret（終わったら消す）
oc delete secret task-api-db-admin -n "$NS" --ignore-not-found >/dev/null
oc create secret generic task-api-db-admin -n "$NS" \
  --from-literal=PGHOST="$EP" --from-literal=PGUSER="$MASTER_USER" --from-literal=PGDATABASE="$DB_NAME" \
  --from-literal=PGPASSWORD="$MASTER_PW" --from-literal=APP_PASSWORD="$APP_PW" >/dev/null
unset MASTER_PW

oc delete pod task-api-db-setup -n "$NS" --ignore-not-found >/dev/null
# 注意：Kubernetes は args の中の「$$」を「$」に置き換えるので、SQL に $$ を書かない
cat <<'EOF' | oc apply -n "$NS" -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: task-api-db-setup
spec:
  restartPolicy: Never
  securityContext:
    runAsNonRoot: true
    seccompProfile: { type: RuntimeDefault }
  volumes:
    - name: rds-ca
      configMap: { name: task-api-rds-ca }
  containers:
    - name: psql
      image: public.ecr.aws/docker/library/postgres:17-alpine
      envFrom:
        - secretRef: { name: task-api-db-admin }
      env:
        - { name: PGSSLMODE, value: verify-full }
        - { name: PGSSLROOTCERT, value: /etc/rds-ca/rds-ca.pem }
        - { name: HOME, value: /tmp }
      volumeMounts:
        - { name: rds-ca, mountPath: /etc/rds-ca, readOnly: true }
      securityContext:
        allowPrivilegeEscalation: false
        capabilities: { drop: ["ALL"] }
      command: ["sh", "-c"]
      args:
        - |
          set -e
          psql -v ON_ERROR_STOP=1 -At -c "select '接続 OK: ' || version()" \
               -c "select 'SSL: ' || ssl || ' / ' || version from pg_stat_ssl where pid = pg_backend_pid()"
          psql -v ON_ERROR_STOP=1 -v pw="$APP_PASSWORD" -v db="$PGDATABASE" <<'SQL'
          SELECT 'CREATE ROLE taskapp_app LOGIN'
           WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'taskapp_app') \gexec
          ALTER ROLE taskapp_app PASSWORD :'pw';
          GRANT CONNECT ON DATABASE :"db" TO taskapp_app;
          GRANT USAGE, CREATE ON SCHEMA public TO taskapp_app;
          SQL
          echo "taskapp_app を作りました（または、パスワードを入れ直しました）"
EOF

oc wait pod/task-api-db-setup -n "$NS" --for=jsonpath='{.status.phase}'=Succeeded --timeout=180s >/dev/null || true
oc logs pod/task-api-db-setup -n "$NS"
PHASE=$(oc get pod task-api-db-setup -n "$NS" -o jsonpath='{.status.phase}')
oc delete pod task-api-db-setup -n "$NS" >/dev/null
oc delete secret task-api-db-admin -n "$NS" >/dev/null
echo "作業用の Pod と Secret を消しました（結果：${PHASE}）"
[ "$PHASE" = "Succeeded" ] || exit 1

# アプリ用の Secret（taskapp_app で、証明書を確かめてつなぐ）
# 本人だけが読める使い捨てのファイルに書いて渡し、すぐ消す（Windows の oc.exe は /dev/stdin を読めないため）
oc delete secret task-api-db -n "$NS" --ignore-not-found >/dev/null
TMP=$(umask 077 && mktemp)
trap 'rm -f "$TMP"' EXIT
printf 'postgres://taskapp_app:%s@%s:5432/%s?sslmode=verify-full' "$APP_PW" "$EP" "$DB_NAME" > "$TMP"
oc create secret generic task-api-db -n "$NS" --from-file=DATABASE_URL="$TMP" >/dev/null
rm -f "$TMP"
unset APP_PW
echo "Secret task-api-db を作りました"

# 動いている Pod があれば、新しいパスワードで起動し直す
if oc get deployment task-api -n "$NS" >/dev/null 2>&1; then
  oc rollout restart deployment/task-api -n "$NS" >/dev/null
  oc rollout status deployment/task-api -n "$NS" --timeout=5m
fi
```

**③ `release.yml` に ⑤-5 ・ ⑥ ・ ⑦ を足す**（全体を置き換えます）

```bash
code .github/workflows/release.yml
```
```yaml
# ⑤ タグ（v1.0.0 など）を付けたときに動く
# タグの確認 → テスト・コードスキャン（同時に動く）→ イメージを作る → イメージスキャン → ⑤-5 ECR に登録
# → ⑥ 人が承認（Environment「production」）→ ⑦ ROSA にデプロイ
# タグが main のコミットに付いていなければ、何もしないで止める
# コードスキャン（CodeQL）の結果は Security タブに出る（イメージを作るかどうかには使わない）
# テストが失敗したら、イメージは作らない（登録もしない）
# イメージスキャンで弱点が見つかっても止めない。結果は必ず人が確認してから、⑥ で承認する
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
    environment: registry # ⑤-5 で AWS に入れるのは、この Environment（v* のタグだけ）からだけ
    permissions:
      contents: read
      security-events: write # スキャン結果を Security タブに登録するため
      id-token: write # ⑤-5 で GitHub の OIDC の身分証明を受け取るため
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

      # ---------- ⑤-5 ECR に登録 ----------
      - name: AWS に入る（OIDC。鍵は置かない）
        uses: aws-actions/configure-aws-credentials@e1253824e5c10ff9df46874f81ed3ec929e19cfd # v6.3.0
        with:
          role-to-assume: ${{ secrets.AWS_ROLE_ARN }} # task-api-github-ecr-push（ECR の task-api への push だけ）
          aws-region: ap-northeast-1
          mask-aws-account-id: true # アカウント番号をログに出さない（公開リポジトリのため）

      - name: ⑤-5 ECR に登録する
        env:
          ECR_REGISTRY: ${{ secrets.ECR_REGISTRY }} # <アカウント番号>.dkr.ecr.ap-northeast-1.amazonaws.com
        run: |
          aws ecr get-login-password | docker login --username AWS --password-stdin "$ECR_REGISTRY"
          docker tag "$IMAGE" "$ECR_REGISTRY/task-api:$GITHUB_REF_NAME"
          docker push "$ECR_REGISTRY/task-api:$GITHUB_REF_NAME"
          echo "✅ ECR に task-api:$GITHUB_REF_NAME を登録しました" >> "$GITHUB_STEP_SUMMARY"

  # ---------- ⑥ 承認 → ⑦ ROSA にデプロイ ----------
  deploy:
    name: ROSA にデプロイ
    needs: image # ECR に登録できたときだけ動く
    runs-on: ubuntu-24.04
    # ⑥ Environment「production」の承認者が Approve するまで、このジョブは始まらない
    environment: production
    permissions:
      contents: read
    env:
      IMAGE: ${{ secrets.ECR_REGISTRY }}/task-api:${{ github.ref_name }}
      OC_SERVER: ${{ secrets.OC_SERVER }} # ROSA の API の URL（クラスターを作るたびに入れ直す）
      OC_TOKEN: ${{ secrets.OC_TOKEN }} # 入れ替え用の ServiceAccount のトークン（同上）
      OC_VERSION: "4.22.22"
      OC_SHA256: dafaca983ff4a1de782fc0f281552789955a2020cdbddd8f505d16f0f7d879aa
    steps:
      - name: クラスターの接続情報があるか確かめる
        id: check
        run: |
          if [ -z "$OC_SERVER" ] || [ -z "$OC_TOKEN" ]; then
            echo "::warning title=ROSA にデプロイ::Environment「production」に OC_SERVER と OC_TOKEN がないので、⑦ を飛ばしました（クラスターが動いていないとき）"
            echo "skip=true" >> "$GITHUB_OUTPUT"
          fi

      - name: コードを取ってくる
        if: steps.check.outputs.skip != 'true'
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1

      - name: oc を入れる
        if: steps.check.outputs.skip != 'true'
        run: |
          curl -fsSLo oc.tar.gz "https://mirror.openshift.com/pub/openshift-v4/clients/ocp/$OC_VERSION/openshift-client-linux-$OC_VERSION.tar.gz"
          echo "$OC_SHA256  oc.tar.gz" | sha256sum -c - # 中身が変わっていないか確かめる
          tar -xzf oc.tar.gz oc
          sudo mv oc /usr/local/bin/oc
          oc version --client

      - name: ⑦ 新しいイメージに入れ替える
        if: steps.check.outputs.skip != 'true'
        run: |
          oc login --server="$OC_SERVER" --token="$OC_TOKEN" > /dev/null
          for f in deploy/openshift/app/*.yaml; do
            sed "s|IMAGE_PLACEHOLDER|$IMAGE|g" "$f" | oc apply -n task-api -f -
          done
          oc rollout status deployment/task-api -n task-api --timeout=5m

      - name: /health を確かめる
        if: steps.check.outputs.skip != 'true'
        run: |
          host=$(oc get route task-api -n task-api -o jsonpath='{.spec.host}')
          echo "::add-mask::$host" # Route の名前（クラスターの名前を含む）を、公開のログに出さない
          curl -fsS --retry 6 --retry-delay 5 --retry-all-errors "https://$host/health" | tee health.json
          grep -q '"status":"ok"' health.json
          echo "✅ Route の /health が ok を返しました（$(cat health.json)）" >> "$GITHUB_STEP_SUMMARY"
```

| 書き方 | 理由 |
|---|---|
| `environment: registry` ・ `id-token: write` | ⑤-5 で GitHub の OIDC の身分証明を受け取り、11-3 のロールに入る |
| `mask-aws-account-id: true` | アカウント番号を公開のログに出さない |
| `environment: production` | ⑥ 承認者が Approve するまで、デプロイのジョブを始めない |
| OC_SERVER ・ OC_TOKEN がなければ飛ばす | クラスターが止まっているときも、⑤-5 までは確かめられる |
| oc を版と sha256 で固定 | 中身が差し替えられていないかを確かめてから使う |
| `::add-mask::$host` | Route の名前（クラスターの名前を含む）を、公開のログに出さない |

push して PR を作り、✅ を確かめてからマージします。

```bash
git add deploy .github/workflows/release.yml
git commit -m "ROSA へのデプロイ（⑤-5 ・ ⑥ ・ ⑦）を追加"
git push -u origin e4-deploy
gh pr create --base main --title "ROSA へのデプロイ" --body "ECR 登録、承認、oc でのデプロイを追加"
gh pr merge --merge --delete-branch
git switch main
git pull
```

### 11-8. クラスターを作るたびにやること
チームがクラスターを作り直すと、API の URL ・ cluster-admin のパスワード ・ クラスターの中のもの（プロジェクト、Secret）が変わります。ECR ・ RDS ・ IAM ・ ピアリングはクラスターの外にあるので、そのまま使えます。

```bash
oc login <新しい API の URL> -u cluster-admin
oc new-project task-api
oc apply -n task-api -f deploy/openshift/admin/
AWS_PROFILE=<AWS のプロファイル> bash deploy/openshift/admin/setup-db-user.sh
oc whoami --show-server | tr -d '\n' | gh secret set OC_SERVER --env production -R <GitHub のユーザー名>/task-api
oc extract secret/task-api-deployer-token -n task-api --keys=token --to=- | tr -d '\n' \
  | gh secret set OC_TOKEN --env production -R <GitHub のユーザー名>/task-api
```

| コマンド | すること |
|---|---|
| `oc apply … admin/` | ⑦ 用の ServiceAccount と、プロジェクト task-api の中だけの権限、そのトークンを作る |
| `setup-db-user.sh` | 使い捨ての Pod から RDS にアプリ用のユーザー `taskapp_app` を作り（パスワードを入れ直し）、Secret `task-api-db` を作る。最後に、作業用の Pod と Secret を消す |
| `gh secret set OC_SERVER / OC_TOKEN` | ⑦ の接続先とトークンを、Environment `production` に入れる（画面に出さない） |

`setup-db-user.sh` の表示が、次のようになれば OK です。

```
接続 OK: PostgreSQL 17.12 on …
SSL: true / TLSv1.3
…
作業用の Pod と Secret を消しました（結果：Succeeded）
Secret task-api-db を作りました
```

> 💡 ROSA の VPC そのものが作り直されたときは、ピアリングと道順（11-5 ②の `create-vpc-peering-connection` 以降）も作り直します。ワーカーのサブネットの CIDR が変わったときは、RDS の SG の許可も直します。

### 11-9. タグを付けて、デプロイまで通す
```bash
git switch main
git pull
git tag -a v1.0.3 -m "v1.0.3"
git push origin v1.0.3
```

1. 「Actions」→「Release」→ `v1.0.3` を開くと、⑤ が進み、「ROSA にデプロイ」が **Waiting** で止まります
2. Summary の Trivy の結果と、「Security」→「Code scanning」を確かめます
3. 「**Review deployments**」→ `production` に ✅ →「**Approve and deploy**」を押します（⑥）
4. 「ROSA にデプロイ」が、入れ替え → `/health` の確認まで ✅ になれば OK です（⑦）

手元からも確かめます。

```bash
H=$(oc get route task-api -n task-api -o jsonpath='{.spec.host}')
curl https://$H/health
curl -X POST https://$H/tasks -H 'Content-Type: application/json' -d '{"title":"ROSA からの初めてのタスク"}'
curl https://$H/tasks
```

| 確かめること | 期待する結果 |
|---|---|
| `/health` | `{"status":"ok","db":"ok"}` |
| タスクの登録 ・ 一覧 | 登録したタスクが返る（データは RDS に保存される） |
| `http://` でのアクセス | `https://` に移される（302） |
| 公開のログ | アカウント番号と Route の名前は `***` で隠れている |

> 💡 12章（D）で画面を足した後は、API の Route はなくなります。そのあとは `https://<画面のホスト名>/api/health` のように、画面の URL で確かめます。

### 11-10. 片付けるとき
| 止め方 | 費用 | 注意 |
|---|---|---|
| RDS を一時停止（`aws rds stop-db-instance --db-instance-identifier task-api-db`） | 保存しているデータの分だけ（約 3 ドル / 月） | 7 日たつと自動で動き出す |
| すべて消す | 0 | RDS は削除保護を外してから消す。最後のスナップショットを残すかを決める。ピアリング → ROSA 側の道順 → RDS → サブネットグループ → SG → サブネット → VPC の順。ECR（`task-api` と `task-api-web`）・ IAM ロール ・ OIDC プロバイダー（ほかに使っている人がいなければ）も消す |

---

## 12. D：画面を作って載せる（React ・ nginx）

ここまでの API は、`curl` などのコマンドでしか使えません。この章では、**ブラウザで使える画面**を作り、API と同じ流れ（テスト → スキャン → ECR → 承認 → ROSA）で載せます。

| 決めごと | 内容 | 理由 |
|---|---|---|
| 置き場所 | 同じリポジトリの `web/` フォルダ。API とは別のアプリ・別のコンテナ | API と画面を、別々に直して別々に出せる |
| 作り方 | React ＋ TypeScript ＋ Vite。テストは Vitest | API と同じ TypeScript と Vitest を使える |
| 配り方 | nginx のコンテナが画面を配り、`/api/…` を API に回す | 公開の URL が 1 つで済み、CORS の設定がいらない。API に外からの入口（Route）がいらなくなる |
| タグ | API は `v*`、画面は `web-v*`（例：`web-v1.0.0`） | 片方だけを出せる |

```
ブラウザ ── https ──→ 画面の Route（task-web）── nginx（8080）
                                          ├─ /        … 画面のファイル（index.html など）
                                          └─ /api/…   … API の Service（task-api:3100）へ回す
                                                          └─ RDS
```

| 手順 | 内容 | 作るもの（月額の目安） |
|---|---|---|
| 12-1 | 画面のプロジェクトを作る | — |
| 12-2 | 画面のコードを書く | — |
| 12-3 | 画面のテストを書いて、手元で動かす | — |
| 12-4 | nginx で配るイメージを作る | — |
| 12-5 | API を直し、compose に画面を足す | — |
| 12-6 | CI に画面を足す | — |
| 12-7 | 画面のリリースと、ROSA のマニフェストを書く | — |
| 12-8 | AWS と GitHub の設定を足す | ECR（1 ドル未満） |
| 12-9 | PR を通して、API ・ 画面の順に出す | — |

> 💡 **Windows では、12-1〜12-7 は PowerShell、12-8 と 12-9 の AWS ・ `oc` ・ `curl` のコマンドは Git Bash で実行します**（11章と同じです）。Git Bash では `cd ~/task-api` してから実行します。

### 12-1. 画面のプロジェクトを作る
```powershell
cd $HOME\task-api
git switch main
git pull
git switch -c web-frontend
mkdir web\src, web\nginx
```

`web/package.json` を作ります。部品の版は、**出てから 2 週間以上たったもの**に固定しています（出たばかりの版は、問題が見つかって取り消されることがあるため）。

```powershell
code $HOME\task-api\web\package.json
```
```json
{
  "name": "task-web",
  "version": "1.0.0",
  "private": true,
  "type": "module",
  "scripts": {
    "dev": "vite",
    "build": "tsc --noEmit && vite build",
    "test": "vitest run",
    "preview": "vite preview"
  },
  "dependencies": {
    "react": "19.3.1",
    "react-dom": "19.3.1"
  },
  "devDependencies": {
    "@testing-library/jest-dom": "7.0.1",
    "@testing-library/react": "16.3.3",
    "@testing-library/user-event": "14.6.13",
    "@types/react": "19.3.0",
    "@types/react-dom": "19.3.0",
    "@vitejs/plugin-react": "6.3.0",
    "jsdom": "31.0.1",
    "typescript": "7.0.2",
    "vite": "8.3.8",
    "vitest": "5.1.2"
  }
}
```

```powershell
cd $HOME\task-api\web
npm install
```
`found 0 vulnerabilities` と出れば OK です。`web/package-lock.json` ができます。

> 💡 vitest だけは、API と同じ 5.1.2 にしています。それより前の版では、npm 11.4 の不具合でインストールが止まりました（[15-35](#15-35-npm-install-が-cannot-read-properties-of-null-reading-edgesout-で止まる)）。

| 部品 | すること |
|---|---|
| `react` ・ `react-dom` | 画面を作る部品 |
| `vite` ・ `@vitejs/plugin-react` | 開発用のサーバーと、ブラウザで動くファイルへの変換（ビルド） |
| `typescript` | 型チェック（API と同じ 7.0.2） |
| `vitest` ・ `jsdom` | テスト。`jsdom` は、ブラウザーのまねをする部品 |
| `@testing-library/*` | 「ボタンを押す」「文字が出ているか」など、人の操作に近い形でテストする部品 |

設定のファイルを 4 つ作ります。

```powershell
code $HOME\task-api\web\tsconfig.json
```
```json
{
  "compilerOptions": {
    "target": "es2022",
    "lib": ["es2022", "dom", "dom.iterable"],
    "module": "preserve",
    "moduleResolution": "bundler",
    "jsx": "react-jsx",
    "types": ["vite/client", "@testing-library/jest-dom/vitest"],
    "strict": true,
    "noEmit": true,
    "skipLibCheck": true
  },
  "include": ["src", "vite.config.ts"]
}
```

```powershell
code $HOME\task-api\web\vite.config.ts
```
```ts
import { defineConfig } from "vitest/config";
import react from "@vitejs/plugin-react";

export default defineConfig({
  plugins: [react()],
  server: {
    port: 5173,
    // 手元で開発するとき（npm run dev）：/api/… を、手元の API（3100番）に回す
    // 本番では、同じことを nginx がする（nginx/default.conf.template）
    proxy: {
      "/api": {
        target: "http://localhost:3100",
        rewrite: (path) => path.replace(/^\/api/, ""),
      },
    },
  },
  test: {
    environment: "jsdom", // ブラウザーのまねをする部品の上で、画面を動かす
    setupFiles: ["./src/test-setup.ts"],
    include: ["src/**/*.test.{ts,tsx}"],
  },
});
```

`npm run dev` で開発するときは、Vite が `/api/…` を手元の API（3100 番）に回します。本番では、同じことを nginx がします（12-4）。

```powershell
code $HOME\task-api\web\index.html
```
```html
<!doctype html>
<html lang="ja">
  <head>
    <meta charset="UTF-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1.0" />
    <title>タスク管理</title>
  </head>
  <body>
    <div id="root"></div>
    <script type="module" src="/src/main.tsx"></script>
  </body>
</html>
```

```powershell
code $HOME\task-api\web\.gitignore
```
```
node_modules/
dist/
```

### 12-2. 画面のコードを書く

| ファイル | すること |
|---|---|
| `src/api.ts` | API を呼ぶ。URL は `/api/…` だけを書く（画面と同じ場所に送る） |
| `src/App.tsx` | 画面そのもの（一覧 ・ 追加 ・ 完了の切り替え ・ 削除 ・ エラーの表示） |
| `src/main.tsx` | 画面を `index.html` の `<div id="root">` に表示する |
| `src/App.css` | 見た目 |

```powershell
code $HOME\task-api\web\src\api.ts
```
```ts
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
```

```powershell
code $HOME\task-api\web\src\App.tsx
```
```tsx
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
```

> 💡 React は、`{task.title}` のように書いた文字を、**HTML としてではなく文字として**表示します。タイトルに `<img src=x onerror=…>` のような文が入っていても、動きません（XSS を防ぐ）。`dangerouslySetInnerHTML` は使いません。

```powershell
code $HOME\task-api\web\src\main.tsx
```
```tsx
import { StrictMode } from "react";
import { createRoot } from "react-dom/client";
import { App } from "./App";
import "./App.css";

createRoot(document.getElementById("root")!).render(
  <StrictMode>
    <App />
  </StrictMode>,
);
```

```powershell
code $HOME\task-api\web\src\App.css
```
```css
:root {
  font-family: system-ui, "Hiragino Sans", "Yu Gothic UI", "Meiryo", sans-serif;
  color: #1f2933;
  background: #f5f7fa;
}
body { margin: 0; }
main { max-width: 640px; margin: 40px auto; padding: 0 16px; }
h1 { font-size: 1.6rem; }
form label { display: block; font-weight: bold; margin-bottom: 4px; }
.row { display: flex; gap: 8px; }
.row input { flex: 1; padding: 8px; font-size: 1rem; border: 1px solid #9aa5b1; border-radius: 6px; }
button { padding: 8px 16px; font-size: 1rem; border: none; border-radius: 6px; background: #2563eb; color: #fff; cursor: pointer; }
button:disabled { background: #9aa5b1; cursor: default; }
button.delete { background: #dc2626; padding: 4px 12px; font-size: 0.9rem; }
.error { background: #fde8e8; color: #9b1c1c; padding: 8px 12px; border-radius: 6px; }
.count, .empty { color: #52606d; }
ul { list-style: none; padding: 0; }
li { display: flex; justify-content: space-between; align-items: center; background: #fff; padding: 10px 12px; margin-bottom: 8px; border-radius: 6px; box-shadow: 0 1px 2px rgb(0 0 0 / 0.08); }
li label { display: flex; align-items: center; gap: 10px; cursor: pointer; overflow-wrap: anywhere; }
li input { width: 18px; height: 18px; }
li.done span { text-decoration: line-through; color: #9aa5b1; }
```

### 12-3. 画面のテストを書いて、手元で動かす
本物の API の代わりに、テストの中で `fetch` の答えを決めておきます。DB も API も動かさずに、画面だけを確かめられます。

```powershell
code $HOME\task-api\web\src\test-setup.ts
```
```ts
// toBeInTheDocument() など、画面のテスト用の確かめ方を使えるようにする
import "@testing-library/jest-dom/vitest";
import { cleanup } from "@testing-library/react";
import { afterEach, vi } from "vitest";

afterEach(() => {
  cleanup(); // テストごとに画面を片付ける
  vi.unstubAllGlobals(); // テストで差し替えた fetch を元に戻す
});
```

```powershell
code $HOME\task-api\web\src\App.test.tsx
```
```tsx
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
```

```powershell
npm test
npm run build
```

| 確かめること | 期待する結果 |
|---|---|
| `npm test` | `Tests  9 passed (9)` |
| `npm run build` | `✓ built in …`。`web/dist/` に `index.html` と `assets/` ができる |

手元の API につないで、ブラウザで試します。API（3100 番）が動いている状態で、次を実行します。

```powershell
npm run dev
```
ブラウザで **http://localhost:5173** を開き、タスクの追加 ・ チェック ・ 削除ができれば OK です。終わったら `Ctrl + C` で止めます。

### 12-4. nginx で配るイメージを作る
画面は、ビルドすると**ただのファイル**（HTML ・ JavaScript ・ CSS）になります。Node.js はいらないので、nginx で配ります。

```powershell
code $HOME\task-api\web\nginx\default.conf.template
```
```nginx
# 画面（React をビルドしたファイル）を配り、/api/… を API に回す nginx の設定
# ${API_URL} は、起動のときに環境変数の値に置き換わる（例：http://task-api:3100）

server_tokens off; # nginx の版を、外に知らせない

server {
    listen 8080; # root でなくても使える番号
    server_name _;
    root /usr/share/nginx/html;
    client_max_body_size 16k; # タスクの登録に、大きなデータはいらない

    # ブラウザーを守るためのヘッダー（どの応答にも付ける）
    add_header Content-Security-Policy "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; object-src 'none'; frame-ancestors 'none'; base-uri 'self'; form-action 'self'" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header X-Frame-Options "DENY" always;
    add_header Referrer-Policy "no-referrer" always;
    add_header Permissions-Policy "camera=(), microphone=(), geolocation=()" always;
    add_header Strict-Transport-Security "max-age=31536000" always;
    add_header Cross-Origin-Opener-Policy "same-origin" always; # ほかのサイトの画面と、同じ窓を分け合わない
    add_header Cross-Origin-Embedder-Policy "require-corp" always; # ほかのサイトのものを、許可なく埋め込まない
    add_header Cross-Origin-Resource-Policy "same-origin" always; # ほかのサイトから読み込ませない

    # OpenShift が「動いているか」を確かめる場所
    location = /healthz {
        access_log off;
        default_type text/plain;
        return 200 "ok\n";
    }

    # /api/tasks → API の /tasks（先頭の /api を外して渡す）
    location /api/ {
        proxy_pass ${API_URL}/;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for; # 本当のアクセス元を API に伝える
        proxy_hide_header X-Content-Type-Options; # 上で付けるので、二重にしない
        proxy_hide_header Cross-Origin-Resource-Policy; # 同上
        proxy_connect_timeout 5s;
        proxy_read_timeout 30s;
    }

    # 名前にハッシュが付いたファイルは、中身が変わると名前も変わるので、長く覚えさせてよい
    location /assets/ {
        expires 1y;
        try_files $uri =404;
    }

    # それ以外は index.html を返す（毎回、新しいものを取りに来させる）
    location / {
        expires -1;
        try_files $uri $uri/ /index.html;
    }
}
```

| 設定 | 理由 |
|---|---|
| `listen 8080` | root でない利用者でも使える番号。OpenShift は root で動かすことを許さない |
| `proxy_pass ${API_URL}/` | `/api/tasks` を、先頭の `/api` を外して API の `/tasks` に渡す。`${API_URL}` は起動のときに環境変数の値になる |
| `X-Forwarded-For` | 本当のアクセス元を API に伝える（12-5） |
| `Content-Security-Policy` など | 自分のサイトのファイルしか読み込ませない、ほかのサイトの枠の中に表示させない、など。ブラウザーを守る |
| `/assets/` を 1 年覚えさせる | ファイル名にハッシュが付いていて、中身が変わると名前も変わるため |
| `try_files … /index.html` | 画面の中の URL（`/some/page` など）を直接開いても、画面が出るようにする |
| `/healthz` | OpenShift が「動いているか」を確かめる場所 |

```powershell
code $HOME\task-api\web\Dockerfile
```
```dockerfile
# ---------- ① ビルド用の段階：React と TypeScript を、ブラウザーで動くファイルに変える ----------
FROM public.ecr.aws/docker/library/node:24-alpine AS build
WORKDIR /app

COPY package.json package-lock.json ./
RUN npm ci

COPY tsconfig.json vite.config.ts index.html ./
COPY src ./src
RUN npm run build

# ---------- ② 実行用の段階：nginx で、できたファイルを配るだけ ----------
# root で動かない nginx（OpenShift の「ランダムな利用者番号」でも動く）
FROM public.ecr.aws/nginx/nginx-unprivileged:1.30-alpine

# OS の部品を最新にする（イメージスキャンで見つかる弱点を減らす）
USER root
RUN apk upgrade --no-cache
USER 101

# API の場所（compose や OpenShift で変えられる）
ENV API_URL=http://task-api:3100

COPY nginx/default.conf.template /etc/nginx/templates/default.conf.template
COPY --from=build /app/dist /usr/share/nginx/html

EXPOSE 8080
```

```powershell
code $HOME\task-api\web\.dockerignore
```
```
# イメージに入れないもの
node_modules
dist
.env
*.log
```

> 💡 `nginx-unprivileged` は、**root で動かない**作りの nginx です。OpenShift は、コンテナを「ランダムな利用者番号」で動かしますが、このイメージはそれでも動きます。

### 12-5. API を直し、compose に画面を足す
**① API に、本当のアクセス元を数えさせる**

nginx を通すと、API から見たアクセス元は、全員が「nginx」になります。そのままでは、8-5 の「1 分に 100 回まで」を**全員で分け合ってしまいます**。そこで、中継の数だけ `X-Forwarded-For` を信じるようにします。

```powershell
code $HOME\task-api\src\app.ts
```
`app.disable("x-powered-by");` の行の下に、次を足します。

```ts
// 前に nginx や OpenShift のルーターがいるときは、本当のアクセス元を X-Forwarded-For から読む
// （読まないと、全員が「nginx から来た」ことになり、下の回数制限を全員で分け合ってしまう）
// TRUST_PROXY_HOPS は、間にいる中継の数（compose は 1、ROSA は 2）。決めていなければ読まない
app.set("trust proxy", Number(process.env.TRUST_PROXY_HOPS) || false);
```

| 動かす場所 | `TRUST_PROXY_HOPS` | 間にいる中継 |
|---|---|---|
| compose | `1` | 画面の nginx |
| ROSA | `2` | OpenShift のルーター → 画面の nginx |
| 決めていない（CI のテストなど） | なし | `X-Forwarded-For` を読まない（今までどおり） |

> ⚠️ 数を実際より多くしないでください。多くすると、利用者が `X-Forwarded-For` に好きな IP アドレスを書いて、回数の制限をすり抜けられるようになります。

**② API のイメージに、画面のフォルダを入れない**

`.dockerignore`（リポジトリのいちばん上）を、次のようにします。

```
# イメージに入れないもの（web/ は画面の別のアプリ。web/Dockerfile で別に作る）
node_modules
dist
test
.env
.git
*.log
web
```

**③ compose に画面を足す**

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

  app:
    build: .
    init: true
    environment:
      DATABASE_URL: postgres://${POSTGRES_USER}:${POSTGRES_PASSWORD}@db:5432/${POSTGRES_DB}
      PORT: "3100"
      TRUST_PROXY_HOPS: "1" # 前に web（nginx）が1つある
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

  # 画面（React を nginx で配る）。ブラウザーで http://localhost:8080 を開く
  web:
    build: ./web
    environment:
      API_URL: http://app:3100 # /api/… をここに回す
    ports:
      - "127.0.0.1:8080:8080"
    depends_on:
      app:
        condition: service_healthy

volumes:
  db-data:
```

```powershell
cd $HOME\task-api
docker compose up -d --build
docker compose ps
```

`web` が `Up` になったら、ブラウザで **http://localhost:8080** を開きます。

| 確かめること | 期待する結果 |
|---|---|
| 画面 | 「タスク管理」の画面が出て、追加 ・ チェック ・ 削除ができる |
| `http://localhost:8080/api/health` | `{"status":"ok","db":"ok"}`（nginx を通して API に届いている） |
| `http://localhost:8080/some/page` | 画面が出る（404 にならない） |

ROSA と同じ「ランダムな利用者番号」でも動くか、確かめておきます。

```powershell
docker run --rm -d --name webuid --user 1000770000:0 --cap-drop ALL -e API_URL=http://host.docker.internal:3100 -p 127.0.0.1:8081:8080 task-api-web
Invoke-RestMethod http://127.0.0.1:8081/api/health
docker rm -f webuid
```
`ok` が 2 つ出れば OK です（`task-api-web` は、compose が作った画面のイメージの名前です）。

### 12-6. CI に画面を足す
`ci.yml` に、次の 3 つを足します。

| 足すもの | すること |
|---|---|
| 「変わった場所を調べる」ジョブ | 最初に、変わったファイルを調べる。`web/` の外が変わったら API のテスト、`web/` かワークフローが変わったら画面のテストを動かす |
| 「画面のテスト」ジョブ | `web/` で、画面のテスト ・ 型チェック ・ ビルド |
| 「画面のセキュリティテスト（ZAP）」ジョブ | ③ のときだけ。画面のコンテナを起動して、ZAP のベースラインスキャンで外から確かめる。見つかっても止めない |

```powershell
code $HOME\task-api\.github\workflows\ci.yml
```
```yaml
# ② feature ブランチへの push と、③ main 向けのプルリクエストで動く CI
# （⑤ タグ付けのときも、release.yml から呼ばれて同じテストが動く）
# 失敗したら ❌ になり、そのジョブの残りのステップは動かない（push や PR そのものは完了する）
# ③ のプルリクエストのときだけ、セキュリティテスト（OWASP ZAP）も動く
# 変わった場所を最初に調べ、API（web/ の外）と画面（web/）のうち、変わったほうのテストだけを動かす
name: CI

on:
  push:
    branches-ignore: [main] # main への push（マージ）では動かさない（③と同じ中身のため）
  pull_request:
    branches: [main] # main に仮マージした状態でテストする
  workflow_call: # release.yml / release-web.yml から呼び出せるようにする
    inputs:
      target:
        description: "テストするもの（api = API、web = 画面）"
        type: string
        default: api

# このワークフローには、コードを読む権限だけを渡す
permissions:
  contents: read

jobs:
  # どこが変わったかを調べる（API と画面の、どちらのテストを動かすかを決める）
  changes:
    name: 変わった場所を調べる
    runs-on: ubuntu-24.04
    outputs:
      api: ${{ steps.diff.outputs.api }}
      web: ${{ steps.diff.outputs.web }}
    steps:
      - name: コードを取ってくる（比べるため、履歴もすべて）
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          fetch-depth: 0

      - name: 変わったファイルを調べる
        id: diff
        env:
          TARGET: ${{ inputs.target }}
          BASE_REF: ${{ github.base_ref }}
        run: |
          # ⑤ のタグから呼ばれたとき：呼んだ側が決めたものだけ
          if [ -n "$TARGET" ]; then
            [ "$TARGET" = "api" ] && api=true || api=false
            [ "$TARGET" = "web" ] && web=true || web=false
          else
            # ③ は main との差、② は main から分かれたところとの差を見る
            base="origin/${BASE_REF:-main}"
            if files=$(git diff --name-only "$base"...HEAD); then
              echo "変わったファイル："; echo "$files"
              # web/ の外が変わった → API。web/ かワークフローが変わった → 画面
              echo "$files" | grep -qv '^web/' && api=true || api=false
              echo "$files" | grep -qE '^(web/|\.github/workflows/)' && web=true || web=false
            else
              echo "比べられなかったので、両方のテストを動かします"
              api=true; web=true
            fi
          fi
          echo "API のテスト：$api ／ 画面のテスト：$web"
          echo "api=$api" >> "$GITHUB_OUTPUT"
          echo "web=$web" >> "$GITHUB_OUTPUT"

  # 下のジョブの if の考え方：
  #   「変わっていない（false）」と分かったときだけ飛ばす（飛ばしたジョブは、必須チェックでは合格になる）
  #   調べるジョブが失敗して分からないときは、念のため動かす
  unit-test:
    name: 単体テスト
    needs: changes
    if: ${{ !cancelled() && needs.changes.outputs.api != 'false' }}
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
    needs: changes
    if: ${{ !cancelled() && needs.changes.outputs.api != 'false' }}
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

  # ③ main 向けのプルリクエストのときだけ動く（②の push や、⑤のタグのときは動かない）
  # アプリを起動して、OWASP ZAP で外から攻撃してみる（DAST）
  # 弱点が見つかっても止めない（⚠ の知らせを出す）。結果は必ず人が確認する
  security-test:
    name: セキュリティテスト（ZAP）
    needs: changes
    if: ${{ !cancelled() && github.event_name == 'pull_request' && needs.changes.outputs.api != 'false' }}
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

  # 画面（web/）のテスト：型チェック、画面のテスト（Vitest）、ビルド
  web-test:
    name: 画面のテスト
    needs: changes
    if: ${{ !cancelled() && needs.changes.outputs.web != 'false' }}
    runs-on: ubuntu-24.04
    defaults:
      run:
        working-directory: web
    steps:
      - name: コードを取ってくる
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1

      - name: Node.js を用意する
        uses: actions/setup-node@8fccf151e3ba8038c300f83b40c8fd1e94f9c5ce # v7.2.0
        with:
          node-version: 24
          cache: npm
          cache-dependency-path: web/package-lock.json

      - name: 部品をインストール
        run: npm ci

      - name: 画面のテスト
        run: npm test

      - name: 型チェックとビルド
        run: npm run build

  # ③ のプルリクエストで、画面が変わったときだけ動く
  # 画面のコンテナ（nginx）を起動して、OWASP ZAP で外から確かめる（ヘッダーの付け忘れなど）
  # API の確かめは、上の「セキュリティテスト（ZAP）」がする。ここでは API は動かさない
  web-security-test:
    name: 画面のセキュリティテスト（ZAP）
    needs: changes
    if: ${{ !cancelled() && github.event_name == 'pull_request' && needs.changes.outputs.web != 'false' }}
    runs-on: ubuntu-24.04
    env:
      ZAP_IMAGE: ghcr.io/zaproxy/zaproxy:2.17.0@sha256:9624669db72f54d86c4b46a7064518bd9bf79d8c61a4c31befa9923489f328af
    steps:
      - name: コードを取ってくる
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1

      - name: 画面のイメージを作って起動する
        run: |
          docker build -t task-web:ci web
          docker run -d --name web -p 8080:8080 -e API_URL=http://127.0.0.1:3100 task-web:ci
          for i in $(seq 1 30); do
            if curl -fsS http://localhost:8080/healthz; then echo "✅ 画面が起動しました"; exit 0; fi
            sleep 1
          done
          echo "::error title=画面の起動::30秒たっても画面が起動しませんでした"
          docker logs web
          exit 1

      - name: セキュリティテスト（OWASP ZAP のベースラインスキャン）
        id: zap
        continue-on-error: true # 弱点が見つかっても、次のステップへ進む
        run: |
          # 確かめたうえで「問題なし」とした項目は、web/zap-baseline.conf に理由と一緒に書いてある
          mkdir -p zap && chmod 777 zap
          cp web/zap-baseline.conf zap/
          status=0
          docker run --rm --network host -v "$PWD/zap:/zap/wrk:rw" "$ZAP_IMAGE" \
            zap-baseline.py -t http://localhost:8080 -c zap-baseline.conf \
            -r zap-web-report.html -w zap-web-report.md || status=$?
          # 終わりの番号の意味：0 = 問題なし、1 = FAIL あり、2 = WARN あり、3 = ZAP 自体のエラー
          {
            echo "## 画面のセキュリティテスト（OWASP ZAP）の結果"
            if [ -f zap/zap-web-report.md ]; then cat zap/zap-web-report.md; else echo "レポートが作られませんでした（終わりの番号：$status）"; fi
          } >> "$GITHUB_STEP_SUMMARY"
          echo "status=$status" >> "$GITHUB_OUTPUT"
          exit $status

      - name: 弱点が見つかったことを知らせる
        if: steps.zap.outcome == 'failure'
        run: |
          if [ "${{ steps.zap.outputs.status }}" = "3" ]; then
            echo "::warning title=画面のセキュリティテスト::ZAP がうまく動きませんでした。ログを確認してください"
          else
            echo "::warning title=画面のセキュリティテスト::弱点（FAIL か WARN）が見つかりました。実行結果のページ（Summary）と、レポート（zap-web-report）を必ず確認してください"
          fi

      - name: レポートを保存する
        if: always()
        uses: actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7.0.2
        with:
          name: zap-web-report
          path: |
            zap/zap-web-report.html
            zap/zap-web-report.md
          if-no-files-found: warn
```

| 書き方 | 理由 |
|---|---|
| `if: … != 'false'` | 「変わっていない」と分かったときだけ飛ばす。調べるジョブが失敗して分からないときは、念のため動かす |
| ワークフローの `paths:` は使わない | `paths:` でワークフローごと動かさないと、必須チェックが「待ち」のままになり、マージできなくなる。**ジョブを `if` で飛ばしたときは、必須チェックは合格**になる |
| `inputs.target` | ⑤ のタグから呼ぶときに、API（`api`）と画面（`web`）のどちらをテストするかを、呼ぶ側が決める |

ZAP で見つかったもののうち、確かめたうえで「問題なし」とした項目を、理由と一緒に書いておきます。

```powershell
code $HOME\task-api\web\zap-baseline.conf
```
```
# 画面の ZAP（ベースラインスキャン）で、確かめたうえで「問題なし」とした項目
# 形：ルールの番号<TAB>IGNORE<TAB>(理由)
10049	IGNORE	(Storable and Cacheable Content：/assets/ はファイル名にハッシュが付くので、わざと長くキャッシュさせている。index.html は no-cache)
10109	IGNORE	(Modern Web Application：React の画面だと知らせるだけの情報。弱点ではない)
```

> ⚠️ 項目の番号と `IGNORE` と理由の間は、**タブ**で区切ります（スペースではありません）。

`release.yml`（API のリリース）も 2 か所直します。

① テストを呼ぶところに、`with: target: api` を足します。

```yaml
  tests:
    name: テスト
    needs: check-tag # タグが main のコミットに付いているときだけ動く
    uses: ./.github/workflows/ci.yml # 単体テストと機能テスト（ci.yml と同じもの）
    with:
      target: api
```

② 最後の「/health を確かめる」を、次に置き換えます。API には外からの入口（Route）がなくなるので、画面の Route を通して確かめます。

```yaml
      - name: /health を確かめる
        if: steps.check.outputs.skip != 'true'
        run: |
          # API には外からの入口（Route）がないので、画面（task-web）の Route の /api/health で確かめる
          if ! host=$(oc get route task-web -n task-api -o jsonpath='{.spec.host}' 2>/dev/null) || [ -z "$host" ]; then
            echo "✅ 画面がまだないので、Pod の準備の確認（readiness：/health）が通ったことで確かめました" >> "$GITHUB_STEP_SUMMARY"
            exit 0
          fi
          echo "::add-mask::$host" # Route の名前（クラスターの名前を含む）を、公開のログに出さない
          curl -fsS --retry 6 --retry-delay 5 --retry-all-errors "https://$host/api/health" | tee health.json
          grep -q '"status":"ok"' health.json
          echo "✅ 画面の Route を通して、API の /health が ok を返しました（$(cat health.json)）" >> "$GITHUB_STEP_SUMMARY"
```

### 12-7. 画面のリリースと、ROSA のマニフェストを書く
**① 画面のリリース**

`web-v1.0.0` のようなタグで動きます。中身は `release.yml` とほぼ同じで、違うのは次のところです。

| | API（`release.yml`） | 画面（`release-web.yml`） |
|---|---|---|
| タグ | `v*` | `web-v*` |
| テスト | `target: api` | `target: web` |
| イメージの作り方 | `docker build .` | `docker build web` |
| ECR | `task-api:v1.0.4` | `task-api-web:v1.0.0`（タグの `web-` を外す） |
| Security タブの分類 | `trivy-image` | `trivy-web-image` |
| デプロイするもの | `deploy/openshift/app/` | `deploy/openshift/web/` |
| 最後の確認 | 画面の Route の `/api/health` | 画面の Route の `/` と `/api/health` |

```powershell
code $HOME\task-api\.github\workflows\release-web.yml
```
```yaml
# 画面（web/）のリリース。web-v で始まるタグ（web-v1.0.0 など）を付けたときに動く
# （API のリリースは release.yml。v で始まるタグで動く。2つは別々に出せる）
# タグの確認 → 画面のテスト・コードスキャン（同時に動く）→ イメージを作る → イメージスキャン
# → ⑤-5 ECR（task-api-web）に登録 → ⑥ 人が承認（Environment「production」）→ ⑦ ROSA にデプロイ
# イメージスキャンで弱点が見つかっても止めない。結果は必ず人が確認してから、⑥ で承認する
name: Release（画面）

on:
  push:
    tags: ["web-v*"]

permissions:
  contents: read

jobs:
  check-tag:
    name: タグの確認
    runs-on: ubuntu-24.04
    outputs:
      version: ${{ steps.version.outputs.version }}
    steps:
      - name: コードを取ってくる（main の履歴も）
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          fetch-depth: 0

      - name: タグが main のコミットに付いているか確かめる
        run: |
          git rev-list --first-parent origin/main > main-commits.txt
          if grep -qx "$GITHUB_SHA" main-commits.txt; then
            echo "✅ $GITHUB_REF_NAME は main のコミット（${GITHUB_SHA:0:7}）に付いています"
          else
            echo "::error title=タグの確認::$GITHUB_REF_NAME が main のコミットに付いていません。main にマージした後のコミットにタグを付けてください"
            exit 1
          fi

      - name: 版の番号を取り出す（web-v1.0.0 → v1.0.0）
        id: version
        run: |
          version="${GITHUB_REF_NAME#web-}"
          if ! echo "$version" | grep -qE '^v[0-9]+\.[0-9]+\.[0-9]+$'; then
            echo "::error title=タグの確認::タグは web-v1.0.0 の形にしてください（今は $GITHUB_REF_NAME）"
            exit 1
          fi
          echo "version=$version" >> "$GITHUB_OUTPUT"

  tests:
    name: テスト
    needs: check-tag
    uses: ./.github/workflows/ci.yml # 画面のテスト（ci.yml と同じもの）
    with:
      target: web

  codeql:
    name: コードスキャン
    needs: check-tag
    permissions:
      contents: read
      security-events: write
    uses: ./.github/workflows/codeql.yml

  image:
    name: イメージ作成とスキャン
    needs: [check-tag, tests] # テストが成功したときだけ動く
    runs-on: ubuntu-24.04
    environment: registry # ⑤-5 で AWS に入れるのは、この Environment（決めたタグだけ）からだけ
    permissions:
      contents: read
      security-events: write
      id-token: write # ⑤-5 で GitHub の OIDC の身分証明を受け取るため
    env:
      IMAGE: task-web:${{ needs.check-tag.outputs.version }}
      VERSION: ${{ needs.check-tag.outputs.version }}
    steps:
      - name: コードを取ってくる
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1

      - name: コンテナのイメージを作る
        run: docker build -t "$IMAGE" web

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
              "$IMAGE" || status=$?
            echo '```'
          } > scan-result.md
          cat scan-result.md >> "$GITHUB_STEP_SUMMARY"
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
          category: trivy-web-image # API のイメージの結果とは分けて登録する

      # ---------- ⑤-5 ECR に登録 ----------
      - name: AWS に入る（OIDC。鍵は置かない）
        uses: aws-actions/configure-aws-credentials@e1253824e5c10ff9df46874f81ed3ec929e19cfd # v6.3.0
        with:
          role-to-assume: ${{ secrets.AWS_ROLE_ARN }} # task-api-github-ecr-push（ECR の task-api と task-api-web への push だけ）
          aws-region: ap-northeast-1
          mask-aws-account-id: true # アカウント番号をログに出さない（公開リポジトリのため）

      - name: ⑤-5 ECR に登録する
        env:
          ECR_REGISTRY: ${{ secrets.ECR_REGISTRY }}
        run: |
          aws ecr get-login-password | docker login --username AWS --password-stdin "$ECR_REGISTRY"
          docker tag "$IMAGE" "$ECR_REGISTRY/task-api-web:$VERSION"
          docker push "$ECR_REGISTRY/task-api-web:$VERSION"
          echo "✅ ECR に task-api-web:$VERSION を登録しました" >> "$GITHUB_STEP_SUMMARY"

  # ---------- ⑥ 承認 → ⑦ ROSA にデプロイ ----------
  deploy:
    name: ROSA にデプロイ
    needs: [check-tag, image]
    runs-on: ubuntu-24.04
    environment: production # ⑥ 承認者が Approve するまで、このジョブは始まらない
    permissions:
      contents: read
    env:
      IMAGE: ${{ secrets.ECR_REGISTRY }}/task-api-web:${{ needs.check-tag.outputs.version }}
      OC_SERVER: ${{ secrets.OC_SERVER }}
      OC_TOKEN: ${{ secrets.OC_TOKEN }}
      OC_VERSION: "4.22.22"
      OC_SHA256: dafaca983ff4a1de782fc0f281552789955a2020cdbddd8f505d16f0f7d879aa
    steps:
      - name: クラスターの接続情報があるか確かめる
        id: check
        run: |
          if [ -z "$OC_SERVER" ] || [ -z "$OC_TOKEN" ]; then
            echo "::warning title=ROSA にデプロイ::Environment「production」に OC_SERVER と OC_TOKEN がないので、⑦ を飛ばしました（クラスターが動いていないとき）"
            echo "skip=true" >> "$GITHUB_OUTPUT"
          fi

      - name: コードを取ってくる
        if: steps.check.outputs.skip != 'true'
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1

      - name: oc を入れる
        if: steps.check.outputs.skip != 'true'
        run: |
          curl -fsSLo oc.tar.gz "https://mirror.openshift.com/pub/openshift-v4/clients/ocp/$OC_VERSION/openshift-client-linux-$OC_VERSION.tar.gz"
          echo "$OC_SHA256  oc.tar.gz" | sha256sum -c -
          tar -xzf oc.tar.gz oc
          sudo mv oc /usr/local/bin/oc
          oc version --client

      - name: ⑦ 新しいイメージに入れ替える
        if: steps.check.outputs.skip != 'true'
        run: |
          oc login --server="$OC_SERVER" --token="$OC_TOKEN" > /dev/null
          for f in deploy/openshift/web/*.yaml; do
            sed "s|IMAGE_PLACEHOLDER|$IMAGE|g" "$f" | oc apply -n task-api -f -
          done
          oc rollout status deployment/task-web -n task-api --timeout=5m

      - name: 画面と API を確かめる
        if: steps.check.outputs.skip != 'true'
        run: |
          host=$(oc get route task-web -n task-api -o jsonpath='{.spec.host}')
          echo "::add-mask::$host" # Route の名前（クラスターの名前を含む）を、公開のログに出さない
          curl -fsS --retry 6 --retry-delay 5 --retry-all-errors -o index.html "https://$host/"
          grep -q '<div id="root">' index.html
          curl -fsS --retry 6 --retry-delay 5 --retry-all-errors "https://$host/api/health" | tee health.json
          grep -q '"status":"ok"' health.json
          {
            echo "✅ 画面（/）が開けました"
            echo "✅ 画面を通して、API の /health が ok を返しました（$(cat health.json)）"
          } >> "$GITHUB_STEP_SUMMARY"
```

**② ROSA のマニフェスト**

```powershell
mkdir deploy\openshift\web
git mv deploy/openshift/app/route.yaml deploy/openshift/web/route.yaml
```
API の Route は使わなくなるので、画面のフォルダに移して、画面用に書き換えます。

```powershell
code $HOME\task-api\deploy\openshift\web\route.yaml
```
```yaml
# 利用者からの入口（HTTPS）。ここが、ただ1つの公開の URL になる
# 名前（ホスト名）は ROSA が自動で付ける
apiVersion: route.openshift.io/v1
kind: Route
metadata:
  name: task-web
  labels:
    app: task-web
spec:
  to:
    kind: Service
    name: task-web
  port:
    targetPort: http
  tls:
    termination: edge # HTTPS はルーターで受けて、Pod へはクラスターの中で渡す
    insecureEdgeTerminationPolicy: Redirect # http で来たら https に移す
```

```powershell
code $HOME\task-api\deploy\openshift\web\service.yaml
```
```yaml
# 画面の Pod への入口（クラスターの中）
apiVersion: v1
kind: Service
metadata:
  name: task-web
  labels:
    app: task-web
spec:
  selector:
    app: task-web
  ports:
    - name: http
      port: 8080
      targetPort: http
```

```powershell
code $HOME\task-api\deploy\openshift\web\deployment.yaml
```
```yaml
# 画面（nginx で React を配り、/api/… を API の Service に回す）
# ⑦ のデプロイのたびに、release-web.yml が IMAGE_PLACEHOLDER を
# ECR のイメージ（例：<レジストリ>/task-api-web:v1.0.0）に置き換えて oc apply する
apiVersion: apps/v1
kind: Deployment
metadata:
  name: task-web
  labels:
    app: task-web
spec:
  replicas: 1
  revisionHistoryLimit: 3
  selector:
    matchLabels:
      app: task-web
  strategy:
    type: RollingUpdate
    rollingUpdate:
      maxUnavailable: 0 # 新しい Pod が準備できるまで、古い Pod を止めない
      maxSurge: 1
  template:
    metadata:
      labels:
        app: task-web
    spec:
      securityContext:
        runAsNonRoot: true # ユーザー番号は OpenShift が決める（restricted-v2）
        seccompProfile:
          type: RuntimeDefault
      containers:
        - name: web
          image: IMAGE_PLACEHOLDER
          ports:
            - name: http
              containerPort: 8080
          env:
            - name: API_URL # /api/… の回し先（API の Service。クラスターの中だけで通じる名前）
              value: http://task-api:3100
          readinessProbe:
            httpGet:
              path: /healthz
              port: http
            periodSeconds: 10
          livenessProbe:
            httpGet:
              path: /healthz
              port: http
            initialDelaySeconds: 5
            periodSeconds: 20
          securityContext:
            allowPrivilegeEscalation: false
            capabilities:
              drop: ["ALL"]
          resources:
            requests:
              cpu: 20m
              memory: 32Mi
            limits:
              memory: 128Mi
```

API の `deploy/openshift/app/deployment.yaml` の、アプリの `env:` の `PORT` の下に、次を足します。

```yaml
            - name: TRUST_PROXY_HOPS # 前にいる中継の数（OpenShift のルーター → 画面の nginx の 2 つ）
              value: "2"
```

`deploy/openshift/README.md` も、画面に合わせて直します。

```powershell
code $HOME\task-api\deploy\openshift\README.md
```
````markdown
# ROSA（OpenShift）へのデプロイの設定

| フォルダ | 中身 | だれが ・ いつ使うか |
|---|---|---|
| `admin/` | ⑦ で GitHub Actions が使う ServiceAccount と権限 | 人が cluster-admin で、クラスターを作るたびに1回 |
| `app/` | API の Deployment ・ Service と、RDS の証明書（ConfigMap） | `release.yml` の「ROSA にデプロイ」が、`v*` のタグのたびに自動で使う |
| `web/` | 画面（nginx）の Deployment ・ Service ・ Route | `release-web.yml` の「ROSA にデプロイ」が、`web-v*` のタグのたびに自動で使う |

外からの入口（Route）は、画面の `task-web` の 1 つだけです。API には Route を作らず、画面の nginx が `/api/…` をクラスターの中で API の Service（`task-api:3100`）に回します。

本物の秘密（RDS のパスワード、トークン）は、ここには置きません。

## クラスターを作るたびにやること（cluster-admin で）

```bash
oc new-project task-api
oc apply -n task-api -f deploy/openshift/admin/
```

RDS にアプリ用のユーザー `taskapp_app` を作り、接続情報を Secret `task-api-db` に入れます（パスワードは画面に出ません）。

```bash
AWS_PROFILE=<AWS のプロファイル> bash deploy/openshift/admin/setup-db-user.sh
```

- RDS の管理者パスワードは Secrets Manager が 7 日ごとに変えるので、アプリには使わせません
- 接続文字列は `?sslmode=verify-full` 付きです。通信を暗号化し、相手が本物の RDS かも確かめます。確かめるための RDS の証明書は `app/rds-ca.yaml`（ConfigMap）にあり、環境変数 `NODE_EXTRA_CA_CERTS` でアプリに渡します

GitHub の Environment「production」に、接続先とトークンを入れます。トークンは画面に出さずに、そのまま渡します。

```bash
oc whoami --show-server | gh secret set OC_SERVER --env production
oc extract secret/task-api-deployer-token -n task-api --keys=token --to=- | gh secret set OC_TOKEN --env production
```

## デプロイのしくみ

| | API（`v1.0.4` など） | 画面（`web-v1.0.0` など） |
|---|---|---|
| ワークフロー | `release.yml` | `release-web.yml` |
| ECR | `task-api:v1.0.4` | `task-api-web:v1.0.0` |
| 置き換えて `oc apply` するもの | `app/*.yaml` | `web/*.yaml` |
| 入れ替えの完了を待つ | `deployment/task-api` | `deployment/task-web` |
| 最後の確認 | 画面の Route の `/api/health`（画面がまだなければ、readiness で確認） | 画面の Route の `/` と `/api/health` |

初めて出すときは、API → 画面の順に出します（画面の nginx は、起動のときに API の Service の名前を引くため）。

Pod は起動の前に、`initContainers` で `node dist/migrate.js` を動かしてテーブルを作ります（すでにあれば何もしません）。
````

> 💡 ⑦ で使う ServiceAccount（11-7 の `deployer.yaml`）は、Deployment ・ Service ・ Route をプロジェクトの中で作れる権限をすでに持っているので、直す必要はありません。

### 12-8. AWS と GitHub の設定を足す
ここからは **Git Bash** で、`cd ~/task-api` してから実行します。
11-1 のとおり、AWS にログインしてから実行します。

**① 画面用の ECR のリポジトリ**（11-2 と同じ設定）

```bash
aws ecr create-repository --repository-name task-api-web \
  --image-tag-mutability IMMUTABLE \
  --image-scanning-configuration scanOnPush=true \
  --encryption-configuration encryptionType=AES256 \
  --tags Key=Project,Value=task-api
aws ecr put-lifecycle-policy --repository-name task-api-web --lifecycle-policy-text \
  '{"rules":[{"rulePriority":1,"description":"untagged 7 days","selection":{"tagStatus":"untagged","countType":"sinceImagePushed","countUnit":"days","countNumber":7},"action":{"type":"expire"}}]}'
POLICY=$(aws ecr get-repository-policy --repository-name task-api --query policyText --output text)
aws ecr set-repository-policy --repository-name task-api-web --policy-text "$POLICY"
```
最後の 2 行は、`task-api` と同じ「ROSA のワーカーだけが読める」設定を写しています。

**② IAM ロールに、画面のリポジトリへの push を許す**（11-3 の `PERM` の `Resource` を 2 つにする）

```bash
ACCT=$(aws sts get-caller-identity --query Account --output text)
PERM=$(cat <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    { "Sid": "EcrLogin", "Effect": "Allow", "Action": "ecr:GetAuthorizationToken", "Resource": "*" },
    { "Sid": "PushTaskApiRepos", "Effect": "Allow",
      "Action": ["ecr:BatchCheckLayerAvailability","ecr:InitiateLayerUpload","ecr:UploadLayerPart","ecr:CompleteLayerUpload","ecr:PutImage","ecr:BatchGetImage","ecr:DescribeImages"],
      "Resource": ["arn:aws:ecr:ap-northeast-1:${ACCT}:repository/task-api",
                   "arn:aws:ecr:ap-northeast-1:${ACCT}:repository/task-api-web"] }
  ]
}
EOF
)
aws iam put-role-policy --role-name task-api-github-ecr-push \
  --policy-name ecr-push-task-api --policy-document "$PERM"
```
`put-role-policy` は、同じ名前の権限を**上書き**します。ほかのリポジトリには、今までどおり push できません。

**③ Environment で、`web-v*` のタグも通す**

```bash
REPO=<GitHub のユーザー名>/task-api
gh api -X POST repos/$REPO/environments/registry/deployment-branch-policies -f name='web-v*' -f type=tag
gh api -X POST repos/$REPO/environments/production/deployment-branch-policies -f name='web-v*' -f type=tag
```

**④ main を守るルールに、「画面のテスト」を足す**（12-9 の PR で、一度「画面のテスト」が動いた後にやります）

1. リポジトリの「Settings」→「Rules」→「Rulesets」→「main を守る」を開きます
2. 「Require status checks to pass」の「Add checks」で `画面のテスト` を選びます
3. 「Save changes」を押します

| ③ ・ ④ のあと | 動き |
|---|---|
| `web-v1.0.0` のタグ | `registry` で ECR に入れ、`production` で承認を待つ |
| 画面のテストが ❌ の PR | マージできない |
| API だけを変えた PR | 「画面のテスト」は飛ばされ（合格の扱い）、マージできる |

### 12-9. PR を通して、API ・ 画面の順に出す
**① PR を作る**

```powershell
git add -A
git status
git commit -m "画面（React）を追加し、nginx で API につなぐ"
git push -u origin web-frontend
gh pr create --base main --fill
```

PR で、次のチェックが ✅ になれば、12-8 ④ をやってからマージします。

| チェック | 期待する結果 |
|---|---|
| 変わった場所を調べる | API と画面の両方が `true`（両方とも変えたため） |
| 単体テスト ・ 機能テスト ・ 画面のテスト | ✅ |
| セキュリティテスト（ZAP）・ 画面のセキュリティテスト（ZAP） | ✅、Summary で `WARN-NEW: 0` |

```powershell
gh pr merge --merge --delete-branch
git switch main
git pull
```

**② API を先に出す**（`TRUST_PROXY_HOPS` を入れるため。画面の nginx は、起動のときに API の Service の名前を引くので、API が先に要ります）

```powershell
git tag -a v1.0.4 -m "v1.0.4"
git push origin v1.0.4
```
「Actions」→「Release」で承認すると、⑦ の最後は「画面がまだないので、Pod の準備の確認（readiness：/health）が通ったことで確かめました」になります（正しい動きです）。

**③ 画面を出す**

```powershell
git tag -a web-v1.0.0 -m "web-v1.0.0"
git push origin web-v1.0.0
```
「Actions」→「Release（画面）」で、画面のテスト（API のテストは飛ばされる）→ Trivy → ECR に `task-api-web:v1.0.0` → 承認 →「画面と API を確かめる」まで ✅ になれば OK です。

**④ ブラウザで確かめる**

Git Bash で実行します。
```bash
oc get route task-web -n task-api -o jsonpath='{.spec.host}'; echo
```
表示されたホスト名を、ブラウザで `https://<ホスト名>` として開きます。

| 確かめること | 期待する結果 |
|---|---|
| 画面 | タスクの一覧が出て、追加 ・ チェック ・ 削除ができる（データは RDS に入る） |
| `https://<ホスト名>/api/health` | `{"status":"ok","db":"ok"}` |
| `http://<ホスト名>` | `https://` に移される |

**⑤ 古い API の Route を消す**（11章でクラスターに作った Route が残っている場合だけ）

`route.yaml` を `app/` から移したので、⑦ は API の Route をもう作りません。ただし、**すでにクラスターにある Route は、自動では消えません**。画面から使えることを確かめてから、cluster-admin で消します。

```bash
oc get route -n task-api
oc delete route task-api -n task-api
```
消えるのは「外からの入口」だけです。API の Pod ・ Service ・ RDS のデータはそのまま残り、画面からは今までどおり使えます。消した後に API を直接試すときは、`https://<画面のホスト名>/api/tasks` のように、画面の URL を使います。

> 💡 11-8 でクラスターを作り直したときは、API の Route はもう作られません。11-8 のあと、API（`v*`）→ 画面（`web-v*`）の順に、新しいタグを付けて出し直します。

---

## 13. 日常の作業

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

### 画面（web）
| やりたいこと | コマンド |
|---|---|
| 画面を開く | `docker compose up -d` の後、ブラウザで http://localhost:8080 |
| 画面のテスト | `cd web` → `npm test` |
| 画面を開発用に起動する | API を動かしたまま、`cd web` → `npm run dev` → http://localhost:5173（保存すると、すぐ画面に出る） |
| 画面だけを作り直す | `docker compose up -d --build web` |
| 画面のログを見る | `docker compose logs web` |

### 変更を入れる流れ
| # | やること | コマンド |
|---|---|---|
| ① | ブランチを作って直し、単体テストを動かす | `git switch -c <ブランチ名>` → `npm run test:unit`（機能テストも見るなら `npm test`）。画面を直したら `cd web` → `npm test` |
| ② | push する（GitHub Actions が動く） | `git push -u origin <ブランチ名>` → `gh run watch` |
| ③ | PR を作る | `gh pr create --base main` → PR の画面で ✅ を確かめる。セキュリティテスト（ZAP）に ⚠ があれば、Summary とレポートを確かめる |
| ④ | マージする | `gh pr merge --merge --delete-branch` → `git switch main` → `git pull` |
| ⑤ | リリースするときだけ、タグを付ける | API：`git tag -a v1.0.5 -m "v1.0.5"` → `git push origin v1.0.5`。画面：`git tag -a web-v1.0.1 -m "web-v1.0.1"` → `git push origin web-v1.0.1`。Summary と Security タブを確かめる |
| ⑥ | スキャン結果を確かめて、承認する | 「Actions」→「Release」（画面は「Release（画面）」）→「Review deployments」→ `production` →「Approve and deploy」 |
| ⑦ | デプロイを確かめる | 「ROSA にデプロイ」が ✅。クラスターを作り直した後は、先に 11-8 をやる |

---

## 14. 動作確認チェックリスト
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
- [ ] （C）タグを付けると、⑤-5 で ECR に `task-api:<タグ>` が登録される
- [ ] （C）「ROSA にデプロイ」は、⑥ で承認するまで Waiting で止まる
- [ ] （C）承認すると、⑦ の入れ替えと `/health` の確認まで ✅ になる
- [ ] （C）Route の `https://…/health` が `{"status":"ok","db":"ok"}` を返し、タスクを登録 ・ 一覧できる
- [ ] （C）RDS はインターネットから見えず（`PubliclyAccessible: False`）、削除保護が付いている
- [ ] （C）公開のログに、アカウント番号と Route の名前が出ていない（`***`）
- [ ] （D）`web/` で `npm test` が 9 件通り、`npm run build` ができる
- [ ] （D）`docker compose ps` で `web` が `Up`。http://localhost:8080 で、追加 ・ チェック ・ 削除ができる
- [ ] （D）http://localhost:8080/api/health が `{"status":"ok","db":"ok"}` を返す
- [ ] （D）画面だけを変えた PR では API のテストが、API だけを変えた PR では画面のテストが `skipping` になり、マージできる
- [ ] （D）PR で「画面のセキュリティテスト（ZAP）」が動き、`WARN-NEW: 0`
- [ ] （D）`web-v*` のタグで、ECR に `task-api-web:<版>` が登録され、承認すると「画面と API を確かめる」まで ✅ になる
- [ ] （D）画面の Route から使える。`oc get route -n task-api` が `task-web` だけ（API の Route がない）
- [ ] （D）画面の応答に `Content-Security-Policy` のヘッダーがある

---

## 15. トラブルシューティング
15-1〜15-9 は、構築中に実際に起きた問題とその対処です。15-10〜15-12 は起きやすい問題、15-13〜15-16 は Windows で起きやすい問題、15-17 以降は GitHub Actions（B3・B4）、15-28 以降はクラウド（C）、15-35 以降は画面（D）に関する問題です。

### 15-1. `Cannot POST /tasks` の HTML が返る（新しいコードが動かない）
- 症状：`curl` などで `/tasks` を呼ぶと、JSON ではなく `<pre>Cannot POST /tasks</pre>` という HTML が返る。`npm run dev` のターミナルに `EADDRINUSE` と出ている
- 原因：前に起動した古いサーバー（A1 の `npm start` など）が、3100 番を使ったまま残っている。新しいコードは起動に失敗していて、通知は古いサーバーに届いている
- 対処：古いサーバーを `Ctrl + C` で止める。どこで動いているか分からないときは、次のように探して止める
  ```powershell
  Get-NetTCPConnection -LocalPort 3100 -State Listen | Select-Object OwningProcess
  Stop-Process -Id <OwningProcess の番号>
  ```
  A5 の後は、`app` のコンテナが 3100 番を使っていることもある（`docker compose stop app` で止める）

### 15-2. `unauthorized: incorrect username or password`（イメージが取ってこられない）
- 原因：Docker に、古い Docker Hub のログイン情報が残っている
- 対処：この手順書は Amazon ECR Public（`public.ecr.aws/...`）のイメージを使うので、ふつうは起きない。`image:` を `postgres:17-alpine` のように Docker Hub の書き方に変えた場合は、`docker logout` を実行する

### 15-3. `unauthorized: email must be verified before using account`
- 原因：Docker Hub のアカウントの、メールアドレスの確認が終わっていない。確認した後も、PC の Docker が確認前のログイン情報を持っていると、同じエラーになる
- 対処：確認メールのリンクを押してから、`docker logout` → `docker login` でログインし直す。または ECR Public のイメージを使う（この手順書のまま）

### 15-4. `npm test` で `28P01`（`auth_failed`）になる
- 症状：`Serialized Error: { ... code: '28P01', ... routine: 'auth_failed' }`、`Tests  no tests`
- 原因：`.env` の `TEST_DATABASE_URL` のパスワードが違う。よくあるのは、`<自分で決めたパスワード>` のまま、または消しただけで**空っぽ**（`taskapp:@localhost`）
- 対処：`TEST_DATABASE_URL` の行を消し、`DATABASE_URL` の行をコピーして、先頭を `TEST_DATABASE_URL=` に、最後の `/taskdb` を `/taskdb_test` に変える

### 15-5. 送ったリクエストが、思ったのと違う結果になる
- 原因：VS Code でファイルを**保存していない**（タブに `●` が付いている）。または、別のフォルダの同じ名前のファイル（ci-cd-tool の `tsconfig.json` など）を開いて書き換えている
- 対処：タブの `●` が消えるまで保存する。タブにマウスを乗せて、どのフォルダのファイルか確かめる

### 15-6. `.env.example` に本物のパスワードを書いてしまった
- 原因：`.env` を直すときに、`.env.example` にも同じように本物のパスワードを入れてしまった
- 対処（**push する前に気づいた場合**）：`.env.example` を `<自分で決めたパスワード>` に戻して保存し、`git add .env.example` でもう一度選び直す（`git add` は、実行したときの中身を記録するため）
- 対処（**push した後に気づいた場合**）：もう公開されたものとして扱う。ファイルを直して push するだけでは、**履歴に残る**。そのパスワードは二度と使わず、`.env` と DB のパスワードを変える（DB のデータを消してよければ、`docker compose down -v` で作り直すのが簡単）

### 15-7. `git init` で hint や Reinitialized と表示される
- `hint: ...`：最初のブランチ名についての案内。エラーではない。`git branch -m main` で `main` にする
- `Reinitialized existing Git repository`：`git init` を2回実行した。コミット前なら問題ない

### 15-8. `push declined due to email privacy restrictions`（`GH007`）
- 原因：GitHub でメールアドレスを非公開にしているのに、コミットに本物のアドレスが入っている
- 対処：7-2 のとおり noreply アドレスを設定し、`git commit --amend --reset-author --no-edit` で直前のコミットのアドレスを直してから、もう一度 push する

### 15-9. CodeQL で `Missing rate limiting` が出る
- 原因：DB を使う入口に、アクセス回数の制限がない
- 対処：8-5 のとおり、`express-rate-limit` を入れる。push して再検査が終わると、指摘は自動で Closed になる

### 15-10. `docker compose up` で `port is already allocated`（5432 番）
- 原因：PC に、別の PostgreSQL（Homebrew などで入れたものや、ほかのプロジェクトのコンテナ）が動いていて、5432 番を使っている
- 対処：そちらを止める。止められない場合は、`compose.yaml` の `"127.0.0.1:5432:5432"` を `"127.0.0.1:5433:5432"` に変え、`.env` の `DATABASE_URL` と `TEST_DATABASE_URL` の `localhost:5432` を `localhost:5433` に変える

### 15-11. `app` が `unhealthy` になる・すぐ止まる
- 対処：`docker compose logs app` でログを見る
  - `❌ DATABASE_URL が設定されていません` / `password authentication failed`：`.env` の `POSTGRES_*` の値を確かめる
  - `ECONNREFUSED 127.0.0.1:5432`：コンテナの中から `localhost` につなごうとしている。`compose.yaml` の `app` の `DATABASE_URL` が `@db:5432` になっているか確かめる
  - DB のパスワードを後から変えた場合：PostgreSQL は、**最初に起動したときの**パスワードを覚えている。データを消してよければ `docker compose down -v` で作り直す

### 15-12. `docker compose exec db psql ...` で `service "db" is not running`
- 原因：DB のコンテナが止まっている、または task-api 以外のフォルダで実行している
- 対処：`cd $HOME\task-api` → `docker compose up -d db` してから実行する

### 15-13. API に送った日本語が文字化けする
- 原因：Windows PowerShell 5.1 の `Invoke-RestMethod` は、本文を UTF-8 で送らないことがある
- 対処：PowerShell 7（`pwsh`）を使う。`-ContentType "application/json; charset=utf-8"` を付ける

### 15-14. `curl -X POST ...` で `パラメーター名 'X' に一致するパラメーターが見つかりません`
- 原因：PowerShell では、`curl` が `Invoke-WebRequest` の別名になっている
- 対処：この手順書のとおり `Invoke-RestMethod` を使う。`curl.exe` を使うこともできるが、JSON の `"` の書き方が PowerShell の版によって変わるので、おすすめしない

### 15-15. `npm` で「このシステムではスクリプトの実行が無効になっている」と出る
- 原因：PowerShell の実行ポリシーで、`npm.ps1` が止められている
- 対処：`Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` を1回実行する

### 15-16. `docker` で `error during connect` / `The system cannot find the file specified`
- 原因：Docker Desktop が起動していない
- 対処：Docker Desktop を起動し、左下が「Engine running」になってから実行する

### 15-17. `git push` が `GH013: Repository rule violations found for refs/heads/main` で断られる
- 原因：9-4 のルールで、`main` への直接の push を禁止しているため（正しい動き）
- 対処：ブランチを作って push し、PR を作る。間違えて `main` でコミットしてしまった場合は、`git switch -c <ブランチ名>` でそのままブランチを作って push し、`main` は `git switch main` → `git reset --hard origin/main` で元に戻す

### 15-18. PR のマージボタンが押せない（`This branch is out-of-date with the base branch`）
- 原因：PR を作った後で、別の PR が main にマージされた。9-4 で「main の最新を取り込む」ことを必須にしているため
- 対処：PR の画面の「**Update branch**」を押す（または `gh pr update-branch`）。main の最新を取り込んだ状態で、③のテストがもう一度動き、✅ になればマージできる

### 15-19. PR のマージボタンが押せない（`Required status checks are expected` / `Waiting for status to be reported`）
- 原因：ルールセットの必須チェックの名前が、ジョブの名前（`name:`）と一致していない。またはワークフローが動いていない
- 対処：`ci.yml` の `name: 単体テスト` / `name: 機能テスト` と、ルールセットの「Require status checks to pass」の名前が同じか確かめる。「Actions」タブで CI が動いたかも確かめる

### 15-20. CI の機能テストで `ECONNREFUSED 127.0.0.1:5432` / `TEST_DATABASE_URL が設定されていません`
- 原因：`ci.yml` の `services: db` の `ports`、または `env: TEST_DATABASE_URL` を書き忘れた・間違えた
- 対処：9-2 の `ci.yml` と見比べる。ユーザー名・パスワード・ポートが、`services` と `TEST_DATABASE_URL` で同じになっているか確かめる

### 15-21. CodeQL のジョブが `CodeQL analyses from advanced configurations cannot be processed when the default setup is enabled` で失敗する
- 原因：CodeQL の「初期設定」が有効なまま、`codeql.yml`（高度な設定）を動かした
- 対処：10-1 ②のとおり、初期設定を止めてから、PR に新しいコミットを push する（または「Re-run jobs」）

### 15-22. タグを付けたのに、Release が「タグの確認」で止まる
- 原因：タグが、main の本線ではないコミット（PR のブランチのコミットなど）に付いている
- 対処：`git switch main` → `git pull` の後でタグを付ける。push 済みのタグは付け直さず、次の番号（`v1.0.1` など）を使う

### 15-23. Release の「イメージスキャン（Trivy）」に ⚠ が付く
- 原因：イメージに、深刻度が高く、直った版がある弱点が見つかった（止めない作りなので、Release そのものは成功する）。`Dockerfile` を変えていなくても、**新しい弱点が見つかると、ある日から出る**ことがある
- 対処：Summary の表の `Library`（部品）と `Fixed Version`（直った版）を見る。OS の部品なら `apk upgrade` が入っているか、npm の部品なら npm を消しているか確かめる（10-2）。元にしたイメージ（`node:24-alpine`）が新しくなっていれば、`docker compose build --pull app` で取り直す

### 15-24. `npm test` が機能テストで失敗する（`ECONNREFUSED` / `28P01`）
- 原因：手元の `db` コンテナが動いていない、または `.env` の `TEST_DATABASE_URL` が違う
- 対処：`docker compose up -d db` を実行してから、もう一度 `npm test`。単体テストだけなら、DB なしで `npm run test:unit` が使える

### 15-25. `gh run watch` で `no runs found` と出る / 何も表示されない
- 原因：task-api 以外のフォルダで実行した、または動いている実行がない
- 対処：`cd $HOME\task-api` してから実行する。終わった実行は `gh run list` → `gh run view <番号>` で見る

### 15-26. 「セキュリティテスト（ZAP）」に ⚠ が付く
- 原因：ZAP が弱点（FAIL か WARN）を見つけた（止めない作りなので、ジョブそのものは ✅ になる）。アプリを変えていなくても、**ZAP の検査項目が増えると、ある日から出る**ことがある
- 対処：Summary の表で指摘の名前を見て、レポート（`zap-report`）の HTML で URL と応答を確かめる。500 が返っているなら、`app.log` にアプリのエラーが出ているので、原因を直す（10-6）。誤検知（本当は問題ないもの）なら、チームで確認したうえで記録しておく

### 15-27. 「セキュリティテスト（ZAP）」が「ZAP がうまく動きませんでした」になる / `PASS` がほとんどない
- 原因：アプリが起動していない、`openapi.yaml` の書き方が間違っている、または `RATE_LIMIT_PER_MINUTE` を書き忘れて、ほとんどの応答が 429（アクセスが多すぎる）になった
- 対処：ログの「アプリを起動する」で `✅ アプリが起動しました` が出ているか確かめる。`openapi.yaml` は 10-5 ② と見比べる。`ci.yml` の `security-test` の `env` に `RATE_LIMIT_PER_MINUTE: "100000"` があるか確かめる

### 15-28. ⑤-5 で `Not authorized to perform sts:AssumeRoleWithWebIdentity` と出る
- 原因：IAM ロールの信頼条件の `sub` が、GitHub が送る名前と違う。GitHub の新しい形（`repo:<ユーザー名>@<ID>/task-api@<ID>:…`）を使っているリポジトリでは、古い形（`repo:<ユーザー名>/task-api:…`）では入れない
- 対処：11-3 ①で `sub_claim_prefix` を確かめ、`aws iam update-assume-role-policy` で信頼条件を直す。ジョブの `environment:` の名前（`registry`）とも合っているか確かめる

### 15-29. ⑦ で Pod が `ImagePullBackOff` になる（`not authorized to perform: ecr:BatchGetImage`）
- 原因：ROSA のワーカーの標準の権限は、`red-hat-managed=true` の印が付いた ECR のリポジトリしか読めない
- 対処：11-2 の ECR のリポジトリポリシーを入れる。入れた後、`oc delete pod -n task-api -l app=task-api` で Pod を作り直す

### 15-30. `setup-db-user.sh` で `syntax error at or near "$"` と出る
- 原因：Kubernetes は、Pod の `args` の中の `$$` を `$` に置き換える。SQL の `DO $$ … $$` が壊れる
- 対処：SQL に `$$` を書かない。`setup-db-user.sh` のように `\gexec` を使う

### 15-31. アプリが DB につながらない（`self-signed certificate in certificate chain` / `no encryption`）
- 原因：RDS の PostgreSQL は SSL が必須。接続文字列に `sslmode` がない、または RDS の証明書を信頼していない
- 対処：Secret の `DATABASE_URL` が `?sslmode=verify-full` で終わっているか（`setup-db-user.sh` で作り直す）、`rds-ca.yaml` が入っていて `NODE_EXTRA_CA_CERTS` が設定されているかを確かめる

### 15-32. ⑦ が ⚠「OC_SERVER と OC_TOKEN がないので、⑦ を飛ばしました」で終わる
- 原因：Environment `production` に、クラスターの接続先とトークンが入っていない（クラスターを作り直した直後など）
- 対処：11-8 の手順で入れ直し、失敗したジョブを「Re-run jobs」する（もう一度承認が要る）

### 15-33. `oc` で `no such host` / `Unauthorized` と出る
- 原因：チームがクラスターを作り直して、API の URL や cluster-admin のパスワード、トークンが変わった
- 対処：作った人から新しい URL とパスワードを受け取り、11-8 をやり直す

### 15-34. VPC を作れない（`VpcLimitExceeded`）
- 原因：リージョンの VPC の数が上限（ふつう 5）に届いている
- 対処：アカウントの管理者に、Service Quotas で上限を上げてもらう。使っていない VPC を消すときは、持ち主の了解を取る

### 15-35. `npm install` が `Cannot read properties of null (reading 'edgesOut')` で止まる
- 原因：npm 11.4 の不具合。`web/` で vitest 5.1.1 以前と vite 8 を一緒に入れると起きた
- 対処：12-1 のとおり、`web/package.json` の vitest を `5.1.2` にしてから、`node_modules` と `package-lock.json` を消して `npm install` し直す。または npm を新しくする（`npm install -g npm@11.6`）

### 15-36. 画面に「サーバーにつながりません」や「エラーが起きました（502）」と出る
- 原因：画面の nginx から API に届いていない。API が止まっている、または `API_URL` が違う
- 対処：compose：`docker compose ps` で `app` が `healthy` か確かめ、`docker compose logs web` を見る。ROSA：`oc get pods -n task-api` で API の Pod が動いているか、画面の Deployment の `API_URL` が `http://task-api:3100` か確かめる。`npm run dev` のときは、API が 3100 番で動いているか確かめる

### 15-37. 画面のコンテナがすぐ止まる（`host not found in upstream "task-api"`）
- 原因：nginx は、起動のときに API の名前を引く。API の Service（ROSA）やコンテナ（compose）がまだない
- 対処：ROSA では、API（`v*`）を先に出してから画面（`web-v*`）を出す（12-9 ②）。compose では、`web` の `depends_on` に `app` があるか確かめる

### 15-38. `docker compose up` で `port is already allocated`（8080 番）
- 原因：PC のほかのアプリが 8080 番を使っている
- 対処：そのアプリを止める。止められない場合は、`compose.yaml` の `"127.0.0.1:8080:8080"` を `"127.0.0.1:8090:8080"` に変え、http://localhost:8090 を開く

### 15-39. 画面が真っ白になる
- 原因：画面の JavaScript が読み込めていない、またはセキュリティのヘッダー（CSP）に止められている
- 対処：ブラウザーの開発者ツール（F12）の「コンソール」を見る。`Refused to execute inline script` なら、`index.html` に `<script>` の中身を直接書かない（CSP で止めている）。`/assets/…` が 404 なら、`docker compose up -d --build web` で作り直す

### 15-40. 画面を少し操作しただけで「アクセスが多すぎます」と出る
- 原因：API の `TRUST_PROXY_HOPS` が設定されていない。全員が「nginx から来た」ことになり、1 分 100 回を全員で分け合っている
- 対処：12-5 のとおり、compose の `app` に `TRUST_PROXY_HOPS: "1"`、ROSA の API の Deployment に `"2"` を入れる

### 15-41. 「Release（画面）」が `Tag "web-v1.0.0" is not allowed to deploy to registry` で止まる
- 原因：Environment の `registry`（と `production`）で、`web-v*` のタグを許していない
- 対処：12-8 ③ を実行し、失敗したジョブを「Re-run jobs」する

### 15-42. 画面の ⑤-5 で `not authorized to perform: ecr:InitiateLayerUpload`（`task-api-web`）と出る
- 原因：IAM ロールの権限で、`task-api-web` への push を許していない
- 対処：12-8 ② を実行し、失敗したジョブを「Re-run jobs」する

### 15-43. PR のマージボタンが押せない（`画面のテスト` が `Expected — Waiting for status to be reported`）
- 原因：PR のブランチの `ci.yml` が古く、「画面のテスト」のジョブがない。またはルールの名前がジョブの名前と違う
- 対処：PR の画面の「Update branch」で main の最新を取り込む。ルールの名前が `画面のテスト`（`ci.yml` の `name:`）と同じか確かめる
