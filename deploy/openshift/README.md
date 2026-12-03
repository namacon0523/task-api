# ROSA（OpenShift）へのデプロイの設定

| フォルダ | 中身 | だれが ・ いつ使うか |
|---|---|---|
| `admin/` | ⑦ で GitHub Actions が使う ServiceAccount と権限 | 人が cluster-admin で、クラスターを作るたびに1回 |
| `app/` | アプリの Deployment ・ Service ・ Route と、RDS の証明書（ConfigMap） | `release.yml` の「ROSA にデプロイ」が、タグのたびに自動で使う |

本物の秘密（RDS のパスワード、トークン）は、ここには置きません。

## クラスターを作るたびにやること（cluster-admin で）

```bash
oc new-project task-api
oc apply -n task-api -f deploy/openshift/admin/
```

RDS の接続情報を、Secret として作ります。`<...>` は自分で置き換えます。

```bash
oc create secret generic task-api-db -n task-api \
  --from-literal=DATABASE_URL='postgres://<ユーザー>:<パスワード>@<RDS のエンドポイント>:5432/<DB 名>?sslmode=verify-full'
```

`sslmode=verify-full` で、通信を暗号化し、相手が本物の RDS かも確かめます。確かめるための RDS の証明書は `app/rds-ca.yaml`（ConfigMap）にあり、環境変数 `NODE_EXTRA_CA_CERTS` でアプリに渡します。パスワードに記号が入っているときは、URL 用に変換（エンコード）してから入れます。

GitHub の Environment「production」に、接続先とトークンを入れます。トークンは画面に出さずに、そのまま渡します。

```bash
oc whoami --show-server | gh secret set OC_SERVER --env production
oc extract secret/task-api-deployer-token -n task-api --keys=token --to=- | gh secret set OC_TOKEN --env production
```

## デプロイのしくみ

1. `release.yml` が、ECR のイメージ名で `app/*.yaml` の `IMAGE_PLACEHOLDER` を置き換えて、`oc apply` する
2. `oc rollout status` で入れ替えが終わるのを待つ
3. Route の `https://<ホスト名>/health` が `{"status":"ok","db":"ok"}` を返すか確かめる

Pod は起動の前に、`initContainers` で `node dist/migrate.js` を動かしてテーブルを作ります（すでにあれば何もしません）。
