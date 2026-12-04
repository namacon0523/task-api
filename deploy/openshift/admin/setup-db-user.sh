#!/bin/bash
# RDS にアプリ用のユーザー taskapp_app を作り（あれば、パスワードを入れ直し）、
# OpenShift の Secret task-api-db（DATABASE_URL）を作る。クラスターを作るたびに1回動かす。
#
# 使い方（task-api のフォルダで、aws login と cluster-admin での oc login を済ませてから）：
#   AWS_PROFILE=<プロファイル> bash deploy/openshift/admin/setup-db-user.sh
#   （名前に印を付けたとき：NAME_SUFFIX=-test AWS_PROFILE=<プロファイル> bash …）
#
# ・RDS の管理者パスワードは、Secrets Manager が 7 日ごとに自動で変える。アプリには使わせない
# ・アプリ用のパスワードは、ここで新しく作り、Secret task-api-db にだけ入れる（画面にもファイルにも出さない）
# ・RDS は VPC の中にしかないので、クラスターの中に使い捨ての Pod を作って psql を動かし、終わったら消す
set -euo pipefail
export AWS_REGION="${AWS_REGION:-ap-northeast-1}"
# 名前の印（例：NAME_SUFFIX=-test）。GitHub の Variables の NAME_SUFFIX と同じ値にする。ふだんは空
NAME_SUFFIX="${NAME_SUFFIX:-}"
NS="task-api${NAME_SUFFIX}"
DB_ID="${DB_ID:-task-api-db${NAME_SUFFIX}}"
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
