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
