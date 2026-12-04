#!/bin/bash
# クラスターを作ったあとに 1 回動かし、task-api を載せる条件がそろっているかを確かめる。
# 読むだけで、何も作らない・変えない。
#
# 使い方（task-api のフォルダで、aws login と oc login を済ませてから）：
#   AWS_PROFILE=<プロファイル> bash deploy/openshift/admin/check-cluster.sh
#   （名前に印を付けたとき：NAME_SUFFIX=-test AWS_PROFILE=<プロファイル> bash …）
#
# 確かめること：
#   1. クラスターが東京（ap-northeast-1）にある
#   2. ROSA の VPC と RDS の VPC の範囲（CIDR）が重ならない
#   3. ワーカーのサブネットから RDS の VPC への道順（ピアリング）がある。逆向きもある
#   4. RDS の SG が、ワーカーのサブネットからの 5432 を許可している
#   5. RDS が動いている
#   6. ECR のリポジトリがあり、ワーカーのロールにイメージの取得を許している
set -uo pipefail
export AWS_REGION="${AWS_REGION:-ap-northeast-1}"
NAME_SUFFIX="${NAME_SUFFIX:-}"
DB_ID="${DB_ID:-task-api-db${NAME_SUFFIX}}"
REPOS=("task-api${NAME_SUFFIX}" "task-api-web${NAME_SUFFIX}")
NG=0
ok() { echo "✅ $*"; }
ng() { echo "❌ $*"; NG=$((NG + 1)); }
hint() { echo "   → $*"; }

# CIDR が重なるかを調べる（node で計算。Windows の Git Bash にも python3 がないことが多いため）
overlap() {
  node -e '
    const ip = s => s.split(".").reduce((a, b) => a * 256 + Number(b), 0);
    const r = c => { const [a, m] = c.split("/"); const s = ip(a); const n = 2 ** (32 - Number(m)); return [s - (s % n), s - (s % n) + n - 1]; };
    const [a, b] = [r(process.argv[1]), r(process.argv[2])];
    process.exit(a[0] <= b[1] && b[0] <= a[1] ? 0 : 1);
  ' "$1" "$2"
}

echo "== クラスターと AWS に入れているか"
if ! oc whoami >/dev/null 2>&1; then
  ng "oc でクラスターにログインしていません"; hint "oc login をしてから、もう一度動かしてください"; exit 1
fi
if ! aws sts get-caller-identity >/dev/null 2>&1; then
  ng "AWS にログインしていません"; hint "aws login をしてから、もう一度動かしてください"; exit 1
fi
ok "oc と AWS にログインしています"

echo "== 1. クラスターの場所"
REGION=$(oc get infrastructure cluster -o jsonpath='{.status.platformStatus.aws.region}' 2>/dev/null)
if [ "${REGION}" = "ap-northeast-1" ]; then
  ok "クラスターは東京（ap-northeast-1）にあります"
else
  ng "クラスターの場所が「${REGION:-不明}」です"; hint "ワークフローと RDS は東京が前提です。クラスターを東京で作り直してください"
fi

echo "== ワーカーを調べる"
IDS=$(oc get nodes -o jsonpath='{range .items[*]}{.spec.providerID}{"\n"}{end}' 2>/dev/null | sed -n 's#.*/\(i-[0-9a-f]*\)$#\1#p' | tr '\n' ' ')
if [ -z "${IDS}" ]; then
  ng "ワーカーが見つかりません（ノードを読む権限がない、またはまだ準備中）"; hint "cluster-admin で oc login してください。ワーカーができあがるまで待ってください"; exit 1
fi
# shellcheck disable=SC2086
read -r SUBNETS ROSA_VPC WORKER_PROFILE <<<"$(aws ec2 describe-instances --instance-ids ${IDS} \
  --query 'Reservations[].Instances[].[SubnetId,VpcId,IamInstanceProfile.Arn]' --output text \
  | awk '{s[$1]=1; v=$2; p=$3} END {for (k in s) printf "%s,", k; printf " %s %s\n", v, p}')"
SUBNETS="${SUBNETS%,}"
ok "ワーカー：$(echo "${IDS}" | wc -w | tr -d ' ') 台、サブネット ${SUBNETS}"
ROSA_CIDR=$(aws ec2 describe-vpcs --vpc-ids "${ROSA_VPC}" --query 'Vpcs[0].CidrBlock' --output text)

echo "== 5. RDS"
read -r DB_STATUS DB_VPC DB_SG <<<"$(aws rds describe-db-instances --db-instance-identifier "${DB_ID}" \
  --query 'DBInstances[0].[DBInstanceStatus,DBSubnetGroup.VpcId,VpcSecurityGroups[0].VpcSecurityGroupId]' --output text 2>/dev/null)"
if [ -z "${DB_STATUS:-}" ]; then
  ng "RDS「${DB_ID}」が見つかりません"; hint "RDS を作る手順を先にやってください"; exit 1
elif [ "${DB_STATUS}" = "available" ]; then
  ok "RDS「${DB_ID}」は動いています"
else
  ng "RDS「${DB_ID}」の状態が「${DB_STATUS}」です"
  hint "止まっているなら：aws rds start-db-instance --db-instance-identifier ${DB_ID}（動いている間は費用がかかります）"
fi
DB_CIDR=$(aws ec2 describe-vpcs --vpc-ids "${DB_VPC}" --query 'Vpcs[0].CidrBlock' --output text)

echo "== 2. VPC の範囲"
if overlap "${ROSA_CIDR}" "${DB_CIDR}"; then
  ng "ROSA の VPC（${ROSA_CIDR}）と RDS の VPC（${DB_CIDR}）の範囲が重なっています"; hint "ピアリングを作れません。重ならない範囲の VPC でクラスターを作ってください"
else
  ok "ROSA の VPC（${ROSA_CIDR}）と RDS の VPC（${DB_CIDR}）は重なっていません"
fi

echo "== 3. ピアリングと道順"
PCX=$(aws ec2 describe-vpc-peering-connections \
  --filters "Name=status-code,Values=active" "Name=requester-vpc-info.vpc-id,Values=${DB_VPC},${ROSA_VPC}" "Name=accepter-vpc-info.vpc-id,Values=${DB_VPC},${ROSA_VPC}" \
  --query 'VpcPeeringConnections[0].VpcPeeringConnectionId' --output text)
if [ -z "${PCX}" ] || [ "${PCX}" = "None" ]; then
  ng "ROSA の VPC と RDS の VPC の間に、使えるピアリングがありません"
  hint "VPC が作り直されたときは、手順書の「RDS 用の VPC と ROSA の VPC をつなぐ」のピアリング作成からやり直してください"
else
  ok "ピアリング ${PCX} があります（active）"
  # ワーカーのサブネット → RDS の VPC
  for SN in ${SUBNETS//,/ }; do
    SN_CIDR=$(aws ec2 describe-subnets --subnet-ids "${SN}" --query 'Subnets[0].CidrBlock' --output text)
    RT=$(aws ec2 describe-route-tables --filters "Name=association.subnet-id,Values=${SN}" --query 'RouteTables[0].RouteTableId' --output text)
    if [ "${RT}" = "None" ] || [ -z "${RT}" ]; then
      RT=$(aws ec2 describe-route-tables --filters "Name=vpc-id,Values=${ROSA_VPC}" "Name=association.main,Values=true" --query 'RouteTables[0].RouteTableId' --output text)
    fi
    if aws ec2 describe-route-tables --route-table-ids "${RT}" --query "RouteTables[0].Routes[?DestinationCidrBlock=='${DB_CIDR}' && VpcPeeringConnectionId=='${PCX}'] | length(@)" --output text | grep -qx '[1-9][0-9]*'; then
      ok "ワーカーのサブネット ${SN}（${SN_CIDR}）から RDS の VPC への道順があります"
    else
      ng "ワーカーのサブネット ${SN}（${SN_CIDR}）のルートテーブル ${RT} に、${DB_CIDR} → ${PCX} の道順がありません"
      hint "aws ec2 create-route --route-table-id ${RT} --destination-cidr-block ${DB_CIDR} --vpc-peering-connection-id ${PCX}"
    fi
    # RDS の VPC → ワーカーのサブネット（RDS のサブネットグループの各サブネットのルートテーブル）
    for DRT in $(aws ec2 describe-route-tables --filters "Name=vpc-id,Values=${DB_VPC}" --query 'RouteTables[].RouteTableId' --output text); do
      if aws ec2 describe-route-tables --route-table-ids "${DRT}" --query "RouteTables[0].Routes[?VpcPeeringConnectionId=='${PCX}'].DestinationCidrBlock" --output text | tr '\t' '\n' | while read -r C; do [ -n "${C}" ] && overlap "${C}" "${SN_CIDR}" && echo y; done | grep -q y; then
        ok "RDS の VPC のルートテーブル ${DRT} に、ワーカーのサブネット（${SN_CIDR}）への道順があります"
      else
        ng "RDS の VPC のルートテーブル ${DRT} に、${SN_CIDR} → ${PCX} の道順がありません"
        hint "aws ec2 create-route --route-table-id ${DRT} --destination-cidr-block ${SN_CIDR} --vpc-peering-connection-id ${PCX}"
      fi
    done

    echo "== 4. RDS の SG（${SN_CIDR} から 5432）"
    if aws ec2 describe-security-groups --group-ids "${DB_SG}" \
      --query "SecurityGroups[0].IpPermissions[?FromPort<=\`5432\` && ToPort>=\`5432\`].IpRanges[].CidrIp" --output text | tr '\t' '\n' | while read -r C; do [ -n "${C}" ] && overlap "${C}" "${SN_CIDR}" && echo y; done | grep -q y; then
      ok "RDS の SG ${DB_SG} は、${SN_CIDR} からの 5432 を許可しています"
    else
      ng "RDS の SG ${DB_SG} に、${SN_CIDR} からの 5432 の許可がありません"
      hint "aws ec2 authorize-security-group-ingress --group-id ${DB_SG} --protocol tcp --port 5432 --cidr ${SN_CIDR}"
    fi
  done
fi

echo "== 6. ECR とワーカーのロール"
WORKER_ROLE=$(aws iam get-instance-profile --instance-profile-name "${WORKER_PROFILE##*/}" --query 'InstanceProfile.Roles[0].RoleName' --output text 2>/dev/null)
ok "ワーカーのロール：${WORKER_ROLE:-不明}"
for R in "${REPOS[@]}"; do
  if ! aws ecr describe-repositories --repository-names "${R}" >/dev/null 2>&1; then
    ng "ECR のリポジトリ「${R}」がありません"; hint "手順書の「ECR のリポジトリを作る」をやってください"; continue
  fi
  POLICY=$(aws ecr get-repository-policy --repository-name "${R}" --query policyText --output text 2>/dev/null)
  if [ -n "${WORKER_ROLE}" ] && echo "${POLICY}" | grep -q "role/${WORKER_ROLE}\""; then
    ok "ECR「${R}」は、ワーカーのロール「${WORKER_ROLE}」にイメージの取得を許しています"
  else
    ng "ECR「${R}」のリポジトリポリシーに、ワーカーのロール「${WORKER_ROLE:-不明}」がありません（このままだと ImagePullBackOff）"
    hint "手順書の「ECR のリポジトリを作る」の、リポジトリポリシーの WORKER_ROLE を「${WORKER_ROLE}」にして、入れ直してください"
  fi
done

echo
if [ "${NG}" -eq 0 ]; then
  echo "🎉 すべての条件がそろっています。手順書の「クラスターを作るたびにやること」に進んでください"
else
  echo "⚠️  そろっていない条件が ${NG} 個あります。→ の直し方を見て直してから、もう一度動かしてください"
  exit 1
fi
