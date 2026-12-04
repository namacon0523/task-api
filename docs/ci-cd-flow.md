# task-api の CI/CD 処理フロー

開発から ROSA へのデプロイまでに、いつ・何が・どのツールで動くかの一覧です。手順の詳しい説明は、構築手順書（[Mac 版](manual-mac.md) / [Windows 版](manual-windows.md)）の 9〜13章を見てください。

- 最終確認日：2026-12-04
- ⑤-5〜⑦ も動いています（2026-12-03 に v1.0.3 で、承認からデプロイまで確認）
- 画面（`web/`）も同じ流れで動いています（2026-12-03 に API v1.0.4 ・ 画面 web-v1.0.0 で、承認からデプロイまで確認）
- API のテストは `web/` の外が変わったとき、画面のテストは `web/` かワークフローが変わったときだけ動きます（飛ばしたジョブは、必須チェックでは合格の扱い）

## 全体の流れ
```
① ローカル：feature ブランチで直す → 単体テスト ／ 画面のテスト
   ↓ git push
② GitHub Actions：変わった場所を調べる → 単体テスト・機能テスト ／ 画面のテスト ＋ CodeQL
   ↓ gh pr create
③ GitHub Actions：main に仮マージした状態で、②と同じテスト ＋ CodeQL ＋ セキュリティテスト（ZAP。API と画面）
     ├─ 全部 ✅ → マージできる
     ├─ どれか ❌ → マージできない（main を守るルール）
     └─ ZAP で弱点が見つかっても止めない（⚠ の知らせ。人が確認する）
   ↓ マージ
④ main：テストは動かさない（CodeQL だけ）
   ↓ git tag v1.0.0（API）／ web-v1.0.0（画面）→ git push origin <タグ>
⑤ GitHub Actions（Release ／ Release（画面））：タグの確認 → テスト ＋ CodeQL → イメージ作成 → イメージスキャン → ECR に登録
   ↓
⑥ デプロイの承認（スキャン結果を見て、人が Approve）
   ↓
⑦ ROSA にデプロイ（入れ替え → 完了を待つ → 画面の URL の /api/health を確認。データは RDS）
```

## ① ローカル（feature ブランチ）
| 処理 | ツール | 失敗したとき | 手順書 |
|---|---|---|---|
| ブランチを作って直す | Git、VS Code | — | 13章 |
| 単体テスト（`npm run test:unit`、DB なし、12件） | Vitest | 止めない。作業を続けられる | 9-1 ⑧、13章 |
| 画面のテスト（`web/` で `npm test`、API なし、9件） | Vitest、jsdom、Testing Library | 同上 | 12-3、13章 |
| （任意）全部のテスト（`npm test`、42件） | Vitest、Docker（`db` コンテナ） | 同上 | 9-1 ⑧ |

## ② feature ブランチへの push
| 処理 | ツール | 失敗したとき | 手順書 |
|---|---|---|---|
| 変わった場所を調べる（API と画面の、どちらのテストを動かすか） | GitHub Actions（`ci.yml` の「変わった場所を調べる」）、Git | 調べられないときは、両方のテストを動かす | 12-6 |
| 単体テスト | GitHub Actions（`ci.yml` の「単体テスト」）、Vitest | そのジョブの残りのステップは動かない。push は完了する | 9-2 |
| 型チェック・ビルド → 機能テスト（30件、使い捨ての DB） | GitHub Actions（`ci.yml` の「機能テスト」）、TypeScript、Vitest、PostgreSQL（`services`） | 同上 | 9-2 |
| 画面の型チェック ・ 画面のテスト（9件）・ ビルド | GitHub Actions（`ci.yml` の「画面のテスト」）、TypeScript、Vitest、Vite | 同上 | 12-6 |
| コードスキャン | GitHub Actions（`codeql.yml`）、CodeQL | 結果を Security タブに出す | 10-1 |

## ③ main 向けのプルリクエスト
| 処理 | ツール | 失敗したとき | 手順書 |
|---|---|---|---|
| ②と同じテスト（**main に仮マージした状態**で） | GitHub Actions（`ci.yml`）、Vitest | ❌ になる。PR は作られる | 9-2、9-3 |
| コードスキャン | GitHub Actions（`codeql.yml`）、CodeQL | 問題があれば ❌ | 10-1 |
| セキュリティテスト（アプリを起動して、外から攻撃してみる） | GitHub Actions（`ci.yml` の「セキュリティテスト（ZAP）」）、OWASP ZAP 2.17.0、`openapi.yaml` | **止めない**。⚠ の知らせを出し、結果を Summary とレポート（zap-report）に出す。**人が必ず確認する**。マージの判定には使わない | 10-5、10-6 |
| 画面のセキュリティテスト（画面のコンテナを起動して、外から確かめる） | GitHub Actions（`ci.yml` の「画面のセキュリティテスト（ZAP）」）、OWASP ZAP 2.17.0（ベースラインスキャン）、`web/zap-baseline.conf` | **止めない**。結果を Summary とレポート（zap-web-report）に出す。**人が必ず確認する** | 12-6 |
| マージの判定 | GitHub ルールセット「main を守る」 | ❌ があるとマージできない（必須は「単体テスト」「機能テスト」「画面のテスト」）。main が先に進んでいたら「Update branch」で取り込みが必要 | 9-4、10-1 ③、12-8 ④ |

## ④ マージ（main への push）
| 処理 | ツール | 失敗したとき | 手順書 |
|---|---|---|---|
| テストは動かさない（③と同じ中身のため） | — | — | 9-2（`branches-ignore: [main]`） |
| コードスキャン（Security タブの基準にするため） | GitHub Actions（`codeql.yml`）、CodeQL | — | 10-1 |
| main への直接の push を断る | GitHub ルールセット | `GH013` で断られる | 9-4 |

## ⑤ タグ付け（API は `v1.0.0`、画面は `web-v1.0.0` など）
| 処理 | ツール | 失敗したとき | 手順書 |
|---|---|---|---|
| ⑤-1 タグの確認（main の本線のコミットか） | GitHub Actions（`release.yml` の「タグの確認」）、Git | 止める。以降は動かない | 10-3 |
| ⑤-2 単体テスト・機能テスト | GitHub Actions（`release.yml` から `ci.yml` を呼ぶ）、Vitest | 止める。イメージは作らない | 10-3 |
| ⑤-2 コードスキャン（テストと同時に動く） | GitHub Actions（`release.yml` から `codeql.yml` を呼ぶ）、CodeQL | 結果を Security タブに出す（イメージを作るかどうかには使わない） | 10-3、10-4 |
| ⑤-3 イメージ作成 | GitHub Actions、Docker | 止める | 10-3 |
| ⑤-4 イメージスキャン | GitHub Actions、Trivy 0.77.0 | **止めない**。⚠ の知らせを出し、結果を Summary の表と Security タブ（SARIF）に出す。**人が必ず確認する** | 10-2、10-3 |
| ⑤-5 ECR に登録 | GitHub Actions（Environment「registry」）、AWS OIDC ・ IAM、Amazon ECR | 止める（⑥ ⑦ は動かない） | 11-2〜11-4、11-7 |
| 画面のタグ（`web-v*`）のとき | `release-web.yml`。同じ流れで、テストは画面のテストだけ、イメージは `web/Dockerfile`（nginx）、ECR は `task-api-web` | 同上 | 12-7、12-8 |

## ⑥ 承認 ・ ⑦ デプロイ
| 処理 | ツール | 失敗したとき | 手順書 |
|---|---|---|---|
| ⑥ デプロイの承認（スキャン結果を見て Approve） | GitHub の Environment「production」 | 承認するまで、デプロイのジョブは始まらない（Waiting） | 11-4、11-9 |
| ⑦ ROSA にデプロイ（マニフェストの適用 → 入れ替えの完了を待つ） | GitHub Actions、`oc` 4.22.22、OpenShift（ROSA） | ❌ になる。古い Pod は残るので、アプリは止まらない | 11-7、11-9、12-7、12-9 |
| ⑦ 画面の Route の `/api/health` を確認（DB にもつながるか。画面のリリースでは `/` も） | `curl`、nginx、Amazon RDS（別の VPC、ピアリングでつなぐ） | ❌ になる（API のリリースで画面がまだないときは、readiness の確認だけ） | 11-5、11-6、11-8、12-9 |
| （クラスターを作り直した後）接続情報がないとき | GitHub Actions | ⚠ を出して ⑦ を飛ばす | 11-8 |

## 流れの外で動いているもの
| 処理 | ツール | 手順書 |
|---|---|---|
| 部品の弱点の見張りと、直す PR の自動作成 | Dependabot | 8-2 |
| トークンなどの秘密が push されるのを防ぐ | Secret scanning、Push protection | 7-4 |
| 定期のコードスキャン（毎週月曜 3:00） | GitHub Actions（`codeql.yml`）、CodeQL | 10-1 |
