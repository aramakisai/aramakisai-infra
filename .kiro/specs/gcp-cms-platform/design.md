# Design Document: gcp-cms-platform

## Overview
**Purpose**: 荒牧祭 CMS(Payload 3.x)の稼働基盤を、Hetzner 上の K3s(Deployment・CloudNativePG・Hetzner Object Storage・ArgoCD フック・Infisical + ESO)から、GCP(Cloud Run・Cloud SQL・Secret Manager、asia-northeast1)と Cloudflare R2 へ移す。公開 URL `cms.aramakisai.com` と既存の Cloudflare 設定(メディアキャッシュ・公開 JSON キャッシュ・ログイン rate limit・旧 URL の Bulk Redirect)は維持する。

**Users**: インフラ運用者は Terraform・GCP の権限・GitHub Actions で基盤とデータを運用する。Web サイト担当者は aramakisai-web の main へのマージで本番 CMS を、PR でステージング CMS(`cms-dev.aramakisai.com`)を更新する。CMS 利用者(実行委員・学生団体)は移行前と同じ URL で CMS を使う。

**Impact**: CMS の実行・DB・メディア・シークレット・デプロイの経路がすべて置き換わる。Infisical の利用は CMS 以外も含めて終了し、シークレットの正本は Secret Manager になる。infra への bump PR と ArgoCD フックは廃止する。Cloudflare の zone 設定 Always Use HTTPS はオフになり、HTTP→HTTPS の転送は Single Redirect 1 ルールに移る。

### Goals
- `cms.aramakisai.com` を Cloud Run ドメインマッピング + Cloudflare proxied で提供し、既存の Cloudflare 設定をそのまま効かせる
- DB を Cloud SQL(db-f1-micro・IAM 認証・コネクタ経由)へ移し、自動バックアップ・PITR・R2 への定期エクスポートで保全する
- aramakisai-web の main へのマージだけで、migrate → GRANT → ANALYZE → トラフィック切替の順に本番へデプロイする
- 本番と同じインスタンス内に、権限で分離しマスクしたデータを持つステージング CMS を置く
- Infisical の全キー・全利用箇所を Secret Manager へ移し、終了条件を満たした時点で Infisical をやめる
- 2027 年度の年度切替より前、かつ 2027-03-31 までに CMS の切替を終える

### Non-Goals
- Google ログインと権限判定(S-2)、SMTP リレーへの切替(S-3)、cms-worker のジョブ移行と Cloud Scheduler(S-4)、監視・アラート(S-5)、Hetzner・K3s・ArgoCD・Tunnel の撤去(S-6)
- `parking_snapshots` とその保存データ、旧 `directus` DB、駐車場と緊急地震速報の env・シークレット
- Cloud SQL のマシンタイプの見直し(通年 db-f1-micro で確定)
- 公開経路のロードバランサ化(6.9 の切替先として構成を定義するが、6.8 の実測で問題が出るまで作らない)

## Boundary Commitments

### This Spec Owns
- GCP プロジェクト・API・IAM(運用者グループ・サービスアカウント・Workload Identity 連携)の Terraform 定義
- Cloud SQL インスタンス、データベース `payload`・`payload_staging`・`payload_refresh`、IAM DB ユーザーとロールの割り当て、bootstrap SQL
- Cloud Run サービス `cms-prod`・`cms-staging` とジョブ `cms-prod-migrate`・`cms-staging-migrate` の実行設定(イメージ以外)、ドメインマッピングとドメイン所有確認
- Secret Manager のシークレット(器・IAM・Terraform が生成する値の書き込み)、Infisical の棚卸し記録と移行手順、終了手順
- Cloudflare: `cms`・`cms-dev` の DNS、Always Use HTTPS のオフ、HTTP→HTTPS の Single Redirect、`cms-dev` の Access アプリとプレビュー用サービストークン、R2 バケット 4 つ(本番メディア・ステージングメディア・DB エクスポート・年度アーカイブ)
- 定期エクスポートとステージング更新のワークフロー(aramakisai-infra)とマスク定義
- payload DB とメディアの本番移行の手順と実施、切替後の応答時間の実測と記録
- 運用ドキュメント(移行手順、手元の DB 接続、Google ログイン障害時の手順、シークレットの保管先)
- aramakisai-web のコード改修(契約は CmsRuntimeEnv・CmsDeployPipeline・StagingAccessGuard・FrontendStagingAccess): CMS の DB 接続の Cloud SQL コネクタ化(プール上限の `DB_POOL_MAX` 化を含む)、migrate ジョブでの GRANT・ANALYZE、`cms-ci.yml` のデプロイジョブ、ステージング CMS の Access JWT 検証、frontend のプレビュー・dev の参照先とサービストークンの付与、web のワークフロー・手元スクリプトの Secret Manager 化、web の `docs/cms-operations.md` のシークレット記載の更新(5.13)

### Out of Boundary
- `parking_snapshots` と緊急地震速報の撤去(aramakisai-web の discontinued-features-removal)
- Google ログイン(S-2)。本 spec は S-2 が使う env とシークレットの器を Secret Manager に用意するだけ
- SMTP の接続先(S-3)。切替時点で S-3 の SMTP 設定が使えることを前提にする
- cms-worker のジョブの実行と Cloud Scheduler(S-4)。本 spec の CMS は `CMS_JOBS_AUTORUN=false` で動く
- 監視・アラート・uptime check(S-5)
- Tunnel 自体・K3s 上の ESO・Ansible・旧基盤の CI の撤去と、`api.aramakisai.com` の付け替え(S-6)
- terraform 定義外のホスト(旧 WP、portal、docs 等)

### Allowed Dependencies
- Cloudflare(既存 zone・アカウント、provider `~> 4.0`)、HCP Terraform のワークスペース `aramakisai-infra`(execution mode local、state の保存のみ)
- GHCR の public パッケージ `aramakisai-cms`・`aramakisai-cms-migrate`
- GitHub Actions の OIDC、GitHub Environment(承認の前例は `dr-recovery`)
- Google Workspace(aramakisai.com)の組織・課金アカウント・運用者グループ
- 移行期間中に限り、移行元(K3s 上の CNPG・Hetzner Object Storage)と Infisical の読み取り
- 依存の向き: aramakisai-web の改修は本 spec が定める契約(env・ジョブ名・サービス名・シークレット ID)に従って実装する。Terraform の定義は web のコードを参照しない

### Revalidation Triggers
- CMS の env 名・DB 接続の契約(後述の CmsRuntimeEnv)の変更
- `users` コレクションの列の追加・削除(マスク定義と列の検査に影響)
- Cloud Run のサービス名・ジョブ名・リージョン、Secret Manager のシークレット ID の変更
- `cms-ci.yml` のファイル名・トリガー・ジョブ構成の変更(Workload Identity の condition に影響)
- 接続予算に関わる変更(primary プール本数、S-4 のジョブの同時接続、最大インスタンス数)
- `cms-dev` の Access ポリシー・サービストークンの変更(frontend のプレビュー・dev が影響を受ける)
- 年度アーカイブのバケット名の変更(web の binding `ARCHIVE_BUCKET`)

## Architecture

### Existing Architecture Analysis
- 現行: Cloudflare(proxied)→ Tunnel → K3s の `cms` Service。DB は CNPG `directus-db` の `payload` DB(owner `payload`・実行時 `payload_app`)。シークレットは Infisical → ESO → `cms-secrets`。デプロイは `cms-ci.yml` が GHCR へ push して infra に bump PR を出し、ArgoCD の PreSync(db-init → migrate → grant)と PostSync(analyze)が動く。
- 維持する統合点: `cms.aramakisai.com` のホスト名と proxied、`cloudflare_media_cache.tf` のキャッシュルール、`cloudflare_cms_login_ratelimit.tf`、`cloudflare_cms_media_redirects.tf` の転送先 `/api/media/serve/<id>/original`、`/api/health`、media の ID とオブジェクトキー(prefix `payload-uploads`)。
- 解消する負債: steering と `main.tf` の「HCP Terraform リモート実行」の記載(実態は local)は、5.13 のドキュメント更新で直す。

### Architecture Pattern & Boundary Map
採用: research.md の Option C(同一ワークスペースに GCP を追加、web の改修は別 PR、ステージングで通し検証してから本番切替)。

```mermaid
graph TB
    subgraph Cloudflare
        Edge[Proxied edge cms and cms-dev]
        Access[Access app cms-dev]
        Redirect[Single Redirect http to https]
        R2Media[R2 media prod]
        R2Stg[R2 media staging]
        R2Backup[R2 db exports]
        R2Archive[R2 annual archive]
    end
    subgraph GCP
        Mapping[Domain mappings]
        RunProd[Cloud Run cms-prod]
        RunStg[Cloud Run cms-staging]
        JobProd[Job cms-prod-migrate]
        JobStg[Job cms-staging-migrate]
        SQL[Cloud SQL db-f1-micro]
        SM[Secret Manager]
        WIF[Workload Identity pools]
    end
    subgraph GitHub
        WebCI[web cms-ci]
        InfraOps[infra export and refresh workflows]
    end
    Users[Browsers and frontend Workers] --> Edge
    Edge --> Access
    Edge --> Mapping
    Mapping --> RunProd
    Mapping --> RunStg
    RunProd --> SQL
    RunStg --> SQL
    JobProd --> SQL
    JobStg --> SQL
    RunProd --> R2Media
    RunStg --> R2Stg
    RunProd --> SM
    RunStg --> SM
    WebCI --> WIF
    InfraOps --> WIF
    WIF --> JobProd
    WIF --> RunProd
    WIF --> JobStg
    WIF --> RunStg
    InfraOps --> SQL
    InfraOps --> R2Backup
    InfraOps --> R2Stg
```

**Architecture Integration**:
- 境界: 本番とステージングは「同一インスタンス・同一プロジェクト」を共有し、分離は (1) PostgreSQL の CONNECT、(2) サービスアカウントごとの IAM(Cloud Run・ジョブ・シークレット単位)、(3) バケット単位の R2 キー、(4) Workload Identity のプール、の 4 層で行う。
- 既存パターンの維持: Terraform のファイル粒度(種別ごとに 1 ファイル)、Cloudflare の `cloudflare_<用途>.tf`、`access.tf` のアプリ + `allow_zitadel` + サービストークン個別ポリシー、承認付きワークフロー(`dr-recovery` の Environment)、`job_workflow_ref` による workflow 限定(kube-access)。
- 新規要素の理由: Workload Identity プールは長期鍵を置かないため(10.1)、`payload_refresh` DB はマスク前データをステージングに置かないため(12.8)、Single Redirect は Always Use HTTPS をオフにした後の HTTPS 転送を残すため(6.4)。
- 依存の向き(違反はレビューで差し戻す): Cloudflare の基盤リソース → GCP の基盤(プロジェクト・SQL・シークレット・SA)→ Cloud Run の実行設定 → CI のデプロイ操作。CI は Terraform が作った名前だけを参照し、Terraform は CI が決めるイメージを参照しない。

### Technology Stack

| Layer | Choice / Version | Role in Feature | Notes |
|-------|------------------|-----------------|-------|
| IaC | Terraform `>= 1.11`(手元 1.15.9)、google provider `~> 8.0`(最新 8.12.0)、cloudflare provider `~> 4.0`(ロック 4.52.9) | GCP と Cloudflare の定義 | `required_version` を `>= 1.9` から上げる(write-only 引数のため)。cloudflare は 4.x のまま |
| 実行 | Cloud Run サービス(request-based 課金、min 0)とジョブ | CMS と migrate | 第 1 世代実行環境(既定)。SSH は使わない |
| DB | Cloud SQL for PostgreSQL 16、Enterprise エディション、db-f1-micro | payload・ステージング・作業用 DB | 移行元 16.8 と同じメジャー。`edition = "ENTERPRISE"` を明示 |
| DB 接続 | Cloud SQL Node.js Connector(CMS・migrate)、Cloud SQL Auth Proxy v2(runner・手元) | IAM DB 認証 | `ssl_mode = TRUSTED_CLIENT_CERTIFICATE_REQUIRED` |
| ストレージ | Cloudflare R2(location APAC) | メディア・エクスポート・アーカイブ | S3 互換。CMS は `@aws-sdk/client-s3` 3.1118 |
| シークレット | Secret Manager(user-managed replication asia-northeast1) | 全シークレットの正本 | Infisical の後継 |
| CI/CD | GitHub Actions、`google-github-actions/auth@v3`・`get-secretmanager-secrets@v3`、gcloud CLI | デプロイ・定期作業 | アクションは commit SHA で固定(既存方針) |
| イメージ | GHCR public(`ghcr.io/aramakisai/aramakisai-cms`・`aramakisai-cms-migrate`) | Cloud Run のデプロイ元 | Artifact Registry は使わない(research.md) |

## File Structure Plan

### Directory Structure
```
terraform/
├── gcp_project.tf          # プロジェクト(org・課金は data source で名前から引く)、API、運用者グループへの IAM
├── gcp_iam.tf              # サービスアカウントと、SA 間・リソース単位の IAM
├── gcp_wif.tf              # Workload Identity プール・プロバイダ(用途ごと)と SA への付与
├── gcp_sql.tf              # Cloud SQL インスタンス、データベース、IAM DB ユーザーと database_roles
├── gcp_run.tf              # Cloud Run サービス・ジョブ、ドメインマッピング、ドメイン所有確認
├── gcp_secrets.tf          # シークレットの器(for_each の一覧が棚卸し記録の正本)、シークレット単位の IAM、Terraform 生成値の書き込み
├── gcp_secret_inputs.tf    # Terraform 自身が読むシークレット(provider 用は ephemeral、リソース引数用は data source)
├── cloudflare_https_redirect.tf  # Always Use HTTPS のオフと Single Redirect 1 ルール
scripts/cms-db/
├── bootstrap.sql           # DB ごとに 1 回: owner 変更、PUBLIC の CONNECT 剥奪、CONNECT 付与(冪等)
├── mask.sql                # users のマスクと列一覧の検査(未知の列で失敗)
└── connect.sh              # 運用者が手元で Auth Proxy を起動して psql に入る(5.8・11.2)
.github/workflows/
├── cms-db-export.yml       # 定期エクスポート(cron + dispatch、main のみ)
└── cms-staging-refresh.yml # ステージング更新(dispatch、Environment cms-staging-refresh の承認付き)
docs/
└── cms-gcp-runbook.md      # 移行手順、手元接続、Google ログイン障害時の SQL 手順、ロールバック、応答時間の記録
```

### Modified Files
- `terraform/providers.tf` — google provider 追加、`required_version >= 1.11`、cloudflare 等の provider 認証を ephemeral のシークレットから渡す(移行の段階 P2 以降)
- `terraform/dns.tf` — `cloudflare_record.cms` を `ghs.googlehosted.com` へ(切替時)、`cms-dev` の CNAME と所有確認の TXT を追加
- `terraform/access.tf` — `cms-dev` のアプリを `local.access_applications` に追加、プレビュー用サービストークンと non_identity ポリシー
- `terraform/cloudflare_r2.tf` — バケット 4 つを追加
- `terraform/tunnel.tf` — 切替完了後に `cms.aramakisai.com` の ingress を削除
- `terraform/variables.tf` — Infisical の `TF_VAR_*` 由来の変数を `gcp_secret_inputs.tf` の参照へ置き換え(P2)
- `terraform/main.tf` — 「HCP Terraform リモート実行」のコメントを実態(local 実行)に直す
- `gitops/manifests/prod/cms/`・`cms-secrets/` — 切替完了後に削除(Application の削除を含む。K3s 自体の撤去は S-6)
- `CLAUDE.md`・`.kiro/steering/tech.md`・`structure.md`・`dr.md` — シークレットの保管先と取得手順、Terraform の実行方法、新ファイル(5.13)

### Modified Files(aramakisai-web)
- `cms/src/payload.config.ts` — `DATABASE_URL` の読み取りを CmsRuntimeEnv の接続 env とコネクタ(IAM 認証)に置き換え、プール上限を `DB_POOL_MAX` で受ける
- `cms/src/db/read-replica.ts` — 接続文字列の判定をやめ、`DB_POOL_MAX` を使う
- `cms/Dockerfile` — migrate イメージの起動処理で migrate → GRANT → ANALYZE を実行する(CmsMigrateEnv)
- `cms/src/` 配下 — StagingAccessGuard(Access JWT 検証、CmsStagingGuardEnv)を追加する
- `.github/workflows/cms-ci.yml` — CmsDeployPipeline のデプロイジョブ(PR のステージング、main の本番)
- `.github/workflows/frontend-ci.yml`・`.github/workflows/bus-timetable-update.yml`・`.github/actions/setup-infisical/action.yml`・`scripts/dev.sh` — Secret Manager からの取得に切り替える。`frontend-ci.yml` はプレビュー・dev の参照先とサービストークンの付与(FrontendStagingAccess)も含む
- `frontend/src/` 配下 — CMS 取得処理へのサービストークンのヘッダ付与
- `docs/cms-operations.md` — シークレットの保管先と取得手順を Secret Manager に改める(5.13)

## System Flows

### 本番デプロイ(10.4・10.5・10.7・10.10)
```mermaid
sequenceDiagram
    participant GH as cms-ci on main
    participant GHCR as GHCR
    participant WIF as WIF pool cms-prod-deploy
    participant Job as Job cms-prod-migrate
    participant SQL as Cloud SQL payload
    participant Run as Service cms-prod
    GH->>GHCR: push runner and migrate tagged with commit sha
    GH->>WIF: OIDC token
    WIF-->>GH: impersonate cms-prod-deployer
    GH->>Job: update image to migrate digest
    GH->>Job: execute and wait
    Job->>SQL: migrate as owner
    Job->>SQL: grant DML to runtime and SELECT to readers
    Job->>SQL: analyze
    Job-->>GH: success or failure
    GH->>Run: deploy runner digest with commit label
    Run-->>GH: new revision ready then traffic 100 percent
```
- ジョブが失敗した時点でワークフローは止まり、`gcloud run deploy` を実行しない(10.5)。新リビジョンが readiness を通らなければ Cloud Run はトラフィックを移さない。
- `concurrency` は本番デプロイのジョブに `group: cms-deploy-prod`・`cancel-in-progress: false` を付け、1 件ずつ実行する(10.10)。GitHub は同じ group で待機中の実行を 1 件だけ残し、それより古い待機中の実行を取り消す。main は直線的に進むため、取り消された実行の変更は最新の実行に含まれる。PR の verify は従来どおり ref 単位で取り消してよい。
- ステージングは同じ流れを `pull_request` で、プール `cms-staging-deploy`・ジョブ `cms-staging-migrate`・サービス `cms-staging`・`group: cms-deploy-staging`(`cancel-in-progress: false`)で行う(12.4)。PR でもイメージを GHCR へ push する。fork からの PR は OIDC トークンを取れないため、ステージングへデプロイされない。

### ステージング更新(12.6・12.7・12.8)
```mermaid
flowchart TB
    Start[Operator dispatches refresh] --> Approve{Environment approval by infra team}
    Approve -->|rejected| Stop[Stop]
    Approve -->|approved| Dump[pg_dump payload as refresh SA]
    Dump --> Scratch[Restore into payload_refresh]
    Scratch --> Check{users columns match expected list}
    Check -->|unknown column| Fail[Drop payload_refresh contents and fail]
    Check -->|match| Mask[Apply mask sql]
    Mask --> Copy[pg_dump payload_refresh then restore into payload_staging as staging owner]
    Copy --> Media[Sync R2 media prod to staging]
    Media --> Migrate[Run cms-staging-migrate job]
    Migrate --> Clean[Empty payload_refresh]
    Clean --> Done[Done]
```
- マスク前のデータが存在するのは `payload_refresh`(CONNECT はステージング更新用 SA と運用者グループだけ)と runner の一時領域だけで、ステージングの CMS・DB・バケットには入らない(12.8)。
- 失敗時も `payload_refresh` の中身を消す手順を必ず実行する(`if: always()`)。

### 本番移行(9.x)
```mermaid
flowchart TB
    P0[P0 prerequisites outside Terraform] --> P1[P1 Terraform foundation under infisical run]
    P1 --> P2[P2 register secrets and switch Terraform to Secret Manager]
    P2 --> V0[V-0 Cloudflare token and redirect]
    V0 --> P3[P3 staging up on cms-dev with V-1 to V-5]
    P3 --> P4[P4 rehearsal restore into prod database then empty it]
    P4 --> Gate{S-3 and S-4 ready}
    Gate -->|no| Wait[Wait]
    Gate -->|yes| P5[P5 cutover]
    P5 --> P6[P6 latency measurement and Tunnel ingress removal]
    P6 --> P7[P7 Infisical shutdown when legacy users stop]
```
詳細は Migration Strategy。

## Requirements Traceability

| Requirement | Summary | Components | Interfaces | Flows |
|-------------|---------|------------|------------|-------|
| 1.1 | 組織配下のプロジェクト | GcpProject | data google_organization | P1 |
| 1.2 | IAM は運用者グループ | GcpProject | google_project_iam_member group | P1 |
| 1.3 | 個人へ直接付与しない | GcpProject, ServiceAccounts | IAM 一覧 | P1 |
| 1.4 | asia-northeast1 | 全 GCP コンポーネント | region 変数 | P1 |
| 1.5 | Terraform で定義 | 全 Terraform コンポーネント | — | P1 |
| 2.1 | Cloud Run サービス | CmsRunServices | cms-prod | 本番デプロイ |
| 2.2 | 最小 0 | CmsRunServices | scaling | — |
| 2.3 | 最大インスタンスの目安 | CmsRunServices, ConnectionBudget | max_instance_count | V-5 |
| 2.4 | ヘルスチェック失敗時に振り分けない | CmsRunServices | readiness probe | — |
| 2.5 | 0 台から起動 | CmsRunServices | min 0 | — |
| 3.1 | Cloud SQL | CloudSqlInstance | — | P1 |
| 3.2 | 通年 db-f1-micro | CloudSqlInstance | tier | — |
| 3.3 | パブリック IP + IAM + コネクタ | CloudSqlInstance, CmsRuntimeEnv | ssl_mode, IAM ユーザー | — |
| 3.4 | owner と DML のロール分離 | DbRoleModel | IAM DB ユーザー | — |
| 3.5 | 実行時は DML ロール | DbRoleModel, CmsRunServices | DB_USER | — |
| 3.6 | 上限で増加を抑える | ConnectionBudget | max_instance_count | — |
| 4.1 | 自動バックアップ | CloudSqlInstance | backup_configuration | — |
| 4.2 | PITR | CloudSqlInstance | point_in_time_recovery_enabled | — |
| 4.3 | R2 への定期エクスポート | DbExportWorkflow | cms-db-export.yml | — |
| 4.4 | 失敗のログ | DbExportWorkflow | Actions の実行結果 | — |
| 4.5 | 空の PostgreSQL へ復元できる形式 | DbExportWorkflow | custom 形式 | — |
| 5.1 | 全キーの棚卸しと分類 | SecretStore, SecretInventory | secret 一覧 | P2 |
| 5.2 | 利用箇所の棚卸し | SecretInventory | 区分表 | P2 |
| 5.3 | 切替前に登録 | SecretStore | 移行手順 | P2 |
| 5.4 | Cloud Run へ Secret Manager から | CmsRunServices, SecretStore | secret env | — |
| 5.5 | Actions は WIF で取得 | IdentityFederation, SecretStore | get-secretmanager-secrets | — |
| 5.6 | Terraform は運用者の権限で取得 | TerraformSecretInputs | ephemeral, data source | P2 |
| 5.7 | Terraform 生成値を直接書く | SecretStore | secret_data_wo | — |
| 5.8 | 手元から本番 DB とスクリプト | OperatorAccess | connect.sh | — |
| 5.9 | コード・リポジトリ・CI ログに値を出さない | SecretStore, 全ワークフロー | マスク | — |
| 5.10 | 読み取りを SA と運用者に限る | SecretStore | secret 単位 IAM | — |
| 5.11 | 更新後の値を次のデプロイ以降で使う | SecretStore, CmsRunServices | version latest | — |
| 5.12 | 条件成立で Infisical 終了 | SecretInventory | 終了手順 | P7 |
| 5.13 | ドキュメントの改訂 | Runbook | — | P7 |
| 6.1 | ドメインマッピング | DomainRouting | google_cloud_run_domain_mapping | P5 |
| 6.2 | proxied 維持 | DomainRouting | cloudflare_record.cms | P5 |
| 6.3 | Always Use HTTPS オフ | HttpsRedirect | zone_settings_override | V-0 |
| 6.4 | cms・cms-dev 以外を HTTPS へ転送 | HttpsRedirect | Single Redirect | V-0 |
| 6.5 | cms-dev で証明書を実測 | DomainRouting | — | V-3 |
| 6.6 | キャッシュ・rate limit を同条件で | 既存 Cloudflare 設定 | 無改修 | P5 |
| 6.7 | ログイン中はキャッシュしない | 既存 Cloudflare 設定 | payload-token bypass | P5 |
| 6.8 | 応答時間の実測と記録 | Runbook | — | P6 |
| 6.9 | ロードバランサへ切り替えられる | DomainRouting | LB 構成の定義 | P6 |
| 7.1 | R2 バケット | MediaStorage | cloudflare_r2_bucket | P1 |
| 7.2 | 同じキーで全コピー | MediaMigration | — | P5 |
| 7.3 | parking_snapshots をコピーしない | MediaMigration | 除外 prefix | P5 |
| 7.4 | CMS 経由の配信、非公開バケット | MediaStorage | — | — |
| 7.5 | 旧 ID で同じファイル | MediaMigration | 検証 | P5 |
| 7.6 | 権限の無い要求に返さない | MediaStorage | CMS の既存制御 | — |
| 8.1 | アーカイブ専用バケット | MediaStorage | aramakisai-web-archive | P1 |
| 8.2 | Terraform で定義 | MediaStorage | — | P1 |
| 8.3 | バケット名の共有 | MediaStorage | 名前の契約 | — |
| 8.4 | メディアと分ける | MediaStorage | — | — |
| 9.1 | payload DB だけ | DbMigration | — | P5 |
| 9.2 | 停止してから pg_dump | DbMigration | — | P5 |
| 9.3 | 行数の一致確認 | DbMigration | — | P5 |
| 9.4 | GRANT と統計更新の後に再開 | DbMigration | migrate ジョブ | P5 |
| 9.5 | 失敗時に移行元へ戻す | DbMigration | ロールバック手順 | P5 |
| 9.6 | 期限 | DbMigration | 段階の順序 | 全体 |
| 10.1 | WIF・SA キーなし | IdentityFederation | プール | — |
| 10.2 | 対象をデプロイ用ワークフローに限る | IdentityFederation | attribute condition | — |
| 10.3 | Cloud Run が使えるレジストリ | ImagePolicy | GHCR public | — |
| 10.4 | migrate → GRANT → ANALYZE | CmsDeployPipeline | migrate ジョブ | 本番デプロイ |
| 10.5 | 失敗時は切り替えない | CmsDeployPipeline | — | 本番デプロイ |
| 10.6 | イミュータブルな識別子 | CmsDeployPipeline, ImagePolicy | digest | 本番デプロイ |
| 10.7 | main マージで infra PR なしに本番へ | CmsDeployPipeline | cms-ci.yml | 本番デプロイ |
| 10.8 | 直前のリビジョンへ戻す | CmsDeployPipeline, Runbook | update-traffic | — |
| 10.9 | 稼働中のコミットを確認 | CmsDeployPipeline | revision label | — |
| 10.10 | 1 件ずつ実行 | CmsDeployPipeline | concurrency | 本番デプロイ |
| 11.1 | 緊急用アカウントを作らない | OperatorAccess | — | — |
| 11.2 | GCP の権限だけで executive 操作 | OperatorAccess | IAM グループ DB ログイン | — |
| 11.3 | 運用者グループ以外に使わせない | OperatorAccess, DbRoleModel | IAM | — |
| 11.4 | 手順を記載 | Runbook | — | — |
| 12.1 | 共有のステージング CMS | CmsRunServices | cms-staging | — |
| 12.2 | 同一インスタンス内の別 DB | CloudSqlInstance | payload_staging | — |
| 12.3 | 専用 R2 | MediaStorage | aramakisai-cms-media-staging | — |
| 12.4 | PR でデプロイとマイグレーション | CmsDeployPipeline | cms-staging-migrate | 本番デプロイ |
| 12.5 | プレビューと dev はステージングを参照 | FrontendStagingAccess | 契約 | — |
| 12.6 | 運用者の実行で複製 | StagingRefreshWorkflow | cms-staging-refresh.yml | ステージング更新 |
| 12.7 | users の個人項目をマスク | StagingRefreshWorkflow | mask.sql | ステージング更新 |
| 12.8 | マスク前を読めない | StagingRefreshWorkflow, DbRoleModel | payload_refresh | ステージング更新 |
| 12.9 | 本番へ書き込めない | DbRoleModel, SecretStore, IdentityFederation, MediaStorage | IAM・CONNECT・R2 キー | — |
| 12.10 | 本番 DB への接続権限を与えない | DbRoleModel | REVOKE CONNECT | — |
| 12.11 | cms-dev をマッピング + proxied | DomainRouting | — | P3 |
| 12.12 | Access で保護し未通過を届けない | StagingAccessGuard | Access + JWT 検証 + run.app 無効 | V-2 |
| 12.13 | Worker のサーバー側取得手段 | StagingAccessGuard | サービストークン | V-2 |
| 12.14 | ブラウザからメディアを表示 | FrontendStagingAccess | V-2 の結果で分岐 | V-2 |

## Components and Interfaces

| Component | Domain/Layer | Intent | Req Coverage | Key Dependencies (P0/P1) | Contracts |
|-----------|--------------|--------|--------------|--------------------------|-----------|
| GcpProject | GCP 基盤 | プロジェクト・API・運用者グループの IAM | 1.1–1.5 | Workspace 組織・課金(P0) | State |
| ServiceAccounts | GCP 基盤 | 用途ごとの SA と最小権限 | 1.3, 3.4, 5.10, 12.9 | GcpProject(P0) | State |
| IdentityFederation | GCP 基盤 | GitHub からの認証を用途ごとに限定 | 5.5, 10.1, 10.2, 12.9 | GitHub OIDC(P0) | API |
| CloudSqlInstance | データ | インスタンス・DB・IAM DB ユーザー | 3.1–3.3, 4.1, 4.2, 12.2 | GcpProject(P0) | State |
| DbRoleModel | データ | owner・DML・reader の分離と CONNECT | 3.4, 3.5, 11.3, 12.8–12.10 | CloudSqlInstance(P0)、V-1(P0) | State, Batch |
| ConnectionBudget | データ | 接続数の配分と最大インスタンス数 | 2.3, 3.6 | V-5(P1) | State |
| SecretStore | シークレット | 器・IAM・Terraform 生成値 | 5.1, 5.3–5.5, 5.7, 5.9–5.11 | GcpProject(P0) | State |
| TerraformSecretInputs | シークレット | Terraform 自身のシークレット取得 | 5.6 | SecretStore(P0) | State |
| SecretInventory | シークレット | 棚卸し・移行・終了の手順 | 5.1–5.3, 5.12, 5.13 | 他 spec の撤去(P1) | Batch |
| CmsRunServices | 実行 | サービス・ジョブの実行設定 | 2.1–2.5, 3.5, 5.4, 12.1 | CloudSqlInstance・SecretStore(P0) | State |
| CmsRuntimeEnv | 実行(web との契約) | CMS と migrate が読む env | 3.3, 3.5, 5.4 | aramakisai-web(P0) | Service |
| CmsDeployPipeline | CI(web との契約) | デプロイ順序・直列化・ロールバック | 10.4–10.10, 12.4 | IdentityFederation(P0) | Batch |
| ImagePolicy | CI | イメージの置き場所と所有 | 10.3, 10.6 | GHCR(P0) | State |
| DomainRouting | 公開経路 | ドメインマッピング・DNS・所有確認・LB 切替先 | 6.1, 6.2, 6.5, 6.9, 12.11 | V-3(P0) | API |
| HttpsRedirect | 公開経路 | Always Use HTTPS のオフと Single Redirect | 6.3, 6.4 | V-0(P0) | State |
| StagingAccessGuard | 公開経路 | cms-dev の Access・JWT 検証・サービストークン | 12.12, 12.13 | V-2(P0) | API |
| FrontendStagingAccess | web との契約 | プレビューと dev の参照先と画像表示 | 12.5, 12.14 | V-2(P0) | Service |
| MediaStorage | ストレージ | R2 バケット 4 つとキー | 7.1, 7.4, 7.6, 8.1–8.4, 12.3 | Cloudflare(P0) | State |
| DbExportWorkflow | 運用 | 定期エクスポート | 4.3–4.5 | IdentityFederation(P0) | Batch |
| StagingRefreshWorkflow | 運用 | マスク付き複製 | 12.6–12.8 | DbRoleModel(P0) | Batch |
| OperatorAccess | 運用 | 手元接続と Google ログイン障害時の操作 | 5.8, 11.1–11.3 | IAM グループ認証(P0) | Batch |
| DbMigration / MediaMigration | 移行 | 一回限りの本番移行 | 7.2, 7.3, 7.5, 9.1–9.6 | S-3・S-4(P0) | Batch |
| Runbook | 運用 | 手順と記録 | 5.13, 6.8, 10.8, 11.4 | — | — |

### GCP 基盤

#### GcpProject
| Field | Detail |
|-------|--------|
| Intent | 委員会組織配下のプロジェクトと、運用者グループだけの IAM |
| Requirements | 1.1, 1.2, 1.3, 1.4, 1.5 |

**Responsibilities & Constraints**
- `data.google_organization`(domain `aramakisai.com`)と `data.google_billing_account`(表示名)で ID を引き、リポジトリに ID を書かない。`google_project` は `deletion_policy = "PREVENT"`。
- 有効化する API: run、sqladmin、secretmanager、iam、iamcredentials、sts、siteverification、cloudresourcemanager。`disable_on_destroy = false`。
- 運用者グループ(アドレスは変数 `gcp_operators_group`)に `roles/owner` を付与する。data source は実行者が閲覧できる組織・課金アカウントだけを検索するため、運用者グループには組織の `roles/resourcemanager.organizationViewer` と課金アカウントの `roles/billing.viewer` も付ける(P0。初回 apply の実行者以外が plan できるようにする。1.5・5.6)。個人アカウントへの付与は 0 件で、plan の IAM 差分で確認する(1.3)。

**Dependencies**
- External: Google Workspace 組織・課金アカウント(P0)、運用者グループ(P0、Workspace 管理コンソールで作成。Terraform 管理外として tech.md に明記)

**Contracts**: State [x]

**Implementation Notes**
- Integration: 初回 apply の実行者は組織の `roles/resourcemanager.projectCreator` と課金アカウントの `roles/billing.user` を持つ必要がある(google provider は plan のたびに課金アカウントを読む)。これらの付与は Workspace 組織側の作業(P0)。
- Risks: Workspace 組織は既定でドメイン全員に Project Creator と Billing Account Creator を付与している。本プロジェクトの IAM には影響しないが、公式は付け直しを推奨している(組織の設定で本 spec の範囲外。報告事項)。

#### ServiceAccounts
| Field | Detail |
|-------|--------|
| Intent | 用途ごとに分けた SA と、その権限の一覧 |
| Requirements | 1.3, 3.4, 5.10, 12.9 |

| SA | 用途 | GCP 権限 | DB 上の役割 | R2 / シークレット |
|----|------|----------|-------------|-------------------|
| `cms-prod-runtime` | `cms-prod` の実行 | cloudsql.client・instanceUser | `payload` の DML | 本番メディアキー、`prod_*` の実行時シークレット |
| `cms-prod-migrator` | `cms-prod-migrate` | cloudsql.client・instanceUser | `payload` の owner | `prod_PAYLOAD_SECRET` 等 migrate に要るもの |
| `cms-prod-deployer` | 本番デプロイ(WIF から impersonate) | `cms-prod`・`cms-prod-migrate` に run.developer、runtime・migrator に serviceAccountUser | なし | なし |
| `cms-staging-runtime` | `cms-staging` の実行 | cloudsql.client・instanceUser | `payload_staging` の DML | ステージングメディアキー、`staging_*` |
| `cms-staging-migrator` | `cms-staging-migrate` | 同上 | `payload_staging` の owner | `staging_*` の migrate 用 |
| `cms-staging-deployer` | PR からのデプロイ | ステージングのサービス・ジョブに run.developer、ステージングの runtime・migrator に serviceAccountUser | なし | なし |
| `cms-db-export` | 定期エクスポート | cloudsql.client・instanceUser | `payload` の SELECT | エクスポート用 R2 キー |
| `cms-staging-refresh` | ステージング更新 | cloudsql.client・instanceUser・`cms-staging-migrate` ジョブへの run.jobsExecutor と run.viewer (更新後に migrate ジョブで GRANT を戻すため。viewer は `--wait` の実行状態の取得用) | `payload` の SELECT、`payload_refresh` の owner、`payload_staging` の owner ロールへの所属 | 更新用 R2 キー 2 本(本番メディア Object Read only、ステージングメディア Object Read & Write) |

- ステージング系の SA は本番のサービス・ジョブ・シークレット・DB(CONNECT)・本番メディアキーのいずれにも権限を持たない(12.9)。
- web の CI 用(frontend-ci・bus-timetable-update 等)は SA を作らず、IdentityFederation のプールに対してシークレット単位で `secretAccessor` を付ける(Secret Manager は direct resource access に対応)。

**Contracts**: State [x]

#### IdentityFederation
| Field | Detail |
|-------|--------|
| Intent | GitHub Actions の OIDC を用途ごとのプールで受け、長期鍵なしで GCP に入れる |
| Requirements | 5.5, 10.1, 10.2, 12.9 |

**Responsibilities & Constraints**
- すべてのプロバイダの condition に `assertion.repository_owner_id == <aramakisai の数値 ID>` と `assertion.repository_id == <対象リポジトリの数値 ID>` を含める(名前でなく数値 ID)。各プールの SA への付与は `principalSet://iam.googleapis.com/projects/<番号>/locations/global/workloadIdentityPools/<プール>/*` に `roles/iam.workloadIdentityUser`。

##### API Contract(プールと condition)
| プール | 対象 | condition(上記の共通条件に加えて) | 付与先 |
|--------|------|-----------------------------------|--------|
| `cms-prod-deploy` | web `cms-ci.yml` の本番デプロイ | `job_workflow_ref == 'aramakisai/aramakisai-web/.github/workflows/cms-ci.yml@refs/heads/main'`、`ref == 'refs/heads/main'`、`event_name in ['push','workflow_dispatch']` | `cms-prod-deployer` を impersonate |
| `cms-staging-deploy` | web `cms-ci.yml` の PR デプロイ | `job_workflow_ref.startsWith('aramakisai/aramakisai-web/.github/workflows/cms-ci.yml@')`、`event_name == 'pull_request'` | `cms-staging-deployer` を impersonate |
| `web-ci` | web の CI のうち main で動くもの(`frontend-ci.yml` の本番デプロイ、`bus-timetable-update.yml`) | `job_workflow_ref` が `aramakisai/aramakisai-web/.github/workflows/frontend-ci.yml@refs/heads/main` か `.../bus-timetable-update.yml@refs/heads/main` に一致、`ref == 'refs/heads/main'`、`event_name in ['push','schedule','workflow_dispatch']` | 各シークレットに direct で `secretAccessor`(`ci_*` のうち本番の値) |
| `web-ci-pr` | web `frontend-ci.yml` の PR(プレビュー・e2e)と dev への push(dev のデプロイ) | `job_workflow_ref.startsWith('aramakisai/aramakisai-web/.github/workflows/frontend-ci.yml@')`、`event_name == 'pull_request'`、または `ref == 'refs/heads/dev'` かつ `event_name == 'push'` | 各シークレットに direct で `secretAccessor`(`ci_*` のうちプレビュー・dev が使う値) |
| `cms-db-export` | infra `cms-db-export.yml` | `job_workflow_ref == '...aramakisai-infra/.github/workflows/cms-db-export.yml@refs/heads/main'`、`event_name in ['schedule','workflow_dispatch']` | `cms-db-export` を impersonate |
| `cms-staging-refresh` | infra `cms-staging-refresh.yml` | 同様に main 上のファイルに限定、`event_name == 'workflow_dispatch'`、`environment == 'cms-staging-refresh'` | `cms-staging-refresh` を impersonate |

- Cloud Run は WIF の direct resource access に非対応のため、デプロイは SA の impersonation を使う。
- `cms-staging-deploy` は PR の版の `cms-ci.yml` で動くため、PR の作成者はこのプールの権限の範囲で任意の操作ができる。その範囲がステージングに限られることで 12.9 を満たす。
- `web-ci-pr` も PR の版の `frontend-ci.yml` で動き、dev はレビューなしで push できるため、書き込み権限を持つ人はこのプールで読める値を取り出せる。本番の値だけを `web-ci`(main のみ)に分けて PR から外す。`web-ci-pr` で読める値と理由:

  | シークレット | 理由 |
  |--------------|------|
  | `ci_CLOUDFLARE_API_TOKEN` | プレビュー・dev のデプロイ(wrangler)。下記の web CI 専用トークン |
  | `ci_STAMP_SIGNING_SECRET_STAGING` | プレビュー・dev の Worker の secret |
  | `ci_CF_ACCESS_CLIENT_ID`・`ci_CF_ACCESS_CLIENT_SECRET` | e2e がプレビューの Access を通る |
  | `ci_CMS_DEV_ACCESS_CLIENT_ID`・`ci_CMS_DEV_ACCESS_CLIENT_SECRET` | プレビュー・dev の Worker がステージング CMS を取得する(FrontendStagingAccess) |
  | `ci_STAFF_OIDC_CLIENT_SECRET` | dev のデプロイが本番と同じ値を Worker の secret に渡している(現行の web の構成) |

  `web-ci` だけが読む値: `ci_STAMP_SIGNING_SECRET`(本番)、`ci_GH_APP_ID`・`ci_GH_APP_PRIVATE_KEY`。`ci_CLOUDFLARE_API_TOKEN`・`ci_STAFF_OIDC_CLIENT_SECRET` は両方のプールが読む。
- 残るリスク: PR のプレビューは本番の Worker `aramakisai-web` にバージョンをアップロードする(現行の web の構成)ため、`ci_CLOUDFLARE_API_TOKEN` は本番の Worker の Editor を含み、PR から本番の Worker を差し替える余地が残る。プレビュー用の Worker を分けるのは web の構成変更で、本 spec の範囲外。
- `ci_CLOUDFLARE_API_TOKEN` は Terraform 用の `tf_CLOUDFLARE_API_TOKEN` と別の、web の CI 専用に新しく発行するトークンにする。権限は web が使う各 Worker への Workers Editor(Worker 単位のスコープ)、D1 の Edit、`aramakisai.com` ゾーンの Workers Routes の Edit、static archive 用 R2 バケットへの Workers R2 Storage の Edit(デプロイが `wrangler r2 object get/put/delete --remote` でこのバケットを読み書きするため。バケット単位に絞れる場合は絞る)。D1 をデータベース単位に絞れる場合は、dev と本番の 2 つのデータベースに絞る。これで Cloudflare の全設定を変更できる Terraform 用のトークンは web の CI から外れる。

**Contracts**: API [x]

### データ

#### CloudSqlInstance
| Field | Detail |
|-------|--------|
| Intent | 本番・ステージング・作業用の DB を持つ 1 インスタンス |
| Requirements | 3.1, 3.2, 3.3, 4.1, 4.2, 12.2 |

**Responsibilities & Constraints**
- `database_version = POSTGRES_16`、`settings.edition = ENTERPRISE`、`tier = db-f1-micro`、ゾーン単一、SSD 10GB(自動増加有効)、`deletion_protection = true`。
- 接続: パブリック IP、authorized networks なし、`ssl_mode = TRUSTED_CLIENT_CERTIFICATE_REQUIRED`、フラグ `cloudsql.iam_authentication = on`。コネクタ・Auth Proxy 以外の接続はインスタンスが拒否する(3.3)。
- バックアップ: 自動バックアップ有効、保持 14 世代(仮)、PITR 有効、ログ保持 7 日(Enterprise の上限。保持世代より小さい)。
- メンテナンスウィンドウ: 平日の夜間 1 時間を指定する(具体の曜日・時刻は開催日程を踏まえて運用ドキュメントで決める)。
- データベース: `payload`(本番)、`payload_staging`、`payload_refresh`(マスク作業用)。旧 `directus` は作らない(9.1)。
- IAM DB ユーザー(`google_sql_user`): 上表の各 SA を `CLOUD_IAM_SERVICE_ACCOUNT`、運用者グループを `CLOUD_IAM_GROUP` で登録。所属は `database_roles` で付ける: 運用者グループ → `cloudsqlsuperuser`・`cms-prod-migrator`・`cms-staging-migrator`・`cms-staging-refresh`(bootstrap.sql の owner 変更に新 owner への SET ROLE が要るため)、`cms-staging-refresh` → `cms-staging-migrator`(ロール名は SA の DB ユーザー名)。

**Contracts**: State [x]

**Implementation Notes**
- Risks: 共有コアは SLA 対象外・本番非推奨(公式)。決定は覆さない。メンテナンス時は平均 30 秒未満の切断がある。

#### DbRoleModel
| Field | Detail |
|-------|--------|
| Intent | owner・DML・reader の分離と、データベース単位の接続の分離 |
| Requirements | 3.4, 3.5, 11.3, 12.8, 12.9, 12.10 |

| データベース | owner | CONNECT を持つもの(PUBLIC は剥奪) | DML | SELECT のみ |
|--------------|-------|-----------------------------------|-----|-------------|
| `payload` | `cms-prod-migrator` | prod runtime・prod migrator・db-export・staging-refresh・運用者グループ | prod runtime | db-export・staging-refresh |
| `payload_staging` | `cms-staging-migrator` | staging runtime・staging migrator・staging-refresh(owner ロール経由)・運用者グループ | staging runtime | — |
| `payload_refresh` | `cms-staging-refresh` | staging-refresh・運用者グループ | — | — |

##### Batch / Job Contract(bootstrap.sql)
- Trigger: データベースを作った直後に 1 回、運用者が `connect.sh` 経由で実行する(再実行しても同じ結果になる)。
- Input: 対象データベース名、owner ロール名、CONNECT を与えるロール名の一覧、運用者グループのロール名(psql 変数)。
- 処理: `SET ROLE <運用者グループ>` の後に `ALTER DATABASE ... OWNER TO owner`、`REVOKE CONNECT, TEMPORARY ON DATABASE ... FROM PUBLIC`、`GRANT CONNECT ON DATABASE ... TO` 一覧。PG16 の DB owner 変更は実行ロール自身の CREATEDB を要求し継承されないため、CREATEDB を持つ運用者グループのロールに切り替える。
- テーブル・シーケンスの GRANT は bootstrap では行わず、毎デプロイの migrate ジョブ(CmsDeployPipeline)が行う。
- Idempotency: すべての文が再実行で同じ状態に収束する。

**Contracts**: State [x] / Batch [x]

**Implementation Notes**
- Validation: 設計確定前に V-1 で可否を確認する(後述「設計確定前の実機検証」)。
- owner が `cloudsqlsuperuser` でない DB は Cloud SQL Admin API(gcloud・Terraform)から削除できない。削除時は先に owner を `cloudsqlsuperuser` に戻す。

#### ConnectionBudget
| Field | Detail |
|-------|--------|
| Intent | `max_connections` を利用者ごとに配分し、Cloud Run の最大インスタンス数を決める |
| Requirements | 2.3, 3.6 |

| 利用者 | 上限の決め方 | 値(`max_connections`・予約・`cms-prod` は V-5 で確定。他は仮) |
|--------|--------------|-----------------------------------|
| `max_connections` | 公式表の tiny 行 | 25 |
| Cloud SQL の予約 | 実測(`superuser_reserved_connections`・`reserved_connections`) | `superuser_reserved_connections` 3、`reserved_connections` 0(利用可能 22) |
| `cms-staging` | 最大 1 インスタンス × `DB_POOL_MAX` 5 | 5 |
| `cms-prod` | 2.3 の式 (25 − 5) ÷ 5 = 4 を目安に、デプロイ中の新旧リビジョンの重なりと下の利用者の分を引く | 最大 2 インスタンス × `DB_POOL_MAX` 5 = 10 |
| migrate ジョブ | `DB_POOL_MAX` 2、本番とステージングが重なりうる | 2 × 2 = 4 |
| db-export・staging-refresh・運用者の手元接続 | 各 1〜2 | 最大 3 |
| S-4 のジョブ | S-4 の design で決める | 未定 |

- 不変条件: 全利用者の上限の合計 ≤ `max_connections` − 予約接続。上の値の合計は 10 + 5 + 4 + 3 = 22 で、予約接続(`superuser_reserved_connections` = 3、`reserved_connections` = 0)を引いた利用可能 22 に収まる(V-5 で実測)。
- プールの上限は接続文字列による判定でなく env `DB_POOL_MAX` で渡す(CmsRuntimeEnv)。現行の `cms/src/db/read-replica.ts` は接続文字列が `DATABASE_URL` と一致するときだけ 5 にし、外れると 10 になるため、コネクタ化で `DATABASE_URL` を廃止すると前提が崩れる。
- 最大インスタンス数はサービス単位で設定する(Cloud Run の既定はリビジョン単位で、デプロイ中の新旧リビジョンがそれぞれ上限まで増えうる)。
- 2.3 の式は目安で、最大インスタンス数はインスタンス作成後に V-5 の実測値で確定し、design のこの表と Terraform の値を更新する。上限に達した場合は Cloud Run の最大インスタンス数で接続の増加を抑える(3.6)。
- 開催ピークの実測(CMS オリジン約 8 req/s)は、Cloud Run の既定 concurrency 80 で 1〜2 インスタンスに収まる見込み(試算上)。

**Contracts**: State [x]

### シークレット

#### SecretStore
| Field | Detail |
|-------|--------|
| Intent | 全シークレットの正本と、読み取り権限・Terraform 生成値の書き込み |
| Requirements | 5.1, 5.3, 5.4, 5.5, 5.7, 5.9, 5.10, 5.11 |

**Responsibilities & Constraints**
- シークレット ID は `<scope>_<KEY>`。scope は `prod`(本番 CMS の実行時)・`staging`(ステージング CMS)・`ci`(GitHub Actions)・`tf`(Terraform の実行)・`ops`(手元の運用作業・旧基盤からの持ち越し)。KEY は Infisical のキー名を引き継ぐ。replication は user-managed の asia-northeast1。
- 器(`google_secret_manager_secret`)は `gcp_secrets.tf` の `for_each` 一覧で定義し、この一覧を 5.1 の「Secret Manager へ移す」分類の記録とする。値は Terraform に書かない。人が持つ値は運用者が `gcloud secrets versions add --data-file=-` で登録する。
- 読み取り権限はシークレット単位で、使う SA(または `web-ci`・`web-ci-pr` プール)と運用者グループ(`roles/owner`)だけ(5.10)。
- Infisical に無く、本 spec で新しく値を作る器:

  | ID | 値 | 読む主体 |
  |----|----|----------|
  | `prod_S3_ACCESS_KEY_ID`・`prod_S3_SECRET_ACCESS_KEY` | 本番メディアの R2 キー | `cms-prod-runtime` |
  | `staging_S3_ACCESS_KEY_ID`・`staging_S3_SECRET_ACCESS_KEY` | ステージングメディアの R2 キー | `cms-staging-runtime` |
  | `staging_PAYLOAD_SECRET` | ステージング CMS 用に新しく生成する | `cms-staging-runtime`・`cms-staging-migrator` |
  | `ops_EXPORT_S3_ACCESS_KEY_ID`・`ops_EXPORT_S3_SECRET_ACCESS_KEY` | エクスポート用の R2 キー | `cms-db-export` |
  | `ops_REFRESH_PROD_MEDIA_S3_ACCESS_KEY_ID`・`ops_REFRESH_PROD_MEDIA_S3_SECRET_ACCESS_KEY` | 更新用の本番メディア R2 キー(Object Read only) | `cms-staging-refresh` |
  | `ops_REFRESH_STAGING_MEDIA_S3_ACCESS_KEY_ID`・`ops_REFRESH_STAGING_MEDIA_S3_SECRET_ACCESS_KEY` | 更新用のステージングメディア R2 キー | `cms-staging-refresh` |
  | `ci_CLOUDFLARE_API_TOKEN` | web の CI 専用の Cloudflare トークン(IdentityFederation) | `web-ci`・`web-ci-pr` |
  | `ci_CMS_DEV_ACCESS_CLIENT_ID`・`ci_CMS_DEV_ACCESS_CLIENT_SECRET` | Terraform が書く(下記) | `web-ci-pr` |

- Infisical のキー名から ID を決めるときの例外: `STAMP_SIGNING_SECRET` は prod と staging で値が異なるため、prod を `ci_STAMP_SIGNING_SECRET`、staging を `ci_STAMP_SIGNING_SECRET_STAGING` にする。
- 本番 CMS が今使っているログインの値(`CMS_PROD_OIDC_CLIENT_ID`・`CMS_PROD_OIDC_CLIENT_SECRET`、CMS の env 名は `AUTHENTIK_CLIENT_ID`・`AUTHENTIK_CLIENT_SECRET`)は、`prod_CMS_PROD_OIDC_CLIENT_ID`・`prod_CMS_PROD_OIDC_CLIENT_SECRET` へそのまま引き継ぎ、`cms-prod-runtime` が読む。
- ステージング CMS には purge・サイネージ通知・SMTP の値を渡さない。CMS は未設定のとき purge と通知を行わず警告をログに出し、招待メールは送信失敗として扱う。
- Terraform が生成する値(`cms-dev` のプレビュー用 Access サービストークン等)は `google_secret_manager_secret_version` の `secret_data_wo` で書く(5.7)。値は生成元リソースの state には残る(現行と同じ)。
- Cloud Run への受け渡しは secret env の version `latest`。env はインスタンス起動時に解決されるため、更新後に起動するインスタンスと次のデプロイ以降が新しい値を使う(5.11)。公式はバージョン固定を推奨しているが、固定するとローテーションのたびに Terraform の変更が要るため `latest` を選ぶ。

**Contracts**: State [x]

#### TerraformSecretInputs
| Field | Detail |
|-------|--------|
| Intent | Terraform 自身が使うシークレットを、運用者の ADC で Secret Manager から読む |
| Requirements | 5.6 |

- provider の認証値(Cloudflare・hcloud・Tailscale・UptimeRobot・Healthchecks.io・Netdata)は ephemeral の `google_secret_manager_secret_version` で読み、provider ブロックへ渡す。state に残らない。
- リソースの引数に要る値(Access の IdP のクライアントシークレット等、現行の `TF_VAR_*`)は data source で読む。state に残るのは現行の変数と同じ。
- 既定値を持たず公開リポジトリに書かない非機密の入力(`cloudflare_account_id`・`cloudflare_zone_id`・`ssh_public_key`・`ci_ssh_public_key`・`netdata_space_id`)も、同じく `tf_TF_VAR_<name>` の器に置いて data source で読む。器は gcp_secrets.tf の一覧に加え、値の登録は SecretStore の他の値と同じ手順で行う。
- 運用者は `gcloud auth application-default login` のあと `terraform plan/apply` を実行する。`infisical run` は使わない。HCP Terraform のワークスペースは state の保存だけに使う。

**Contracts**: State [x]

#### SecretInventory
| Field | Detail |
|-------|--------|
| Intent | 棚卸し・分類・移行・Infisical 終了の手順 |
| Requirements | 5.1, 5.2, 5.3, 5.12, 5.13 |

##### Batch / Job Contract
- 分類: Infisical の全環境の全キーを「Secret Manager へ移す(scope を付与)」「秘密でない設定値として Terraform の変数・Cloud Run の env に置く」「移さない(駐車場・緊急地震速報・Authentik 時代・旧基盤専用の値を含む)」に分け、移さない・設定値にするものは `docs/cms-gcp-runbook.md` の表に名前と理由だけを書く(値・件数を書かない)。
- 利用箇所の区分(5.2): CMS の実行時 / GitHub Actions(web・infra) / Terraform の実行 / 手元の運用作業 / 他リポジトリ。区分ごとの切替先は、CMS → SecretStore、Actions → `web-ci` 等のプール、Terraform → TerraformSecretInputs、手元 → `gcloud secrets versions access`(OperatorAccess)。infra で Infisical を使う非 CMS ワークフロー(`infra-health-check.yml`・`intrusion-response.yml`)は K3s を対象とする旧基盤用で、切り替えずに旧基盤とともに止める(5.12 の終了条件の「旧基盤用の GitHub Actions」)。他リポジトリは、組織内のコード検索で aramakisai-infra・aramakisai-web 以外に Infisical の参照が無い(棚卸し 2.2 で再確認する)。
- 値の移送: 運用者の手元で Infisical の値を標準出力に出さずにパイプで `gcloud secrets versions add --data-file=-` へ渡す。スクリプトはリポジトリに置かない(使い捨て)。
- 順序: 登録 → 利用箇所の切替 → 動作確認(5.3)。CMS の切替(P5)は CMS 以外の利用箇所の移行を待たない。
- 終了(5.12): 移行対象の切替が完了し、かつ K3s 上の ESO・Ansible・旧基盤用の Actions が停止した時点(S-6 の進捗に依存)で、GitHub Secrets の `INFISICAL_CLIENT_ID`・`INFISICAL_CLIENT_SECRET`、HCP Terraform のワークスペースの未使用変数を削除し、Infisical の利用を終える。続けて 5.13 のドキュメントを改める。

**Contracts**: Batch [x]

### 実行

#### CmsRunServices
| Field | Detail |
|-------|--------|
| Intent | Cloud Run のサービスとジョブの実行設定(イメージ以外) |
| Requirements | 2.1, 2.2, 2.3, 2.4, 2.5, 3.5, 5.4, 12.1 |

| 設定 | `cms-prod` | `cms-staging` |
|------|------------|---------------|
| SA | `cms-prod-runtime` | `cms-staging-runtime` |
| min / max インスタンス(サービス単位) | 0 / 2(ConnectionBudget) | 0 / 1 |
| CPU / メモリ | 1 vCPU / 512Mi(現行の limits に合わせる) | 同左 |
| 課金 | request-based、startup CPU boost 有効 | 同左 |
| probe | startup `/api/health` 5s×36、readiness 10s×3(Cloud Run の上限 3)、liveness 10s×12(readiness 以外は現行値) | 同左 |
| ingress / 認証 | all、`invoker_iam_disabled = true`(組織ポリシー `iam.allowedPolicyMemberDomains` が allUsers への付与を拒否するため) | 同左 |
| run.app URL | `default_uri_disabled = true`(作成時から。公開状態の run.app から、migrate 後の空の DB に初回管理者を作られないようにする) | `default_uri_disabled = true`(ドメインマッピングの作成後) |
| リビジョンのラベル | `commit-sha`(CI が付ける) | 同左 |

- ジョブ `cms-prod-migrate`・`cms-staging-migrate`: SA は各 migrator、タスク 1・再試行 0(ジョブ内の migrate が自前で 3 回試行する現行の判定を引き継ぐ)、タイムアウト 15 分。
- Terraform は `template.containers.image`・リビジョンのラベル `commit-sha`・`client`・`client_version`・`traffic` を `ignore_changes` にする(イメージとトラフィックは CI と運用者が持つ)。Terraform の変更で新しいリビジョンができた場合、トラフィックが最新リビジョン宛てならそのまま反映され、ロールバックで旧リビジョンに固定中なら次のデプロイまで反映されない(Runbook に記載)。
- 初回作成時のイメージは GHCR の main の最新 digest を変数で与える(作成後は CI が更新)。

**Contracts**: State [x]

#### CmsRuntimeEnv(aramakisai-web との契約)
| Field | Detail |
|-------|--------|
| Intent | CMS と migrate が読む env の名前と意味を固定する |
| Requirements | 3.3, 3.5, 5.4 |

##### Service Interface
```typescript
interface CmsDbConnectionEnv {
  readonly CLOUD_SQL_INSTANCE: `${string}:asia-northeast1:${string}`; // instance connection name
  readonly DB_USER: string; // IAM DB user (SA email without .gserviceaccount.com)
  readonly DB_NAME: 'payload' | 'payload_staging';
  readonly DB_POOL_MAX: `${number}`; // primary の Pool の max。実行時 5、migrate 2(ConnectionBudget)
}

interface CmsMigrateEnv extends CmsDbConnectionEnv {
  readonly DB_RUNTIME_ROLE: string; // DML の付与先
  readonly DB_READER_ROLES: string; // カンマ区切り。SELECT の付与先(本番のみ。ステージングは空)
}

interface CmsStorageEnv {
  readonly S3_ENDPOINT: `https://${string}.r2.cloudflarestorage.com`;
  readonly S3_REGION: 'auto';
  readonly S3_BUCKET: 'aramakisai-cms-media' | 'aramakisai-cms-media-staging';
  readonly S3_PREFIX: 'payload-uploads';
  readonly S3_ACCESS_KEY_ID: string;     // secret
  readonly S3_SECRET_ACCESS_KEY: string; // secret
}

interface CmsStagingGuardEnv {
  readonly CF_ACCESS_TEAM_DOMAIN: string; // ステージングのみ
  readonly CF_ACCESS_AUD: string;         // ステージングのみ。cms-dev アプリの AUD
}
```
- Preconditions: 本番・ステージングの DB 接続はコネクタ(`authType: 'IAM'`、`ipType: 'PUBLIC'`)で行い、パスワードを使わない。Cloud Run には `DATABASE_URL` を渡さない。コネクタ使用時は読み取りレプリカを構成しない。コネクタの初期化は再試行し、最終的に失敗したらプロセスを終了して Cloud Run にインスタンスを作り直させる(`/api/health` は DB に触れないため、失敗したまま残ると probe で検出できない)。`CLOUD_SQL_INSTANCE` が未設定のとき(ローカルの docker-compose・CI の使い捨て DB・統合テスト・手元スクリプト)に限り `DATABASE_URL` で接続する。
- Postconditions: 実行時の CMS は `DB_USER` = runtime SA で接続する(3.5)。
- そのほかの env: `PAYLOAD_SECRET`・`CLOUDFLARE_PURGE_TOKEN`・`SIGNAGE_NOTIFY_ACCESS_CLIENT_ID`・`SIGNAGE_NOTIFY_ACCESS_CLIENT_SECRET` は secret、`CLOUDFLARE_ZONE_ID`・`SIGNAGE_NOTIFY_URL`・`NODE_ENV`・`CMS_JOBS_AUTORUN=false`・`CMS_PUBLIC_URL`・`CMS_CORS_ORIGINS` は通常の env。ログイン(S-2)と SMTP(S-3)の env はそれぞれの spec が定め、本 spec は器と受け渡しだけを持つ。
- 持ち込まない: `SIGNAGE_QUAKE_URL`・`SIGNAGE_QUAKE_TOKEN`・`OPS_PARKING_HEALTH_TOKEN`・`GEMINI_API_KEY`・`PARKING_CAMERA_DISCORD_WEBHOOK_URL`。
- R2 の checksum: `@aws-sdk/client-s3` 3.729 以降の既定(Put に追加 checksum、Get で検証)で R2 へのアップロード・取得が失敗した場合、aramakisai-web の S3 クライアントに `requestChecksumCalculation`・`responseChecksumValidation` = `WHEN_REQUIRED` を設定する(V-4)。

**Contracts**: Service [x]

### CI

#### CmsDeployPipeline(aramakisai-web との契約)
| Field | Detail |
|-------|--------|
| Intent | main と PR からのデプロイの順序・直列化・切り戻し |
| Requirements | 10.4, 10.5, 10.6, 10.7, 10.8, 10.9, 10.10, 12.4 |

##### Batch / Job Contract
- Trigger: `cms-ci.yml` の `push`(main)・`workflow_dispatch` → 本番。`pull_request`(同一リポジトリのブランチ)→ ステージング。infra への bump PR は廃止(10.7)。GitHub Environment の承認は入れない。
- Input: verify 済みのコミット。runner・migrate の 2 イメージを GHCR に `:<commit sha>` で push し、push 結果の digest で以降を指定する(10.6)。
- 手順: (1) WIF で deployer SA を impersonate、(2) migrate ジョブのイメージを migrate の digest に更新、(3) `gcloud run jobs execute --wait`(ジョブ内で migrate → `DB_RUNTIME_ROLE` への DML(`public` の USAGE、表の SELECT/INSERT/UPDATE/DELETE、sequence の USAGE/SELECT/UPDATE)と DEFAULT PRIVILEGES・`DB_READER_ROLES` への表と sequence の SELECT(pg_dump が sequence の値を読むため)と DEFAULT PRIVILEGES → `ANALYZE` を順に実行し、"Done." の確認を含めいずれかが失敗すれば非 0 で終わる)、(4) 成功時だけ `gcloud run deploy --image <runner digest> --labels commit-sha=<sha>`(10.4・10.5)。
- 直列化: 本番は `concurrency.group: cms-deploy-prod`、ステージングは `cms-deploy-staging`、どちらも `cancel-in-progress: false`(10.10)。
- 稼働中のコミットの確認(10.9): `gcloud run services describe cms-prod` のトラフィック先リビジョンのラベル `commit-sha` とイメージの tag・digest。運用者グループは閲覧権限を持つ。
- ロールバック(10.8): `gcloud run services update-traffic cms-prod --to-revisions <直前のリビジョン>=100`。限界: マイグレーションは戻らない。旧リビジョンが新スキーマで動くのは、変更が追加のみの場合に限る(web の `cms-schema-check.yml` が破壊的変更を検出する。`breaking-change-acknowledged` で通した変更ではロールバックが成立しない場合がある)。次の通常デプロイでトラフィックは最新に戻る。
- 移行期間(4.3 のマージから P5 の切替まで): `cms-ci.yml` の bump PR ジョブは 4.3 の PR で削除する。新しいイメージは K3s の env(`DATABASE_URL`)で動かないため、K3s 上の本番 CMS は削除時点で bump 済みのイメージのまま切替まで固定し、その間の CMS のコード変更は本番に出さない。 デプロイジョブ(4.12)とプレビュー・dev の参照先変更(4.9)は、PR 上でステージングへのデプロイまで検証したうえで、P5 で本番データの移行(6.2)とステージング更新(4.15 の実行)が済んでからマージする。早くマージすると、main への push が未作成または切替前の `cms-prod` へデプロイし、プレビューの e2e がデータの無いステージングを参照して失敗するため。
- ステージングの注意: 共有の 1 つのため、最後にデプロイした PR が反映される。未マージの PR のマイグレーションがステージング DB に残ることがあり、ステージング更新(12.6)で本番の状態に戻す。

**Contracts**: Batch [x]

#### ImagePolicy
- 置き場所は GHCR の public パッケージ(10.3)。Cloud Run はデプロイ時にイメージを取り込み、スケールアウトで上流から再取得しない。
- イメージは digest で指定する(10.6)。サービスと migrate ジョブのイメージは CI が持ち、Terraform は持たない。
- 残るリスク: serving していない過去リビジョンへ戻すときの再取得の有無は公式に未記載。GHCR の障害と重なるとロールバックできない可能性がある。発生した場合は Artifact Registry のリモートリポジトリ(上流 GHCR)へ移す。

### 公開経路

#### DomainRouting
| Field | Detail |
|-------|--------|
| Intent | `cms`・`cms-dev` をドメインマッピング + proxied で公開し、必要時に LB へ切り替えられるようにする |
| Requirements | 6.1, 6.2, 6.5, 6.9, 12.11 |

**Responsibilities & Constraints**
- 所有確認: `data.google_site_verification_token`(DNS_TXT)→ `dns.tf` の TXT レコード → `google_site_verification_web_resource`。Terraform の実行者以外の運用者は Search Console で確認済み所有者に追加する(Terraform 管理外として tech.md に明記)。
- `google_cloud_run_domain_mapping`(`route_name` = サービス名)。DNS は `cms`・`cms-dev` とも CNAME `ghs.googlehosted.com`、proxied。
- 順序: HttpsRedirect(V-0)→ `cms-dev` のマッピング(V-3)→ 本番切替(P5)で `cloudflare_record.cms` を Tunnel から `ghs.googlehosted.com` へ。DNS を戻せば Tunnel 経由の旧 CMS に戻る状態を P5 の完了まで保つ。
- 証明書の HTTP 検証の経路(CertChallengePath): マネージド証明書の検証要求 `/.well-known/acme-challenge/*` は、proxied のままでは Access のリダイレクトと、証明書が無い origin への HTTPS 接続(525)で届かない(V-3 で実測)。そのため対象ホストのこのパスに限り、(1) Configuration Rule(phase `http_config_settings`)で `ssl = "flexible"`(Cloudflare → origin を HTTP)にし、(2) `cms-dev` では Access の bypass アプリでこのパスを保護対象から外す。公開されるのは検証用のトークンだけで、CMS 本体の保護は変わらない。更新時の検証も同じ経路で通る。`cms` は P5 の DNS 切替と同じ apply で Configuration Rule の対象に加える。
- LB の切替先(6.9、作らない): サーバーレス NEG → バックエンドサービス → URL マップ → HTTPS プロキシ(証明書は Certificate Manager の DNS 認可、proxied でも検証できる)→ グローバル転送ルール($0.025/h)。DNS の向き先を LB の IP へ変える。切り替えるときはドメインマッピングを削除し、`ingress` を `internal-and-cloud-load-balancing` にする。

**Contracts**: API [x]

**Implementation Notes**
- Risks: ドメインマッピングは Preview・本番非推奨・asia-northeast1 で高遅延の既知問題。6.8 で切替後に応答時間を実測し、Runbook に記録する。Google のフロントエンドへは Cloudflare を経由せず到達できる(StagingAccessGuard と Security の「Cloudflare を経由しない到達」)。

#### HttpsRedirect
| Field | Detail |
|-------|--------|
| Intent | Always Use HTTPS を zone でオフにし、cms・cms-dev 以外を Single Redirect で HTTPS へ転送する |
| Requirements | 6.3, 6.4 |

- `cloudflare_zone_settings_override` に `always_use_https = "off"` の 1 キーだけを書く。
- `cloudflare_ruleset`(kind zone、phase `http_request_dynamic_redirect`)に 1 ルール: 条件 `not ssl and not (http.host in {"cms.aramakisai.com" "cms-dev.aramakisai.com"})`、転送先の式 `concat("https://", http.host, http.request.uri.path)`、`preserve_query_string = true`、301。
- 適用順: Single Redirect を先に作り、HTTP の転送が効いていることを確かめてから Always Use HTTPS をオフにする(HTTPS 転送が無い時間を作らない)。
- `cms` は P5 の DNS 切替まで Tunnel 経由の旧 CMS を指し、除外すると旧 CMS が HTTP のまま応答する。そのため P5 までの条件は `cms-dev` だけを除外し、`cms` は DNS を `ghs.googlehosted.com` へ変えるのと同じ apply で除外に加える。
- 前提(V-0): Terraform 用トークンへの Zone > Single Redirect > Edit の追加(現在は GET も拒否)。

**Contracts**: State [x]

#### StagingAccessGuard
| Field | Detail |
|-------|--------|
| Intent | Access を通過していない要求をステージング CMS に届けない |
| Requirements | 12.12, 12.13 |

- Access アプリ `cms-dev.aramakisai.com`(self_hosted)を `local.access_applications` に追加し、`allow_zitadel` で人を通す。プレビュー・dev の Worker 用にサービストークン `cms_dev_preview`(`duration = 8760h`、`min_days_for_renewal = 30`、`create_before_destroy`)と non_identity ポリシーを追加する。値は SecretStore の `ci_CMS_DEV_ACCESS_CLIENT_ID`・`ci_CMS_DEV_ACCESS_CLIENT_SECRET` へ `secret_data_wo` で書く(12.13・5.7)。
- ドメインマッピングには Cloudflare を経由しない到達経路があるため、ステージング CMS は全要求で `Cf-Access-Jwt-Assertion` を `CF_ACCESS_TEAM_DOMAIN` の公開鍵と `CF_ACCESS_AUD` で検証し、無効なら 403 を返す(aramakisai-web の改修。`/api/health` は Cloud Run の probe がコンテナへ直接届くため対象外でよい)。run.app の URL は無効にする。

##### API Contract
| Method | Endpoint | Request | Response | Errors |
|--------|----------|---------|----------|--------|
| ANY | `https://cms-dev.aramakisai.com/*` | Access の cookie またはサービストークンのヘッダ(Cloudflare が `Cf-Access-Jwt-Assertion` を付与) | CMS の応答 | Access 未通過は Cloudflare がログインへ転送、JWT 無効は 403 |

**Contracts**: API [x]

#### FrontendStagingAccess(aramakisai-web との契約)
- プレビュー(`*.workers.dev`)と dev の Worker は、ビルド時の CMS の URL を `https://cms-dev.aramakisai.com` にし、サーバー側の取得にサービストークンのヘッダを付ける(12.5・12.13)。値は `web-ci-pr` プールで SecretStore から取得し、`--secrets-file` で Worker の secret に渡す。
- ブラウザからのメディア表示(12.14)は V-2 の結果で決める。
  - 表示できる場合: 現行どおり CMS の URL を `<img>` に出す。
  - 表示できない場合: frontend の Worker が同一オリジンのパスでメディアを中継し、サーバー側でサービストークンを付けて cms-dev から取得する(aramakisai-web の改修)。Access の bypass で `/api/media/` を公開する案は 12.12 に反するため採らない。

### ストレージ

#### MediaStorage
| Field | Detail |
|-------|--------|
| Intent | R2 バケットとアクセスキーの用意 |
| Requirements | 7.1, 7.4, 7.6, 8.1, 8.2, 8.3, 8.4, 12.3 |

| バケット | 用途 | 書き込み | 読み取り |
|----------|------|----------|----------|
| `aramakisai-cms-media` | 本番メディア | `cms-prod` | `cms-prod`、staging-refresh |
| `aramakisai-cms-media-staging` | ステージングメディア | `cms-staging`、staging-refresh | `cms-staging` |
| `aramakisai-cms-db-exports` | DB エクスポート | db-export | 運用者 |
| `aramakisai-web-archive` | 年度アーカイブ(web の binding `ARCHIVE_BUCKET`、本番と dev で共用) | web の Workers | web の Workers |

- すべて `location = "APAC"`、公開アクセス・r2.dev は無効(7.4)。メディアの配信とアクセス制御は CMS の既存の `/api/media/serve/` が担う(7.6)。
- アーカイブ用バケット名は web の年度アーカイブ spec と共有する契約で、変更は Revalidation Trigger(8.3)。
- S3 互換キーは用途ごとに分け、バケット単位の権限に絞る(R2 の権限はトークン単位で 1 種類のため 5 本: 本番メディア Object Read & Write、ステージングメディア Object Read & Write、エクスポート Object Read & Write(書き込みだけの権限は無い)、更新用の本番メディア Object Read only、更新用のステージングメディア Object Read & Write)。手動で発行して `gcloud secrets versions add` で登録する(Terraform で発行すると Terraform 用トークンにトークン発行権限が要り、tech.md の方針に反するため)。Terraform の生成値ではないので 5.7 の対象外。
- エクスポートの保持期間(30 日、仮)は provider 4.x にライフサイクルのリソースが無いため、ダッシュボードのライフサイクルルールで設定し、tech.md に Terraform 外の設定として記録する。

**Contracts**: State [x]

### 運用

#### DbExportWorkflow
| Field | Detail |
|-------|--------|
| Intent | payload DB の定期エクスポートを R2 に保管する |
| Requirements | 4.3, 4.4, 4.5 |

##### Batch / Job Contract
- Trigger: `schedule`(毎日 1 回、時刻は仮で JST 04:00)と `workflow_dispatch`。main のみ。`concurrency.group: cms-db-export`。
- 処理: WIF で `cms-db-export` を impersonate → runner で Auth Proxy(`--auto-iam-authn`)を起動 → `pg_dump --format=custom --no-owner --no-privileges`(クライアントは本番サーバーと同じメジャー 16。本番 DB のメジャーを上げるときはここも上げる)→ R2 の `aramakisai-cms-db-exports` に `payload/<UTC 日時>.dump` で保管 → オブジェクトの存在とサイズを確認。
- Output: custom 形式は空の PostgreSQL へ `pg_restore --no-owner` で復元できる(4.5)。
- 失敗: どの段階で失敗してもジョブを失敗させ、Actions の実行ログに残す(4.4)。通知は S-5。ログにはデータ・値を出さない(公開リポジトリ)。
- Idempotency: 同じ日に再実行しても別名で保存する。古いものはライフサイクルで消える。

**Contracts**: Batch [x]

#### StagingRefreshWorkflow
| Field | Detail |
|-------|--------|
| Intent | 本番の DB とメディアを、マスクしてステージングへ複製する |
| Requirements | 12.6, 12.7, 12.8 |

##### Batch / Job Contract
- Trigger: `workflow_dispatch` のみ。Environment `cms-staging-refresh`(reviewer は team `infra`、管理者 bypass 無効、main のみ)の承認後に始まる(12.6)。Environment は既存の `dr-recovery` と同じく GitHub の設定画面で手動で作り、Terraform 外の設定として tech.md に記載する。WIF の condition も同じ Environment を要求する。
- 処理: フロー図「ステージング更新」のとおり。`payload_refresh` の `public` スキーマを作り直して本番を復元 → `mask.sql` → `pg_dump` → `payload_staging` の `public` スキーマを作り直して `pg_restore --no-owner --role=<staging migrator>` → R2 の本番メディアをステージングへ同期 → 最後に `cms-staging-migrate` を実行し、スキーマ作り直しで消えた runtime の権限を migrate の GRANT で戻す → `payload_refresh` を空にする。
- マスク(12.7、`mask.sql`): `users` の `email` を ID から作る `user-<id>@aramakisai.invalid` に、パスワードのハッシュとソルト・パスワード再設定トークンを NULL に、外部 IdP の ID(現行 `authentik_sub`、S-2 で追加される列を含む)を NULL に置き換える。`invite_error` は NULL にする(SMTP の失敗理由に宛先アドレスが含まれうるため)。ログインセッションの表(`users_sessions` 等)は空にする。適用前に `users` の列一覧を期待値と比較し、未知の列があれば中止する(列の追加は Revalidation Trigger)。
- ステージング CMS は更新中も動いているが、`payload_staging` への書き込みは `pg_restore` の完了まで不完全になる。共有環境の利用者へ事前に告知する(Runbook)。
- 失敗時: `payload_refresh` を空にする手順を必ず実行する。`payload_staging` が中途半端な場合は再実行で回復する。

**Contracts**: Batch [x]

#### OperatorAccess
| Field | Detail |
|-------|--------|
| Intent | 運用者が自身の GCP 権限だけで DB に入り、Google ログイン障害時も CMS を操作できる |
| Requirements | 5.8, 11.1, 11.2, 11.3 |

- `scripts/cms-db/connect.sh`: 運用者本人の ADC (`gcloud auth application-default login`)で Auth Proxy を `--auto-iam-authn` で起動し、IAM グループ認証のユーザー(本人のアカウント)で psql を開く。シークレットが要るスクリプトは `gcloud secrets versions access` で env に渡す(5.8)。
- Google ログイン障害時(11.2): 同じ経路で `payload` に入り、Runbook の SQL 手順で `users` のロール変更・アカウント作成を行う。運用者グループは owner ロール(`cms-prod-migrator`)に所属するため DML ができる。
- 11.3: IAM グループ認証のログインは `cloudsql.instances.login` と DB 側のグループ登録が必要で、どちらも運用者グループにしか与えない。
- 11.1: 実行委員の緊急用ローカルアカウントを作らず、`CMS_BREAKGLASS_*` 等の資格情報を保管しない。web の `docs/cms-operations.md` の緊急用アカウントの記述は 5.13 で置き換える。
- 制約: SQL での操作は Payload の hook・検証を通らない。Runbook の SQL は対象列を明示し、変更前後の SELECT を含める。

**Contracts**: Batch [x]

### 移行

#### DbMigration / MediaMigration
| Field | Detail |
|-------|--------|
| Intent | 停止を伴う一回限りの本番移行 |
| Requirements | 7.2, 7.3, 7.5, 9.1, 9.2, 9.3, 9.4, 9.5, 9.6 |

##### Batch / Job Contract
- 開始条件: P4 のリハーサルが成功、S-3 の SMTP と S-4 のジョブ実行が Cloud Run 上の CMS で使える状態。
- 手順(9.2〜9.4): GitOps のコミットで `cms`・`cms-worker` を replicas 0 にして書き込みを止める → CNPG の `payload` DB を `make kubectl` の exec で `pg_dump --format=custom` → 運用者の手元から `connect.sh` 経由で `payload` へ `pg_restore --no-owner --no-privileges --exit-on-error --single-transaction --role=<cms-prod-migrator の DB ユーザー>` → 全テーブルの行数を移行元と比較(9.3)→ メディアを同期 → 本番の migrate ジョブを実行(GRANT・ANALYZE を含む)→ `cms-prod` をデプロイ → DNS 切替 → マネージド証明書の発行を待つ → 確認。
- メディア(7.2・7.3): Hetzner Object Storage の `payload-uploads/` 配下を、`parking-snapshots/` を除き同じキーで R2 へコピーし、オブジェクト数とサイズの合計を比較する。移行前に存在した media の ID を数件選び、`/api/media/serve/<id>/original` が同じファイル(ハッシュ一致)を返すことを確認する(7.5)。
- 停止時間: 旧 CMS の停止から証明書の発行までは CMS が全面停止する。証明書の発行は DNS 切替後に始まり、公式には通常約 15 分・最長 24 時間。V-3 で計測した発行時間とリハーサル(P4)の所要時間から停止時間帯を見積もり、事前に告知する。
- 証明書の待機上限: V-3 の発行時間をもとに上限を決めて Runbook に書く。上限を超えても発行されなければ、DNS を Tunnel に戻し、`cms`・`cms-worker` の replicas を戻すコミットで旧 CMS を再開する(この時点では Cloud SQL への書き込みは無い)。
- 切り戻し(9.5): 復元・確認が失敗したら DNS は Tunnel のまま、`cms`・`cms-worker` の replicas を戻すコミットで再開する。DNS 切替後に問題が出た場合も DNS を Tunnel に戻せば旧 CMS に戻るが、切替後に Cloud SQL へ書かれたデータは旧 DB に無い(Runbook に判断基準を書く)。
- 期限(9.6): P5 は 2027 年度の年度切替より前、かつ 2027-03-31 まで。CMS 以外の Infisical 移行(P7)を待たない。

**Contracts**: Batch [x]

## Data Models

### Domain Model
- データの所有: `payload` は CMS(web が定義するスキーマ)。本 spec が持つのはデータベース・ロール・接続権限とマスク定義だけ。
- 不変条件: (1) ステージングのロールは `payload` に CONNECT を持たない。(2) マスク前の `users` は `payload` と `payload_refresh` にしか存在しない。(3) 実行時の CMS は DML だけを持ち、DDL は migrator だけが行う。

### Physical Data Model
- `payload`・`payload_staging`: スキーマ `public`、オブジェクトの owner は各 migrator。`DEFAULT PRIVILEGES FOR ROLE <migrator>` で runtime に DML、本番は reader に SELECT。
- `payload_refresh`: 作業時以外は空(`public` スキーマのみ)。
- R2 のキー: メディアは `payload-uploads/<既存のキー>`(移行元と同じ)。エクスポートは `payload/<UTC 日時>.dump`。

## Error Handling

### Error Strategy
| 事象 | 検知 | 動作 |
|------|------|------|
| migrate・GRANT・ANALYZE の失敗 | ジョブの終了コード、`--wait` | デプロイを止め、トラフィックは現行のまま(10.5) |
| 新リビジョンの readiness 失敗 | Cloud Run | トラフィックを移さない。CI は失敗 |
| 接続数の上限 | PostgreSQL のエラー | 最大インスタンス数で増加を抑える(3.6)。予算表の見直し |
| エクスポートの失敗 | Actions の失敗 | 実行ログに残す(4.4)。通知は S-5 |
| ステージング更新の失敗 | Actions の失敗 | `payload_refresh` を空にする。再実行で回復 |
| マスクの列検査の不一致 | `mask.sql` | 中止(fail closed) |
| 証明書の発行・更新の失敗 | ドメインマッピングの状態 | V-3 の分岐(LB への切替) |
| 移行中の復元・行数の不一致 | 手順内の確認 | 移行元を再開(9.5) |

### Monitoring
- 本 spec では Cloud Logging の既定(Cloud Run・ジョブ・Cloud SQL のログ)と Actions の実行ログを使う。アラートと uptime check は S-5 が本 spec のサービス・インスタンスを対象に作る。

## Testing Strategy

- **Terraform**: `terraform plan` で、(1) 個人アカウントへの IAM 付与が無い、(2) ステージング系 SA が本番のシークレット・サービス・ジョブに権限を持たない、(3) Always Use HTTPS の変更が 1 キーだけ、を確認する。
- **権限の分離(実測)**: ステージングの runtime・migrator で `payload` への接続が拒否される、ステージングの R2 キーで本番バケットへの書き込みが拒否される、`cms-staging-deployer` で `cms-prod` の更新が拒否される、`cms-prod-deploy` のプールに PR の実行からトークン交換できない。通るべき経路(本番デプロイ、運用者の手元接続、プレビュー Worker のサービストークン、人の Access ログイン)も実測する。
- **デプロイ**: ステージングで (1) 正常なマイグレーション、(2) 失敗するマイグレーション(トラフィックが移らない)、(3) readiness が失敗するイメージ、(4) 連続した 2 件のデプロイの直列化、(5) `update-traffic` でのロールバック、を確認する。
- **データ**: リハーサル(P4)で行数の一致と復元時間を測る。エクスポートを空の PostgreSQL 16 へ復元する。ステージング更新後に `users` のマスク対象列にマスク前の値が残っていないことを SQL で確認する。
- **公開経路**: cms-dev で証明書の発行(V-3)、HTTP→HTTPS の転送(cms・cms-dev 以外のホストで 301、cms・cms-dev は Google 側で HTTPS へ)、Cloudflare を経由しない要求が cms-dev で 403 になること、切替後の `/api/media/` のキャッシュヒットとログイン POST の rate limit(6.6・6.7)、応答時間(6.8)。

## Security Considerations
- 長期鍵なし: GitHub からはすべて WIF。SA キーは発行しない(10.1)。
- 公開リポジトリ: Actions のログにデータ・値を出さない。`get-secretmanager-secrets` のマスクは行単位のため、複数行の値は 1 行ずつ長さを確認するか、ファイル経由で渡す。
- Cloudflare を経由しない到達: ステージングは JWT 検証で止める。本番はログイン rate limit(G-6)を迂回されうる。この経路の制限は Payload の既定のアカウント単位ロック(5 回失敗で 10 分)だけとして受け入れる。LB と Cloud Armor は費用のため使わない。
- PR からのステージングデプロイは PR の作成者がステージングの範囲で任意の操作をできる前提で設計している(12.9 の分離が防御線)。

## Performance & Scalability
- ConnectionBudget の表に従う。最大インスタンス数は V-5 の後に確定する。
- コールドスタート: min 0 のため、最初の要求はインスタンス起動を待つ。startup CPU boost を有効にする。公開 JSON とメディアは Cloudflare のキャッシュで吸収する。
- 費用(すべて仮): 本番は月約 $15〜17、ステージングの増分は月数ドル(出典 https://cloud.google.com/sql/pricing 、 https://cloud.google.com/run/pricing)。Secret Manager はアクティブなバージョン 1 つあたり月 $0.06(無料枠 6)。LB に切り替える場合は転送ルール $0.025/h が加わる。

## Migration Strategy

| 段階 | 内容 | 完了の確認 | 戻し方 |
|------|------|-----------|--------|
| P0 | Terraform 外の前提: 運用者グループ作成、組織の projectCreator と課金の billing.user を初回 apply の実行者へ付与、運用者グループへ組織の organizationViewer と課金の billing.viewer を付与、V-0 のトークン権限追加 | 権限の確認 | 付与を外す |
| P1 | `infisical run` のまま Terraform で GCP の基盤(プロジェクト・SQL・SA・WIF・シークレットの器・R2・Access)を作る | plan/apply | `terraform destroy -target`(本番に影響なし) |
| P2 | シークレットの値を登録し、Terraform を TerraformSecretInputs へ切り替える(以後 `infisical run` を使わない) | `infisical run` なしで plan の差分が無い | provider 設定を戻す |
| P3 | HttpsRedirect(V-0)、ステージング(cms-dev、DB bootstrap、PR デプロイ、更新、frontend の参照先)、V-1〜V-5 | 各検証の判定基準 | ステージングのみで本番に影響なし |
| P4 | 移行のリハーサル: CNPG のダンプを未使用の本番 DB `payload` へ復元し、行数比較・migrate ジョブ・メディアの同期を P5 と同じ手順で行う。終わったら `payload` を空にする | 手順と所要時間の記録 | `payload` を空にする |
| P5 | 本番切替(DbMigration) | 行数一致・メディア検証・主要画面の確認 | DbMigration の切り戻し |
| P6 | 応答時間の実測と記録(6.8)、Tunnel の `cms` ingress と `gitops/manifests/prod/cms*` の削除 | 記録 | 問題があれば LB へ(6.9) |
| P7 | 残る Infisical 利用箇所の移行と、終了条件の成立後に Infisical を終了(5.12・5.13) | GitHub Secrets と HCP Terraform 変数の削除 | — |

- P4 のマスク前データは本番 DB にしか入れない(ステージングには入れない)。
- P5 の前に S-3・S-4 の完了を確認する。未完了で切り替えると招待メールと purge が止まる。

## 設計確定前の実機検証

以下は GCP・Cloudflare のリソース作成や本番設定の変更を伴うため、本設計の作成では実施していない。結果によって設計が分岐する。

| ID | 検証内容 | 必要なリソース・操作 | 判定基準 | 結果ごとの設計 |
|----|----------|----------------------|----------|----------------|
| V-0 | Single Redirect の作成と Always Use HTTPS の Terraform 管理 | Terraform 用 Cloudflare トークンへ Zone > Single Redirect > Edit を追加(本番トークンの権限変更、ダッシュボード操作)。`cloudflare_zone_settings_override` の plan | entrypoint の GET が成功する。plan が `always_use_https` 以外を変更しない。apply 後に cms・cms-dev 以外の HTTP が 301 で HTTPS へ転送される | 成功: 本設計どおり。トークンに権限を足しても作成できない: 6.4 を満たせないため停止してユーザーに報告。plan が他の設定を書き戻す: Always Use HTTPS は Terraform 管理外とし、ダッシュボードで変更して tech.md に記録 |
| V-1 | 運用者グループのロールへ SET ROLE して bootstrap.sql を実行でき、migrator SA を DB owner にして migrate と GRANT ができるか | Cloud SQL インスタンス(本番用を作成、課金開始)、試験用データベース、SA 2 つ | 運用者グループのロールへ SET ROLE して bootstrap.sql を実行できる。migrator SA で `payload migrate` が成功し、作られた表に runtime SA が DML できる。staging の SA が `payload` に接続できない | 成功: 本設計どおり。owner 変更の拒否はグループロールへの SET ROLE で解消する |
| V-2 | Access 保護下の cms-dev のメディアを、プレビュー(workers.dev)と dev のブラウザから表示できるか。サービストークンでの要求に `Cf-Access-Jwt-Assertion` が付くか | cms-dev 一式(ステージングの Cloud Run・ドメインマッピング・Access アプリ・サービストークン)、Chrome・Safari・Firefox の実ブラウザ | 各ブラウザでプレビュー・dev のページの CMS 画像が表示される(Access ログイン済みの状態、cms-dev へ直接アクセスしていない状態の両方)。サービストークンの要求でヘッダが付き JWT 検証を通る | 表示できる: `<img>` で直接読む。どれかで表示できない: FrontendStagingAccess の中継方式。ヘッダが付かない: サービストークンの要求を JWT 検証の対象から外す方式は 12.12 に反するため、停止してユーザーに報告 |
| V-3 | proxied・Always Use HTTPS オフのまま、cms-dev のマネージド証明書が発行されるか | cms-dev のドメインマッピングと DNS(V-0 の後) | 24 時間以内に証明書が発行され、Cloudflare 経由で HTTPS が通る。DNS 作成から発行までの時間を記録する(P5 の停止時間と待機上限の根拠)。更新は発行から有効期限前の更新時期に再確認する(Runbook に確認日を記録) | 発行される: 本番も同じ構成。発行されない(2026-12-20 実測: 約 18 時間未発行、検証要求が Access の 301/302 と origin の 525 で届かない): CertChallengePath を加えて cms-dev で再検証する。それでも発行されなければ公開経路を LB(6.9 の構成)に変える(費用 $0.025/h が加わる)。proxied をやめる案は採らない |
| V-4 | `@aws-sdk/client-s3` 3.1118 の既定 checksum で R2 へのアップロード・取得が通るか | ステージングの R2 とステージング CMS | 管理画面からの画像アップロードと表示、削除が成功する | 通る: 変更なし。失敗する: aramakisai-web の S3 クライアントに `WHEN_REQUIRED` を設定 |
| V-5 | `max_connections` と予約接続の実測 | Cloud SQL インスタンス(V-1 と同じ) | `pg_settings` の `max_connections`・`superuser_reserved_connections`・`reserved_connections` を記録 | ConnectionBudget の表と `cms-prod` の最大インスタンス数を確定 |
| V-6 | Terraform の実行者(運用者の ADC)でドメイン所有確認ができるか | `google_site_verification_web_resource` の apply | 確認済みになり、ドメインマッピングを作れる | できない: Search Console で手動確認し、tech.md に Terraform 外の手順として記録 |
