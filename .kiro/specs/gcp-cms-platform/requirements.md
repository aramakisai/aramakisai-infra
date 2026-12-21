# Requirements Document

## Project Description (Input)
インフラ簡略化の一部。Hetzner・K3s を廃止し、Zitadel・docker-mailserver・CloudNativePG・CMS の Docker ホスティングを外部サービスへ移す。目的は、他の人が運用できる基盤、統合された監視、統合されたダッシュボードでのアプリ管理、簡単な引き継ぎ、Web サイトだけを考えればよい環境。期限は 2027-03-31。GCP を採用（asia-northeast1）。公開 Web サイト（Next.js on Cloudflare Workers）と DNS は Cloudflare のまま。CDN（Cloudflare プロキシ）を使わない判断はしない。GCP リソースは既存 aramakisai-infra の Terraform（HCP Terraform）で管理。CMS の GCP 移行は 2027 年度の年度切替より先に行う。

## S-1 gcp-cms-platform（aramakisai-infra）
CMS（Payload）の稼働基盤を K3s から GCP へ移す。
- GCP プロジェクトは委員会 Google Workspace（aramakisai.com）の組織配下。IAM はインフラ運用者だけのグループに付与
- Cloud Run（最小インスタンス 0）。最大台数は Cloud SQL の max_connections（作成時に pg_settings で実測）÷ CMS の primary プール本数（5）を目安に設定
- Cloud SQL for PostgreSQL、通年 db-f1-micro。接続は Cloud SQL コネクタ（パブリック IP + IAM 認証）
- Cloud SQL のバックアップ: 自動バックアップ + PITR に加え、定期エクスポートを Cloudflare R2 に保管
- シークレットは Secret Manager（Infisical / ExternalSecret の後継）
- 公開経路: Cloud Run ドメインマッピング + Cloudflare プロキシ（SSL/TLS の Always Use HTTPS をオフ）。ドメインマッピングは公式に Preview・本番非推奨で、asia-northeast1 で高遅延の既知問題がある。移行後に応答時間を実測し、問題があればサーバーレス NEG の外部アプリケーションロードバランサへ切り替える
- CMS メディア（media・parking_snapshots は対象外: 駐車場は移行後の構成に持ち込まない）を Hetzner Object Storage から Cloudflare R2 へ。配信は今と同じく CMS 経由（アクセス制御を残す）
- 緊急地震速報（サイネージ）は aramakisai-web の discontinued-features-removal でコードごと撤去する。移行後の CMS（Cloud Run・Secret Manager）に SIGNAGE_QUAKE_URL・SIGNAGE_QUAKE_TOKEN を持ち込まない
- 年度アーカイブ用の R2 バケット（aramakisai-web の年度アーカイブ spec が binding を持つ）もここで作る
- DB 移行は CMS を止めて pg_dump / 復元。対象は payload の DB だけ（旧 directus の DB は対象外）
- デプロイは GitHub Actions から Workload Identity 連携。現行 ArgoCD フックの migrate（owner 権限）→ GRANT → ANALYZE の代替を用意。イメージの置き場所（現行 GHCR）を決める
- 既存の考慮漏れ指摘: G-8（Infisical の非 CMS 依存）、G-6（Cloudflare 経由の画像キャッシュ・ログイン rate limit が proxied 前提）、G-7、G-10、G-18

## Introduction
荒牧祭 CMS（Payload 3.x）の稼働基盤を、Hetzner 上の K3s（Deployment・CloudNativePG・Hetzner Object Storage・ArgoCD フック）から GCP（asia-northeast1）と Cloudflare R2 へ移す。公開経路は Cloudflare プロキシ配下の `cms.aramakisai.com` のまま維持し、既存の Cloudflare 設定（メディアキャッシュ・公開 JSON キャッシュ・ログイン rate limit）を引き続き効かせる。GCP リソースは既存 aramakisai-infra の Terraform（HCP Terraform）で管理する。移行は 2027 年度の年度切替より前、かつ 2027-03-31 までに完了させる。

## Boundary Context
- **In scope**: GCP プロジェクトと IAM、Cloud Run での CMS 実行、Cloud SQL for PostgreSQL とそのバックアップ、Infisical の全キーの棚卸しと、CMS の実行時・`cms-ci.yml`・Terraform の実行・手元の運用作業で使うシークレットの Secret Manager への移行、Google ログイン障害時の GCP 権限による管理者アクセス、`cms.aramakisai.com` の公開経路と Cloudflare 設定の付け替え、CMS メディア（`media`）の R2 移行、年度アーカイブ用 R2 バケットの作成、PR プレビューと対になるステージング CMS（本番と同じ Cloud SQL インスタンス内の別データベースと専用の R2、マスクした本番データの複製）、payload DB の移行、GitHub Actions からのデプロイとマイグレーション・GRANT・ANALYZE の代替、イメージ置き場所の決定
- **Out of scope**: `parking_snapshots` とその保存データ（駐車場は移行後の構成に持ち込まない）、旧 `directus` DB、Google ログインと権限判定（S-2 google-login-rbac）、SMTP リレーへの切替（S-3 mail-workspace-migration）、cms-worker が担うジョブの移行と Cloud Scheduler（S-4 cms-jobs-cloud-run）、監視・アラート・uptime check（S-5 cloud-monitoring-migration）、Hetzner・K3s・ArgoCD・Cloudflare Tunnel の撤去と `api.aramakisai.com` の旧画像リダイレクトの付け替え、aramakisai-web の `frontend-ci.yml`・`bus-timetable-update.yml` 等の CMS 以外のワークフローと手元スクリプト・infra の CMS 以外の Infisical 利用箇所の Secret Manager への切替、Infisical の利用終了、運用ドキュメントのシークレット記載の改訂（S-6 legacy-infra-decommission）
- **Adjacent expectations**: aramakisai-web の年度アーカイブ spec が binding `ARCHIVE_BUCKET` で本 spec の作成する R2 バケットを参照する。S-4 は本 spec の Cloud Run サービス・Secret Manager・Cloud SQL を前提にジョブ実行を載せる。S-5 は本 spec の Cloud Run・Cloud SQL を監視対象にする。旧 Directus アセットの Bulk Redirect は `https://cms.aramakisai.com/api/media/serve/<id>/original` を転送先にしており、本 spec の移行後もこの URL が有効であることを前提にする
- **Dependencies**: 他 spec の完了を待たない。本番切替の開始条件は P4 のリハーサルの成功だけである。切替時点の `cms-prod` のメールの送信先は既存の docker-mailserver（`mail.aramakisai.com` の 587、STARTTLS）で、SMTP リレーへの切替は S-3 が後から行う。招待メールの送信（`sendInvitation`）と画像のエッジキャッシュの purge（`purgeMediaEdgeCache`）はジョブで行うため、S-4 cms-jobs-cloud-run が入るまで実行されずキューに残る

## Requirements

### Requirement 1: GCP プロジェクトとアクセス権
**Objective:** As a インフラ運用者, I want CMS 用の GCP リソースを委員会組織の配下で運用者だけが操作できる状態にしたい, so that 引き継ぎ後も委員会の管理下で運用でき、運用者以外が基盤を変更できない

#### Acceptance Criteria
1. The CMS 基盤 shall 委員会 Google Workspace（aramakisai.com）の組織配下の GCP プロジェクトに置かれる
2. The CMS 基盤 shall プロジェクトの IAM ロールを、インフラ運用者だけが所属する Google グループに付与する
3. The CMS 基盤 shall 個人アカウントへ IAM ロールを直接付与しない（デプロイ等の自動化に使うサービスアカウントを除く）
4. The CMS 基盤 shall すべての GCP リソースをリージョン asia-northeast1 に作成する（リージョンを持たないリソースを除く）
5. The CMS 基盤 shall GCP リソースを aramakisai-infra の Terraform（HCP Terraform）で定義し、コンソールでの手動作成に依存しない

### Requirement 2: CMS の実行環境
**Objective:** As a インフラ運用者, I want CMS をサーバーレスのコンテナ実行環境で動かしたい, so that サーバーやクラスタを保守せずに CMS を運用できる

#### Acceptance Criteria
1. The CMS 基盤 shall CMS を Cloud Run サービスとして実行する
2. The CMS 基盤 shall Cloud Run サービスの最小インスタンス数を 0 にする
3. The CMS 基盤 shall 本番の Cloud Run サービスの最大インスタンス数を、Cloud SQL の `max_connections`（インスタンス作成後に `pg_settings` で実測した値）からステージング CMS の最大接続数を差し引き、CMS の primary プール本数 5 で割った値を目安に設定する
4. When CMS のヘルスチェック（`/api/health`）が成功しないとき, the CMS 基盤 shall そのインスタンスにトラフィックを振り分けない
5. While 最小インスタンス数 0 で稼働中のインスタンスが無いとき, when リクエストが届いたとき, the CMS 基盤 shall インスタンスを起動してリクエストに応答する

### Requirement 3: データベース
**Objective:** As a インフラ運用者, I want CMS の DB をマネージドな PostgreSQL に置きたい, so that DB サーバーとオペレーターを自前で保守せずに済む

#### Acceptance Criteria
1. The CMS 基盤 shall CMS の DB を Cloud SQL for PostgreSQL に置く
2. The CMS 基盤 shall Cloud SQL のマシンタイプを通年 db-f1-micro にする
3. The CMS 基盤 shall CMS から Cloud SQL への接続を、パブリック IP と IAM 認証による Cloud SQL コネクタ経由に限る
4. The CMS 基盤 shall マイグレーション用の DB owner ロールと、実行時に使う DML だけのロールを分けて提供する
5. The CMS 基盤 shall 実行時の CMS を DML だけのロールで DB に接続させる
6. If Cloud SQL への接続数が `max_connections` に達したとき, then the CMS 基盤 shall Cloud Run の最大インスタンス数の設定でそれ以上の接続増加を抑える

### Requirement 4: DB バックアップ
**Objective:** As a インフラ運用者, I want CMS の DB を GCP 内と GCP 外の両方に保全したい, so that 誤操作や GCP 側の障害・アカウント事故からデータを復旧できる

#### Acceptance Criteria
1. The CMS 基盤 shall Cloud SQL の自動バックアップを有効にする
2. The CMS 基盤 shall Cloud SQL のポイントインタイムリカバリ（PITR）を有効にする
3. The CMS 基盤 shall payload DB のエクスポートを定期的に作成し、Cloudflare R2 に保管する
4. If 定期エクスポートの作成または R2 への保管が失敗したとき, then the CMS 基盤 shall その失敗をログに記録する
5. When インフラ運用者が R2 に保管したエクスポートから復元するとき, the CMS 基盤 shall そのエクスポートを空の PostgreSQL に復元できる形式で保管している

### Requirement 5: シークレット管理（Infisical から Secret Manager への移行）
**Objective:** As a インフラ運用者, I want Infisical にあるシークレットを棚卸しし、CMS の実行時・`cms-ci.yml`・Terraform の実行・手元の運用作業で使うものを Secret Manager へ移したい, so that CMS 基盤のシークレットの正本が Secret Manager になる

#### Acceptance Criteria
1. The CMS 基盤 shall Infisical プロジェクトの全環境（prod・staging 等）の全キーを棚卸しし、各キーを Secret Manager へ移す・秘密でない設定値としてリポジトリまたは Terraform の変数に置く・不要として移さない、のいずれかに分類して記録する
2. The CMS 基盤 shall Infisical を参照している利用箇所を、CMS の実行時（`cms-secrets` の ExternalSecret）、GitHub Actions（aramakisai-web の `cms-ci.yml`・`frontend-ci.yml`・`bus-timetable-update.yml` 等）、Terraform の実行（`infisical run -- terraform ...`）、手元からの運用作業（`infisical run --env=prod` での本番 DB 接続やスクリプト実行）、aramakisai-infra・aramakisai-web 以外のリポジトリの区分で棚卸しする
3. The CMS 基盤 shall Secret Manager へ移すと分類したキーを、そのキーの利用箇所を切り替える前に Secret Manager に登録する
4. The CMS 基盤 shall CMS が実行時に使うシークレットを Secret Manager から Cloud Run サービスと Cloud Run のジョブに渡し、ExternalSecret と Kubernetes Secret を経由しない
5. The CMS 基盤 shall aramakisai-web の `cms-ci.yml` が Workload Identity 連携で GCP に認証して Secret Manager から値を取得し、GitHub Secrets にシークレットを保管しない状態にする
6. The CMS 基盤 shall Terraform の実行に必要なシークレットを、実行するインフラ運用者自身の GCP 権限で Secret Manager から取得させ、`infisical run` を使わない状態にする
7. Where シークレットの値を Terraform が生成または出力する（Cloudflare Access のサービストークン等）, the CMS 基盤 shall その値を Terraform から Secret Manager へ直接書き込み、人の手による転記を介さない
8. When インフラ運用者が手元から本番の CMS DB に接続する、または本番向けの CMS スクリプトを実行するとき, the CMS 基盤 shall Infisical を使わず、運用者自身の GCP 権限で必要な接続情報とシークレットを得られる手段を提供する
9. The CMS 基盤 shall シークレットの値を Terraform のコード・公開リポジトリ・CI のログに含めない
10. The CMS 基盤 shall 各シークレットの読み取り権限を、そのシークレットを使うサービスアカウントとインフラ運用者のグループに限る
11. When Secret Manager のシークレットの値を更新したとき, the CMS 基盤 shall 次のデプロイ以降の利用箇所が更新後の値を使う

### Requirement 6: 公開経路と Cloudflare 連携
**Objective:** As a CMS 利用者, I want 移行後も同じ URL で CMS を使いたい, so that 公開サイト・管理画面・既存リンクが移行の影響を受けない

#### Acceptance Criteria
1. The CMS 基盤 shall `cms.aramakisai.com` を Cloud Run ドメインマッピングで Cloud Run サービスに向ける
2. The CMS 基盤 shall `cms.aramakisai.com` の DNS レコードを Cloudflare プロキシ有効（proxied）のまま維持する
3. The CMS 基盤 shall Cloudflare の zone 設定で Always Use HTTPS をオフにする
4. While Always Use HTTPS がオフのとき, the CMS 基盤 shall `cms.aramakisai.com` と `cms-dev.aramakisai.com` を除く zone 内の全ホストへの HTTP 要求を、Terraform で管理する Single Redirect ルールで HTTPS へ転送する
5. When Always Use HTTPS をオフにしたとき, the CMS 基盤 shall Cloud Run ドメインマッピングのマネージド証明書が、Cloudflare プロキシ有効のまま発行・更新されることを、ステージング（`cms-dev.aramakisai.com`）で実測して確認する
6. While `cms.aramakisai.com` が Cloud Run を向いているとき, the CMS 基盤 shall `/api/media/` 配下の未ログイン要求のキャッシュ、公開 JSON の 60 秒キャッシュ、ログイン系 POST の rate limit を移行前と同じ条件で効かせる
7. While `cms.aramakisai.com` が Cloud Run を向いているとき, the CMS 基盤 shall ログイン中（`payload-token` Cookie 付き）の要求を Cloudflare でキャッシュさせない
8. When 移行が完了したとき, the CMS 基盤 shall `cms.aramakisai.com` の応答時間を実測し、その結果を記録する
9. If 実測した応答時間に問題があるとき, then the CMS 基盤 shall 公開経路をサーバーレス NEG の外部アプリケーションロードバランサへ切り替えられる

### Requirement 7: CMS メディアの R2 移行
**Objective:** As a CMS 利用者, I want 既存の画像・ファイルを移行後もそのまま表示したい, so that 掲載済みのコンテンツや既存のリンクが壊れない

#### Acceptance Criteria
1. The CMS 基盤 shall CMS の `media` コレクションの保存先として Cloudflare R2 のバケットを用意する
2. The CMS 基盤 shall Hetzner Object Storage にある `media` の全オブジェクトを、同じキーで R2 にコピーする
3. The CMS 基盤 shall `parking_snapshots` のオブジェクトを R2 にコピーしない
4. The CMS 基盤 shall メディアの配信を CMS 経由（`/api/media/serve/` 等の CMS エンドポイント）のまま維持し、R2 バケットを公開アクセスにしない
5. When 移行が完了したとき, the CMS 基盤 shall 移行前に存在した `media` のドキュメント ID で `/api/media/serve/<id>/original` を要求すると、移行前と同じファイルを返す
6. While メディアにアクセス制限がかかっているとき, the CMS 基盤 shall 権限の無い要求にそのファイルを返さない

### Requirement 8: 年度アーカイブ用 R2 バケット
**Objective:** As a Web サイト担当者, I want 過去年度サイトの保存先バケットをインフラ側で用意してほしい, so that aramakisai-web の年度アーカイブ機能が binding で利用できる

#### Acceptance Criteria
1. The CMS 基盤 shall 年度アーカイブ専用の Cloudflare R2 バケットを作成する
2. The CMS 基盤 shall 年度アーカイブ用バケットを Terraform で定義する
3. The CMS 基盤 shall 年度アーカイブ用バケットのバケット名を、aramakisai-web の Workers が binding（`ARCHIVE_BUCKET`）で参照できるよう共有する
4. The CMS 基盤 shall 年度アーカイブ用バケットを CMS メディア用のバケットと分ける

### Requirement 9: DB の移行
**Objective:** As a インフラ運用者, I want CMS のデータを欠損なく新しい DB へ移したい, so that 移行後も既存のコンテンツ・アカウントをそのまま使える

#### Acceptance Criteria
1. The CMS 基盤 shall 移行対象を CloudNativePG の `payload` DB だけに限り、旧 `directus` DB を移行しない
2. When DB を移行するとき, the CMS 基盤 shall 移行元の CMS を停止して書き込みを止めてから `pg_dump` を取得する
3. When ダンプを Cloud SQL に復元したとき, the CMS 基盤 shall 移行元と移行先で各テーブルの行数が一致することを確認する
4. When 復元が完了したとき, the CMS 基盤 shall 実行時用ロールに必要な DML 権限を付与し、統計情報を更新してから CMS を再開する
5. If 移行中に復元または確認が失敗したとき, then the CMS 基盤 shall 移行元の CMS を再開して移行前の状態に戻せる
6. The CMS 基盤 shall CMS の GCP 移行を 2027 年度の年度切替より前、かつ 2027-03-31 までに完了する

### Requirement 10: デプロイパイプライン
**Objective:** As a インフラ運用者, I want CMS の更新を GitHub Actions から GCP へ安全にデプロイしたい, so that ArgoCD を使わずに、長期鍵を持たないまま CMS を更新できる

#### Acceptance Criteria
1. The CMS 基盤 shall GitHub Actions から GCP への認証を Workload Identity 連携で行い、サービスアカウントキーを発行しない
2. The CMS 基盤 shall Workload Identity 連携でデプロイ権限を持てる対象を、aramakisai の CMS デプロイ用ワークフローに限る
3. The CMS 基盤 shall CMS のコンテナイメージの置き場所を、Cloud Run がデプロイ元として使えるレジストリに定める
4. When 新しい CMS イメージをデプロイするとき, the CMS 基盤 shall DB owner ロールでのマイグレーション、実行時用ロールへの DML 権限付与、DB 全体の統計情報更新の順に実行する
5. If マイグレーションが失敗したとき, then the CMS 基盤 shall 新しいイメージへトラフィックを切り替えず、稼働中のリビジョンで提供を続ける
6. The CMS 基盤 shall デプロイするイメージを、イミュータブルな識別子（コミット SHA またはダイジェスト）で特定する
7. When aramakisai-web の main に CMS の変更がマージされたとき, the CMS 基盤 shall aramakisai-infra への PR を介さずに、本番の CMS へデプロイする
8. When デプロイしたリビジョンに問題があるとき, the CMS 基盤 shall 直前に稼働していたリビジョンへトラフィックを戻せる
9. The CMS 基盤 shall 本番で稼働している CMS のコミットを、インフラ運用者が確認できる状態にする
10. When 連続してデプロイが起動したとき, the CMS 基盤 shall マイグレーションとデプロイを 1 件ずつ順に実行する

### Requirement 11: Google ログインが使えないときの管理者アクセス
**Objective:** As a インフラ運用者, I want Google ログインが使えないときも GCP の権限で CMS を管理できるようにしたい, so that 緊急用のローカルアカウントとその資格情報を保管せずに、ログイン障害時の CMS 操作を続けられる

#### Acceptance Criteria
1. The CMS 基盤 shall 実行委員用の緊急用ローカルアカウントを作らず、その資格情報も保管しない
2. If Google ログインで CMS に入れないとき, then the CMS 基盤 shall インフラ運用者が自身の GCP 権限だけで、CMS の実行委員の権限による操作（アカウントの作成・ロール変更を含む）を行える手段を提供する
3. The CMS 基盤 shall 前項の手段をインフラ運用者のグループ以外に使わせない
4. The CMS 基盤 shall 前項の手段の操作手順を運用ドキュメントに記載する

### Requirement 12: ステージング環境
**Objective:** As a Web サイト担当者, I want PR のプレビューと対になる、本番相当のデータを持つステージングの CMS を使いたい, so that CMS とフロントエンドの変更を本番へ出す前に、実データに近い状態で確認できる

#### Acceptance Criteria
1. The CMS 基盤 shall 本番とは別に、共有のステージング CMS（Cloud Run サービス）を 1 つ用意する
2. The CMS 基盤 shall ステージングの DB を、本番と同じ Cloud SQL インスタンス内の別のデータベースとして置く
3. The CMS 基盤 shall ステージングのメディアを、本番とは別のステージング専用 R2 バケットに置く
4. When CMS の変更を含む PR(リポジトリ内のブランチからのもの。fork からの PR は OIDC トークンを取れないため対象外)が作成または更新されたとき, the CMS 基盤 shall その PR のイメージをステージング CMS へデプロイし、ステージングの DB でマイグレーションを実行する
5. While ステージング CMS が稼働しているとき, the CMS 基盤 shall aramakisai-web の PR プレビューと dev 環境が参照する CMS を、本番 CMS ではなくステージング CMS にする
6. When インフラ運用者がステージングのデータ更新を実行したとき, the CMS 基盤 shall 本番の DB とメディアをステージングへ複製する
7. When 本番のデータをステージングへ複製するとき, the CMS 基盤 shall `users` コレクションの個人に結びつく項目（メールアドレス、パスワードのハッシュ、外部 IdP のユーザー ID 等）をマスクする
8. The CMS 基盤 shall マスク前のデータを、ステージングの CMS・DB・バケットから読み取れる状態にしない
9. The CMS 基盤 shall ステージングから本番の DB・メディアバケット・シークレットへ書き込めない状態にする
10. The CMS 基盤 shall ステージング CMS が使う DB ロールに本番のデータベースへの接続権限を与えず、PostgreSQL の権限で本番のデータベースから分離する
11. The CMS 基盤 shall ステージング CMS を `cms-dev.aramakisai.com` で、Cloud Run ドメインマッピングと Cloudflare プロキシ（proxied）を通して公開する
12. The CMS 基盤 shall `cms-dev.aramakisai.com` を Cloudflare Access で保護し、Access を通過していない要求をステージング CMS に届けない
13. The CMS 基盤 shall aramakisai-web の PR プレビューと dev 環境の Worker が、サーバー側からステージング CMS を取得できる手段（サービストークン等）を提供する
14. While 利用者が Access を通過して PR プレビューまたは dev 環境を閲覧しているとき, the CMS 基盤 shall ブラウザから直接読み込まれるステージング CMS のメディアを表示できる状態にする
