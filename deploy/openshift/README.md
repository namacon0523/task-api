# ROSA（OpenShift）へのデプロイの設定

| フォルダ | 中身 | だれが ・ いつ使うか |
|---|---|---|
| `admin/` | ⑦ で GitHub Actions が使う ServiceAccount と権限。条件の確認（`check-cluster.sh`）と、RDS のユーザーづくり（`setup-db-user.sh`） | 人が cluster-admin で、クラスターを作るたびに1回 |
| `app/` | API の Deployment ・ Service と、RDS の証明書（ConfigMap） | `release.yml` の「ROSA にデプロイ」が、`v*` のタグのたびに自動で使う |
| `web/` | 画面（nginx）の Deployment ・ Service ・ Route | `release-web.yml` の「ROSA にデプロイ」が、`web-v*` のタグのたびに自動で使う |

外からの入口（Route）は、画面の `task-web` の 1 つだけです。API には Route を作らず、画面の nginx が `/api/…` をクラスターの中で API の Service（`task-api:3100`）に回します。

本物の秘密（RDS のパスワード、トークン）は、ここには置きません。

## 名前の印（NAME_SUFFIX）

ふだんは使いません。1 つの AWS アカウント ・ クラスターに、何人かが並べて作るときだけ、GitHub の Variables に `NAME_SUFFIX`（例：`-test`）を入れます。次の名前の後ろに付きます。

| もの | 印なし | `NAME_SUFFIX=-test` |
|---|---|---|
| プロジェクト | `task-api` | `task-api-test` |
| ECR | `task-api` ・ `task-api-web` | `task-api-test` ・ `task-api-web-test` |
| RDS（スクリプトが見る名前） | `task-api-db` | `task-api-db-test` |

プロジェクトの中のもの（Deployment、Service、Route、Secret など）の名前は変わりません。プロジェクトが別なら、同じ名前でもぶつからないためです。

手元のスクリプト（`check-cluster.sh` ・ `setup-db-user.sh`）にも、同じ値を `NAME_SUFFIX=-test bash …` のように渡します。以下のコマンドの `task-api` は、印を付けたときは `task-api-test` に読み替えます。

## クラスターを作るたびにやること（cluster-admin で）

まず、クラスターが条件（東京にある、RDS への道順と SG の許可がある、ECR がワーカーのロールに取得を許している など）を満たしているかを確かめます。読むだけで、何も変えません。❌ が出たら、表示された直し方で直します。

```bash
AWS_PROFILE=<AWS のプロファイル> bash deploy/openshift/admin/check-cluster.sh
```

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
