# task-api の処理とツールの一覧

CI/CD の各処理で「何をしているか」と「どのツールが、何を担当しているか」の一覧です。いつ動くかの流れは [ci-cd-flow.md](ci-cd-flow.md)、作り方は構築手順書（[Mac 版](manual-mac.md) / [Windows 版](manual-windows.md)）を見てください。

- 最終確認日：2026-12-04
- ⑤-5〜⑦ も動いています（構築手順書の 11章 C）
- 画面（`web/`）も、同じ流れで動いています（構築手順書の 12章 D）

---

## ① ローカル（feature ブランチ）
| 処理 | ツール | ツールがすること | 設定・ファイル |
|---|---|---|---|
| ブランチを作る | Git | 作業用のブランチ（`git switch -c`）を作り、main と分けて作業する | — |
| コードを書く | VS Code | 編集・保存 | — |
| 単体テスト | Vitest | DB を使わずに、関数（`parseId`・`isValidTitle`）だけを確かめる（12件） | `vitest.config.ts` の `unit`、`test/unit/` |
| 全部のテスト（任意） | Vitest、Docker Compose、PostgreSQL | 手元の `db` コンテナのテスト用 DB（`taskdb_test`）を使って、API を通しで確かめる（42件） | `vitest.config.ts` の `functional`、`test/functional/`、`.env` |
| 画面のテスト | Vitest、jsdom、Testing Library | 本物の API の代わりに `fetch` の答えを決めて、画面の表示と操作（追加 ・ チェック ・ 削除 ・ エラー）を確かめる（9件） | `web/vite.config.ts`、`web/src/App.test.tsx` |
| 画面を試す | Vite（`npm run dev`） | 画面を 5173 番で動かし、`/api/…` を手元の API（3100 番）に回す | `web/vite.config.ts` |

## ② feature ブランチへの push
| 処理 | ツール | ツールがすること | 設定・ファイル |
|---|---|---|---|
| push を受けて CI を始める | GitHub Actions | push を合図に、GitHub のサーバー（`ubuntu-24.04`）でワークフローを動かす | `.github/workflows/ci.yml`（`push: branches-ignore: [main]`） |
| コードを取ってくる | actions/checkout（v7.0.1） | push されたコミットを取ってくる | `ci.yml` |
| 変わった場所を調べる | Git（`git diff --name-only`） | main との差を見て、`web/` の外が変わったら API のテスト、`web/` かワークフローが変わったら画面のテストを動かす。飛ばしたジョブは、必須チェックでは合格の扱い | `ci.yml` の「変わった場所を調べる」 |
| Node.js を用意する | actions/setup-node（v7.2.0） | Node.js 24 を入れ、npm の部品を使い回す（キャッシュ） | `ci.yml` |
| 部品を入れる | npm（`npm ci`） | `package-lock.json` のとおりに部品を入れる | `package-lock.json` |
| 単体テスト | Vitest | ①と同じ単体テスト | `ci.yml` の「単体テスト」 |
| テスト用の DB を用意する | PostgreSQL 17（`services`） | このジョブの間だけ動く、使い捨ての DB | `ci.yml` の `services: db` |
| 型チェックとビルド | TypeScript（`tsc`） | 型の間違いを見つけ、JavaScript に変換する | `tsconfig.json` |
| 機能テスト | Vitest、supertest | 使い捨ての DB で API を呼んで確かめる（30件） | `ci.yml` の「機能テスト」 |
| 画面のテスト | Vitest、TypeScript（`tsc --noEmit`）、Vite | `web/` で、画面のテスト（9件）・ 型チェック ・ ビルド | `ci.yml` の「画面のテスト」 |
| コードスキャン | CodeQL（codeql-action v4.39.5） | 自分で書いたコードの弱点（SQL インジェクションなど）を探し、Security タブに出す | `.github/workflows/codeql.yml` |

## ③ main 向けのプルリクエスト
| 処理 | ツール | ツールがすること | 設定・ファイル |
|---|---|---|---|
| PR を作る | GitHub CLI（`gh pr create`） | main 向けの PR を作る | — |
| 仮マージした状態でテスト | GitHub Actions、Vitest | feature ブランチを main に仮マージしたコードで、②と同じ単体テスト・機能テストを動かす | `ci.yml`（`pull_request: branches: [main]`） |
| コードスキャン | CodeQL | ②と同じ検査を、仮マージした状態で行う | `codeql.yml` |
| アプリを起動する | Node.js、PostgreSQL 17（`services`） | 使い捨ての DB でアプリを起動し、`/health` が答えるまで待つ | `ci.yml` の「セキュリティテスト（ZAP）」 |
| セキュリティテスト | OWASP ZAP 2.17.0（API スキャン） | `openapi.yaml` を読んで、動いている API に攻撃のリクエストを送り、弱点（ヘッダーの不足、インジェクションなど）を探す。見つかっても止めず、⚠ の知らせを出す | `ci.yml`、`openapi.yaml` |
| 画面のセキュリティテスト | Docker、nginx、OWASP ZAP 2.17.0（ベースラインスキャン） | 画面のイメージを作って起動し、応答のヘッダー（CSP など）を確かめる。確かめたうえで問題なしとした項目は、理由と一緒に除外する | `ci.yml` の「画面のセキュリティテスト（ZAP）」、`web/zap-baseline.conf` |
| ZAP の結果を残す | GitHub Actions の Summary、actions/upload-artifact（v7.0.2） | 結果の表を実行結果のページに出し、HTML のレポートを保存する（zap-report） | `ci.yml` |
| マージしてよいか判定 | GitHub ルールセット「main を守る」 | 「単体テスト」「機能テスト」「画面のテスト」が ✅（飛ばされたものは合格）、CodeQL の問題が 0 件、main の最新を取り込み済み、のときだけマージを許す | GitHub の Settings → Rules |

## ④ マージ（main への push）
| 処理 | ツール | ツールがすること | 設定・ファイル |
|---|---|---|---|
| マージする | GitHub CLI（`gh pr merge`） | PR を main に取り込む | — |
| テストは動かさない | GitHub Actions | main への push では `ci.yml` を動かさない（③と同じ中身のため） | `ci.yml` の `branches-ignore: [main]` |
| コードスキャン | CodeQL | main の結果を、これからの PR と比べる「基準」として登録する | `codeql.yml` |
| 直接の push を断る | GitHub ルールセット | PR を通さない main への push を `GH013` で断る。main の削除・強制 push も禁止 | GitHub の Settings → Rules |

## ⑤ タグ付け（API は `v1.0.0`、画面は `web-v1.0.0` など）
| 処理 | ツール | ツールがすること | 設定・ファイル |
|---|---|---|---|
| タグを付ける | Git（`git tag -a` → `git push origin <タグ>`） | main のマージのコミットに、リリースの番号を付ける | — |
| ⑤-1 タグの確認 | GitHub Actions、Git（`git rev-list --first-parent`） | タグが main の本線のコミットに付いているか確かめる。違えば止める | `.github/workflows/release.yml` の「タグの確認」 |
| ⑤-2 単体テスト・機能テスト | GitHub Actions（`ci.yml` を呼ぶ）、Vitest | ②と同じテスト。失敗したら、以降は動かない | `release.yml` の「テスト」 |
| ⑤-2 コードスキャン | GitHub Actions（`codeql.yml` を呼ぶ）、CodeQL | ②と同じ検査を、タグのコミットで行う（テストと同時に動く）。結果は Security タブに出す | `release.yml` の「コードスキャン」 |
| ⑤-3 イメージ作成 | Docker | `Dockerfile` からアプリのイメージを作る（OS の部品を最新にし、npm を消す） | `Dockerfile` |
| ⑤-4 イメージスキャン | Trivy 0.77.0 | イメージの部品（OS・npm）の弱点を調べる。見つかっても止めず、⚠ の知らせを出す | `release.yml` の「イメージスキャン（Trivy）」 |
| ⑤-4 結果を残す | GitHub Actions の Summary、codeql-action/upload-sarif | 弱点の表を実行結果のページに出し、SARIF 形式で Security タブに登録する | `release.yml` |
| ⑤-5 AWS に入る | aws-actions/configure-aws-credentials（v6.3.0）、GitHub の OIDC、IAM ロール | 鍵を置かずに、その場かぎりの権限を受け取る（Environment「registry」のジョブだけが入れる） | `release.yml`、IAM ロール `task-api-github-ecr-push` |
| ⑤-5 ECR に登録 | Docker、Amazon ECR | イメージにタグを付けて登録する（同じタグの上書きは禁止） | `release.yml`、ECR `task-api` |
| 画面のリリース | GitHub Actions（`release-web.yml`）、Docker、nginx（nginx-unprivileged 1.30）、Trivy、Amazon ECR | `web-v*` のタグで、同じ流れを画面に対して行う（テストは画面だけ、ECR は `task-api-web`、Security タブの分類は `trivy-web-image`） | `release-web.yml`、`web/Dockerfile` |

## ⑥ 承認 ・ ⑦ デプロイ
| 処理 | ツール | ツールがすること | 設定・ファイル |
|---|---|---|---|
| ⑥ デプロイの承認 | GitHub の Environment「production」 | 承認者が Approve するまで、デプロイのジョブを止めておく（`v*` と `web-v*` のタグだけ） | GitHub の Settings → Environments |
| ⑦ oc を用意する | `oc` 4.22.22 | 版と sha256 で固定して入れる | `release.yml` |
| ⑦ ROSA にログイン | ServiceAccount `task-api-deployer` のトークン | プロジェクト task-api の入れ替えだけができる | `deploy/openshift/admin/deployer.yaml`、Secret `OC_SERVER` ・ `OC_TOKEN` |
| ⑦ 入れ替え | OpenShift（ROSA） | マニフェストを適用し、新しい Pod の準備ができてから古い Pod を止める。起動の前に initContainer でテーブルを作る | `deploy/openshift/app/`（API）、`deploy/openshift/web/`（画面） |
| ⑦ 画面を配る ・ API に回す | nginx | 画面のファイルを配り、`/api/…` をクラスターの中で API の Service（`task-api:3100`）に回す。外からの入口は画面の Route だけ | `web/nginx/default.conf.template`、`deploy/openshift/web/` |
| ⑦ イメージを取る | ROSA のワーカー、Amazon ECR | ECR のリポジトリポリシーで許されたワーカーのロールが、イメージを取る | ECR のリポジトリポリシー |
| ⑦ データを保存 | Amazon RDS for PostgreSQL 17、VPC ピアリング | 別の VPC の RDS に、証明書を確かめて（`verify-full`）つなぐ。アプリ用ユーザー `taskapp_app` を使う | Secret `task-api-db`、`rds-ca.yaml`、`setup-db-user.sh` |
| ⑦ 確認 | `curl` | 画面の Route の `/api/health` が ok を返すか（画面のリリースでは `/` も）確かめる（URL は公開のログでは隠す） | `release.yml`、`release-web.yml` |

## 流れの外で動いているもの
| 処理 | ツール | ツールがすること |
|---|---|---|
| 部品の弱点の見張り | Dependabot | `package.json` の部品に弱点が見つかったら知らせ、直す PR を自動で作る |
| 秘密の漏れを防ぐ | Secret scanning、Push protection | トークンなどの「決まった形」の秘密を見つけ、push を止める |
| 定期のコードスキャン | CodeQL | 毎週月曜 3:00（日本時間）に main を検査する |

---

## ツールの一覧
| ツール | 種類 | 使う場所 | バージョン |
|---|---|---|---|
| Git | バージョン管理 | ①④⑤ | 2.56 |
| GitHub CLI（`gh`） | GitHub の操作 | ③④、結果の確認（`gh run watch`） | 2.103 |
| VS Code | エディター | ① | — |
| Node.js | 実行環境 | ①②③⑤、アプリ本体 | 24 |
| npm | 部品の管理 | ①②③⑤ | Node.js 24 に付属 |
| TypeScript | 型チェック・変換 | ②③⑤ | 7.0.2 |
| Vitest | テスト | ①②③⑤ | 5.1.2 |
| supertest | API のテスト | ②③⑤（機能テスト） | 7.3 |
| Express | Web アプリの部品 | アプリ本体 | 5.3 |
| React | 画面の部品 | 画面 | 19.3 |
| Vite | 画面の開発用サーバー ・ ビルド | ①②③⑤（画面） | 8.3 |
| Testing Library ・ jsdom | 画面のテスト | ①②③⑤（画面） | React 16.3 ・ jsdom 31.0 |
| nginx（nginx-unprivileged） | 画面を配る ・ API に回す | 画面のコンテナ、⑦ | 1.30（`public.ecr.aws/nginx/nginx-unprivileged:1.30-alpine`） |
| PostgreSQL | データベース | ①（`db` コンテナ）、②③⑤（CI の使い捨て DB） | 17（`postgres:17-alpine`） |
| Docker Desktop / Compose | コンテナ | ①、⑤-3 | Docker 29 / Compose v5 |
| GitHub Actions | CI | ②③④⑤ | ランナー `ubuntu-24.04` |
| actions/checkout | コードの取得 | ②③④⑤ | v7.0.1（コミット番号で固定） |
| actions/setup-node | Node.js の用意 | ②③⑤ | v7.2.0（コミット番号で固定） |
| CodeQL（github/codeql-action） | コードスキャン | ②③④⑤、毎週 | v4.39.5（コミット番号で固定） |
| Trivy | イメージスキャン | ⑤-4 | 0.77.0（`public.ecr.aws/aquasecurity/trivy`） |
| OWASP ZAP | セキュリティテスト（動いている API への攻撃） | ③ | 2.17.0（`ghcr.io/zaproxy/zaproxy`、ダイジェストで固定） |
| actions/upload-artifact | レポートの保存 | ③ | v7.0.2（コミット番号で固定） |
| GitHub ルールセット | マージの制御 | ③④ | — |
| Dependabot | 部品の弱点の見張り | 常に | — |
| Secret scanning / Push protection | 秘密の漏れを防ぐ | 常に | — |
| aws-actions/configure-aws-credentials | AWS へのログイン（OIDC） | ⑤-5 | v6.3.0（コミット番号で固定） |
| AWS IAM（OIDC プロバイダー ・ ロール） | 鍵を置かない権限 | ⑤-5 | — |
| Amazon ECR | イメージの置き場所 | ⑤-5、⑦ | — |
| GitHub Environment（registry ・ production） | 権限の範囲 ・ 承認 | ⑤-5、⑥ | — |
| OpenShift（ROSA HCP）、`oc` | デプロイ先 | ⑦ | 4.22.22 |
| Amazon RDS for PostgreSQL | データベース | ⑦ | 17.12（db.t4g.micro） |
| AWS Secrets Manager | RDS の管理者パスワードの保管（7日ごとに自動で変える） | 11-6、11-8 | — |
| Amazon VPC（ピアリング） | ROSA の VPC と RDS の VPC をつなぐ | ⑦ | — |
| AWS CLI | AWS の操作 | 11章 | 2 |
