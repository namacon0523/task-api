# task-api の CI/CD 処理フロー

開発から ROSA へのデプロイまでに、いつ・何が・どのツールで動くかの一覧です。手順の詳しい説明は、構築手順書（[Mac 版](manual-mac.md) / [Windows 版](manual-windows.md)）の 9〜12章を見てください。

- 最終確認日：2026-12-03
- ⑤-5〜⑦ も動いています（2026-12-03 に v1.0.3 で、承認からデプロイまで確認）

## 全体の流れ
```
① ローカル：feature ブランチで直す → 単体テスト
   ↓ git push
② GitHub Actions：単体テスト・機能テスト ＋ CodeQL
   ↓ gh pr create
③ GitHub Actions：main に仮マージした状態で、単体テスト・機能テスト ＋ CodeQL ＋ セキュリティテスト（ZAP）
     ├─ 全部 ✅ → マージできる
     ├─ どれか ❌ → マージできない（main を守るルール）
     └─ ZAP で弱点が見つかっても止めない（⚠ の知らせ。人が確認する）
   ↓ マージ
④ main：テストは動かさない（CodeQL だけ）
   ↓ git tag v1.0.0 → git push origin v1.0.0
⑤ GitHub Actions（Release）：タグの確認 → テスト ＋ CodeQL → イメージ作成 → イメージスキャン → ECR に登録
   ↓
⑥ デプロイの承認（スキャン結果を見て、人が Approve）
   ↓
⑦ ROSA にデプロイ（入れ替え → 完了を待つ → /health を確認。データは RDS）
```

## ① ローカル（feature ブランチ）
| 処理 | ツール | 失敗したとき | 手順書 |
|---|---|---|---|
| ブランチを作って直す | Git、VS Code | — | 12章 |
| 単体テスト（`npm run test:unit`、DB なし、12件） | Vitest | 止めない。作業を続けられる | 9-1 ⑧、12章 |
| （任意）全部のテスト（`npm test`、42件） | Vitest、Docker（`db` コンテナ） | 同上 | 9-1 ⑧ |

## ② feature ブランチへの push
| 処理 | ツール | 失敗したとき | 手順書 |
|---|---|---|---|
| 単体テスト | GitHub Actions（`ci.yml` の「単体テスト」）、Vitest | そのジョブの残りのステップは動かない。push は完了する | 9-2 |
| 型チェック・ビルド → 機能テスト（30件、使い捨ての DB） | GitHub Actions（`ci.yml` の「機能テスト」）、TypeScript、Vitest、PostgreSQL（`services`） | 同上 | 9-2 |
| コードスキャン | GitHub Actions（`codeql.yml`）、CodeQL | 結果を Security タブに出す | 10-1 |

## ③ main 向けのプルリクエスト
| 処理 | ツール | 失敗したとき | 手順書 |
|---|---|---|---|
| ②と同じテスト（**main に仮マージした状態**で） | GitHub Actions（`ci.yml`）、Vitest | ❌ になる。PR は作られる | 9-2、9-3 |
| コードスキャン | GitHub Actions（`codeql.yml`）、CodeQL | 問題があれば ❌ | 10-1 |
| セキュリティテスト（アプリを起動して、外から攻撃してみる） | GitHub Actions（`ci.yml` の「セキュリティテスト（ZAP）」）、OWASP ZAP 2.17.0、`openapi.yaml` | **止めない**。⚠ の知らせを出し、結果を Summary とレポート（zap-report）に出す。**人が必ず確認する**。マージの判定には使わない | 10-5、10-6 |
| マージの判定 | GitHub ルールセット「main を守る」 | ❌ があるとマージできない。main が先に進んでいたら「Update branch」で取り込みが必要 | 9-4、10-1 ③ |

## ④ マージ（main への push）
| 処理 | ツール | 失敗したとき | 手順書 |
|---|---|---|---|
| テストは動かさない（③と同じ中身のため） | — | — | 9-2（`branches-ignore: [main]`） |
| コードスキャン（Security タブの基準にするため） | GitHub Actions（`codeql.yml`）、CodeQL | — | 10-1 |
| main への直接の push を断る | GitHub ルールセット | `GH013` で断られる | 9-4 |

## ⑤ タグ付け（`v1.0.0` など）
| 処理 | ツール | 失敗したとき | 手順書 |
|---|---|---|---|
| ⑤-1 タグの確認（main の本線のコミットか） | GitHub Actions（`release.yml` の「タグの確認」）、Git | 止める。以降は動かない | 10-3 |
| ⑤-2 単体テスト・機能テスト | GitHub Actions（`release.yml` から `ci.yml` を呼ぶ）、Vitest | 止める。イメージは作らない | 10-3 |
| ⑤-2 コードスキャン（テストと同時に動く） | GitHub Actions（`release.yml` から `codeql.yml` を呼ぶ）、CodeQL | 結果を Security タブに出す（イメージを作るかどうかには使わない） | 10-3、10-4 |
| ⑤-3 イメージ作成 | GitHub Actions、Docker | 止める | 10-3 |
| ⑤-4 イメージスキャン | GitHub Actions、Trivy 0.77.0 | **止めない**。⚠ の知らせを出し、結果を Summary の表と Security タブ（SARIF）に出す。**人が必ず確認する** | 10-2、10-3 |
| ⑤-5 ECR に登録 | GitHub Actions（Environment「registry」）、AWS OIDC ・ IAM、Amazon ECR | 止める（⑥ ⑦ は動かない） | 11-2〜11-4、11-7 |

## ⑥ 承認 ・ ⑦ デプロイ
| 処理 | ツール | 失敗したとき | 手順書 |
|---|---|---|---|
| ⑥ デプロイの承認（スキャン結果を見て Approve） | GitHub の Environment「production」 | 承認するまで、デプロイのジョブは始まらない（Waiting） | 11-4、11-9 |
| ⑦ ROSA にデプロイ（マニフェストの適用 → 入れ替えの完了を待つ） | GitHub Actions、`oc` 4.22.22、OpenShift（ROSA） | ❌ になる。古い Pod は残るので、アプリは止まらない | 11-7、11-9 |
| ⑦ `/health` を確認（DB にもつながるか） | `curl`、Amazon RDS（別の VPC、ピアリングでつなぐ） | ❌ になる | 11-5、11-6、11-8 |
| （クラスターを作り直した後）接続情報がないとき | GitHub Actions | ⚠ を出して ⑦ を飛ばす | 11-8 |

## 流れの外で動いているもの
| 処理 | ツール | 手順書 |
|---|---|---|
| 部品の弱点の見張りと、直す PR の自動作成 | Dependabot | 8-2 |
| トークンなどの秘密が push されるのを防ぐ | Secret scanning、Push protection | 7-4 |
| 定期のコードスキャン（毎週月曜 3:00） | GitHub Actions（`codeql.yml`）、CodeQL | 10-1 |
