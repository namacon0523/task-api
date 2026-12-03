# task-api の処理とツールの一覧

CI/CD の各処理で「何をしているか」と「どのツールが、何を担当しているか」の一覧です。いつ動くかの流れは [ci-cd-flow.md](ci-cd-flow.md)、作り方は構築手順書（[Mac 版](manual-mac.md) / [Windows 版](manual-windows.md)）を見てください。

- 最終確認日：2026-12-03
- 「予定」と書いたものは、クラウド移行（E4）で追加します（まだ動いていません）

---

## ① ローカル（feature ブランチ）
| 処理 | ツール | ツールがすること | 設定・ファイル |
|---|---|---|---|
| ブランチを作る | Git | 作業用のブランチ（`git switch -c`）を作り、main と分けて作業する | — |
| コードを書く | VS Code | 編集・保存 | — |
| 単体テスト | Vitest | DB を使わずに、関数（`parseId`・`isValidTitle`）だけを確かめる（12件） | `vitest.config.ts` の `unit`、`test/unit/` |
| 全部のテスト（任意） | Vitest、Docker Compose、PostgreSQL | 手元の `db` コンテナのテスト用 DB（`taskdb_test`）を使って、API を通しで確かめる（42件） | `vitest.config.ts` の `functional`、`test/functional/`、`.env` |

## ② feature ブランチへの push
| 処理 | ツール | ツールがすること | 設定・ファイル |
|---|---|---|---|
| push を受けて CI を始める | GitHub Actions | push を合図に、GitHub のサーバー（`ubuntu-24.04`）でワークフローを動かす | `.github/workflows/ci.yml`（`push: branches-ignore: [main]`） |
| コードを取ってくる | actions/checkout（v7.0.1） | push されたコミットを取ってくる | `ci.yml` |
| Node.js を用意する | actions/setup-node（v7.2.0） | Node.js 24 を入れ、npm の部品を使い回す（キャッシュ） | `ci.yml` |
| 部品を入れる | npm（`npm ci`） | `package-lock.json` のとおりに部品を入れる | `package-lock.json` |
| 単体テスト | Vitest | ①と同じ単体テスト | `ci.yml` の「単体テスト」 |
| テスト用の DB を用意する | PostgreSQL 17（`services`） | このジョブの間だけ動く、使い捨ての DB | `ci.yml` の `services: db` |
| 型チェックとビルド | TypeScript（`tsc`） | 型の間違いを見つけ、JavaScript に変換する | `tsconfig.json` |
| 機能テスト | Vitest、supertest | 使い捨ての DB で API を呼んで確かめる（30件） | `ci.yml` の「機能テスト」 |
| コードスキャン | CodeQL（codeql-action v4.39.5） | 自分で書いたコードの弱点（SQL インジェクションなど）を探し、Security タブに出す | `.github/workflows/codeql.yml` |

## ③ main 向けのプルリクエスト
| 処理 | ツール | ツールがすること | 設定・ファイル |
|---|---|---|---|
| PR を作る | GitHub CLI（`gh pr create`） | main 向けの PR を作る | — |
| 仮マージした状態でテスト | GitHub Actions、Vitest | feature ブランチを main に仮マージしたコードで、②と同じ単体テスト・機能テストを動かす | `ci.yml`（`pull_request: branches: [main]`） |
| コードスキャン | CodeQL | ②と同じ検査を、仮マージした状態で行う | `codeql.yml` |
| アプリを起動する | Node.js、PostgreSQL 17（`services`） | 使い捨ての DB でアプリを起動し、`/health` が答えるまで待つ | `ci.yml` の「セキュリティテスト（ZAP）」 |
| セキュリティテスト | OWASP ZAP 2.17.0（API スキャン） | `openapi.yaml` を読んで、動いている API に攻撃のリクエストを送り、弱点（ヘッダーの不足、インジェクションなど）を探す。見つかっても止めず、⚠ の知らせを出す | `ci.yml`、`openapi.yaml` |
| ZAP の結果を残す | GitHub Actions の Summary、actions/upload-artifact（v7.0.2） | 結果の表を実行結果のページに出し、HTML のレポートを保存する（zap-report） | `ci.yml` |
| マージしてよいか判定 | GitHub ルールセット「main を守る」 | 「単体テスト」「機能テスト」が ✅、CodeQL の問題が 0 件、main の最新を取り込み済み、のときだけマージを許す | GitHub の Settings → Rules |

## ④ マージ（main への push）
| 処理 | ツール | ツールがすること | 設定・ファイル |
|---|---|---|---|
| マージする | GitHub CLI（`gh pr merge`） | PR を main に取り込む | — |
| テストは動かさない | GitHub Actions | main への push では `ci.yml` を動かさない（③と同じ中身のため） | `ci.yml` の `branches-ignore: [main]` |
| コードスキャン | CodeQL | main の結果を、これからの PR と比べる「基準」として登録する | `codeql.yml` |
| 直接の push を断る | GitHub ルールセット | PR を通さない main への push を `GH013` で断る。main の削除・強制 push も禁止 | GitHub の Settings → Rules |

## ⑤ タグ付け（`v1.0.0` など）
| 処理 | ツール | ツールがすること | 設定・ファイル |
|---|---|---|---|
| タグを付ける | Git（`git tag -a` → `git push origin <タグ>`） | main のマージのコミットに、リリースの番号を付ける | — |
| ⑤-1 タグの確認 | GitHub Actions、Git（`git rev-list --first-parent`） | タグが main の本線のコミットに付いているか確かめる。違えば止める | `.github/workflows/release.yml` の「タグの確認」 |
| ⑤-2 単体テスト・機能テスト | GitHub Actions（`ci.yml` を呼ぶ）、Vitest | ②と同じテスト。失敗したら、以降は動かない | `release.yml` の「テスト」 |
| ⑤-2 コードスキャン | GitHub Actions（`codeql.yml` を呼ぶ）、CodeQL | ②と同じ検査を、タグのコミットで行う（テストと同時に動く）。結果は Security タブに出す | `release.yml` の「コードスキャン」 |
| ⑤-3 イメージ作成 | Docker | `Dockerfile` からアプリのイメージを作る（OS の部品を最新にし、npm を消す） | `Dockerfile` |
| ⑤-4 イメージスキャン | Trivy 0.77.0 | イメージの部品（OS・npm）の弱点を調べる。見つかっても止めず、⚠ の知らせを出す | `release.yml` の「イメージスキャン（Trivy）」 |
| ⑤-4 結果を残す | GitHub Actions の Summary、codeql-action/upload-sarif | 弱点の表を実行結果のページに出し、SARIF 形式で Security タブに登録する | `release.yml` |
| ⑤-5 ECR に登録（予定） | AWS OIDC・IAM、Amazon ECR | 鍵を置かずに AWS に入り、イメージを登録する | E4 で追加 |

## ⑥・⑦（予定）
| 処理 | ツール | ツールがすること |
|---|---|---|
| ⑥ デプロイの承認 | GitHub の Environment「production」 | 人がスキャン結果を確かめて Approve するまで、デプロイを止めておく |
| ⑦ ROSA にデプロイ | `oc`、OpenShift（ROSA）、Amazon RDS | 新しいイメージに入れ替え、完了を待ち、`/health` で動いているか確かめる |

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
| AWS OIDC・IAM、Amazon ECR、Amazon RDS（予定） | クラウド | ⑤-5、⑦ | E4 で決める |
| OpenShift（ROSA）、`oc`（予定） | デプロイ先 | ⑦ | E4 で決める |
| GitHub Environment（予定） | 承認 | ⑥ | — |
