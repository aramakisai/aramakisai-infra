# Research & Design Decisions

---
**Purpose**: `gcp-cms-platform` の設計の根拠を残す。gap 分析(既存資産と要件の対応)、公式ドキュメントで確認した事実、検討した案と決定、残るリスクを記録する。

**Usage**:
- design.md の判断の出典と、却下した案の理由を確認するときに読む。
- 設計確定前の実機検証の結果が出たら、該当する Research Log と Design Decisions を更新する。
---

## Summary
- **Feature**: `gcp-cms-platform`
- **Discovery Scope**: Complex Integration(GCP は既存 Terraform に初めて入る。Cloudflare 側は既存パターンの延長。aramakisai-web の CI・CMS コードと、S-2〜S-6 の他 spec にまたがる)
- **調査対象**: aramakisai-infra(main)、aramakisai-web(origin/main)、Cloudflare API(GET のみ)、公式ドキュメント
- **Key Findings**:
  1. Cloudflare 側のキャッシュルール・ログイン rate limit・Bulk Redirect は条件がすべて `http.host` とパスで、オリジンが Tunnel から Cloud Run に変わっても書き換えは要らない。変わるのは `cloudflare_record.cms` の向き先と `tunnel.tf` の ingress。
  2. Cloud Run ドメインマッピングの公開先(Google のフロントエンド)には、Cloudflare を経由せずに `Host: cms-dev.aramakisai.com` で直接到達できる。ドメインマッピングには送信元を絞る設定が無いため、Cloudflare Access だけでは 12.12 を満たせない。ステージング CMS 自身が Access の JWT を検証する必要がある。
  3. 現在の Terraform 用 Cloudflare API トークンは、phase `http_request_dynamic_redirect` の GET にも `request is not authorized` を返す(2026-11-27 実測。同じトークンで `http_request_cache_settings`・`http_request_firewall_custom` は成功)。Single Redirect を Terraform で作るには、トークンへの権限追加が先に要る。
  4. Cloud SQL の IAM DB 認証は、CMS(Node)では言語コネクタ、psql・pg_dump では Cloud SQL Auth Proxy を使う。Cloud Run の組み込み接続(Unix ソケット)で IAM DB 認証ができるという記述は公式に無い。Auth Proxy を Cloud Run のサイドカーにする公式の手順も無い。
  5. db-f1-micro は Enterprise エディションにしか無い。PG16 以降は API の既定が Enterprise Plus のため、`edition = "ENTERPRISE"` を明示する。共有コアは SLA の対象外で、公式は本番に使わないよう書いている。通年 db-f1-micro は会話で確定済みの決定なので覆さず、リスクとして記録する。

## Research Log

### 既存資産の調査: aramakisai-infra(gap 分析)
| 領域 | 既存資産 | 備考 |
|------|----------|------|
| Terraform 構成 | `terraform/providers.tf`(hcloud・tailscale・cloudflare `~> 4.0`(ロックは 4.52.9)・null・random・uptimerobot・healthchecksio・netdata)、`cloud {}` で HCP Terraform のワークスペース `aramakisai-infra` | google provider は未導入。ファイル粒度は「リソース種別ごとに 1 ファイル」、Cloudflare の機能別ファイルは `cloudflare_<用途>.tf` |
| 実行形態 | 実行モードは `local`(会話で確定)。`main.tf` の「HCP Terraform リモート実行」コメント、steering/tech.md と steering/dr.md の同趣旨の記述は実態と食い違う | local モードではワークスペース変数を評価しないため、未使用の変数が残っている |
| R2 | `cloudflare_r2.tf` に `cloudflare_r2_bucket.aramakisai_web_cache`(`location = "APAC"`) | メディア・アーカイブ・ステージング・バックアップのバケットはこのファイルに足す |
| D1 | `cloudflare_d1.tf` が本番と dev を別リソースで定義 | ステージング資源を別リソースで並べる前例 |
| DNS | `dns.tf` の `cloudflare_record.cms`(CNAME → Tunnel、proxied)、`api`(旧 Directus の Bulk Redirect 用に残置) | Cloud Run ドメインマッピングの向き先に差し替える |
| Tunnel | `tunnel.tf` の ingress `cms.aramakisai.com → cms.prod.svc.cluster.local:80` | 切替後に削除(Tunnel 自体の撤去は S-6) |
| キャッシュ | `cloudflare_media_cache.tf` の `cloudflare_ruleset.directus_assets_cache`(`payload-token` 付き bypass、`/api/media/` 30 日、公開 JSON 60 秒)、`cloudflare_tiered_cache.smart` | 条件は host とパスのみ。6.6・6.7 は既存のまま満たせる |
| rate limit | `cloudflare_cms_login_ratelimit.tf`(Free プランの 1 ルール枠を使用済み) | 同上。`cms-dev` に rate limit を足す枠は無い |
| 旧 URL 転送 | `cloudflare_cms_media_redirects.tf`(account 単位の Bulk Redirect で `/api/media/serve/<id>/original` へ 301)。7-10 行に「zone の Redirect Rules は Free プランの API トークンでは "request is not authorized"」とある | media の ID を保つ限り影響なし(7.5)。Redirect Rules の不可は「Free プランの制約」ではなくトークン権限の不足(後述の実測) |
| Access | `access.tf`: Zitadel IdP、self_hosted アプリ群、`allow_zitadel`(`for_each = local.access_applications`)、用途別サービストークン+`non_identity` ポリシーを個別リソースで定義 | `cms-dev` のアプリとプレビュー用サービストークンは既存パターンで足せる。サービストークンの値は現状「apply 後に手動で Infisical へ登録」で、5.7 がこの手順を置き換える |
| ゾーン設定 | Always Use HTTPS・SSL モードは Terraform 管理外。`cloudflare_media_cache.tf` 6-9 行に `cloudflare_zone_settings_override` を見送った理由(read-only の設定を書き戻して失敗)がある | 6.3 の Terraform 化の方式を決める必要がある |
| CMS 実行 | `gitops/manifests/prod/cms/`: `deployment.yaml`(replicas 1、port 3000、`/api/health` の startup 5s×36・readiness 10s×6・liveness 10s×12、limits 512Mi)、`worker-deployment.yaml`、`kustomization.yaml`(runner と migrate を tag+digest で固定) | Cloud Run の probe 設定へ移す |
| DB 関連フック | `db-init-job.yaml`(PreSync、CREATE DATABASE)、`migrate-job.yaml`(PreSync、owner 接続、"Done." の出力で成否判定・3 回再試行)、`grant-job.yaml`(PreSync、`payload_app` への DML と DEFAULT PRIVILEGES)、`analyze-job.yaml`(PostSync、`ANALYZE`) | SQL と判定ロジックは流用する。認証(パスワード → IAM)と実行基盤(K8s Job → Cloud Run ジョブ)が変わる |
| DB | `db-cluster.yaml`(CNPG、PostgreSQL 16.8、payload と旧 directus が同居) | 移行元。9.1 で payload DB だけ移す |
| シークレット | `gitops/manifests/prod/cms-secrets/external-secret.yaml`(ESO → `cms-secrets`)。env 名と Infisical キー名が一致しないものがある(例: `S3_ACCESS_KEY_ID` ← `CMS_S3_ACCESS_KEY_ID`、`AUTHENTIK_CLIENT_ID` ← `CMS_PROD_OIDC_CLIENT_ID`、`CLOUDFLARE_ZONE_ID` ← `TF_VAR_cloudflare_zone_id`) | Secret Manager 移行時の対応表が要る |
| 認証の前例 | kube-access(`ansible/roles/k3s-server/templates/authentication-config.yaml.j2`)が GitHub OIDC の `job_workflow_ref` を main 上の許可ワークフローに限定 | 10.2 の Workload Identity 条件に流用する |
| 承認付きワークフローの前例 | `dr-recovery.yml` が Environment `dr-recovery`(reviewer は team `infra`)で承認を要求 | 12.6 のステージング更新の起動者制限に流用する |
| infra の CI | `.github/workflows/` の dr-*・infra-health-check・intrusion-response・k3s-* が Infisical を使う | 旧基盤用。K3s 撤去(S-6)で止まり、5.12 の終了条件に入る |

### 既存資産の調査: aramakisai-web(origin/main)
| 領域 | 既存資産 | 備考 |
|------|----------|------|
| CMS バージョン | Payload 3.88.0、Next 16.4.2、pg 8.20.0、`@payloadcms/storage-s3` 3.88.0、`@aws-sdk/client-s3` 3.1118.0 | |
| DB 設定 | `payload.config.ts` の `postgresAdapter({ pg: createPgWithPoolErrorHandler(databaseUrl), pool: { connectionString } })`、`requireEnv('DATABASE_URL')`。`read-replica.ts` は `connectionString === primaryUrl` で max 5 / 10 を振り分け | IAM 認証のコネクタは `connectionString` を使わないため改修が要る(web 側) |
| ストレージ | `s3Storage` が `media` と `parking_snapshots` を同じバケット・prefix(`payload-uploads`)配下に置く。endpoint・region・キーは env | R2 は env の差し替え。`parking_snapshots` の撤去は web 側 discontinued-features-removal |
| メディア配信 | `media.ts` の `/serve/:id/:size` が `canReadMediaFile` で絞り込み、`/api/media/file/...` へ 302。未ログインは `public, max-age=60` | CMS 経由の配信とアクセス制御は R2 でも変わらない(7.4・7.6) |
| 認証 | Zitadel OIDC(env 名は `AUTHENTIK_*`)。`users.ts` はローカル認証を「実行委員の緊急用」とし、`authentik_sub` で突合 | 11.1 で緊急用を廃止。ログインの置き換えは S-2 |
| メール | `SMTP_HOST`(クラスタ内 Service)へ 587 | クラスタ内 Service には Cloud Run から届かないため、公開ホスト名 `mail.aramakisai.com` の 587 を使う。SMTP リレーへの切替は S-3 が後から行う |
| ジョブ | `jobs.autoRun` は `CMS_JOBS_AUTORUN=false` で止め、`cms-worker` だけが実行。`judgeParkingSnapshot`(`GEMINI_API_KEY`)・`checkParkingCameras`(`PARKING_CAMERA_DISCORD_WEBHOOK_URL`)は駐車場のジョブ | min 0 の Cloud Run では autoRun が成立しない。S-4 が前提。駐車場用の env は持ち込まない |
| 持ち込まない env | `SIGNAGE_QUAKE_URL`・`SIGNAGE_QUAKE_TOKEN`(緊急地震速報)、`OPS_PARKING_HEALTH_TOKEN`・`GEMINI_API_KEY`・`PARKING_CAMERA_DISCORD_WEBHOOK_URL`(駐車場) | `SIGNAGE_NOTIFY_*` は一般のサイネージ通知(pin・snapshot)なので持ち込む |
| イメージ | `cms/Dockerfile` の `runner`(PORT 3000)と `migrator` ステージ。GHCR の両パッケージは public | |
| CI | `cms-ci.yml`: verify → GHCR へ 2 イメージ push(main・dispatch のみ)→ infra へ bump PR。`concurrency` は `cms-ci-${{ github.ref }}`・`cancel-in-progress: true` | 10.10 と衝突。PR ではイメージを push していない |
| スキーマ変更ゲート | `cms-schema-check.yml`(PR で破壊的なコンテンツモデル変更を検出、`breaking-change-acknowledged` ラベルで通す) | 10.8 のロールバックが成立する前提(追加のみの変更)を支える |
| フロント | `frontend-ci.yml` の deploy-preview は `wrangler versions upload --secrets-file`、ビルド時に `NEXT_PUBLIC_CMS_URL=https://cms.aramakisai.com`。deploy-dev も同じ | Access ヘッダの付与は無い |
| Infisical 利用 | `.github/actions/setup-infisical`、3 ワークフロー、`Makefile`、`scripts/dev.sh`、`.devcontainer`、`cms/scripts/seed-dev-*.ts`、`cms/src/env.ts` のエラーメッセージ、`docs/cms-operations.md`、ワークフローのテスト | 5.2 の棚卸しの一次資料 |
| 年度アーカイブ | `annual-archive-rollover` spec(dev ブランチ)は binding `ARCHIVE_BUCKET` をトップレベルと `[env.dev]` に置く | 同じバケット名を両方に置く設計 |

### Requirement-to-Asset Map(gap 分析時点。設計での扱いは design.md)
タグ: **Missing**(存在しない)/ **Unknown**(要調査)/ **Constraint**(既存構成・外部仕様の制約)

| 要件 | 再利用・改修する既存資産 | ギャップ |
|------|------------------------|---------|
| 1 | `providers.tf`・HCP Terraform(local 実行) | **Missing**: google provider、プロジェクト・API・グループへの IAM。**Constraint**: 組織配下のプロジェクト作成に組織レベルと課金アカウントの権限が要る(R-10)。**Constraint**: 運用者グループの作成は Workspace の管理権限が要る |
| 2 | `deployment.yaml` の probe 値・リソース値 | **Missing**: Cloud Run サービス。**Constraint**: db-f1-micro の既定 25 接続では最大インスタンス数は 5 以下 |
| 3 | `grant-job.yaml` の SQL、owner / DML のロール分離 | **Missing**: Cloud SQL、IAM DB ユーザー、コネクタ対応(web)。**Unknown**: IAM の SA で owner の DDL(R-1) |
| 4 | CNPG の ScheduledBackup(移行元) | **Missing**: 定期エクスポートの実行基盤と R2。**Constraint**: マネージドエクスポートの出力先は Cloud Storage |
| 5 | `cms-secrets` の ExternalSecret、tech.md のシークレット一覧 | **Missing**: Secret Manager、Terraform からの書き込み、手元運用の取得手段、ワークフロー改修(web)。**Unknown**: Terraform の provider 認証値の取り出し方(R-5) |
| 6 | `cloudflare_record.cms`、キャッシュ・rate limit の ruleset(無改修) | **Missing**: ドメインマッピング、ドメイン所有確認、Single Redirect。**Constraint**: ドメインマッピングは Preview |
| 7 | `s3Storage` の env、`media.ts`、Bulk Redirect | **Missing**: R2 バケット・キー、コピー手順(`parking-snapshots/` を除く)。**Unknown**: SDK の checksum と R2(R-7) |
| 8 | `cloudflare_r2.tf` のパターン | **Missing**: バケット 1 つ |
| 9 | `db-init`・`grant`・`analyze` の SQL | **Missing**: 停止・dump・restore・行数比較・切戻しの手順。**Constraint**: S-3・S-4 の完了が前提 |
| 10 | `cms-ci.yml` の verify と build、`migrate-job.yaml` の判定、kube-access の workflow 限定 | **Missing**: WIF、Cloud Run ジョブ、切替手順。**Constraint**: `cancel-in-progress: true` と 10.10 の衝突 |
| 11 | `users.ts` のローカル認証 | **Missing**: 運用者の GCP 権限だけで executive 操作をする手段(R-9) |
| 12 | `cloudflare_d1.tf` の dev 分離、`access.tf`、deploy-preview の `--secrets-file` | **Missing**: 同一インスタンス内のステージング DB、R2、Cloud Run、`cms-dev` の DNS・マッピング・Access、PR 用の WIF、マスク付き複製、frontend の Access ヘッダ(web)。**Unknown**: ブラウザが Access 保護下の画像を読めるか(R-4) |

### Research Needed(R-1〜R-10)の結論
| ID | 項目 | 結論 | 状態 |
|----|------|------|------|
| R-1 | IAM の SA で owner のマイグレーション(DDL・所有)ができるか | 公式に明示なし。IAM ユーザーは通常の DB ロールで、`google_sql_user.database_roles` で既存ロールを割り当てられる。グループユーザーがオブジェクトを所有しうる前提の記述(削除前の reassign)はある。PG16 の `ALTER DATABASE ... OWNER TO` は実行ロール自身の CREATEDB(継承されない)と新 owner への SET ROLE が要り、CREATEROLE は ADMIN OPTION の無いロールを変更できない | 設計は「owner SA を DB の owner にする」で確定。可否は実機検証 V-1 |
| R-2 | db-f1-micro の `max_connections` と予約接続 | 公式表は tiny(~0.5GB)が 25、db-f1-micro のメモリは 0.6GiB。表にマシンタイプ名は無い。`superuser_reserved_connections` と cloudsqladmin 用の予約数は未記載 | 接続予算は 25 を仮置き。実測は V-5 |
| R-3 | Always Use HTTPS をホスト単位にできるか | できない(zone 全体の設定。Configuration Rules にも無い)。Cloudflare 公式は「一部だけ HTTPS にするなら Always Use HTTPS を有効にせず Single Redirect を使う」と案内。Free は 10 ルール | 会話で決定済み(zone でオフ + Single Redirect)。トークン権限の不足を実測(V-0) |
| R-4 | Access 保護下の `cms-dev` の画像をブラウザが読めるか | 公式に画像の記述なし。アプリの cookie はホストごとに発行され、別ホストのトークンはそのホストへ到達したときに発行される。第三者 cookie はブラウザに遮断されうる | 実機検証 V-2 |
| R-5 | Terraform の provider 認証値を Secret Manager から渡す方式 | ephemeral の `google_secret_manager_secret_version`(google provider 7.6.0 以降、Terraform 1.10 以降)を provider ブロックで参照できる(公式に明記)。ephemeral 値は state に残らない。リソースの引数には ephemeral 値を渡せないため、引数に要る値は data source で読む(state に残る。現行の `TF_VAR_*` と同じ扱い) | 確定 |
| R-6 | ドメインマッピングの証明書の検証方式と proxied | 検証方式は公式に未記載。Cloudflare 利用時は Always Use HTTPS のオフが必須、サードパーティ CDN が検証要求を横取りすると失敗しうる、CAA は `pki.goog` と `letsencrypt.org` を許可 | 6.5 どおり cms-dev で実測(V-3) |
| R-7 | `@aws-sdk/client-s3` 3.1118 の checksum と R2 | SDK 3.729.0 以降は Put に追加の checksum、Get で検証を既定で行う。R2 の互換表は CRC64NVME の FULL_OBJECT、CRC32・CRC32C・SHA1・SHA256 の COMPOSITE に対応と記載。R2 の JS 例に注意書きは無い | 互換は表の記載で見込みあり。不一致時の設定(`WHEN_REQUIRED`)を web 側の分岐として design に書く。ステージングでのアップロード試験で確定 |
| R-8 | 共有コアの SLA・メンテナンス | 共有コアと単一ゾーンは SLA の対象外。「本番インスタンスに使わない」と記載。Enterprise のメンテナンスは平均 30 秒未満の切断。ウィンドウは曜日・時刻(1 時間枠)で指定 | 確定(決定は覆さずリスクとして記録) |
| R-9 | Google ログイン障害時の手段 | `gcloud beta run services ssh` は Preview(2026-10-07)、第 2 世代・IAP・OS Login が必要、min 0 では SSH 用にインスタンスを起動する、起動順を指定したマルチコンテナではコールドスタート時に失敗しうる。Cloud SQL の IAM グループ認証は PostgreSQL で GA(2024-07-26) | Cloud SQL への IAM 接続を採用 |
| R-10 | 組織配下のプロジェクト作成に要る権限 | 組織の `roles/resourcemanager.projectCreator` と課金アカウントの `roles/billing.user`。google provider は plan のたびに課金アカウントを読む。Workspace 組織は既定でドメイン全員に Project Creator と Billing Account Creator を付与し、公式は付け直しを推奨 | 確定 |

### Cloud SQL: エディション・バックアップ・接続
- **Sources**: https://docs.cloud.google.com/sql/docs/postgres/editions-intro 、 https://docs.cloud.google.com/sql/docs/postgres/instance-settings 、 https://cloud.google.com/sql/sla 、 https://docs.cloud.google.com/sql/docs/postgres/maintenance 、 https://docs.cloud.google.com/sql/docs/postgres/backup-recovery/restore 、 https://docs.cloud.google.com/sql/docs/postgres/backup-recovery/backups 、 https://docs.cloud.google.com/sql/docs/postgres/flags 、 https://docs.cloud.google.com/sql/docs/postgres/configure-ssl-instance 、 https://docs.cloud.google.com/sql/docs/postgres/connect-overview 、 https://docs.cloud.google.com/sql/docs/postgres/import-export 、 https://www.postgresql.org/docs/current/app-pgdump.html
- **Findings**:
  - 共有コアは Enterprise のみ。PG16 以降は API の既定が Enterprise Plus。Terraform は `settings.edition`。最新メジャーは PostgreSQL 18。
  - PITR のログは Cloud Storage(同リージョン)に置かれ、インスタンスあたりの追加費用なし。Enterprise の保持は 1〜7 日(既定 7)で、バックアップ保持数より小さくする。
  - `ssl_mode` は `ALLOW_UNENCRYPTED_AND_ENCRYPTED`(既定)・`ENCRYPTED_ONLY`・`TRUSTED_CLIENT_CERTIFICATE_REQUIRED`。後者で IAM 認証を使う場合は Proxy かコネクタが必須。authorized networks は空にでき、コネクタはパブリック IP でも authorized networks なしで接続できる。
  - マネージドエクスポートの出力先は Cloud Storage。実行中は自動バックアップをブロックする。
  - pg_dump は自分より新しいメジャーのサーバーからダンプできない。
  - 実測(V-5、2026-12-19): インスタンス `cms`(db-f1-micro、PG 16.16)の `max_connections` は 25、`superuser_reserved_connections` は 3、`reserved_connections` は 0。利用可能は 22 で、design の ConnectionBudget の値と一致した。
- **Implications**: PostgreSQL 16(移行元 16.8 と同じメジャー)・Enterprise を明示。`ssl_mode = TRUSTED_CLIENT_CERTIFICATE_REQUIRED` で 3.3(コネクタ経由に限る)をインスタンス側で強制する。エクスポートは pg_dump(本番サーバーと同じメジャー 16 のクライアント)を自前で取る。

### Cloud SQL: IAM DB 認証とロール
- **Sources**: https://docs.cloud.google.com/sql/docs/postgres/iam-authentication 、 https://docs.cloud.google.com/sql/docs/postgres/add-manage-iam-users 、 https://docs.cloud.google.com/sql/docs/postgres/iam-logins 、 https://docs.cloud.google.com/sql/docs/postgres/users 、 https://raw.githubusercontent.com/hashicorp/terraform-provider-google/main/website/docs/r/sql_user.html.markdown 、 https://www.postgresql.org/docs/16/release-16.html 、 https://www.postgresql.org/docs/16/sql-alterdatabase.html 、 https://www.postgresql.org/docs/16/ddl-priv.html
- **Findings**:
  - IAM グループ認証は PostgreSQL で GA。メンバーは個人のアカウントでログインし、初回に個人の DB ユーザーが作られる。権限はグループに付与し、メンバーが継承する。反映に約 15 分。
  - `google_sql_user.type` は `CLOUD_IAM_SERVICE_ACCOUNT`・`CLOUD_IAM_GROUP` 等。`database_roles` は既存のロールを割り当てる(write-only、既存の割り当てを上書き)。
  - SA の DB ユーザー名はメールから `.gserviceaccount.com` を除いたもの。ログインには `cloudsql.instances.login` 権限が要る。
  - 組み込みユーザーは `cloudsqlsuperuser`(CREATEROLE・CREATEDB・LOGIN)。真の superuser は作れない。
  - データベースの既定では PUBLIC が CONNECT と TEMPORARY を持つ。CONNECT は接続開始時に検査される。owner は既定の権限を REVOKE できる。
  - 実測(V-1、2026-12-20): 運用者グループのロールへ SET ROLE して bootstrap.sql を 3 データベースに適用でき、2 回目の適用でも owner と ACL は変わらなかった。migrator SA の migrate ジョブ(`cms-staging-migrate`)で `payload migrate` が "Done." で終わり、GRANT 後に runtime SA が `public` の表へ INSERT できた。staging の SA は `payload` の ACL に含まれない。分岐は本設計どおり。
- **Implications**: ロールの所属(membership)は SQL の GRANT ではなく `database_roles` で Terraform から付ける(PG16 の ADMIN OPTION 制約を避ける)。データベースの owner 変更と CONNECT の整理だけは、運用者が一度だけ実行する bootstrap SQL に残る(V-1 で可否を確認)。

### Cloud Run: 実行・ジョブ・イメージ・シークレット
- **Sources**: https://docs.cloud.google.com/run/docs/release-notes 、 https://docs.cloud.google.com/run/docs/deploying 、 https://docs.cloud.google.com/run/docs/create-jobs 、 https://docs.cloud.google.com/run/docs/rollouts-rollbacks-traffic-migration 、 https://docs.cloud.google.com/run/docs/configuring/services/secrets 、 https://docs.cloud.google.com/run/docs/configuring/healthchecks 、 https://docs.cloud.google.com/run/docs/execute/jobs 、 https://docs.cloud.google.com/sdk/gcloud/reference/run/jobs/execute 、 https://docs.cloud.google.com/run/docs/reference/iam/roles 、 https://docs.cloud.google.com/sql/docs/postgres/connect-run 、 https://docs.cloud.google.com/sql/docs/postgres/sql-proxy 、 https://github.com/GoogleCloudPlatform/cloud-sql-nodejs-connector
- **Findings**:
  - サービスのサイドカーは GA(2023-11)、ジョブのサイドカーも GA(2025-04)。ただし Auth Proxy をサイドカーにする Cloud Run 向けの公式手順は無く、ジョブでメインコンテナが終了したときのサイドカーの扱いは未記載。
  - 組み込みの Cloud SQL 接続(Unix ソケット)で IAM DB 認証ができる記述は無い。Node コネクタは `connector.getOptions({ instanceConnectionName, authType: 'IAM', ipType: 'PUBLIC' })` を `pg.Pool` に展開する。
  - Google は Auth Proxy を「a Cloud SQL connector」と呼ぶ(sql-proxy ページ)。
  - public の GHCR イメージはデプロイ時に取り込まれ、serving 中のリビジョンが使う間は保持される。スケールアウトで上流から再取得しない。serving していない過去リビジョンへ戻すときに再取得するかは未記載。可用性のためには Artifact Registry のリモートリポジトリを推奨。
  - `gcloud run deploy` は新リビジョンが ready になってからトラフィックを移す。`update-traffic --to-revisions REV=100` で戻せる。
  - シークレットの env は「インスタンス起動時」に解決される。公式は `latest` ではなくバージョン固定を推奨。
  - `gcloud run jobs execute --wait` は実行完了まで待つ。タスクのタイムアウトは既定 10 分・上限 168 時間。
  - `default_uri_disabled`(Preview)で run.app の URL を無効にでき、ドメインマッピングは有効なまま。
- **Implications**: CMS と migrate はコネクタ(web の改修)。psql・pg_dump を使う作業は Auth Proxy をプロセスとして同じ環境で動かす。イメージは GHCR を直接使う。シークレットは `latest` を使い、5.11 の「次のデプロイ以降」はインスタンス起動時の解決で満たす。

### Cloud Run: ドメインマッピングと所有確認
- **Sources**: https://docs.cloud.google.com/run/docs/mapping-custom-domains 、 https://github.com/hashicorp/terraform-provider-google/blob/main/website/docs/r/cloud_run_domain_mapping.html.markdown 、 https://github.com/hashicorp/terraform-provider-google/tree/main/website/docs 、 https://docs.cloud.google.com/run/docs/securing/ingress
- **Findings**:
  - Preview、本番非推奨。asia-northeast1 は対応。公式の Terraform 例は `google_cloud_run_v2_service` と `google_cloud_run_domain_mapping` の組み合わせ。
  - 所有確認は `data.google_site_verification_token`(DNS_TXT)→ TXT レコード → `google_site_verification_web_resource` で Terraform から行える。他の運用者は Search Console で確認済み所有者に追加する必要がある。
  - ドメインマッピングには送信元 IP で絞る設定が無い。
  - 実測(V-6、2026-12-19): `google_site_verification_web_resource`(`aramakisai.com`、DNS_TXT、apex の TXT)は Terraform の実行者(運用者の ADC)で確認済みになり、`cms-dev` のドメインマッピングを作れた。ユーザーの ADC から Site Verification API を呼ぶには quota project の明示が要る。所有確認の data source とリソースだけ `user_project_override` を有効にした別名の google provider を使う(既定の provider で有効にすると Cloud Billing API などもプロジェクトでの有効化が要る)。
- **Implications**: TXT レコードは `dns.tf` の Cloudflare で作る。Terraform の実行者(運用者本人の ADC)で所有確認の API を呼べるか(OAuth スコープ等)は provider docs に未記載で、通らなければ Search Console での手動確認を tech.md に記録する。Cloudflare を経由しない直接到達は防げないため、ステージングは Access の JWT をアプリで検証する。本番は Cloudflare を経由しない要求に rate limit が効かない(Payload の `maxLoginAttempts` は origin/main の CMS で未設定)。

### Cloudflare: Single Redirect と Always Use HTTPS
- **Sources**: https://developers.cloudflare.com/ssl/edge-certificates/additional-options/always-use-https/ 、 https://developers.cloudflare.com/rules/url-forwarding/#availability 、 https://developers.cloudflare.com/rules/url-forwarding/single-redirects/terraform-example/ 、 https://developers.cloudflare.com/rules/url-forwarding/single-redirects/create-api/ 、 https://developers.cloudflare.com/fundamentals/api/reference/permissions/ 、 https://github.com/cloudflare/terraform-provider-cloudflare/blob/v4.52.9/docs/resources/zone_settings_override.md
- **Findings**:
  - 公式文言: 「If only some parts of your application can support HTTPS traffic, do not enable Always Use HTTPS and use a single redirect to selectively perform the redirect to HTTPS.」
  - Single Redirect は Free で 10 ルール、正規表現は使えない。API には Zone > Single Redirect > Edit(API 名 Dynamic URL Redirects)が要る。
  - 実測(2026-11-27、GET のみ): 現行の Terraform 用トークンは `http_request_dynamic_redirect` の entrypoint に `request is not authorized`、`http_request_cache_settings` と `http_request_firewall_custom` は成功。`always_use_https` は `on`・editable。
  - provider 4.52.9 には `cloudflare_zone_setting`(単一設定)が無い。`cloudflare_zone_settings_override` のソースは「設定したキーだけを送る」と読めるが、リポジトリのコメントは「全設定を書き戻して失敗した」としており、どちらが正しいかは未検証。
  - 実測(V-0、2026-12-19): `http_request_dynamic_redirect` の entrypoint の GET は 404(ルールセット未作成)で、認証・権限は通った。Single Redirect を作成し、`cloudflare_zone_settings_override` の plan は `always_use_https` の 1 キーだけで、apply も成功した(provider の書き戻し問題は起きなかった)。apply 後、`cms-dev` 以外のホスト(apex・www・dev・cms)の HTTP がクエリを保って 301 で HTTPS へ転送される。cms は本番切替まで旧 CMS を指すため転送対象に含め、本番切替の apply で除外に加える(design の HttpsRedirect)。
  - 観測: `cms-dev` の HTTP は、転送ルールの対象外かつ Always Use HTTPS オフでも Cloudflare が 301 で HTTPS へ転送する(Access アプリが保護するホストのため)。証明書の HTTP 検証への影響は V-3 で確かめる。
  - 実測(V-3、2026-12-19〜20): ドメインマッピングの作成(2026-12-19 12:14Z)から約 18 時間、`CertificatePending`(challenge data was not visible)のままだった。acme-challenge パスの Access bypass を適用した約 1 時間後(2026-12-20 07:41Z)に `CertificateProvisioned` になった。作成から発行まで約 19.5 時間。発行時点では同じパスの Configuration Rule(ssl flexible)はトークン権限の不足で未作成で、その後に作成した。Cloud Run は存在しない challenge トークンのパスに HTTP で要求すると 302 で HTTPS へ転送する。発行後、サービストークン付きの `https://cms-dev.aramakisai.com/api/health`・`/api/globals/site_settings`・`/admin/login` は 200、サービストークン無しの `/` と `/api/health` は Access のログインへ 302、run.app の URL は 404。
- **Implications**: Single Redirect の前にトークンへ Single Redirect の Edit を足す(V-0)。Always Use HTTPS は `cloudflare_zone_settings_override` に `always_use_https` だけを書き、plan がその 1 キーだけを変えることを確認する(V-0)。

### Cloudflare: R2・Access
- **Sources**: https://developers.cloudflare.com/r2/api/tokens/ 、 https://developers.cloudflare.com/r2/api/s3/api/ 、 https://developers.cloudflare.com/r2/buckets/object-lifecycles/ 、 https://developers.cloudflare.com/fundamentals/api/how-to/create-via-api/ 、 https://developers.cloudflare.com/cloudflare-one/access-controls/service-credentials/service-tokens/ 、 https://developers.cloudflare.com/cloudflare-one/access-controls/applications/http-apps/authorization-cookie/ 、 https://github.com/aws/aws-sdk-js-v3/issues/6810
- **Findings**:
  - R2 の S3 キーは API トークンの id と値の SHA-256。トークンを Terraform で作るには、Terraform のトークンに User > API Tokens > Edit(「Create additional tokens」テンプレートでのみ付与可)が要る。
  - provider 4.52.9 の `cloudflare_r2_bucket` は `account_id`・`name`・`location` だけ。ライフサイクルは 5.x の `cloudflare_r2_bucket_lifecycle` にしかない。R2 自体は経過日数での削除に対応。
  - `cloudflare_zero_trust_access_service_token` の出力は `client_id`・`client_secret`(作成時のみ)・`expires_at`。`min_days_for_renewal` と `create_before_destroy` で更新する。
  - Access の cookie: アプリドメインの `CF_Authorization` はホストごと、SameSite の既定は None。第三者 cookie はブラウザに遮断されうる。`<img>` の記述は無い。
- **Implications**: tech.md「CMS の purge 用 Cloudflare API トークン」は、Terraform のトークンにトークン発行権限を持たせない方針を明記している。R2 のキーを Terraform で発行するとこの方針と衝突するため、R2 キーは手動発行を推奨し、ユーザー判断点にする。バックアップの保持期間はダッシュボードのライフサイクルで設定し、tech.md に記録する(Terraform 外の設定の明記ルール)。

### Workload Identity 連携・Secret Manager・Terraform
- **Sources**: https://docs.cloud.google.com/iam/docs/workload-identity-federation-with-deployment-pipelines 、 https://docs.cloud.google.com/iam/docs/federated-identity-supported-services 、 https://docs.github.com/en/actions/reference/security/oidc 、 https://github.com/google-github-actions/auth 、 https://github.com/google-github-actions/get-secretmanager-secrets 、 https://github.com/google-github-actions/deploy-cloudrun 、 https://cloud.google.com/secret-manager/pricing 、 https://developer.hashicorp.com/terraform/language/block/ephemeral 、 https://developer.hashicorp.com/terraform/language/manage-sensitive-data 、 https://developer.hashicorp.com/terraform/cloud-docs/workspaces/settings#execution-mode 、 https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/google_project 、 https://docs.cloud.google.com/billing/docs/how-to/billing-access 、 https://docs.cloud.google.com/resource-manager/docs/default-access-control
- **Findings**:
  - GitHub 用の WIF は組織で絞る attribute condition が必須。名前でなく数値の `*_id` claim を推奨(名前は再取得されうる)。
  - Cloud Run は WIF の direct resource access に非対応で、SA の impersonation が要る。Secret Manager は direct に対応。デプロイ側は runtime SA に対する `roles/iam.serviceAccountUser` が要る。
  - fork からの PR は `GITHUB_TOKEN` が read 権限に落ち、`id-token: write` が無いと OIDC トークンを取れない(組み合わせからの推論)。
  - `get-secretmanager-secrets@v3` は値をマスクに登録するが、複数行の秘密は行ごとにマスクされ短い行は漏れうる。
  - `google_secret_manager_secret_version.secret_data_wo`(6.23.0 以降、Terraform 1.11 以降)は state に残らない。v8 では `secret_data_wo_version` が必須。`secret_data` は state に平文で残る。
  - Secret Manager はアクティブなバージョン $0.06/月、アクセス $0.03/1 万回、無料枠はバージョン 6 個・アクセス 1 万回。
  - google provider の最新は v8.12.0(2026-11-17)。手元の Terraform は 1.15.9。
  - local 実行モードはワークスペース変数を評価しない。state は HCP Terraform に残る。
- **Implications**: プール(信頼の境界)を用途ごとに分け、各プールの attribute condition で workflow・ref・event まで絞る。Terraform の `required_version` を `>= 1.11` に上げる。

### Cloud Scheduler と定期実行
- **Sources**: https://docs.cloud.google.com/run/docs/execute/jobs-on-schedule 、 https://cloud.google.com/scheduler/pricing
- **Findings**: Scheduler から `run.googleapis.com/v2/.../jobs/JOB:run` を OAuth で呼ぶ。$0.10/ジョブ/31 日、課金アカウントあたり 3 ジョブ無料。
- **Implications**: 定期エクスポートの起動を Scheduler + Cloud Run ジョブにすると、psql・pg_dump・R2 クライアントを含む専用イメージの保守が要る。GitHub Actions の cron で runner 上の pg_dump と Auth Proxy を使えば、追加のイメージも Scheduler も要らない(Design Decisions 参照)。

## Architecture Pattern Evaluation

| Option | Description | Strengths | Risks / Limitations | Notes |
|--------|-------------|-----------|---------------------|-------|
| A: 既存構成へ追加(extend) | google provider を `providers.tf` に足し、GCP リソースを `gcp_*.tf` に置く。Cloudflare 側は既存ファイルに追記 | 既存の state・ワークスペース・命名に乗る。Cloudflare と GCP の相互参照(ドメインマッピング ↔ DNS、Access トークン → Secret Manager)を 1 回の apply で解決 | 撤去予定の Hetzner/K3s と同居し plan が大きい。`tailscale_tailnet_key` の既知差分が混ざる | 要件 1.5 と整合 |
| B: 新しいワークスペース(new) | GCP 用に別ワークスペースを作り、Cloudflare の CMS 関連を移す | 撤去対象と分離できる | R2・DNS・Access の state 移動が要る。provider 認証が 2 系統 | 1.5 の「既存 aramakisai-infra の Terraform」と食い違う |
| C: hybrid(採用) | Terraform は A。CMS のコード改修(コネクタ・R2 の env・Access JWT 検証・ワークフロー)は aramakisai-web で別 PR。移行は「基盤作成 → ステージングで通し検証 → 本番 DB で移行のリハーサル → 停止を伴う本番移行 → DNS 切替 → Tunnel ingress 削除」 | ステージングで手順を先に検証できる。切替単位が DNS 1 レコードで戻しやすい | infra と web の 2 リポジトリ、S-2・S-3・S-4 との順序調整 | 採用 |

## Design Decisions

### Decision: DB 接続の方式
- **Context**: 3.3(コネクタ経由・IAM 認証)、3.4・3.5(owner と DML の分離)。CMS は `connectionString` 前提。
- **Alternatives Considered**:
  1. CMS と migrate を Node コネクタに改修する(web)
  2. Auth Proxy を Cloud Run のサイドカーにして `connectionString` を残す
  3. Cloud Run の組み込み接続(Unix ソケット)
- **Selected Approach**: 1。psql・pg_dump を使う作業(エクスポート・ステージング更新・手元の運用・bootstrap SQL)は Auth Proxy をプロセスとして起動して使う。インスタンスは `ssl_mode = TRUSTED_CLIENT_CERTIFICATE_REQUIRED`。
- **Rationale**: 2 は Cloud Run 向けの公式手順が無く、ジョブではメイン終了時のサイドカーの扱いが未記載。3 は IAM DB 認証の記述が無い。1 は公式の README と connect-run に例がある。
- **Trade-offs**: web 側の改修が要る。Payload の pool 設定(`read-replica.ts` の判定)の改修も同時に要る。
- **Follow-up**: web の改修はステージングで接続数とコールドスタートを確認する。

### Decision: DB ロールと所有
- **Context**: 3.4・3.5・12.10。IAM の SA でのオブジェクト所有は公式に明示なし(R-1)。
- **Alternatives Considered**:
  1. owner SA を DB の owner にし、ロール所属は `database_roles` で付ける
  2. 現行どおり NOLOGIN の `payload` ロールを作って owner にし、owner SA を所属させて `SET ROLE` する
  3. 組み込みユーザー(パスワード)を owner にする
- **Selected Approach**: 1。DB の owner 変更・`REVOKE CONNECT ... FROM PUBLIC`・`GRANT CONNECT` は運用者(`cloudsqlsuperuser` を割り当てた運用者グループ)が一度だけ実行する冪等な bootstrap SQL で行う。
- **Rationale**: 2 は Payload の migrate が `SET ROLE` しないため、オブジェクトが SA の所有になり意味を持たない。3 はパスワードの保管が生じ 3.3 の IAM 認証から外れる。
- **Trade-offs**: bootstrap SQL が Terraform 外に残る。DB を作り直したときは再実行が要る。
- **Follow-up**: V-1 で可否を確認。owner 変更の拒否は運用者グループのロールへの SET ROLE で解消する。

### Decision: デプロイの順序とトラフィック切替
- **Context**: 10.4・10.5・10.7・10.10。
- **Alternatives Considered**:
  1. migrate・GRANT・ANALYZE を 1 つの Cloud Run ジョブの 1 実行で順に行い、成功後に `gcloud run deploy` で切り替える
  2. 新リビジョンを `--no-traffic` で先に作り、ジョブ成功後に `update-traffic`
  3. GRANT・ANALYZE を GitHub runner から psql で実行する
- **Selected Approach**: 1。GRANT・ANALYZE の SQL は migrate イメージ(web)に移す。
- **Rationale**: 順序が 1 実行の中で保証され、デプロイ用 SA に DB 権限が要らない。`gcloud run deploy` は新リビジョンが ready になるまでトラフィックを移さないため、2 の手順は要らない。3 はデプロイ用 SA を DB owner にすることになる。
- **Trade-offs**: GRANT の SQL の所有が infra から web に移る。
- **Follow-up**: 完了判定("Done." の出力)は現行の判定を引き継ぐ。

### Decision: イメージの置き場所と所有
- **Context**: 10.3・10.6。
- **Alternatives Considered**: 1. public の GHCR を直接デプロイ 2. Artifact Registry のリモートリポジトリ(上流 GHCR) 3. Artifact Registry へ直接 push
- **Selected Approach**: 1。Cloud Run のイメージ(サービスと migrate ジョブ)は CI が持ち、Terraform は `ignore_changes` で関与しない。
- **Rationale**: Cloud Run は public の GHCR を直接使え、デプロイ時に取り込んだイメージをスケールアウトで再取得しない。リポジトリと認証の追加が要らない。
- **Trade-offs**: GHCR の障害中はデプロイできない。serving していない過去リビジョンへ戻すときの再取得の有無は未記載で、GHCR 障害と重なると戻せない可能性がある。
- **Follow-up**: GHCR 障害でロールバックが失敗した実績が出たら 2 へ移す(Terraform で 1 リソース追加と image の参照先の変更)。

### Decision: Terraform のシークレット取得
- **Context**: 5.6・5.7・5.9。
- **Alternatives Considered**: 1. ephemeral resource と data source 2. `gcloud secrets versions access` で環境変数に展開するラッパー
- **Selected Approach**: 1。provider の認証値は ephemeral、リソース引数に要る値は data source、Terraform が生成した値は `secret_data_wo` で書く。
- **Rationale**: 運用者は `gcloud auth application-default login` のあと `terraform plan` を実行するだけでよい。ephemeral 値は state に残らない。
- **Trade-offs**: Terraform 1.11 以上と google provider 7.6 以上が必須。初回(プロジェクトとシークレットが未作成の間)は旧来の `infisical run` で apply する段階が要る。

### Decision: Workload Identity 連携の分け方
- **Context**: 5.5・10.1・10.2・12.9。
- **Alternatives Considered**: 1. 用途ごとにプールを分け、attribute condition で絞り、`principalSet://.../pools/POOL/*` に付与 2. 1 つのプールで属性(`attribute.*`)を組み合わせて分ける
- **Selected Approach**: 1。
- **Rationale**: principalSet は 1 属性の一致しか表せず、PR の `job_workflow_ref` は `@refs/pull/N/merge` で値が変わる。プールの condition は CEL で workflow・ref・event・environment を組み合わせられる。プールは無料。

### Decision: 定期エクスポートとステージング更新の実行基盤
- **Context**: 4.3・4.4・4.5・12.6・12.7・12.8。Scheduler は S-4 が CMS のジョブ用に持つ(会話)。
- **Alternatives Considered**:
  1. aramakisai-infra の GitHub Actions(エクスポートは cron、更新は Environment 承認付きの dispatch)で、runner 上の Auth Proxy と pg_dump・aws CLI を使う
  2. Cloud Scheduler + Cloud Run ジョブ + 専用イメージ(psql・pg_dump・Auth Proxy・R2 クライアント)
- **Selected Approach**: 1。
- **Rationale**: 専用イメージのビルド・保守と Scheduler が要らない。承認付き起動の前例(`dr-recovery`)がある。失敗は Actions の実行ログに残る(4.4)。
- **Trade-offs**: GitHub の障害中はエクスポートが止まる(Cloud SQL の自動バックアップと PITR は止まらない)。データは一時的に GitHub の runner を通る。公開リポジトリの実行ログは誰でも読めるため、データや値を出力しない。

### Decision: マスク付きの複製の順序
- **Context**: 12.7・12.8。
- **Alternatives Considered**: 1. 作業用の別データベースに復元してマスクし、マスク後をステージング DB へ流す 2. ステージング DB に直接復元し、その間ステージングの CONNECT を外す 3. `users` を除外してダンプし、`users` はマスクした SELECT で別に流す
- **Selected Approach**: 1。マスク前に `users` の列一覧が期待どおりかを検査し、未知の列があれば中止する。
- **Rationale**: 2 は失敗時にマスク前のデータがステージング DB に残る。3 は列一覧をすべて書き直す必要があり、新しい列の追加で壊れる。
- **Trade-offs**: 作業用データベースが 1 つ増える(同一インスタンス内、費用はストレージのみ)。

### Decision: Google ログイン障害時の手段
- **Context**: 11.2・11.3。会話で SSH か Cloud SQL への IAM 接続と決定済み。
- **Selected Approach**: Cloud SQL への IAM グループ接続(手元の Auth Proxy + psql)。運用ドキュメントに SQL の手順を置く。
- **Rationale**: SSH は Preview・第 2 世代必須で、min 0 のコールドスタートで失敗しうる。IAM グループ認証は GA で、5.8 の手元接続と同じ経路で済む。
- **Trade-offs**: Payload の hook・検証を通らない。アカウント作成は `users` へ必要な列を直接入れる手順になる。

### Decision: ステージングの Access 保護
- **Context**: 12.12。ドメインマッピングには Cloudflare を経由しない直接到達がある。
- **Selected Approach**: Access(人の Zitadel ログインとプレビュー用サービストークン)に加え、ステージング CMS が `Cf-Access-Jwt-Assertion` を検証し、無効な要求を拒否する(web)。run.app の URL は `default_uri_disabled` で無効にする。
- **Rationale**: Access だけでは Cloudflare を経由しない要求を止められない。Cloudflare 公式は「You should validate the token with your public key to ensure that the request came from Access and not a malicious third party.」と書いている(https://developers.cloudflare.com/cloudflare-one/access-controls/applications/http-apps/authorization-cookie/validating-json/)。
- **Follow-up**: サービストークンでの要求にも `Cf-Access-Jwt-Assertion` が付くかは公式に未記載。V-2 で確認する。

## Risks & Mitigations
- db-f1-micro は SLA 対象外・本番非推奨(公式)— 決定は覆さない。自動バックアップ・PITR・R2 への定期エクスポートで復旧手段を持つ。メンテナンスウィンドウを開催日から外す運用を S-5 の監視とあわせて運用ドキュメントに書く。
- ドメインマッピングは Preview・asia-northeast1 で高遅延の既知問題 — 6.8 の実測と、6.9 のロードバランサ構成を design に用意する。
- 接続数の上限(既定 25)— 接続予算表で各利用者の上限を固定し、最大インスタンス数は実測後に確定する。
- Cloudflare を経由しない直接到達 — ステージングは JWT 検証で止める。本番はログイン rate limit(G-6)を迂回されうる。ロードバランサ + Cloud Armor で Cloudflare の IP に絞る案は常時費用が掛かるため、ユーザー判断点にする。
- Infisical の終了は旧基盤の停止に依存するため S-6 legacy-infra-decommission が担い、CMS の切替(9.6)はそれを待たない。
- S-4(ジョブ)が入るまで、招待メールの送信と purge は実行されずキューに残る — 他 spec の完了は待たずに切り替える。切替時点の SMTP は既存の docker-mailserver の値を引き継ぐため、S-3 も待たない。
- 公開リポジトリの Actions ログへの漏えい — エクスポート・更新のワークフローはデータ・値を出力しない。値は Secret Manager からマスク付きで取得する。
- 工数・リスクの目安(gap 分析時点): 全体 XL / High。要件 3・5・6・12 が High。

## References
- [Cloud Run ドメインマッピング](https://docs.cloud.google.com/run/docs/mapping-custom-domains) — Preview、Cloudflare 利用時の Always Use HTTPS
- [Cloudflare Always Use HTTPS](https://developers.cloudflare.com/ssl/edge-certificates/additional-options/always-use-https/) — 部分的な HTTPS 化は Single Redirect
- [Single Redirects の提供範囲](https://developers.cloudflare.com/rules/url-forwarding/#availability) — Free 10 ルール
- [Cloud SQL の料金](https://cloud.google.com/sql/pricing) / [Cloud Run の料金](https://cloud.google.com/run/pricing) — 費用試算の出典
- [Cloud SQL の IAM 認証](https://docs.cloud.google.com/sql/docs/postgres/iam-authentication)
- [Cloud SQL Node.js コネクタ](https://github.com/GoogleCloudPlatform/cloud-sql-nodejs-connector)
- [Workload Identity 連携(デプロイパイプライン)](https://docs.cloud.google.com/iam/docs/workload-identity-federation-with-deployment-pipelines)
- [WIF の direct resource access 対応表](https://docs.cloud.google.com/iam/docs/federated-identity-supported-services)
- [Terraform ephemeral](https://developer.hashicorp.com/terraform/language/block/ephemeral) / [機密データの扱い](https://developer.hashicorp.com/terraform/language/manage-sensitive-data)
- [R2 の API トークン](https://developers.cloudflare.com/r2/api/tokens/) / [R2 の S3 互換表](https://developers.cloudflare.com/r2/api/s3/api/)
- [Access の authorization cookie](https://developers.cloudflare.com/cloudflare-one/access-controls/applications/http-apps/authorization-cookie/)
- [Cloud Run の Secret](https://docs.cloud.google.com/run/docs/configuring/services/secrets)
- [Cloud Run SSH(Preview)](https://docs.cloud.google.com/run/docs/troubleshooting/ssh)
