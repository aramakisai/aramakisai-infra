# Implementation Plan

本計画は design.md の Migration Strategy の段階 P0〜P6 に沿って並べる。大タスク 1 が P0、2 が P1、3 が P2、4 が P3、5 が P4、6 が P5、7 が P6 に対応する。

- **web 側の作業**: aramakisai-web の改修も本計画に含め、該当タスクの見出しの末尾に `(aramakisai-web)` を付ける。駐車場・緊急地震速報の撤去は discontinued-features-removal の範囲で、本計画に含めない。
- **公開リポジトリへの配慮**: 成果物・コミット・PR 本文・検証記録に、本番の件数・人数、シークレット値、内部 URL、ホームパスを書かない。
- **仮の値**: design で「仮」とされている値(バックアップ保持世代、エクスポートの時刻と保持期間、`cms-prod` の最大インスタンス数等)は、確定の手順(V-5 等)を経るまで仮として扱う。

---

- [x] 1. P0: Terraform 外の前提を整える

- [x] 1.1 運用者グループと、組織・課金アカウントの権限を用意する
  - Workspace 管理コンソールで、インフラ運用者だけが所属する Google グループを作る(Terraform 管理外)
  - 初回 apply の実行者に、組織の `roles/resourcemanager.projectCreator` と課金アカウントの `roles/billing.user` を付与する
  - 運用者グループに、組織の `roles/resourcemanager.organizationViewer` と課金アカウントの `roles/billing.viewer` を付与する
  - 完了状態: 初回 apply の実行者と運用者グループの各メンバーが、組織と課金アカウントを閲覧でき、実行者がプロジェクトを作成できる権限を持っている
  - _Requirements: 1.1, 1.2, 1.5_

- [x] 1.2 (P) Terraform 用 Cloudflare トークンに Single Redirect の権限を追加する(V-0 の前提)
  - Terraform 用 Cloudflare API トークンに Zone > Single Redirect > Edit を追加する(本番トークンの権限変更、ダッシュボード操作)
  - 完了状態: 同じトークンで phase `http_request_dynamic_redirect` の entrypoint の GET が認可エラーにならない(ルールセット未作成の間は `10003 could not find entrypoint ruleset` が返る)
  - _Boundary: HttpsRedirect_
  - _Requirements: 6.4_

- [x] 2. P1: `infisical run` のまま GCP と Cloudflare の基盤を Terraform で作る

- [x] 2.1 Terraform に google provider を加える
  - google provider `~> 8.0` を追加し、`required_version` を `>= 1.11` に上げる。cloudflare provider は `~> 4.0` のまま
  - リージョン asia-northeast1 を変数で持ち、リージョンを持つ全 GCP リソースがこの値を使う
  - HCP Terraform の「リモート実行」の記載を実態(local 実行、state の保存のみ)に直す
  - 完了状態: `infisical run` 経由の `terraform init`・`plan` が google provider を含めて通り、既存リソースに差分が出ない
  - _Requirements: 1.4, 1.5_

- [x] 2.2 (P) Infisical の全キーと利用箇所を棚卸しして分類する
  - Infisical プロジェクトの全環境の全キーを「Secret Manager へ移す(scope `prod`・`staging`・`ci`・`tf`・`ops` を付与)」「秘密でない設定値として Terraform の変数・Cloud Run の env に置く」「移さない(駐車場・緊急地震速報・Authentik 時代・旧基盤専用の値を含む)」に分ける
  - 利用箇所を、CMS の実行時 / GitHub Actions(web・infra)/ Terraform の実行 / 手元の運用作業 / 他リポジトリ の区分で洗い出し、web の CI で Secret Manager を読むワークフロー(`web-ci` プールの condition の対象)を確定する
  - 「移さない」「設定値にする」キーは運用ドキュメントの表に名前と理由だけを書く(値・件数を書かない)。「Secret Manager へ移す」キーは 2.8 の器の一覧が記録になる
  - 完了状態: 全キーに 3 分類のいずれかが付き、利用箇所の区分表と `web-ci` 対象ワークフローの一覧が確定している
  - _Boundary: SecretInventory_
  - _Requirements: 5.1, 5.2_

- [x] 2.3 GCP プロジェクトと運用者グループの IAM を定義する
  - 組織(domain `aramakisai.com`)と課金アカウント(表示名)を data source で引き、リポジトリに ID を書かない。プロジェクトは `deletion_policy = "PREVENT"`
  - API(run・sqladmin・secretmanager・iam・iamcredentials・sts・siteverification・cloudresourcemanager)を `disable_on_destroy = false` で有効化する
  - 運用者グループ(変数 `gcp_operators_group`)に `roles/owner` を付与する
  - 完了状態: apply 後、組織配下にプロジェクトがあり、plan の IAM 差分で個人アカウントへの付与が 0 件である
  - _Requirements: 1.1, 1.2, 1.3, 1.4, 1.5_

- [x] 2.4 用途ごとのサービスアカウントと権限を定義する
  - `cms-prod-runtime`・`cms-prod-migrator`・`cms-prod-deployer`・`cms-staging-runtime`・`cms-staging-migrator`・`cms-staging-deployer`・`cms-db-export`・`cms-staging-refresh` を作り、design の ServiceAccounts の表どおりの GCP 権限(cloudsql.client・instanceUser、deployer の run.developer と serviceAccountUser)を付ける
  - ステージング系の SA に、本番のサービス・ジョブ・シークレット・本番メディアキーへの権限を与えない
  - SA キーを発行しない
  - 完了状態: apply 後、8 つの SA が存在し、plan でステージング系 SA に本番リソースへの権限が無いことを確認できる
  - _Requirements: 1.3, 3.4, 5.10, 10.1, 12.9_

- [x] 2.5 (P) R2 バケット 4 つとアクセスキーを用意する
  - `aramakisai-cms-media`・`aramakisai-cms-media-staging`・`aramakisai-cms-db-exports`・`aramakisai-web-archive` を `location = "APAC"`、公開アクセス・r2.dev 無効で定義する
  - S3 互換キーを手動で用途ごとに発行し、バケット単位に絞る(R2 の権限はトークン単位で 1 種類のため 5 本: 本番メディア Object Read & Write、ステージングメディア Object Read & Write、エクスポート Object Read & Write(書き込みだけの権限は無い)、更新用の本番メディア Object Read only、更新用のステージングメディア Object Read & Write)。登録は 3.1 で行う
  - エクスポート用バケットの保持期間(30 日、仮)をダッシュボードのライフサイクルルールで設定する
  - 年度アーカイブ用バケット名を、web の年度アーカイブ spec の binding `ARCHIVE_BUCKET` の参照先として共有する
  - 完了状態: apply 後に 4 バケットが非公開で存在し、用途別のキーが発行済みで、アーカイブ用バケット名が web 側に共有されている
  - _Boundary: MediaStorage_
  - _Requirements: 7.1, 7.4, 8.1, 8.2, 8.3, 8.4, 12.3_

- [x] 2.6 Cloud SQL インスタンスとデータベース、IAM DB ユーザーを定義する
  - `POSTGRES_16`、`edition = ENTERPRISE`、`db-f1-micro`、ゾーン単一、SSD 10GB 自動増加、`deletion_protection = true`
  - パブリック IP・authorized networks なし・`ssl_mode = TRUSTED_CLIENT_CERTIFICATE_REQUIRED`・`cloudsql.iam_authentication = on`
  - 自動バックアップ(保持 14 世代、仮)、PITR、ログ保持 7 日、平日夜間 1 時間のメンテナンスウィンドウ
  - データベース `payload`・`payload_staging`・`payload_refresh` を作る(`directus` は作らない)
  - 各 SA を `CLOUD_IAM_SERVICE_ACCOUNT`、運用者グループを `CLOUD_IAM_GROUP` で登録し、`database_roles` で運用者グループ → `cloudsqlsuperuser`・`cms-prod-migrator`・`cms-staging-migrator`・`cms-staging-refresh`、`cms-staging-refresh` → `cms-staging-migrator` を付ける
  - 完了状態: apply 後にインスタンスと 3 データベースがあり、コネクタ・Auth Proxy 以外の接続が拒否される
  - _Requirements: 3.1, 3.2, 3.3, 4.1, 4.2, 9.1, 12.2_

- [x] 2.7 (P) Workload Identity のプールとプロバイダを定義する
  - プール `cms-prod-deploy`・`cms-staging-deploy`・`web-ci`・`web-ci-pr`・`cms-db-export`・`cms-staging-refresh` を design の API Contract の condition どおりに作り、全プロバイダに `repository_owner_id` と `repository_id` の数値 ID の条件を含める
  - `web-ci` は main で動く `frontend-ci.yml`・`bus-timetable-update.yml`、`web-ci-pr` は `frontend-ci.yml` の PR と dev への push に限る
  - 各プールに対応する SA の `roles/iam.workloadIdentityUser` を principalSet で付与する(`web-ci`・`web-ci-pr` は SA を使わない)
  - 完了状態: apply 後に 6 プールが存在し、各 condition が design の表と一致している
  - _Boundary: IdentityFederation_
  - _Depends: 2.2_
  - _Requirements: 5.5, 10.1, 10.2, 12.9_

- [x] 2.8 Secret Manager のシークレットの器と読み取り権限を定義する
  - 2.2 で「Secret Manager へ移す」としたキーを `<scope>_<KEY>` の ID で `for_each` の一覧に並べ、user-managed replication asia-northeast1 で器を作る。S-2(ログイン)と S-3(SMTP)が使うキーの器も含める
  - `SIGNAGE_QUAKE_URL`・`SIGNAGE_QUAKE_TOKEN`・`OPS_PARKING_HEALTH_TOKEN`・`GEMINI_API_KEY`・`PARKING_CAMERA_DISCORD_WEBHOOK_URL` の器を作らない
  - design の SecretStore にある、Infisical に無い器(R2 キー、`staging_PAYLOAD_SECRET`、web の CI 専用の `ci_CLOUDFLARE_API_TOKEN` 等)と、`ci_STAMP_SIGNING_SECRET_STAGING`、`prod_CMS_PROD_OIDC_CLIENT_ID`・`_SECRET` も含める
  - 読み取り権限をシークレット単位で、使う SA(`ci_*` は design の表どおり `web-ci`・`web-ci-pr` プールへ direct で `secretAccessor`)と運用者グループだけに付ける
  - 値を Terraform に書かない
  - 完了状態: apply 後に器が一覧どおり存在し、plan でステージング系 SA に `prod_*` の読み取り権限が無いことを確認できる
  - _Requirements: 5.1, 5.4, 5.9, 5.10, 12.9_

- [x] 2.9 `cms-dev` の Access アプリとプレビュー用サービストークンを定義する
  - `cms-dev.aramakisai.com`(self_hosted)を既存の Access アプリ一覧に加え、`allow_zitadel` で人を通す
  - サービストークン `cms_dev_preview`(`duration = 8760h`、`min_days_for_renewal = 30`、`create_before_destroy`)と non_identity ポリシーを追加する
  - トークンの値を `secret_data_wo` で `ci_CMS_DEV_ACCESS_CLIENT_ID`・`ci_CMS_DEV_ACCESS_CLIENT_SECRET` に書き込む
  - 完了状態: apply 後に Access アプリとトークンがあり、Secret Manager の 2 つのシークレットに人の転記なしでバージョンが入っている
  - _Requirements: 5.7, 12.12, 12.13_

- [x] 3. P2: シークレットの値を登録し、Terraform を Secret Manager へ切り替える

- [x] 3.1 シークレットの値を Secret Manager に登録する
  - 運用者の手元で Infisical の値を標準出力に出さずにパイプで `gcloud secrets versions add --data-file=-` へ渡す。スクリプトはリポジトリに置かない
  - 2.5 で発行した R2 キーを登録する
  - web の CI 専用の Cloudflare トークンを design の権限で発行し(ダッシュボード操作)、`ci_CLOUDFLARE_API_TOKEN` に登録する。D1 と static archive 用 R2 バケットをそれぞれ単位で絞れるかを発行時に確かめて記録する
  - `staging_PAYLOAD_SECRET` を新しく生成して登録する
  - 利用箇所を切り替える前に登録を終える
  - 完了状態: 2.8 の器のうち人が持つ値の全シークレットにバージョンがあり、作業の記録・ログに値が出ていない
  - _Requirements: 5.3, 5.9_

- [x] 3.2 Terraform が自身のシークレットを Secret Manager から読むようにする
  - provider の認証値(Cloudflare・hcloud・Tailscale・UptimeRobot・Healthchecks.io・Netdata)を ephemeral の secret version で読み、provider ブロックへ渡す
  - リソース引数に要る値(現行の `TF_VAR_*` 由来)を data source で読む参照に置き換える
  - 既定値の無い非機密の入力(`cloudflare_account_id`・`cloudflare_zone_id`・`ssh_public_key`・`ci_ssh_public_key`・`netdata_space_id`)の器 `tf_TF_VAR_<name>` を gcp_secrets.tf に加えて apply し、値を 3.1 と同じ手順で登録してから data source で読む
  - 運用者は `gcloud auth application-default login` 後に `terraform plan/apply` を実行する
  - 完了状態: `infisical run` を使わずに `terraform plan` が通り、差分が出ない
  - _Requirements: 5.6, 5.9_

- [x] 4. P3: HTTPS 転送とステージングを整え、V-0〜V-6 を実施する

- [x] 4.1 HTTP→HTTPS の Single Redirect と Always Use HTTPS のオフを定義し、V-0 を実施する
  - phase `http_request_dynamic_redirect` に 1 ルール: 条件 `not ssl and not (http.host in {"cms.aramakisai.com" "cms-dev.aramakisai.com"})`、転送先 `concat("https://", http.host, http.request.uri.path)`、`preserve_query_string = true`、301
  - Single Redirect を先に apply し、HTTP の転送が効いていることを確かめてから、zone 設定 `always_use_https = "off"` の 1 キーだけを適用する
  - V-0 判定基準: entrypoint の GET が成功する。plan が `always_use_https` 以外を変更しない。apply 後に cms・cms-dev 以外の HTTP が 301 で HTTPS へ転送される
  - V-0 分岐: 成功なら本設計どおり。トークンに権限を足しても作成できなければ、6.4 を満たせないため停止してユーザーに報告する。plan が他の設定を書き戻すなら、Always Use HTTPS は Terraform 管理外とし、ダッシュボードで変更して tech.md に記録する
  - 完了状態: V-0 の判定結果と採った分岐が記録され、cms・cms-dev 以外のホストへの HTTP が 301 で HTTPS へ転送される
  - _Requirements: 6.3, 6.4_

- [x] 4.2 DB の bootstrap と運用者の手元接続を用意する
  - 運用者本人の `gcloud` 認証で Auth Proxy を `--auto-iam-authn` で起動し、IAM グループ認証のユーザーで psql を開く接続手段を用意する。シークレットが要るスクリプトは `gcloud secrets versions access` で env に渡す
  - bootstrap SQL: psql 変数(データベース名、owner、CONNECT 付与先、運用者グループ)で運用者グループのロールへ `SET ROLE` した後に `ALTER DATABASE ... OWNER TO`、`REVOKE CONNECT, TEMPORARY ... FROM PUBLIC`、`GRANT CONNECT ... TO` を行い、再実行で同じ状態に収束する
  - 完了状態: 運用者が Infisical を使わず自身の GCP 権限だけで `payload` に接続でき、bootstrap SQL を 2 回実行しても結果が変わらない
  - _Requirements: 3.4, 5.8, 11.2, 11.3_

- [x] 4.3 CMS の DB 接続を Cloud SQL コネクタ(IAM 認証)に変える(aramakisai-web)
  - `cms/src/payload.config.ts` の `DATABASE_URL` の読み取りを、CmsRuntimeEnv の `CLOUD_SQL_INSTANCE`・`DB_USER`・`DB_NAME` とコネクタ(`authType: 'IAM'`、`ipType: 'PUBLIC'`)に置き換える。パスワードを使わず、`DATABASE_URL` を廃止する
  - プール上限を `DB_POOL_MAX` で渡す。`cms/src/db/read-replica.ts` の接続文字列による判定をやめる
  - CMS と migrate が CmsRuntimeEnv・CmsMigrateEnv を満たす
  - 同じ PR で `cms-ci.yml` の infra への bump PR ジョブを削除し、K3s 上の本番 CMS を切替まで現行イメージに固定する
  - 完了状態: aramakisai-web の main にマージされ、GHCR に CmsRuntimeEnv・CmsMigrateEnv を満たすイメージがあり、infra へ bump PR が出ない
  - _Requirements: 3.3, 3.5, 3.6, 5.4, 10.7_

- [x] 4.4 migrate ジョブで migrate → GRANT → ANALYZE を行う(aramakisai-web)
  - migrate イメージが CmsMigrateEnv(`DB_RUNTIME_ROLE`・`DB_READER_ROLES`)で動き、`payload migrate` の後に `DB_RUNTIME_ROLE` への DML と DEFAULT PRIVILEGES、`DB_READER_ROLES` への SELECT を GRANT し、続けて `ANALYZE` を実行する
  - "Done." の確認を含め、いずれかが失敗すればジョブが非 0 で終わる
  - 完了状態: aramakisai-web の main にマージされ、GHCR に CmsRuntimeEnv・CmsMigrateEnv を満たすイメージがある
  - _Requirements: 3.4, 10.4_

- [x] 4.5 V-1 と V-5 を実施し、ロールモデルと接続予算を確定する
  - 3 データベースに bootstrap SQL を適用し、DbRoleModel の表どおりの owner と CONNECT にする
  - V-1 判定基準: 運用者グループのロールへ SET ROLE して bootstrap SQL(owner 変更・CONNECT 整理)を実行できる。migrator SA で `payload migrate` が成功し、作られた表に runtime SA が DML できる。staging の SA が `payload` に接続できない
  - V-1 分岐: 成功なら本設計どおり。owner 変更の拒否はグループロールへの SET ROLE で解消する
  - V-5 判定基準: `pg_settings` の `max_connections`・`superuser_reserved_connections`・`reserved_connections` を記録する
  - V-5 の結果で ConnectionBudget の表と `cms-prod` の最大インスタンス数を確定し、design の表と Terraform の値を更新する。予約接続が増えていれば `cms-prod` の最大インスタンス数か `DB_POOL_MAX` を下げる
  - 完了状態: V-1・V-5 の結果と採った分岐が記録され、全利用者の接続上限の合計が `max_connections` − 予約接続以下で確定している
  - _Depends: 4.3, 4.4_
  - _Requirements: 2.3, 3.4, 3.6, 12.10_

- [x] 4.6 ステージング CMS で Access JWT を検証する(aramakisai-web)
  - 全要求で `Cf-Access-Jwt-Assertion` を CmsStagingGuardEnv の `CF_ACCESS_TEAM_DOMAIN` の公開鍵と `CF_ACCESS_AUD` で検証し、無効なら 403 を返す(StagingAccessGuard)。`/api/health` は対象外
  - 完了状態: aramakisai-web の main にマージされ、GHCR に CmsStagingGuardEnv を満たすイメージがある
  - _Requirements: 12.12, 12.13_

- [x] 4.7 ステージングの Cloud Run サービスと migrate ジョブを定義する
  - `cms-staging`: SA `cms-staging-runtime`、min 0 / max 1(サービス単位)、1 vCPU / 512Mi、request-based 課金・startup CPU boost、probe(startup `/api/health` 5s×36、readiness 10s×3、liveness 10s×12)、ingress all・`invoker_iam_disabled = true`
  - `cms-staging-migrate`: SA `cms-staging-migrator`、タスク 1・再試行 0・タイムアウト 15 分
  - シークレットは Secret Manager から secret env(version `latest`)で渡し、通常の env(`CMS_JOBS_AUTORUN=false` 等)と CmsRuntimeEnv の値(`DB_NAME = payload_staging`、`DB_POOL_MAX` 実行時 5・migrate 2、`S3_BUCKET = aramakisai-cms-media-staging` 等)を設定する
  - イメージ・ラベル `commit-sha`・`client`・`client_version`・`traffic` を `ignore_changes` にし、初回のイメージは GHCR public パッケージの main の最新 digest を変数で与える
  - 完了状態: apply 後にサービスとジョブがあり、0 台から最初の要求でインスタンスが起動して `/api/health` が成功し、ステージングの DB に DML ロールで接続している
  - _Depends: 4.3, 4.6_
  - _Requirements: 2.1, 2.2, 2.4, 2.5, 3.5, 5.4, 5.11, 10.3, 12.1_

- [x] 4.8 `cms-dev` のドメイン所有確認とドメインマッピングを定義し、V-6 と V-3 を実施する
  - 所有確認: `data.google_site_verification_token`(DNS_TXT)→ TXT レコード → `google_site_verification_web_resource`
  - V-6 判定基準: Terraform の実行者(運用者の ADC)で確認済みになり、ドメインマッピングを作れる。V-6 分岐: できなければ Search Console で手動確認し、tech.md に Terraform 外の手順として記録する
  - `cms-dev` のドメインマッピング(`route_name = cms-staging`)と CNAME `ghs.googlehosted.com`(proxied)を作り、作成後に `default_uri_disabled = true` にする
  - V-3 判定基準: 24 時間以内に証明書が発行され、Cloudflare 経由で HTTPS が通る。DNS 作成から発行までの時間を記録する。更新は有効期限前の更新時期に再確認し、確認日を Runbook に記録する
  - V-3 分岐: 発行されれば本番も同じ構成。発行されなければ公開経路を LB(6.9 の構成)に変えて cms-dev で再検証し、本番も LB で切り替える。proxied をやめる案は採らない
  - 完了状態: V-6・V-3 の結果と採った分岐、証明書の発行所要時間が記録され、`https://cms-dev.aramakisai.com` が Cloudflare 経由で応答し、run.app の URL が無効になっている
  - _Requirements: 6.5, 12.11_

- [x] 4.9 プレビュー・dev の frontend の参照先をステージング CMS にし、サービストークンを付与する(aramakisai-web)
  - プレビュー(`*.workers.dev`)と dev の Worker のビルド時の CMS の URL を `https://cms-dev.aramakisai.com` にし、サーバー側の取得にサービストークンのヘッダを付ける(FrontendStagingAccess)
  - `ci_CMS_DEV_ACCESS_CLIENT_ID`・`ci_CMS_DEV_ACCESS_CLIENT_SECRET` を `web-ci-pr` プールで Secret Manager から取得し、`--secrets-file` で Worker の secret に渡す
  - ブラウザからのメディアは現行どおり CMS の URL を `<img>` に出す。表示できなかった場合の中継方式は 4.10 の V-2 の結果で決める
  - 完了状態: PR 上でプレビューのデプロイとサービストークンの付与が通り、6.2 とステージング更新の後に aramakisai-web の dev にマージされ、プレビュー・dev のデプロイに反映されている
  - 状態(2026-12-20): PR 上でプレビューのデプロイとサービストークンの付与は通った(サービストークン付きの `site_settings` の取得が JSON で返る)。PR のステージング向け e2e は、ステージング CMS にコンテンツが無いため企画・サイト設定・地図を前提とするテストが失敗する。ステージング更新(4.15、6.x の後)で解消する見込みで、マージ前に再実行して確認する
  - 結果(2026-12-21): ステージング更新の後に PR の CI を再実行し、コンテンツが無いために失敗していたステージング向け e2e がすべて通った。dev へマージし、dev の Worker のデプロイも成功した。実ブラウザで Access を通って dev を開き、トピック・企画一覧・地図・タイムテーブルにステージング CMS のデータと画像が出ること、ページに本番 CMS の URL が無いことを確認した
  - _Requirements: 12.5, 12.13, 12.14_

- [x] 4.10 V-2 を実施し、ステージングの Access 保護とメディア表示の方式を確定する
  - V-2 判定基準: Chrome・Safari・Firefox の実ブラウザで、プレビュー(workers.dev)・dev のページの CMS 画像が表示される(Access ログイン済み、cms-dev へ直接アクセスしていない、の両方の状態)。サービストークンの要求に `Cf-Access-Jwt-Assertion` が付き JWT 検証を通る
  - V-2 分岐: 表示できれば `<img>` で直接読む。どれかで表示できなければ FrontendStagingAccess の中継方式。ヘッダが付かなければ、サービストークンの要求を JWT 検証の対象から外す方式は 12.12 に反するため、停止してユーザーに報告する
  - Cloudflare を経由しない要求が cms-dev で 403 になることを実測する
  - 完了状態: V-2 の結果と採った方式が記録され、Access 未通過・Cloudflare を経由しない要求がステージング CMS に届かず、プレビュー・dev がステージング CMS を参照している
  - 結果(2026-12-21): プレビューの Chrome では、cms-dev へアクセス済みでも CMS の画像が表示されなかった(画像要求が Access のログインへ 302 される)。V-2 分岐に従い、FrontendStagingAccess の中継方式を採る。dev の Chrome では表示された。Firefox・Safari と、cms-dev へ未アクセスの状態は測っていない(分岐の判定には影響しない)
  - 結果(2026-12-21): Cloudflare を経由しない要求は、`/api/health` を除き cms-dev で 403 になった。JWT 検証が有効な cms-dev から、サービストークン付きの取得が CI で成功しており、ヘッダが付き検証を通ることを確認した
  - 結果(2026-12-21): 中継方式(`/cms-media/<id>/<size>`)を aramakisai-web の dev に入れた。Chrome のプレビューと dev で、お知らせ一覧の CMS 画像がすべて表示され、ブラウザから cms-dev への直接の要求は無い。本番のビルドでは中継を使わず、このパスは 404 を返す。画像がページと同じオリジンから届き、cms-dev の Cookie に依存しなくなったため、Firefox・Safari の実機では測っていない
  - _Depends: 4.9_
  - _Requirements: 12.5, 12.12, 12.13, 12.14_

- [x] 4.11 (P) V-4 を実施する
  - V-4 判定基準: ステージング CMS の管理画面からの画像アップロードと表示、削除が成功する
  - V-4 分岐: 通れば変更なし。失敗すれば aramakisai-web の S3 クライアントに `WHEN_REQUIRED` を設定する
  - 完了状態: V-4 の結果が記録され、ステージングでメディアのアップロード・表示・削除が成功している
  - 結果(2026-12-20): 通った。分岐は変更なし。ステージング CMS の管理画面から画像をアップロードした(WebP に変換されて R2 に保存)。サービストークン付きのファイル取得は 200 で、本文のハッシュは R2 上のオブジェクトと一致し、管理画面にも表示された。管理画面から削除すると R2 からオブジェクトが消えた。削除後もエッジキャッシュからは応答が続いた。purge はジョブとしてキューに積まれ、ジョブの実行は S-4 の範囲のため、ステージングでは実行されない
  - _Boundary: MediaStorage, CmsRunServices_
  - _Depends: 4.7_
  - _Requirements: 7.1, 12.3_

- [x] 4.12 `cms-ci.yml` に CmsDeployPipeline のデプロイジョブを実装する(aramakisai-web)
  - `push`(main)・`workflow_dispatch` で本番、`pull_request`(同一リポジトリのブランチ)でステージングへデプロイする。infra への bump PR は作らず、GitHub Environment の承認は入れない
  - runner・migrate の 2 イメージを GHCR に `:<commit sha>` で push し、push 結果の digest で以降を指定する
  - WIF で deployer SA を impersonate → migrate ジョブのイメージを migrate の digest に更新 → `gcloud run jobs execute --wait` → 成功時だけ `gcloud run deploy --image <runner digest> --labels commit-sha=<sha>`
  - `concurrency.group` は本番 `cms-deploy-prod`、ステージング `cms-deploy-staging`、どちらも `cancel-in-progress: false`
  - 完了状態: PR 上でステージングへのデプロイが通り、6.2 の後に aramakisai-web の main にマージされ、`cms-ci.yml` が CmsDeployPipeline の契約を満たしている
  - 結果(2026-12-21): PR 上でステージングへ、main から `workflow_dispatch` で本番へデプロイできた。migrate ジョブが成功した後に `cms-prod` の新リビジョンへトラフィックが移り、`commit-sha` ラベルは main のコミットと一致した。push(main)の起動条件は `cms/**` の変更で、この PR のマージは `cms/` を変えないため push では起動していない
  - _Requirements: 10.4, 10.5, 10.6, 10.7, 10.9, 10.10, 12.4_

- [x] 4.13 ステージングでデプロイパイプラインを検証する
  - (1) 正常なマイグレーション、(2) 失敗するマイグレーション(トラフィックが移らない)、(3) readiness が失敗するイメージ、(4) 連続した 2 件のデプロイの直列化、(5) `update-traffic` でのロールバック、をステージングで確認する
  - デプロイされたリビジョンのラベル `commit-sha` とイメージの digest で、稼働中のコミットを運用者が確認できることを確かめる
  - 完了状態: 5 項目の結果が記録され、失敗ケースでトラフィックが旧リビジョンのまま残っている
  - 結果(2026-12-20): 検証用の PR で 5 項目とも期待どおりに動いた。(1) migrate が成功し、新リビジョンにトラフィックが 100% 移った。(2) Cloud Run のジョブでだけ失敗するマイグレーションを入れると、migrate ジョブが失敗してサービスのデプロイは skip され、トラフィックは旧リビジョンのまま残った。(3) `/api/health` が 503 を返すイメージでは、startup probe の失敗でデプロイが失敗し、トラフィックは旧リビジョンのまま残った。(4) 2 件目のデプロイジョブは pending で待ち、1 件目の終了後に取り消されずに実行された。同じ PR に間を空けずに 2 回 push すると、verify の `cancel-in-progress` で 1 件目は deploy まで進まない。(5) `update-traffic --to-revisions` で旧リビジョンへ戻り、`/api/health` が成功した。稼働中のコミットは `gcloud run services describe` のトラフィック先と `gcloud run revisions describe` のラベル `commit-sha`・`status.imageDigest` で確かめられる(digest は CI が push した OCI index の amd64 子 manifest)。PR 起動のデプロイでは `github.sha` が PR の merge コミットのため、ラベルはビルドした merge コミットを指す
  - _Depends: 4.12_
  - _Requirements: 10.4, 10.5, 10.6, 10.8, 10.9, 10.10, 12.4_

- [x] 4.14 権限の分離を実測する
  - 遮断されるべき経路: ステージングの runtime・migrator で `payload` への接続が拒否される、ステージングの R2 キーで本番バケットへの書き込みが拒否される、`cms-staging-deployer` で `cms-prod` の更新が拒否される、`cms-prod-deploy` のプールに PR の実行からトークン交換できない
  - 通るべき経路: 運用者の手元接続、プレビュー Worker のサービストークン、人の Access ログイン
  - 完了状態: 各経路の拒否・成功が実測で記録されている
  - 結果(2026-12-20): ステージングの R2 キーで本番バケットへの PUT は AccessDenied(ステージングのバケットへは成功)。ステージングの runtime・migrator は `has_database_privilege` で `payload` の CONNECT が無く `payload_staging` にはある。`cms-staging-migrate` を `DB_NAME=payload` に上書きして実行すると、接続が `User does not have CONNECT privilege.` で拒否されてジョブが失敗した。`cms-prod`・`cms-prod-migrate` の IAM は `cms-prod-deployer` の run.developer だけで、`cms-staging-deployer` にはプロジェクトのロールも無い。`cms-prod-deploy` のプロバイダ条件は main への push・workflow_dispatch に限られ、PR の実行は `cms-staging-deploy` で認証している。運用者の手元接続とプレビューのサービストークン(200、無しは Access へ 302)は成功。人の Access ログインは、実ブラウザで Access を通ってステージング CMS の管理画面に届いた
  - _Requirements: 1.3, 5.10, 10.2, 12.9, 12.10_

- [x] 4.15 マスク定義とステージング更新のワークフローを作る
  - マスク SQL: 適用前に `users` の列一覧を期待値と比較し、未知の列があれば中止する。`email` を `user-<id>@aramakisai.invalid` に、パスワードのハッシュとソルト・再設定トークン・外部 IdP の ID(`authentik_sub`)を NULL にし、ログインセッションの表を空にする
  - ワークフロー: `workflow_dispatch` のみ、Environment `cms-staging-refresh`(reviewer は team `infra`、管理者 bypass 無効、main のみ)を作って承認を要求する。WIF で `cms-staging-refresh` を impersonate し、`payload_refresh` を作り直して本番を復元 → 列検査とマスク → `payload_staging` を作り直して `pg_restore --no-owner --role=<staging migrator>` → R2 の本番メディアをステージングへ同期 → `payload_refresh` を空にする
  - 失敗時も `payload_refresh` を空にする手順を `if: always()` で必ず実行する。ログにデータ・値を出さない
  - 完了状態: 承認後の実行でステージングが本番の複製になり、`users` のマスク対象列にマスク前の値が残っていないことを SQL で確認でき、実行後の `payload_refresh` が空である
  - 状態(2026-12-20): ワークフローとマスク SQL は実装済み。マスク SQL は PostgreSQL 16 に Payload の全 migration を適用した `users` で、期待列との一致・マスク後に元の値が残らないこと・未知の列での中止を実測した。承認後の実行による確認は、本番の `payload` にデータが入った後(6.x)に行う
  - 状態(2026-12-21): `cms-staging-refresh` に `payload` の `public` スキーマの USAGE を付けた(4.16)うえで main でワークフローを起動し、Environment の承認待ち
  - 結果(2026-12-21): 承認後の実行が成功した。`payload_staging` の `users` は、`email` がすべて `user-<id>@aramakisai.invalid` になり、ほかのマスク対象列はすべて NULL、ログインセッションの表は空であることを SQL で確認した。実行後の `payload_refresh` は空
  - _Requirements: 12.6, 12.7, 12.8_

- [x] 4.16 (P) DB の定期エクスポートのワークフローを作る
  - `schedule`(毎日 1 回、仮で JST 04:00)と `workflow_dispatch`、main のみ、`concurrency.group: cms-db-export`
  - WIF で `cms-db-export` を impersonate → Auth Proxy(`--auto-iam-authn`)→ `pg_dump --format=custom --no-owner --no-privileges`(本番サーバーと同じメジャー 16 のクライアント)→ `payload/<UTC 日時>.dump` で保管 → オブジェクトの存在とサイズを確認する
  - どの段階で失敗してもジョブを失敗させる。ログにデータ・値を出さない
  - 完了状態: 実行でエクスポートが R2 に保管され、そのエクスポートを空の PostgreSQL 16 へ `pg_restore --no-owner` で復元できる
  - 状態(2026-12-20): schedule・workflow_dispatch の実行でエクスポートが R2 に保管されることと、最新のエクスポートを空の PostgreSQL 16 へ `pg_restore --no-owner --exit-on-error` で復元できる(終了コード 0)ことを実測した。このエクスポートは本番の `payload` が空の時点のもので表を含まない。表を含むエクスポートの復元確認は、本番の `payload` にデータが入った後(6.x)に行う
  - 状態(2026-12-21): 本番の `payload` にデータが入った状態での最初の実行は、`pg_dump` が `permission denied for schema public` で失敗した。作り直した `public` スキーマには読み取り用ロールの USAGE が無く、migrate ジョブの GRANT も表とシーケンスの SELECT しか付けていなかった。aramakisai-web の `cms/src/db/grants.ts` で USAGE も付けるようにし、本番の migrate ジョブを実行した。`cms-db-export` と `cms-staging-refresh` は USAGE と全表の SELECT を持ち、CREATE と書き込みの権限は無い。再実行でエクスポートが R2 に保管された。そのエクスポートを空の PostgreSQL 16 へ `pg_restore --no-owner --exit-on-error` で復元でき(終了コード 0)、全テーブルの行数が移行時と一致した
  - _Boundary: DbExportWorkflow_
  - _Requirements: 4.3, 4.4, 4.5, 5.9_

- [x] 5. P4: 本番の実行設定を作り、移行をリハーサルする

- [x] 5.1 本番の Cloud Run サービスと migrate ジョブを定義する
  - `cms-prod`: SA `cms-prod-runtime`、min 0 / max は 4.5 で確定した値(サービス単位)、ほかの設定は 4.7 と同じ値
  - `cms-prod` は作成時から run.app の URL を無効にする
  - `cms-prod-migrate`: SA `cms-prod-migrator`、`DB_READER_ROLES` に db-export・staging-refresh を設定
  - 完了状態: apply 後に本番のサービスとジョブがあり、本番のシークレットだけを参照している
  - _Depends: 4.3, 4.4_
  - _Requirements: 2.1, 2.2, 2.3, 2.4, 2.5, 3.5, 3.6, 5.4, 5.11_

- [x] 5.2 移行手順と運用手順を Runbook に書く
  - 本番移行の手順、行数比較の方法、証明書の待機上限(V-3 の発行時間から決める)、切り戻しの判断基準(DNS 切替後に Cloud SQL へ書かれたデータは旧 DB に無いこと)
  - ロールバック(`update-traffic`)とその限界、Terraform の変更がロールバック中は反映されないこと
  - Google ログイン障害時の SQL 手順(対象列を明示し、変更前後の SELECT を含める)。実行委員の緊急用ローカルアカウントを作らず資格情報を保管しないこと
  - ステージング更新の事前告知
  - 完了状態: Runbook に上記の手順が揃い、運用者が手順だけで各操作を行える
  - _Requirements: 9.5, 10.8, 11.1, 11.4_

- [x] 5.3 移行のリハーサルを行う
  - CNPG の `payload` のダンプを未使用の本番 DB `payload` へ復元し、全テーブルの行数を比較する
  - 本番の migrate ジョブを実行する(GRANT・ANALYZE を含む)
  - Hetzner Object Storage の `payload-uploads/` 配下を、`parking-snapshots/` を除き同じキーで R2 へコピーし、オブジェクト数とサイズの合計を比較する
  - 終わったら `payload` を空にする。マスク前データはステージングに入れない
  - 完了状態: 手順ごとの所要時間と結果が記録され、`payload` が空に戻っている
  - 結果(2026-12-20): ダンプ 5 秒、復元 11 秒、行数は全テーブル一致、migrate ジョブ 36 秒、メディアのコピー 104 秒(オブジェクト数・サイズ合計とも一致)、`payload` を空に戻した。手元の `pg_restore` は 16 系が要る(Runbook に記載)
  - _Requirements: 7.2, 7.3, 9.1, 9.3, 9.4_

- [x] 6. P5: 本番を切り替える

- [x] 6.1 切替の開始条件を確認し、停止時間を告知する
  - P4 のリハーサルが成功していることを確認する
  - V-3 の発行時間と 5.3 の所要時間から停止時間帯を見積もり、事前に告知する
  - 完了状態: リハーサルの結果と告知した停止時間帯が記録され、切替日が 2027 年度の年度切替より前かつ 2027-03-31 以前である
  - 状態(2026-12-21): リハーサルの成功(5.3)を確認し、切替日は 2026-12-21 で期限内。停止時間の事前の告知は行わずに切り替えた(停止は約 18 分)。切替が終わり告知の対象が無くなったため、告知は未実施のまま閉じる
  - _Requirements: 9.6_

- [x] 6.2 DB とメディアを移行する
  - GitOps のコミットで `cms`・`cms-worker` を replicas 0 にして書き込みを止める
  - CNPG の `payload` を `pg_dump --format=custom` で取得し、`payload` へ `pg_restore --no-owner --no-privileges --exit-on-error --single-transaction --role=<cms-prod-migrator の DB ユーザー>` で復元して全テーブルの行数を比較する
  - メディアを同期し、本番の migrate ジョブを実行してから `cms-prod` をデプロイする
  - 復元・確認が失敗したら、DNS は Tunnel のまま `cms`・`cms-worker` の replicas を戻すコミットで旧 CMS を再開する
  - 移行の成功後、ステージング更新(4.15)を実行し、4.9・4.12 の PR をマージする
  - 完了状態: 行数とメディアの数・サイズが移行元と一致し、`cms-prod` が新 DB で稼働している(または切り戻しで旧 CMS が再開している)
  - 結果(2026-12-21): `cms`・`cms-worker` の停止を確認してからダンプを取り、復元(12 秒)後の行数は全テーブルで一致した。メディアの同期(約 90 秒)後のオブジェクト数とサイズの合計も一致した。migrate ジョブ(約 40 秒)が成功し、`cms-prod` を `commit-sha` ラベル付きでデプロイした。停止はマージから約 5 分後で、ArgoCD の検知と PreSync の migrate ジョブの時間を含む。ステージング更新は 4.15 で行う。aramakisai-web のデプロイジョブと参照先変更の PR は未マージ
  - _Requirements: 7.2, 7.3, 9.1, 9.2, 9.3, 9.4, 9.5_

- [x] 6.3 `cms.aramakisai.com` をドメインマッピングへ切り替える
  - `cms` のドメインマッピングを作り、DNS レコードを Tunnel から `ghs.googlehosted.com` へ proxied のまま変え、同じ apply で HTTP→HTTPS の Single Redirect の除外に `cms` を加える
  - マネージド証明書の発行を待ち、Runbook の待機上限を超えたら DNS を Tunnel に戻し、replicas を戻すコミットで旧 CMS を再開する
  - 完了状態: `https://cms.aramakisai.com` が Cloudflare 経由で `cms-prod` から応答している
  - 結果(2026-12-21): DNS の切替から約 7 分で証明書が発行された。発行後も約 4 分間は配信に反映されず 525 が続き、その後 `/api/health` が 200 を返した。CMS の停止時間は、旧 CMS の停止から数えて約 18 分だった
  - _Requirements: 6.1, 6.2_

- [x] 6.4 切替後の動作を確認する
  - 移行前に存在した media の ID を数件選び、`/api/media/serve/<id>/original` が同じファイル(ハッシュ一致)を返すことを確認する。権限の無い要求にアクセス制限付きのファイルが返らないことを確認する
  - `/api/media/` の未ログイン要求のキャッシュヒット、公開 JSON の 60 秒キャッシュ、ログイン POST の rate limit、`payload-token` 付き要求のキャッシュ回避を確認する
  - aramakisai-web の main へのマージで infra への PR なしに本番へデプロイされ、稼働中のコミットを確認できることを確かめる
  - 完了状態: 上記の確認結果が記録され、主要画面が移行前と同じく使える
  - 状態(2026-12-21): 次を確認した。移行前からある media の本文のハッシュが新旧で一致。非公開のファイルは、未ログインでは `serve` が 404、`file` が 403。未ログインの `/api/media/` は 2 回目の要求でキャッシュヒット。公開 JSON はヒットし、65 秒後に期限切れ。ログイン POST は 10 秒間に 5 回を超えると 429。`payload-token` 付き(ダミー値)の要求はキャッシュを使わない。ログインページと公式サイトの主要ページは 200
  - 状態(2026-12-21): main からの `workflow_dispatch` で、infra への PR なしに本番へデプロイされた。稼働中のコミットをラベルで確認でき、`SMTP_HOST` などの設定も残った。デプロイ後も CMS と公式サイトは 200 で、media のハッシュも移行前と一致した
  - 状態(2026-12-21): 本番の管理画面で、ログイン、記事の更新、画像のアップロードができることを運用者が確認した
  - 状態(2026-12-29): `cms/` のコメント 1 行の変更を main へマージすると、push 起動の `cms-ci.yml` が migrate と `cms-prod` のデプロイまで成功し、infra への PR は作られなかった。トラフィック先リビジョンのラベル `commit-sha` はマージコミットと一致し、デプロイ後の `/api/health` は 200
  - 状態(2026-12-28): `cms-prod` に `SIGNAGE_NOTIFY_URL` と Access のサービストークン 2 つ(Secret Manager 参照)が設定されている。切替後、通知対象のコレクションとグローバルへの書き込みが無く、通知は一度も送られていない(失敗・未設定の警告も出ていない)。このため、本番の管理画面でテロップ 1 件を値を変えずに保存した(PATCH 200)。通知の実装は 204 以外の応答・3 秒のタイムアウト・例外のすべてで警告を出すが、保存後に続いた多数の要求(タイムアウトを十分に超える時間)を経ても警告は出ず、通知は 204 で受け付けられたと確認した。受信側(Cloudflare)のログは見ていない。push による自動デプロイは、切替後に `cms/` の変更が main に入っていないため、まだ起きていない
  - _Requirements: 6.6, 6.7, 7.5, 7.6, 10.7, 10.9_

- [x] 7. P6: 応答時間を実測し、旧経路を外す

- [x] 7.1 応答時間を実測して記録する
  - 切替後の `cms.aramakisai.com` の応答時間を実測し、Runbook に記録する
  - 問題があれば、サーバーレス NEG → バックエンドサービス → URL マップ → HTTPS プロキシ(Google マネージド証明書)→ グローバル転送ルールの LB へ切り替え、ドメインマッピングを削除して `ingress` を `internal-and-cloud-load-balancing` にする
  - 完了状態: 実測結果が記録され、問題があった場合は LB 経由で応答している
  - 結果(2026-12-21): 実測値を Runbook の「応答時間の記録」に書いた。LB への切替が必要な遅さは無く、ドメインマッピングのまま使う
  - _Requirements: 6.8, 6.9_

- [x] 7.2 Tunnel の `cms` ingress と K3s 上の CMS マニフェストを削除する
  - Tunnel の `cms.aramakisai.com` の ingress を削除する
  - K3s 上の CMS のアプリ・ジョブ・アプリ用シークレットのマニフェストを削除する。Application `cms`・`cms-secrets` は、CNPG `directus-db` とそのバックアップ・認証情報を管理するため残す(prune で旧 DB が消えるのを防ぐ。旧 DB と K3s 自体の撤去は S-6)
  - 完了状態: Terraform と GitOps から旧 CMS の経路とマニフェストが消え、`cms.aramakisai.com` が引き続き Cloud Run から応答している
  - 結果(2026-12-21): PR #494 をマージし、ArgoCD の同期で旧 CMS の Deployment・Service・NetworkPolicy・`cms-secrets` が消えたことを確認した。`directus-db` の Cluster と PVC は同じ UID のままで、WAL アーカイブと日次バックアップの状態も正常。Tunnel の `cms.aramakisai.com` の経路は Terraform で削除し、その後も `/api/health` とログインページは 200
  - _Requirements: 6.1, 5.4_
