# task-api

TypeScript（Node.js ・ Express）と PostgreSQL で作った小さなタスク管理 API と、ブラウザで使う画面（React ・ nginx）です。

GitHub Actions で、テスト ・ コードスキャン（CodeQL）・ セキュリティテスト（OWASP ZAP）・ イメージスキャン（Trivy）を自動で動かし、人が承認してから、AWS の ROSA（OpenShift）と RDS にデプロイします。

## 手順書

| やりたいこと | 手順書 |
|---|---|
| **clone して、自分のアカウントで同じしくみを動かす** | [Windows](docs/reproduce-windows.md) ・ [Mac](docs/reproduce-mac.md) |
| アプリを 1 から作りながら、しくみを学ぶ | [Windows](docs/manual-windows.md) ・ [Mac](docs/manual-mac.md) |

## しくみの説明

| 資料 | 内容 |
|---|---|
| [docs/ci-cd-flow.md](docs/ci-cd-flow.md) | コードを変えてからデプロイまでの流れ（①〜⑦） |
| [docs/ci-cd-tools.md](docs/ci-cd-tools.md) | 使っている道具と、その役割 |
| [docs/flow-comparison.md](docs/flow-comparison.md) | 想定していた流れと、今の実装の比較 |
| [deploy/openshift/README.md](deploy/openshift/README.md) | ROSA へのデプロイの設定 |

## フォルダ

```
src/                 … API
test/                … API の単体テスト ・ 機能テスト
web/                 … 画面（React。nginx で配る）
db/schema.sql        … テーブルの設計図
.github/workflows/   … CI（ci.yml ・ codeql.yml）とリリース（release.yml ・ release-web.yml）
deploy/openshift/    … ROSA のマニフェストと、クラスターを作るたびに使うスクリプト
compose.yaml         … 手元で web ・ app ・ db をまとめて動かす
```

> ⚠️ このリポジトリは公開です。パスワード ・ トークン ・ アカウント番号は、ファイルに書かないでください。

## 再現の記録
