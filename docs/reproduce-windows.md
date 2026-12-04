# task-api 再現手順書（Windows版）

> Mac の人は [reproduce-mac.md](reproduce-mac.md) を見てください。

このリポジトリを `git clone` して、**自分の GitHub アカウントと AWS アカウントで、同じしくみを動かす**ための手順です。アプリは作りません。できあがっているコードを、そのまま使います。

- 対象：チームのメンバー（Windows）。1 人ずつ、自分の GitHub アカウント ・ AWS アカウントで進めます
- 所要時間：約 2〜3 時間（RDS とクラスターができるまでの待ち時間を含む）
- 最終確認日：2026-12-04
- アプリの作り方を学びたいときは、[manual-windows.md](manual-windows.md)（作りながら学ぶ手順書）を見てください

> ⚠️ 自分の GitHub に作るリポジトリは**公開**です。`<…>` は、自分の値に置き換えてください。**本物のパスワード ・ トークン ・ アカウント番号を、ファイルやチャットに書かないでください。**

> ⚠️ AWS にお金のかかるもの（RDS、ROSA のクラスター）を作ります。終わったら、必ず [10 章](#10-片付ける) で止めます。

---

## 目次
1. [できあがるもの](#1-できあがるもの)
2. [道具を入れる](#2-道具を入れる)
3. [clone して、自分の GitHub に上げる](#3-clone-して自分の-github-に上げる)
4. [手元で動かす](#4-手元で動かす)
5. [GitHub の設定](#5-github-の設定)
6. [クラスターを用意して、ログインする](#6-クラスターを用意してログインする)
7. [AWS の準備（AWS アカウントごとに 1 回）](#7-aws-の準備aws-アカウントごとに-1-回)
8. [クラスターを作るたびにやること](#8-クラスターを作るたびにやること)
9. [CI/CD を通して、デプロイする](#9-cicd-を通してデプロイする)
10. [片付ける](#10-片付ける)
11. [チェックリスト](#11-チェックリスト)
12. [困ったとき](#12-困ったとき)

---

## 1. できあがるもの

```
① 手元：feature ブランチで直す → 単体テスト
   ↓ git push
② GitHub Actions：テスト（API ・ 画面）＋ CodeQL
   ↓ PR を作る
③ GitHub Actions：main に仮マージした状態で、② ＋ セキュリティテスト（ZAP）
     テストが ❌ なら、マージできない
   ↓ マージ
④ main（テストは動かさない）
   ↓ タグを付ける：v1.0.0（API）／ web-v1.0.0（画面）
⑤ GitHub Actions：テスト ＋ CodeQL → イメージ作成 → Trivy → ECR に登録
   ↓
⑥ 人が承認（GitHub の Environment「production」）
   ↓
⑦ ROSA にデプロイ → 画面の URL の /api/health を確かめる
```

```
ブラウザ ─https─→ Route task-web ─→ 画面の Pod（nginx）─ /api/… ─→ API の Pod ─→ RDS
                   （ROSA のクラスター）                                  （別の VPC。ピアリングでつなぐ）
```

自分のアカウントに作るもの：

| 場所 | 作るもの | 費用の目安（東京） |
|---|---|---|
| GitHub | 公開リポジトリ `task-api`、ruleset、Environment ×2、Secret、Variables | 無料 |
| AWS | ECR ×2、IAM（OIDC ・ ロール）、RDS 用の VPC ・ ピアリング | 1 ドル / 月 未満 |
| AWS | RDS（PostgreSQL、db.t4g.micro）、Secrets Manager | 約 22 ドル / 月（止めている間は約 3 ドル / 月） |
| AWS | ROSA のクラスター（社内の手順書で作る） | 動かしている間、約 1 ドル強 / 時間 |

### 名前の印（`S`）について
ふだんは**空**のままにします。自分の AWS アカウントを 1 人で使うなら、名前はぶつかりません。

1 つの AWS アカウント ・ クラスターに、何人かが並べて作るときだけ、`S=-test` のように印を決めます。ECR ・ IAM ロール ・ RDS ・ プロジェクトの名前の後ろに付き、ほかの人のものとぶつからなくなります。印を使うときは、5-5 で GitHub の Variables にも同じ値を入れます。

---

## 2. 道具を入れる

| 道具 | 試した版 | 確かめ方 |
|---|---|---|
| Git | 2.56 | `git --version` |
| GitHub CLI（`gh`） | 2.103 | `gh --version` |
| Node.js | 24 | `node -v` |
| Docker Desktop | Docker 29 / Compose v5 | `docker compose version` |
| AWS CLI | 2 | `aws --version` |
| OpenShift CLI（`oc`） | 4.22 | `oc version --client` |
| VS Code（`code` コマンド） | — | `code -v` |
| PowerShell 7 | 7.4 以降 | `$PSVersionTable.PSVersion` |

PowerShell で入れます。
```powershell
winget install Git.Git
winget install GitHub.cli
winget install OpenJS.NodeJS.LTS
winget install Docker.DockerDesktop
winget install Amazon.AWSCLI
winget install Microsoft.VisualStudioCode
winget install Microsoft.PowerShell
```

`oc` は、[mirror.openshift.com](https://mirror.openshift.com/pub/openshift-v4/clients/ocp/4.22.22/) から `openshift-client-windows-4.22.22.zip` をダウンロードし、中の `oc.exe` を `C:\Program Files\oc\` に置いて、そのフォルダを環境変数 PATH に足します。

入れたあとは、ターミナルを開き直します。

**この手順書で使うターミナル**

| ターミナル | 使う章 | 理由 |
|---|---|---|
| **PowerShell 7**（Windows Terminal で `pwsh`） | 3 ・ 4 章、9 章の git の操作 | git ・ npm ・ docker の操作 |
| **Git Bash**（Git for Windows に付いてくる） | 5〜8 章、10 章 | `$(...)` や `<<EOF` を使うコマンドが多いため |

- Docker Desktop は、WSL 2 を使う設定（初期設定のまま）で起動しておきます
- Git Bash では、`cd ~/task-api` してから実行します（PowerShell の `$HOME\task-api` と同じ場所です）

GitHub にログインします（ブラウザが開きます）。
```powershell
gh auth login
```
「GitHub.com」→「HTTPS」→「Login with a web browser」を選びます。

---

## 3. clone して、自分の GitHub に上げる

### 3-1. clone する
PowerShell 7 で実行します。

```powershell
cd $HOME
git clone --no-tags https://github.com/namacon0523/task-api.git
cd task-api
git remote rename origin upstream
```

| 部分 | 意味 |
|---|---|
| `--no-tags` | 元のリポジトリのタグ（`v1.0.4` など）を持ってこない。タグを自分のリポジトリに push すると、リリース（⑤）が一斉に動いてしまうため |
| `git remote rename origin upstream` | 元のリポジトリを `upstream` という名前にする。このあと作る自分のリポジトリを `origin` にする |

> 💡 チームの organization に置き直したあとは、clone する元の URL をそちらに変えます。

### 3-2. コミットのメールアドレスを、GitHub の noreply アドレスにする
コミットには、記録した人のメールアドレスが入ります。公開リポジトリでは、それを誰でも見られます。
1. GitHub の [Settings → Emails](https://github.com/settings/emails) を開きます
2. 「Keep my email addresses private」の説明にある、`<数字>+<GitHubユーザー名>@users.noreply.github.com` の形のアドレスを確かめます
3. このリポジトリだけ、そのアドレスを使うように設定します

```powershell
git config user.email "<数字>+<GitHubユーザー名>@users.noreply.github.com"
```

### 3-3. 自分の GitHub に公開リポジトリを作り、main だけを上げる
```powershell
gh repo create task-api --public --source=. --remote=origin
git push -u origin main
```

最後に `branch 'main' set up to track 'origin/main'` と出れば成功です。ブラウザで `https://github.com/<GitHubユーザー名>/task-api` を開き、ファイルがあることを確かめます。

> ⚠️ `git push --tags` や `git push --all` は使いません。タグは 9 章で、自分で付けます。

> 💡 公開にするのは、Code Scanning（CodeQL）と ruleset を無料で使うためです。

---

## 4. 手元で動かす

### 4-1. 自分用の `.env` を作る
PowerShell 7 で実行します。

```powershell
Copy-Item .env.example .env
code .env
```
`.env` の `<自分で決めたパスワード>` を、**3 か所とも同じ**、自分で決めたパスワードに書き換えて保存します。`.env` は Git に上げません（`.gitignore` に入っています）。

### 4-2. 部品を入れて、単体テストを動かす
```powershell
npm ci
npm run test:unit
cd web
npm ci
npm test
cd ..
```

| コマンド | 期待する結果 |
|---|---|
| `npm run test:unit` | `Tests  12 passed (12)` |
| `web` で `npm test` | `Tests  9 passed (9)` |

### 4-3. コンテナで起動する
```powershell
docker compose up -d --build
docker compose ps
```
`db` ・ `app` が `Up … (healthy)`、`web` が `Up` になるまで待ちます（初回はイメージを作るので数分かかります）。

ブラウザで http://localhost:8080 を開き、タスクの追加 ・ チェック ・ 削除ができることを確かめます。http://localhost:8080/api/health が `{"status":"ok","db":"ok"}` を返せば OK です。

### 4-4. 機能テストを動かす（DB を使うテスト）
```powershell
npm test
```
`Tests  42 passed (42)` になれば OK です。テストはテスト用の DB（`taskdb_test`）を使うので、画面で登録したタスクは消えません。

---

## 5. GitHub の設定

clone では、GitHub の設定（ruleset、Environment、Secret など）は引き継がれません。ここで自分のリポジトリに入れます。

> 💡 この章のコマンドは **Git Bash** で実行します。

最初に、この章と 7 〜 9 章で使う値を決めます。**ターミナルを開き直したときは、もう一度実行します。**

```bash
cd ~/task-api
REPO=<GitHubユーザー名>/task-api
S=""            # 名前の印。ふだんは空。何人かで 1 つの AWS アカウントを使うときだけ、例：S=-test
```

### 5-1. Dependabot を有効にし、CodeQL の初期設定が「オフ」か確かめる
```bash
gh api -X PUT repos/$REPO/vulnerability-alerts
gh api -X PUT repos/$REPO/automated-security-fixes
gh api repos/$REPO/code-scanning/default-setup --jq .state
```
最後の行が `not-configured` なら OK です。

| 設定 | 理由 |
|---|---|
| Dependabot alerts ・ security updates | 使っている部品の弱点を見張り、直す PR を自動で作る |
| CodeQL の初期設定がオフ | このリポジトリは `.github/workflows/codeql.yml`（高度な設定）で CodeQL を動かす。初期設定がオンだと、結果を受け付けてもらえない（[12 章](#12-困ったとき)） |

`configured` と出たら、「Settings」→「Advanced Security」→「CodeQL analysis」の「…」→「Disable CodeQL」で止めます。

### 5-2. main を守るルール（ruleset）を作る
```bash
cat > ruleset.json <<'EOF'
{
  "name": "main を守る",
  "target": "branch",
  "enforcement": "active",
  "conditions": { "ref_name": { "include": ["~DEFAULT_BRANCH"], "exclude": [] } },
  "rules": [
    { "type": "deletion" },
    { "type": "non_fast_forward" },
    { "type": "pull_request", "parameters": {
        "required_approving_review_count": 0, "dismiss_stale_reviews_on_push": false,
        "require_code_owner_review": false, "require_last_push_approval": false,
        "required_review_thread_resolution": false, "allowed_merge_methods": ["merge", "squash", "rebase"] } },
    { "type": "required_status_checks", "parameters": {
        "strict_required_status_checks_policy": true, "do_not_enforce_on_create": false,
        "required_status_checks": [
          { "context": "単体テスト", "integration_id": 15368 },
          { "context": "機能テスト", "integration_id": 15368 },
          { "context": "画面のテスト", "integration_id": 15368 } ] } },
    { "type": "code_scanning", "parameters": {
        "code_scanning_tools": [ { "tool": "CodeQL", "security_alerts_threshold": "all", "alerts_threshold": "all" } ] } }
  ]
}
EOF
gh api -X POST repos/$REPO/rulesets --input ruleset.json --jq '.name + " / " + .enforcement'
rm ruleset.json
```
`main を守る / active` と出れば OK です。

| ルール | 意味 |
|---|---|
| deletion ・ non_fast_forward | main を消したり、履歴を書き換えたりできない |
| pull_request | main には PR を通してしか入れられない。承認の数は 0（1 人で試すため。自分の PR は自分で承認できない） |
| required_status_checks | 単体テスト ・ 機能テスト ・ 画面のテストが ✅ でないとマージできない。main の最新を取り込んでいることも必須 |
| code_scanning | CodeQL の指摘が 1 件でもあると、マージできない |

> 💡 `integration_id: 15368` は「GitHub Actions」を表す番号です。どのアカウントでも同じです。

### 5-3. Environment（`registry` と `production`）を作る

| Environment | 承認 | 動けるタグ | 使うジョブ |
|---|---|---|---|
| `registry` | なし | `v*` ・ `web-v*` | イメージ作成とスキャン（⑤ ECR に登録） |
| `production` | **あり（承認者が Approve するまで止まる）** | `v*` ・ `web-v*` | ROSA にデプロイ（⑦） |

```bash
MY_ID=$(gh api user --jq .id)
echo '{"deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}}' \
  | gh api -X PUT repos/$REPO/environments/registry --input - --jq .name
echo "{\"prevent_self_review\":false,\"reviewers\":[{\"type\":\"User\",\"id\":$MY_ID}],\"deployment_branch_policy\":{\"protected_branches\":false,\"custom_branch_policies\":true}}" \
  | gh api -X PUT repos/$REPO/environments/production --input - --jq .name
for E in registry production; do
  for P in 'v*' 'web-v*'; do
    gh api -X POST repos/$REPO/environments/$E/deployment-branch-policies -f name="$P" -f type=tag --jq '.name'
  done
done
```
`registry`、`production`、`v*`、`web-v*`、`v*`、`web-v*` と出れば OK です。

`prevent_self_review: false` は、1 人で試すときに、自分のタグを自分で承認できるようにするためです。チームで使うときは、承認者を足して `true` にします。

### 5-4. 最初の PR で、CI が動くことを確かめる
README の「再現の記録」に、自分の名前を 1 行足すだけの PR を作ります。
PowerShell 7 で、`cd $HOME\task-api` してから実行します。

```powershell
git switch -c first-check
code README.md
```
README のいちばん下（「再現の記録」の下）に、`- 再現の確認：<自分の名前>（<日付>）` の 1 行を足して保存します。

```powershell
git add README.md
git commit -m "再現の確認"
git push -u origin first-check
gh pr create --base main --fill
gh pr checks --watch
```

| チェック | 期待する結果 |
|---|---|
| 変わった場所を調べる ・ 単体テスト ・ 機能テスト | ✅ |
| 画面のテスト ・ 画面のセキュリティテスト（ZAP） | `skipping`（`web/` を変えていないため。合格の扱い） |
| セキュリティテスト（ZAP） | ✅（マージは止めない） |
| CodeQL ・ Analyze | ✅ |

すべて ✅ か `skipping` になったら、マージします。
```powershell
gh pr merge --merge --delete-branch
git switch main
git pull
```

> 💡 main に直接 push すると、`GH013: Repository rule violations` で断られます。変更はいつも「ブランチ → PR → ✅ → マージ」で入れます。

### 5-5. （印を使うときだけ）Variables に名前の印を入れる
`S` を空にしたときは、何もしません。
```bash
[ -n "$S" ] && gh variable set NAME_SUFFIX --body="$S" -R $REPO
gh variable list -R $REPO
```
`NAME_SUFFIX` に `S` と同じ値が入っていれば OK です。ワークフローは、ECR のリポジトリとプロジェクトの名前に、この印を付けます。

---

## 6. クラスターを用意して、ログインする

ROSA のクラスターは、**社内のクラスターの手順書**で作ります（この手順書には書きません）。そのとき、次の条件に合わせます。

| 条件 | 違ったときに起きること |
|---|---|
| 東京（`ap-northeast-1`）に作る | ワークフローと RDS は東京が前提。動かない |
| ROSA の VPC の範囲が `10.1.0.0/16` と重ならない | RDS 用の VPC とピアリングでつなげない |
| ROSA の VPC は残し、作り直すのはクラスターだけにする | VPC も作り直すと、7-4 のピアリング ・ 道順を毎回作り直すことになる |
| cluster-admin で `oc login` できる | 8 章で、プロジェクトと権限を作れない |

クラスターが ready になったら、AWS とクラスターにログインします。

> 💡 この章のコマンドは **Git Bash** で実行します。

```bash
aws login --profile <AWS のプロファイル>
export AWS_PROFILE=<AWS のプロファイル>
export AWS_REGION=ap-northeast-1
aws sts get-caller-identity --query Arn --output text
```

OpenShift のコンソールにログインし、右上のユーザー名 →「Copy login command」→「Display Token」に出る `oc login --token=… --server=…` を、そのまま実行します。トークンはチャットなどに貼りません。

```bash
oc whoami
oc get nodes
```
`cluster-admin` と、ワーカーが `Ready` と出れば OK です。

---

## 7. AWS の準備（AWS アカウントごとに 1 回）

この章は、自分の AWS アカウントで 1 回だけやります。クラスターを作り直しても、ここで作ったものはそのまま使えます。

> 💡 この章のコマンドは **Git Bash** で実行します。

5 章の `REPO` ・ `S` と、6 章の `AWS_PROFILE` ・ `AWS_REGION` が入っていることを確かめます。

```bash
echo "REPO=$REPO S=$S AWS_PROFILE=$AWS_PROFILE AWS_REGION=$AWS_REGION"
ACCT=$(aws sts get-caller-identity --query Account --output text)
```

### 7-1. ワーカーと ROSA の VPC を調べる
```bash
ID=$(oc get nodes -o jsonpath='{.items[0].spec.providerID}'); ID=${ID##*/}
read -r WORKER_SUBNET ROSA_VPC PROFILE_ARN <<<"$(aws ec2 describe-instances --instance-ids "$ID" \
  --query 'Reservations[0].Instances[0].[SubnetId,VpcId,IamInstanceProfile.Arn]' --output text)"
WORKER_CIDR=$(aws ec2 describe-subnets --subnet-ids "$WORKER_SUBNET" --query 'Subnets[0].CidrBlock' --output text)
ROSA_RT=$(aws ec2 describe-route-tables --filters Name=association.subnet-id,Values="$WORKER_SUBNET" \
  --query 'RouteTables[0].RouteTableId' --output text)
WORKER_ROLE=$(aws iam get-instance-profile --instance-profile-name "${PROFILE_ARN##*/}" \
  --query 'InstanceProfile.Roles[0].RoleName' --output text)
echo "ROSA_VPC=$ROSA_VPC WORKER_CIDR=$WORKER_CIDR ROSA_RT=$ROSA_RT WORKER_ROLE=$WORKER_ROLE"
```
4 つとも値が入っていれば OK です（例：`WORKER_CIDR=10.0.1.0/24`、`WORKER_ROLE=ManagedOpenShift-HCP-ROSA-Worker-Role`）。

> 💡 `ROSA_RT` が `None` のときは、サブネットに個別のルートテーブルがなく、VPC のメインのルートテーブルを使っています。`ROSA_RT=$(aws ec2 describe-route-tables --filters Name=vpc-id,Values="$ROSA_VPC" Name=association.main,Values=true --query 'RouteTables[0].RouteTableId' --output text)` で入れ直します。

### 7-2. ECR のリポジトリを作る（API と画面）
```bash
POLICY=$(cat <<EOF
{
  "Version": "2012-10-17",
  "Statement": [{
    "Sid": "RosaWorkersPull",
    "Effect": "Allow",
    "Principal": { "AWS": "arn:aws:iam::${ACCT}:role/${WORKER_ROLE}" },
    "Action": ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability"]
  }]
}
EOF
)
for R in "task-api$S" "task-api-web$S"; do
  aws ecr create-repository --repository-name "$R" \
    --image-tag-mutability IMMUTABLE \
    --image-scanning-configuration scanOnPush=true \
    --encryption-configuration encryptionType=AES256 \
    --tags Key=Project,Value=task-api --query repository.repositoryName --output text
  aws ecr put-lifecycle-policy --repository-name "$R" --lifecycle-policy-text \
    '{"rules":[{"rulePriority":1,"description":"untagged 7 days","selection":{"tagStatus":"untagged","countType":"sinceImagePushed","countUnit":"days","countNumber":7},"action":{"type":"expire"}}]}' > /dev/null
  aws ecr set-repository-policy --repository-name "$R" --policy-text "$POLICY" > /dev/null
done
```

| 設定 | 理由 |
|---|---|
| `IMMUTABLE` | 同じタグ（`v1.0.0` など）で、中身の違うイメージを登録できない。**同じ番号のタグは 2 回使えない** |
| `scanOnPush=true` | Trivy に加えて、AWS 側でも弱点を調べる |
| ライフサイクル | タグのないイメージを 7 日で消して、保管料を増やさない |
| リポジトリポリシー | ROSA のワーカーがイメージを取れるようにする。ないと ⑦ で `ImagePullBackOff` になる |

> 💡 JSON はファイルにせず、変数に入れて直接渡します。Windows の `aws.exe` は、Git Bash の `/tmp` のファイルを読めない（`Unable to load paramfile`）ためです。

### 7-3. GitHub の OIDC と IAM ロールを作る（鍵を置かない）
GitHub Actions が、鍵を置かずに、その場かぎりの権限で ECR に push できるようにします。

**① GitHub が身分証明に使う名前（sub）を調べる**
```bash
gh api repos/$REPO/actions/oidc/customization/sub
```
`"use_immutable_subject":true` と出たら、表示された `sub_claim_prefix` の値を `PREFIX` に入れます。
```bash
PREFIX=$(gh api repos/$REPO/actions/oidc/customization/sub --jq .sub_claim_prefix)
echo "$PREFIX"
```
`repo:<ユーザー名>@<数字>/task-api@<数字>` の形なら OK です。`use_immutable_subject` がない（古い形）なら、`PREFIX="repo:$REPO"` にします。

**② OIDC プロバイダーとロールを作る**
```bash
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
    { "Sid": "PushTaskApiRepos", "Effect": "Allow",
      "Action": ["ecr:BatchCheckLayerAvailability","ecr:InitiateLayerUpload","ecr:UploadLayerPart","ecr:CompleteLayerUpload","ecr:PutImage","ecr:BatchGetImage","ecr:DescribeImages"],
      "Resource": ["arn:aws:ecr:ap-northeast-1:${ACCT}:repository/task-api${S}",
                   "arn:aws:ecr:ap-northeast-1:${ACCT}:repository/task-api-web${S}"] }
  ]
}
EOF
)
aws iam create-role --role-name "task-api-github-ecr-push$S" \
  --assume-role-policy-document "$TRUST" --max-session-duration 3600 --query Role.RoleName --output text
aws iam put-role-policy --role-name "task-api-github-ecr-push$S" \
  --policy-name ecr-push-task-api --policy-document "$PERM"
```
OIDC プロバイダーがすでにあると `EntityAlreadyExists` と出ます。アカウントに 1 つあればよいので、そのまま進みます。

| 決めごと | 理由 |
|---|---|
| 使えるのは、自分のリポジトリの Environment `registry` のジョブだけ | `registry` はタグからしか動かない（5-3）。ブランチや PR からは AWS に入れない |
| できるのは、ECR の 2 つのリポジトリへの push だけ | ほかのリポジトリや、ほかのサービスには触れない |

**③ GitHub の Secret に入れる**（アカウント番号を含むので、Git には書かない）
```bash
printf '%s' "arn:aws:iam::${ACCT}:role/task-api-github-ecr-push${S}" | gh secret set AWS_ROLE_ARN --env registry -R $REPO
printf '%s' "${ACCT}.dkr.ecr.ap-northeast-1.amazonaws.com" | gh secret set ECR_REGISTRY -R $REPO
gh secret list -R $REPO
gh secret list --env registry -R $REPO
```
`ECR_REGISTRY` と `AWS_ROLE_ARN` が出れば OK です。

### 7-4. RDS 用の VPC を作り、ROSA の VPC とつなぐ
RDS は、ROSA とは別の VPC に置きます。クラスターを作り直しても、データが残るようにするためです。2 つの VPC は **VPC ピアリング**でつなぎます。

まず、RDS 用の VPC がすでにあるかを調べます。
```bash
VPC=$(aws ec2 describe-vpcs --filters Name=tag:Name,Values=task-api-db-vpc --query 'Vpcs[0].VpcId' --output text)
echo "$VPC"
```

**`None` と出たとき（ふつう）：** ① を飛ばして、② で作ります。

**`vpc-…` と出たとき（同じアカウントで、ほかの人がもう作っている）：** ① で値を読み込み、② は飛ばして 7-5 に進みます。

**① （すでにあるとき）サブネットを読み込む**
```bash
SA=$(aws ec2 describe-subnets --filters Name=vpc-id,Values="$VPC" Name=availability-zone,Values=ap-northeast-1a --query 'Subnets[0].SubnetId' --output text)
SC=$(aws ec2 describe-subnets --filters Name=vpc-id,Values="$VPC" Name=availability-zone,Values=ap-northeast-1c --query 'Subnets[0].SubnetId' --output text)
echo "VPC=$VPC SA=$SA SC=$SC"
```

**② （ないとき）VPC ・ サブネット ・ ピアリング ・ 道順を作る**

VPC の数が上限（ふつう 5）に届いていると作れません（[12 章](#12-困ったとき)）。
```bash
aws ec2 describe-vpcs --query 'length(Vpcs)'
```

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
aws ec2 wait vpc-peering-connection-exists --vpc-peering-connection-ids "$PCX"
aws ec2 accept-vpc-peering-connection --vpc-peering-connection-id "$PCX" --query VpcPeeringConnection.Status.Code --output text
RT=$(aws ec2 describe-route-tables --filters Name=vpc-id,Values="$VPC" Name=association.main,Values=true \
  --query 'RouteTables[0].RouteTableId' --output text)
aws ec2 create-route --route-table-id "$RT" --destination-cidr-block "$WORKER_CIDR" --vpc-peering-connection-id "$PCX"
aws ec2 create-route --route-table-id "$ROSA_RT" --destination-cidr-block 10.1.0.0/16 --vpc-peering-connection-id "$PCX"
echo "VPC=$VPC SA=$SA SC=$SC PCX=$PCX"
```

| 作るもの | 内容 |
|---|---|
| VPC `task-api-db-vpc`（`10.1.0.0/16`） | インターネットへの出口（IGW ・ NAT）は作らない |
| サブネット 1a ・ 1c | RDS の DB サブネットグループは、2 つ以上の AZ が条件 |
| 道順（ルート） | RDS の VPC → ワーカーのサブネット、ROSA の VPC → `10.1.0.0/16`。どちらもピアリングを通る |

### 7-5. RDS を作る
```bash
SG=$(aws ec2 create-security-group --group-name "task-api-rds$S" --vpc-id "$VPC" \
  --description "task-api RDS: 5432 from ROSA worker subnet only" --query GroupId --output text)
aws ec2 authorize-security-group-ingress --group-id "$SG" \
  --ip-permissions "IpProtocol=tcp,FromPort=5432,ToPort=5432,IpRanges=[{CidrIp=${WORKER_CIDR},Description=ROSA workers}]" > /dev/null
aws ec2 revoke-security-group-egress --group-id "$SG" --ip-permissions 'IpProtocol=-1,IpRanges=[{CidrIp=0.0.0.0/0}]' > /dev/null
aws rds create-db-subnet-group --db-subnet-group-name "task-api-db-subnets$S" \
  --db-subnet-group-description "task-api RDS (1a + 1c)" --subnet-ids "$SA" "$SC" > /dev/null
aws rds create-db-instance --db-instance-identifier "task-api-db$S" \
  --engine postgres --engine-version 17.12 --db-instance-class db.t4g.micro \
  --allocated-storage 20 --storage-type gp3 --storage-encrypted \
  --master-username taskapp --manage-master-user-password --db-name taskdb \
  --db-subnet-group-name "task-api-db-subnets$S" --vpc-security-group-ids "$SG" \
  --availability-zone ap-northeast-1a --no-multi-az --no-publicly-accessible \
  --backup-retention-period 7 --deletion-protection --copy-tags-to-snapshot \
  --tags Key=Project,Value=task-api --query DBInstance.DBInstanceStatus --output text
aws rds wait db-instance-available --db-instance-identifier "task-api-db$S"
echo done
```
`done` と出るまで、10〜15 分かかります。

| 設定 | 理由 |
|---|---|
| `--manage-master-user-password` | 管理者のパスワードを、AWS Secrets Manager が作って保管する（7 日ごとに自動で変わる）。アプリには使わせず、8 章でアプリ用のユーザーを作る |
| `--no-publicly-accessible` ・ SG | インターネットからは見えず、ワーカーのサブネットからの 5432 番だけを受け付ける |
| `--deletion-protection` | うっかり消せないようにする |
| `--availability-zone ap-northeast-1a` | ワーカーと同じ AZ に置き、AZ をまたぐ通信料をかけない |

> 💡 `--engine-version 17.12` が使えないと言われたら、`aws rds describe-db-engine-versions --engine postgres --query 'DBEngineVersions[].EngineVersion' --output text | tr '\t' '\n' | grep '^17\.'` で使える版を調べて選びます。

---

## 8. クラスターを作るたびにやること

社内の手順書でクラスターを作り直したら、毎回この章をやります。ECR ・ IAM ・ RDS はクラスターの外にあるので、そのまま使えます。

> 💡 この章のコマンドは **Git Bash** で実行します。

6 章のとおり AWS とクラスターにログインし、5 章の `REPO` ・ `S` を入れてから実行します。

### 8-1. クラスターが条件を満たしているか確かめる
```bash
NAME_SUFFIX="$S" bash deploy/openshift/admin/check-cluster.sh
```
読むだけで、何も変えません。最後に `🎉 すべての条件がそろっています` と出れば OK です。

❌ が出たら、すぐ下の `→` の直し方で直してから、もう一度動かします。

| よくある ❌ | 原因 |
|---|---|
| 道順がありません | ROSA の VPC が作り直された。→ に出たコマンドで、道順を足す |
| ピアリングがありません | ROSA の VPC が作り直された。7-4 ② のピアリングの作成からやり直す |
| SG に 5432 の許可がありません | ワーカーのサブネットが変わった。→ に出たコマンドで、許可を足す |
| リポジトリポリシーに、ワーカーのロールがありません | 7-1 で WORKER_ROLE を調べ直し、7-2 の `POLICY` から `set-repository-policy` をやり直す |
| RDS の状態が stopped | 止めている。→ に出たコマンドで起動する（費用がかかり始める） |

### 8-2. プロジェクトと、デプロイ用のアカウントを作る
```bash
oc new-project "task-api$S"
oc apply -n "task-api$S" -f deploy/openshift/admin/deployer.yaml
```

| 作るもの | 内容 |
|---|---|
| ServiceAccount `task-api-deployer` | ⑦ で GitHub Actions が使うアカウント |
| Role ・ RoleBinding | このプロジェクトの中だけで、Deployment などを入れ替える権限。Secret は読めない |
| Secret `task-api-deployer-token` | そのアカウントのトークン（8-4 で GitHub に入れる） |

### 8-3. RDS にアプリ用のユーザーを作る
```bash
NAME_SUFFIX="$S" bash deploy/openshift/admin/setup-db-user.sh
```
次のように出れば OK です。パスワードは画面に出ません。
```
接続 OK: PostgreSQL 17.12 on …
SSL: true / TLSv1.3
…
作業用の Pod と Secret を消しました（結果：Succeeded）
Secret task-api-db を作りました
```

| すること | 内容 |
|---|---|
| アプリ用のユーザー `taskapp_app` | 新しいパスワードで作る（すでにあれば、パスワードを入れ直す） |
| Secret `task-api-db` | アプリが RDS につなぐための住所（パスワード入り）。クラスターの中にだけ置く |
| 作業用の Pod ・ Secret | クラスターの中から RDS につなぐために一時的に作り、最後に消す |

### 8-4. GitHub に、クラスターの接続先とトークンを入れる
```bash
oc whoami --show-server | tr -d '\n' | gh secret set OC_SERVER --env production -R $REPO
oc extract secret/task-api-deployer-token -n "task-api$S" --keys=token --to=- | tr -d '\n' \
  | gh secret set OC_TOKEN --env production -R $REPO
gh secret list --env production -R $REPO
```
`OC_SERVER` と `OC_TOKEN` が出れば OK です。どちらも画面に出さずに、そのまま渡しています。

> 💡 `OC_SERVER` ・ `OC_TOKEN` がないと、⑦ は「クラスターがない」として飛ばされます（⑤ までは動きます）。

---

## 9. CI/CD を通して、デプロイする

### 9-1. API を出す（`v1.0.0`）
PowerShell 7 で、`cd $HOME\task-api` してから実行します。

```powershell
git switch main
git pull
git tag -a v1.0.0 -m "v1.0.0"
git push origin v1.0.0
```

1. GitHub の「Actions」→「Release」→ `v1.0.0` を開きます
2. 「タグの確認」→「テスト」「コードスキャン」→「イメージ作成とスキャン」が ✅ になり、「ROSA にデプロイ」が **Waiting** で止まります
3. Summary の Trivy の結果と、「Security」→「Code scanning」を確かめます
4. 「**Review deployments**」→ `production` に ✅ →「**Approve and deploy**」を押します（⑥）
5. 「ROSA にデプロイ」が ✅ になれば OK です。最後は「画面がまだないので、Pod の準備の確認（readiness：/health）が通ったことで確かめました」になります（画面は次に出すため）

> 💡 API を先に出すのは、画面の nginx が、起動するときに API の Service の名前を引くためです。

### 9-2. 画面を出す（`web-v1.0.0`）
```powershell
git tag -a web-v1.0.0 -m "web-v1.0.0"
git push origin web-v1.0.0
```
「Actions」→「Release（画面）」→ `web-v1.0.0` で、9-1 と同じように確かめて承認します。「画面と API を確かめる」まで ✅ になれば OK です。

### 9-3. ブラウザで確かめる

> 💡 この章のコマンドは **Git Bash** で実行します。

```bash
oc get route task-web -n "task-api$S" -o jsonpath='{.spec.host}'; echo
```
表示されたホスト名を、ブラウザで `https://<ホスト名>` として開きます。

| 確かめること | 期待する結果 |
|---|---|
| 画面 | タスクの一覧が出て、追加 ・ チェック ・ 削除ができる（データは RDS に入る） |
| `https://<ホスト名>/api/health` | `{"status":"ok","db":"ok"}` |
| `http://<ホスト名>` | `https://` に移される |

### 9-4. 変更を入れる流れを、1 回通してみる
画面の見出しを少し変えて、①〜⑦ を通します。
PowerShell 7 で、`cd $HOME\task-api` してから実行します。

```powershell
git switch -c change-title
code web/src/App.tsx
```
`<h1>タスク管理</h1>` の文字を、少し変えて保存します（例：`<h1>タスク管理（再現テスト）</h1>`）。

```powershell
cd web
npm test
cd ..
git add web/src/App.tsx
git commit -m "画面の見出しを変える"
git push -u origin change-title
gh pr create --base main --fill
gh pr checks --watch
```
- 「画面のテスト」と「画面のセキュリティテスト（ZAP）」が ✅、API のテストが `skipping` になれば、マージします

```powershell
gh pr merge --merge --delete-branch
git switch main
git pull
git tag -a web-v1.0.1 -m "web-v1.0.1"
git push origin web-v1.0.1
```
「Release（画面）」で承認し、ブラウザで見出しが変わったことを確かめます。

| 段階 | どこで見るか |
|---|---|
| ② push ・ ③ PR のテスト | PR の画面のチェック欄 |
| ⑤ イメージのスキャン（Trivy） | 「Actions」の Summary、「Security」→「Code scanning」 |
| ⑥ 承認 | 「Actions」→「Review deployments」 |
| ⑦ デプロイ | 「ROSA にデプロイ」の ✅、ブラウザ |

> ⚠️ ECR は同じタグを 2 回登録できません。タグは、毎回新しい番号にします（`v1.0.1`、`web-v1.0.2` …）。

---

## 10. 片付ける

> 💡 この章のコマンドは **Git Bash** で実行します。

| 止め方 | すること | 費用 |
|---|---|---|
| ふだん（次も使う） | クラスターを社内の手順書で消す。RDS を一時停止する | RDS の保存分だけ（約 3 ドル / 月）。**RDS は 7 日たつと自動で動き出す** |
| すべて消す | 下の順で消す | 0 |

**RDS を一時停止する**
```bash
aws rds stop-db-instance --db-instance-identifier "task-api-db$S" --query DBInstance.DBInstanceStatus --output text
```

**クラスターを消したあと、GitHub のクラスターの接続先を消す**（⑦ が古いクラスターにつなごうとしないように）
```bash
gh secret delete OC_SERVER --env production -R $REPO
gh secret delete OC_TOKEN --env production -R $REPO
```

**すべて消すとき**（消す前に、残したいデータがないか確かめます）

| 順番 | 消すもの | コマンドの例 |
|---|---|---|
| 1 | RDS（削除保護を外してから） | `aws rds modify-db-instance --db-instance-identifier "task-api-db$S" --no-deletion-protection --apply-immediately` → `aws rds delete-db-instance --db-instance-identifier "task-api-db$S" --skip-final-snapshot` |
| 2 | DB サブネットグループ ・ SG | `aws rds delete-db-subnet-group --db-subnet-group-name "task-api-db-subnets$S"`、`aws ec2 delete-security-group --group-id <SG の ID>` |
| 3 | （ほかに使う人がいなければ）ピアリング → ROSA 側の道順 → サブネット → VPC | 7-4 で作ったものを逆の順に |
| 4 | ECR の 2 つのリポジトリ | `aws ecr delete-repository --repository-name "task-api$S" --force`（画面も同じ） |
| 5 | IAM ロール（と、ほかに使う人がいなければ OIDC プロバイダー） | `aws iam delete-role-policy --role-name "task-api-github-ecr-push$S" --policy-name ecr-push-task-api` → `aws iam delete-role --role-name "task-api-github-ecr-push$S"` |
| 6 | GitHub のリポジトリ（要らなければ） | GitHub の「Settings」→「Delete this repository」 |

---

## 11. チェックリスト
- [ ] （4 章）単体テスト 12 件、機能テストを含め 42 件、画面のテスト 9 件が通る
- [ ] （4 章）http://localhost:8080 で、追加 ・ チェック ・ 削除ができる
- [ ] （3 章）自分のリポジトリに、元のリポジトリのタグがない（「Tags」が 0 件。9 章のあとは自分で付けたものだけ）
- [ ] （3 章）コミットのメールアドレスが noreply アドレスになっている
- [ ] （5 章）main に直接 push すると `GH013` で断られる
- [ ] （5 章）PR で、単体テスト ・ 機能テスト ・ CodeQL ・ ZAP が動き、✅ ならマージできる
- [ ] （7 章）RDS はインターネットから見えず（`PubliclyAccessible: False`）、削除保護が付いている
- [ ] （8 章）`check-cluster.sh` がすべて ✅
- [ ] （9 章）タグを付けると、⑤ で ECR に登録され、⑥ で Waiting になり、承認すると ⑦ が ✅ になる
- [ ] （9 章）画面の URL で、追加 ・ チェック ・ 削除ができ、`/api/health` が `{"status":"ok","db":"ok"}`
- [ ] （9 章）公開のログに、アカウント番号と Route のホスト名が出ていない（`***`）
- [ ] （9 章）`oc get route -n "task-api$S"` が `task-web` だけ（API の Route がない）
- [ ] （10 章）終わったら、クラスターを消し、RDS を止めた

---

## 12. 困ったとき

| 症状 | 原因 | 対処 |
|---|---|---|
| `git push` が `GH013: Repository rule violations` で断られる | main に直接 push した | ブランチを作って PR にする |
| PR のマージボタンが押せない（`This branch is out-of-date`） | main に新しいマージが入った | PR の画面の「Update branch」を押し、テストを待つ |
| PR が `Code scanning is waiting for results` で止まる | CodeQL がまだ終わっていない | 「Actions」で CodeQL が終わるのを待つ |
| CodeQL が `cannot be processed when the default setup is enabled` で失敗する | CodeQL の初期設定がオンになっている | 5-1 のとおり、初期設定を止める |
| タグを付けたのに、Release が「タグの確認」で止まる | タグが main のコミットに付いていない | `git switch main` → `git pull` してから、新しい番号でタグを付け直す |
| 「名前の印」で止まる | Variables の `NAME_SUFFIX` の形が違う | 空か、`-` ＋英小文字 ・ 数字 12 文字まで（例：`-test`）にする |
| ⑤ の ECR 登録で `Could not assume role with OIDC` | IAM ロールの sub（7-3 ①）が、自分のリポジトリと合っていない | 7-3 ① の `PREFIX` を確かめ、ロールを作り直す |
| ⑤ の ECR 登録で `tag invalid` ・ `already exists` | 同じ番号のタグを、もう登録している | 新しい番号でタグを付ける |
| ⑦ で Pod が `ImagePullBackOff` | ECR のリポジトリポリシーに、ワーカーのロールがない | `check-cluster.sh` で確かめ、7-2 のポリシーを入れ直す |
| ⑦ が「OC_SERVER と OC_TOKEN がない」で飛ばされる | 8-4 をやっていない（クラスターを作り直した） | 8 章をやる |
| ⑦ で `Unauthorized` | クラスターを作り直して、トークンが古い | 8 章をやる |
| `setup-db-user.sh` が RDS につながらない | 道順 ・ SG ・ RDS の状態 | `check-cluster.sh` で確かめる |
| VPC を作れない（`VpcLimitExceeded`） | リージョンの VPC の数が上限（ふつう 5） | アカウントの管理者に、Service Quotas で上限を上げてもらう |
| IAM ロールを作れない（`EntityAlreadyExists`、ロール） | 同じ名前のロールがもうある（同じアカウントのほかの人） | 名前の印 `S` を使う |
| `npm` で「このシステムではスクリプトの実行が無効になっている」 | PowerShell の実行ポリシー | `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` を 1 回実行する |
| `docker` で `error during connect` | Docker Desktop が起動していない | Docker Desktop を起動し、左下が緑（Engine running）になるまで待つ |
| `aws` で `Unable to load paramfile` | Windows の `aws.exe` は、Git Bash の `/tmp` のファイルを読めない | この手順書のとおり、JSON は変数に入れて渡す |
| `bash deploy/…sh` で `$'\r': command not found` | エディターで保存し直したときに、改行が CRLF になった | VS Code の右下の「CRLF」を押して「LF」にし、保存し直す（clone した直後は、`.gitattributes` で LF に固定している） |
| API に送った日本語が文字化けする | 古い Windows PowerShell 5.1 を使っている | PowerShell 7（`pwsh`）を使う |

ここにない問題は、[manual-windows.md](manual-windows.md) のトラブルシューティング（15 章）も見てください。
