# Technology Stack

## Architecture

3 層構成: **Terraform (IaC)** → **Ansible (構成管理)** → **ArgoCD GitOps (アプリ管理)**

```
terraform apply
  └── Hetzner ノード × 1 (CX33) + Cloudflare DNS/Tunnel/Access + Tailscale auth key

↓ Terraform 完了後に手動実行 (null_resource はコメントアウト済み)

infisical run -- ansible-playbook k3s-bootstrap.yml
  └── K3s シングルノード → Cilium CNI → cloudflared → ArgoCD → App of Apps
```

ノードへの SSH は Tailscale 経由のみ。パブリックポート 22 は開放しない。

tailnet policy (ACL) は `terraform/tailscale-acl.hujson.tftpl` を正本とし、`tailscale_acl.this` で管理する (Admin console で直接編集しない)。tagOwners の個人アカウントは公開リポジトリに載せないため、テンプレート変数 `tailscale_acl_owner_email` (sensitive、GCP Secret Manager の `tf_TF_VAR_tailscale_acl_owner_email`) から注入する。Terraform 用 OAuth クライアントには `policy_file` scope (Read/Write) が必要。Tailscale デバイス削除 (recovery.sh / tailscale-devices.sh) のため `devices:core` (Write) も必要。 grants は許可リスト方式で、autogroup:member から tag:k3s-node・autogroup:self・tag:scaletest へは全ポート、tag:ci から tag:k3s-node へは tcp 22・6443・10250 のみ許可する。tag:k3s-node と tag:scaletest は src にならない (ノード間は private network、検証 VM は他デバイスへ到達不可)。tag:scaletest (owner は autogroup:admin) は festival-peak-scaleout の検証 VM 用。`tests` セクションで tag:ci の到達可否と tag:scaletest の遮断を保存のたびに検証する。

## Core Technologies

- **IaC**: Terraform >= 1.11、local 実行 (GitHub Actions のランナーまたは手元)、tfstate の保存のみ Terraform Cloud (HCP Terraform)
- **構成管理**: Ansible >= 2.14
- **Kubernetes**: K3s v1.36.3+k3s1 (シングルノード、prod-node-1)
- **CNI**: Cilium (Flannel・NetworkPolicy は無効化)
- **GitOps**: ArgoCD — App of Apps パターン
- **シークレット**: Infisical + External Secrets Operator (ESO)
- **DB**: CloudNativePG (PostgreSQL Operator)

## Key Providers & Versions

| Provider | Source | Version |
|----------|--------|---------|
| hcloud | hetznercloud/hcloud | ~> 1.50 |
| tailscale | tailscale/tailscale | ~> 0.17 |
| cloudflare | cloudflare/cloudflare | ~> 4.0 |
| null | hashicorp/null | ~> 3.0 |
| uptimerobot | uptimerobot/uptimerobot | ~> 1.8 |
| healthchecksio | kristofferahl/healthchecksio | ~> 1.6 |
| netdata | netdata/netdata | ~> 0.4 |
| google | hashicorp/google | ~> 8.0 |

IdP は Zitadel。Zitadel のリソース管理は `ansible/roles/zitadel-bootstrap` が担い、Terraform provider は使わない。
Authentik 時代の定義は `terraform/authentik_*.tf.disabled` として残すが、ルートモジュール外のため
`terraform plan/apply` の対象にならない。対応するリソースは state からも除外済みで、
再度 Terraform 管理下に戻すには拡張子を `.tf` へ戻し、provider 定義と `terraform import` が必要。

## Key Technical Decisions

### 設計上の禁止事項

構成の一貫性と引き継ぎ可能性を保つための全体制約。逸脱する場合は理由を本ドキュメントに残す。

- **`kubectl port-forward` を経路にしない**: 一時的なデバッグ用途に限る。運用手順や IaC の前提に組み込むと、特定の端末でしか再現できない手順が恒久化する。
- **NodePort を使わない**: 例外はメールサーバー関連のみ。ノードの全インターフェースに bind されるため、公開範囲がファイアウォールの allow-list 設定だけに依存する状態になる。
- **IP アドレスを直接指定しない**: ノードのパブリック IP・Tailscale IP を含む。例外はメールサーバー関連のみ。接続先はホスト名で表現し、アドレス変更時の追従点を DNS に一本化する。
- **サブドメインを冗長に増やさない**: 既存のホスト名で目的を達成できないか先に検討する。ホスト名が増えるほど DNS レコード・証明書・Tunnel ルート・Access ポリシーの管理点が比例して増える。
- **ArgoCD Application を不用意に増やさない**: 既存 Application のマニフェストに収まらないか先に検討する。Application 単位で sync ポリシー・sync-wave・prune 挙動が独立するため、数が増えるほど反映順序の把握が難しくなる。
- **Terraform 外でリソースを管理しない**: 手動スクリプトや REST API の直接呼び出しによる作成・変更を行わない。Terraform provider に該当リソースが存在せず SaaS の管理画面でしか設定できない項目は、その事実と設定内容を本ドキュメントに明記する。

### シークレット管理
- **ルール**: マニフェストに平文シークレットを書かない
- **方法**: `ExternalSecret` リソースで Infisical から取得
- **唯一の例外**: `infisical-auth` Secret のみ Ansible が直接作成 (ESO 自体の起動に必要なため)。同様に `cloudflared-token` と ArgoCD repo Secret (`aramakisai-infra-repo`) も Ansible が bootstrap 時に作成する
- **既知問題への対処**: ArgoCD が「sync成功」と報告しても `ExternalSecret` の `spec.data` 配列に新規追加した要素が実際にはクラスター側で反映されない場合がある（directus/vaultwarden で複数回再発、原因未解明）。全 `ExternalSecret` に `metadata.annotations: {argocd.argoproj.io/sync-options: Replace=true}` を付与済みだが、**これ単体では直らない**（ArgoCDの差分検出自体が新規配列要素を見逃し、selfHealが同期処理を一切起動しないケースがあるため）。`spec.data` を追加・変更した場合は必ず push 後に `kubectl get externalsecret <name> -n <ns> -o jsonpath='{.metadata.generation}'` 等で実反映を確認し、未反映なら Application オブジェクトへ直接 operation patch で強制sync（[[project_argocd_stale_apply_externalsecret]] 参照）。

### ブートストラップ順序
1. K3s インストール (prod-node-1: `--cluster-init`、シングルノード)
2. **Cilium CNI** を Helm でインストール (`--flannel-backend: none` のため必須。ないと全ノード NotReady)
3. cloudflared を `gitops/manifests/prod/cloudflared/` から直接 kubectl apply (ArgoCD への外部アクセス経路確保)
4. ArgoCD インストール → `infisical-auth` Secret 作成 → GitHub Deploy Key 登録 → DR 用 RBAC binding (`kube-access/dr-recovery.yaml`) の先行適用 → App of Apps 適用
   - ArgoCD v3.4.4 以降の configmap informer ラベル要件に対応するため、`argocd-cm` および `argocd-rbac-cm` に `app.kubernetes.io/name` と `app.kubernetes.io/part-of` ラベルを明示的に付与する。
5. ESO が `sync-wave: "-1"` で先行 sync → 他アプリは `wave: 0`

### K3s クラスター設計
- シングルノード (prod-node-1) が etcd + ワークロードを担う。CX33 (2vCPU/8GB/80GB NVMe) 使用。
- **主要フラグ**: `--flannel-backend none` (Cilium用), `--disable-network-policy` (Ciliumが担当), `--disable traefik,servicelb` (GitOps/Tunnel代替), `--embedded-registry` (Spegel)
- **Swap設定**: 全ノード共通で 4GB swap を Ansible（swap ロール）で作成。kubelet `fail-swap-on=false` を設定（ホスト側プロセスの OOM 安全弁）。Pod cgroup には swap を割り当てない「NoSwap」挙動を維持し、K8s 資源モデルの予測可能性を保つ。
- **障害復旧**: dr-trigger が障害を通知し、人が dr-recovery を起動・承認して復旧する (単一ノード構成のみ自動化)。詳細は [dr.md](dr.md) 参照。

### CMS の実行基盤 (Cloud Run)
- CMS (Payload) は GCP プロジェクト `aramakisai-home-page` の asia-northeast1 で動く。本番は Cloud Run `cms-prod` (`cms.aramakisai.com`、ドメインマッピング)、ステージングは `cms-staging` (`cms-dev.aramakisai.com`)。定義は `terraform/gcp_run.tf`・`gcp_sql.tf`・`gcp_secrets.tf`・`gcp_iam.tf`・`gcp_wif.tf`
- DB は Cloud SQL (PostgreSQL) インスタンス `cms`。データベースは `payload` (本番)・`payload_staging`・`payload_refresh` (ステージング更新の作業用)。IAM DB 認証で接続し、パスワードは持たない。自動バックアップ (保持 14 世代は仮の値) と PITR (トランザクションログ 7 日) を有効にしている
- メディアは Cloudflare R2 のバケット `aramakisai-cms-media` (本番)・`aramakisai-cms-media-staging` に S3 互換 API で置く。DB の定期エクスポートは `aramakisai-cms-db-exports` に保管する (`cms-db-export.yml`、毎日)
- シークレットは GCP Secret Manager (ID は `<scope>_<KEY>`、scope は `prod`・`staging`・`ci`・`tf`・`ops`) に置き、Cloud Run が secret env として読む。一覧と読み取り主体の正本は `terraform/gcp_secrets.tf`。値は Infisical に置かない
- デプロイは aramakisai-web の `cms-ci.yml` が行う。PR は `cms-staging`、main へのマージは `cms-prod` へ、Workload Identity 連携で infra への PR なしに直接デプロイする。migrate は Cloud Run ジョブ (`cms-prod-migrate`・`cms-staging-migrate`)
- Secret Manager のキー (値は書かない): 本番の実行時 `prod_PAYLOAD_SECRET`・`prod_CMS_PROD_OIDC_CLIENT_ID`・`prod_CMS_PROD_OIDC_CLIENT_SECRET` (Zitadel の OIDC クライアント。CMS の env 名は `AUTHENTIK_CLIENT_ID`・`AUTHENTIK_CLIENT_SECRET`)・`prod_NOREPLY_SMTP_PASSWORD`・`prod_CLOUDFLARE_PURGE_TOKEN` (手動発行。詳細は「CMS の purge 用 Cloudflare API トークン」)・`prod_SIGNAGE_NOTIFY_ACCESS_CLIENT_ID`・`prod_SIGNAGE_NOTIFY_ACCESS_CLIENT_SECRET` (`terraform/access.tf` の `cloudflare_zero_trust_access_service_token.signage_notify` の出力を apply 後に手動登録)・`prod_S3_ACCESS_KEY_ID`・`prod_S3_SECRET_ACCESS_KEY`、ステージングの `staging_PAYLOAD_SECRET`・`staging_S3_*`、運用の `ops_*` (R2 キー。下記の表)、aramakisai-web の CI 用の `ci_*`。`CLOUDFLARE_ZONE_ID`・`SIGNAGE_NOTIFY_URL` は秘匿でないため Cloud Run の通常の env
- 手順は [docs/cms-gcp-runbook.md](../../docs/cms-gcp-runbook.md) (ロールバック・手元接続・ステージング更新)

### CMS のジョブ実行
- Payload のジョブ(招待メール送信等)の取得には排他がなく、autoRun が全インスタンスで発火すると同じジョブが重複実行される。`cms-prod`・`cms-staging` は env `CMS_JOBS_AUTORUN=false` で autoRun を止めている (CMS 側は `'false'` のときだけ止める実装)
- ジョブを実行する経路は現状ない。ジョブの実行と Cloud Scheduler は aramakisai-web の spec `cms-jobs-cloud-run` が扱う。それまで招待メールの送信と画像のエッジキャッシュの purge はキューに残る

### 旧 CMS の DB (K3s)
- 本番 CMS (Payload) は Cloud Run の `cms-prod` で動く。K3s には CMS 本体 (Deployment・Service・Job) を置かない
- CNPG `directus-db` (`gitops/manifests/prod/cms/`) は旧データの保全のために残す。ScheduledBackup `directus-db-daily`・監視・NetworkPolicy も継続する。ロール `payload`・`payload_app` は `managed.roles` で管理し、認証情報の Secret は Application `cms-secrets` の ExternalSecret (`cms-db-credentials`・`cms-app-db-credentials`) が用意する
- Application `cms` は prune と finalizer が有効。削除や path の変更で Cluster が消えて旧 DB を復元できなくなるため、DB を廃止するときは専用の手順で行う

### kube-apiserver の認証と RBAC (kube-access)
- **認証方式**: 共有 kubeconfig は使わず、kube-apiserver が 2 種類の資格情報を直接検証する。
  - CI・DR: GitHub Actions OIDC。`k3s-server` ロールが `authentication-config` (AuthenticationConfiguration) を配布し、組織・リポジトリの数値 ID、`ref` = main、`job_workflow_ref` (main 上の許可ファイル)、`event_name`、`runner_environment`、(高権限のみ) `environment` を CEL で照合する。ユーザー名は `gha:<ワークフローファイル名>` で、許可リストは `k3s_github_oidc_workflows` (pull_request 系は許可しない)。匿名認証は明示的に無効。`k3s-upgrade` は kube-apiserver の権限を持たない (ノード上のローカル admin を使う)
  - 人: `make kube-login` が `kube-cert-issue.yml` で発行する短命クライアント証明書 (ユーザー名 `github:<login>:<数値ID>`、有効期限 7 日。`cluster-signing-duration` で同じ上限を課す)。証明書は失効できない
- **`kube-access` Application** (`gitops/apps/prod/kube-access.yaml`、wave -1、prune・selfHeal): 全 RBAC (`gitops/manifests/prod/kube-access/` の `workflows.yaml`・`humans.yaml`・`dr-recovery.yaml`) の正本。binding を Git から消すと同期で即時に剥奪される。権限の付与・剥奪は binding を追加・削除する PR で行う。クラスタ全体の権限を他 Application から独立して prune できるようにするため、専用の Application に分けている
- **bootstrap 時の先行適用 (GitOps 原則の例外)**: `gha:dr-recovery` の binding (`dr-recovery.yaml`) だけは、`k3s-bootstrap.yml` がノード上のローカル admin で ArgoCD の同期より前に適用する。クラスタ再作成直後に DR が OIDC で認証できる必要があるため。定義は同じファイルを参照し値を複製しない。適用後は ArgoCD が引き継ぐ (server-side apply で共同所有)
- **監査ログ**: 要求ごとの認証済みユーザー名・操作・対象を Metadata レベルで記録する (kube-system の ServiceAccount と全 ServiceAccount の read は除外)。ローテーション上限でディスク予算内に収める
- **設定変更の適用**: 認証設定と `config.yaml` の変更は k3s の再起動を伴う。適用後にローカル admin の `/readyz` と匿名 `/version` = 401 を確認し、失敗したら旧設定へ自動ロールバックして playbook を失敗させる
- **発行ワークフローの防御と残存リスク**: 承認権限は CSR の subject を制限できず、発行ワークフローが侵害されると任意の CN (ServiceAccount 名や `gha:*` を含む) の証明書を作れて cluster-admin 相当になる。発行ごとの別メンバー承認は課さない (7 日ごとの再発行が利用者単独で完結する運用を優先)。
  - 防御: API サーバーの claim 照合 (main 上の `kube-cert-issue.yml`・`workflow_dispatch`・github-hosted のみ)、ワークフロー内の CSR 検証 (CN が起動者本人の `github:<login>:<数値ID>` と完全一致、他属性・拡張なし。`kube-cert-validate.sh`)、組み込みの `CertificateSubjectRestriction` (`system:masters` を拒否)、有効期限の上限 7 日、アクションの commit SHA 固定と入力の環境変数渡し、main のブランチ保護
  - 残存リスク: main への悪意ある変更がレビューを通る、または管理者 bypass でマージされた場合、発行済みの不正証明書は有効期限まで失効できない。検知後にできるのは main の修正と binding の削除で、発行済み証明書を無効にできるのは client CA の forced rotation だけ (手順と戻し方は `.kiro/specs/kube-github-auth/design.md` の「client CA forced rotation の手順」)。write 権限保持者のアカウントが乗っ取られた場合は、その本人の binding の範囲で証明書を取得され得る
  - **レビューの扱い**: `kube-cert-issue.yml`・`kube-cert-validate.sh`・`kube-oidc.sh`・`kube-access/` の RBAC・`k3s-server` ロールの認証設定の変更は、cluster-admin 権限の変更と同じ扱いでレビューする
- **Environment `dr-recovery`**: 承認者は team `infra` で、起動者本人の承認を認める (別メンバーの確認は保証しない)。管理者 bypass 無効・deployment branch は main のみ。`dr-recovery.yml` が実行時に `verify-environment-protection.sh` で required reviewers (1 件以上)・管理者 bypass 無効・main 限定を検査し、満たさなければ DR を開始しない (Environment が未作成だと GitHub が承認なしで自動作成するため)。team へのメンバー追加は手動 (Terraform 管理外)
- **Environment `cms-staging-refresh`**: Terraform 管理外。承認者は team `infra`、管理者 bypass 無効・deployment branch は main のみ。`cms-staging-refresh.yml` が実行時に `verify-environment-protection.sh` で検査する
- **再検証が必要になる条件**: 許可ワークフローの追加・改名、リポジトリ・組織の移転・改名、GitHub OIDC の claim 形式の変更、k3s アップグレード (signer 設定・匿名認証の既定値)、Environment の名前・保護設定・team 構成の変更、ノード名・`tls-san` の変更、Tailscale ACL の変更 (`tag:ci` から 6443・10250 への到達が前提で、ACL の変更は PR 差分でしか検知できない)

### CMS の purge 用 Cloudflare API トークン

- 名前 `aramakisai-cms-cache-purge`。所有者は委員会の共有アカウント上のユーザー。権限は Zone > Cache Purge > Purge、対象 zone は aramakisai.com のみ。
- 用途: CMS が非公開化・削除した画像のエッジキャッシュを purge する。
- 値は GCP Secret Manager の `prod_CLOUDFLARE_PURGE_TOKEN`。`cms-prod` が env として読む。
- Terraform では発行しない。普段の `terraform apply` 用トークンにトークン発行権限 (User > API Tokens > Edit) を持たせると、漏えい時の被害がアカウント全体に及ぶため、ダッシュボードで手動発行する。
- ローテーション: ダッシュボードで再発行 → Secret Manager に新しい版を追加 → `cms-prod` を再デプロイする。

### CMS の R2 S3 互換キーとエクスポートの保持期間 (Terraform 外)

- ダッシュボード (R2 → Manage API tokens) で Account API トークンを 5 本発行する。いずれも TTL は無期限で、Specify bucket(s) で 1 バケットに絞る。R2 の権限はトークン単位で 1 種類のため、用途ごとに分ける。

  | トークン名 | バケット | 権限 | 登録先 (GCP Secret Manager) |
  | --- | --- | --- | --- |
  | `cms-prod-media` | `aramakisai-cms-media` | Object Read & Write | `prod_S3_ACCESS_KEY_ID`・`prod_S3_SECRET_ACCESS_KEY` |
  | `cms-staging-media` | `aramakisai-cms-media-staging` | Object Read & Write | `staging_S3_ACCESS_KEY_ID`・`staging_S3_SECRET_ACCESS_KEY` |
  | `cms-db-export` | `aramakisai-cms-db-exports` | Object Read & Write | `ops_EXPORT_S3_ACCESS_KEY_ID`・`ops_EXPORT_S3_SECRET_ACCESS_KEY` |
  | `cms-refresh-prod-media` | `aramakisai-cms-media` | Object Read only | `ops_REFRESH_PROD_MEDIA_S3_ACCESS_KEY_ID`・`ops_REFRESH_PROD_MEDIA_S3_SECRET_ACCESS_KEY` |
  | `cms-refresh-staging-media` | `aramakisai-cms-media-staging` | Object Read & Write | `ops_REFRESH_STAGING_MEDIA_S3_ACCESS_KEY_ID`・`ops_REFRESH_STAGING_MEDIA_S3_SECRET_ACCESS_KEY` |

- Terraform では発行しない。普段の `terraform apply` 用トークンにトークン発行権限を持たせると、漏えい時の被害がアカウント全体に及ぶため、ダッシュボードで手動発行する。
- ローテーション: ダッシュボードで再発行 → `gcloud secrets versions add <ID> --data-file=-` で新しいバージョンを登録 → 旧トークンを削除。
- ライフサイクルルール: `aramakisai-cms-db-exports` に `delete-after-30d` (prefix なし、作成から 30 日で削除) を設定している。30 日は仮の値。cloudflare provider 4.x にはライフサイクルのリソースが無いため、ダッシュボードで設定する。既定の Multipart Abort ルールはそのまま。

### web の CI 専用 Cloudflare トークン

- 名前 `aramakisai-web-ci`。権限は Workers Scripts Write・D1 Write・Workers R2 Storage Write がアカウント単位、Workers Routes Write が zone `aramakisai.com` 単位。
- Worker 単位と D1 の DB 単位は、API トークンの resource キーの形式が公開されておらず指定できなかった。
- R2 は、wrangler が使うアカウント API の objects エンドポイントがバケット単位のスコープでは 403 になるため、アカウント単位にした。

### Terraform の出力パラメータと外部連携
- **healthchecksio_mailserver_backup_ping_url**: mailserver バックアップの生存確認用。Infisical の `HEALTHCHECKS_MAILSERVER_BACKUP_PING_URL` へ反映。
- **netdata_room_id**: Netdata Cloud aramakisai-prod Room ID。Infisical の `NETDATA_CLAIM_ROOMS` へ反映し、エージェントの Claim に使用。

### Authentik OIDC エンドポイント仕様 (Cloudflare Access IdP 連携)
- Authentik の OAuth2 `authorize`/`token` エンドポイントは **slug 非スコープ**の共通パス（`/application/o/authorize/`, `/application/o/token/`）。`jwks`/`issuer`/`end-session` は引き続き slug スコープ（`/application/o/<slug>/jwks/` 等）。
- `access.tf` の `cloudflare_zero_trust_access_identity_provider.authentik` の `auth_url`/`token_url` にこの点を反映済み。設定変更時は `https://idp.aramakisai.com/application/o/<slug>/.well-known/openid-configuration` で実際のエンドポイントパスを確認してから合わせること（Authentik バージョンアップでパス仕様が変わり得る）。
- 2026-07-08: `access_applications` マップが長期間空だったため、この不一致（slug スコープの古い URL のまま）が実トラフィックで検証されず放置され、初めて Access アプリを追加した際に authorize 側 404 として顕在化した。
- **team domain 注意**: `variables.tf` の `cloudflare_access_redirect_uris` は Cloudflare Zero Trust Organization の実 `auth_domain`（例: `<random-words>.cloudflareaccess.com`）を使うこと。`<チーム名>.cloudflareaccess.com` という推測値は実際のteam domainと一致しないことがある。確認は `curl -H "Authorization: Bearer $CF_TOKEN" https://api.cloudflare.com/client/v4/accounts/<account_id>/access/organizations` の `auth_domain`。ここが Authentik 側 `allowed_redirect_uris`（strict match）と食い違うと "Redirect URI Error" になる。2026-07-08 に同様の理由で不一致を検知・修正。
- **grant_types 空リスト問題**: terraform-provider-authentik `< 2026.5.0` は OAuth2 Provider の `grant_types` 属性をサポートしておらず、新規作成された Provider は Authentik server 側で `grant_types` が空リストのままになる。この状態だと `authorize` は通っても `token` 交換時に `Invalid grant_type for provider`（400、認証ログには `auth_via: unauthenticated` として記録される）で失敗し、CF Access 側には「Failed to fetch user/group information from the identity provider」と表示される。2026-07-09 にプロバイダを `>= 2026.5.0` へ更新し、`authentik_provider_oauth2.cloudflare`/`room_presence` に `grant_types = ["authorization_code", "refresh_token"]` を明示（room_presence は従来 API 直接 PATCH で暫定対応していたものを Terraform 管理に統一）。既存の argocd/vaultwarden/roundcube/directus-* は 2026.5.0 未満の provider で作成済みのため元々値が入っており影響なし。
- **provider アップグレード時の副作用**: terraform-provider-authentik `2026.5.0` は `allowed_redirect_uris` の `redirect_uri_type` を新たに round-trip するようになった。HCL 側で明示していないと `"authorization" -> null` の diff が出て apply すると型指定が失われかねないため、既存の `allowed_redirect_uris` ブロック全てに `redirect_uri_type = "authorization"` を明示済み（2026-07-09）。同provider の今後のアップグレードでも `terraform plan` で全 `authentik_provider_oauth2.*` の diff を必ず確認すること。

### Zitadel の言語と自己登録
`zitadel-bootstrap` の resources タスクが、既定言語 `ja`・許可言語 `ja` のみ・ログインポリシーの `allowRegister=false`
(インスタンス既定と org 専用ポリシーの両方) を冪等に維持する。値は `vars/resources.yml` の `zitadel_default_language` /
`zitadel_allowed_languages` / `zitadel_login_allow_register`。

### Zitadel OIDC アプリの `idTokenUserinfoAssertion`
Zitadel の既定値は無効。Cloudflare Access は userinfo エンドポイントを呼ばず id_token 自体から
email claim を読むため、`ansible/roles/zitadel-bootstrap/vars/resources.yml` の
`zitadel_oidc_apps` で `cloudflare-access` エントリのみ `id_token_userinfo_assertion: true`
を指定している（CMS/roundcube 等の他アプリは userinfo を自前で呼ぶため不要）。

### ノード増減の検証 (festival-peak-scaleout)
手順は `docs/node-scaling-runbook.md`。Hetzner 実機の検証は `scripts/scaletest/scaletest.sh` を `infisical run --env=staging --path=/scaletest` 配下で実行する。専用の Hetzner プロジェクト `scaletest`・SSH 鍵 `scaletest-key`・Tailscale OAuth クライアント (scope `devices:core` と `auth_keys` の write、タグは `tag:scaletest` のみ) は再検証用に残す。検証 VM は `tag:scaletest` で登録され、本番ノードと他の検証 VM へは tailnet で到達できない (ノード間は private network `10.250.0.0/16`)。

### Terraform の適用範囲
`terraform/main.tf` の `locals.nodes` は `prod-node-1` のみ (単一ノード)。placement group は `terraform/placement.tf` に残す。

### Terraform の自動適用 (`terraform-apply.yml`)
- main への push (`terraform/**`・ワークフロー・判定スクリプトの変更) と `workflow_dispatch` で、最新の main を plan して apply する。
- 判定は `scripts/check-terraform-plan.py`。作成・更新・読み取りだけなら適用し、削除・置換・未知の操作を含めば何も適用せず失敗して Discord に通知する。例外は `tailscale_tailnet_key.k3s_nodes` の置換だけ。止まった変更は手元で apply する。
- 認証は WIF プール `terraform-apply` で SA `terraform-apply` を impersonate する (main 上の `terraform-apply.yml` に限定)。state 用トークンは Secret Manager の `tf_TFC_API_TOKEN`。
- SA の権限はプロジェクトの `roles/owner` (Terraform 管理) と、組織の `roles/resourcemanager.organizationViewer`・課金アカウントの `roles/billing.viewer` (Terraform 外の手動付与)。ドメイン所有確認の読み取りのため Site Verification の所有者にも加える。
- プロジェクトの owner を持つため、`terraform/**`・`terraform-apply.yml`・`check-terraform-plan.py` の変更は本番権限の変更としてレビューする。
- リポジトリが公開のため、plan ファイル・JSON・terraform の出力はランナーの一時領域に置き、ログと job summary にはリソースアドレスと操作種別だけを出す。失敗の詳細は手元の `terraform plan` で確認する。

### zitadel-bootstrap 系 playbook
本番では `ZITADEL_EXTERNAL_DOMAIN=idp.aramakisai.com` の指定が必須 (README のコマンド例参照)。`--check` 非対応: 参照 API の応答を前提とする処理が check モードで失敗する。

### Ansible 実行タイミング
- `null_resource` + `local-exec` は `main.tf` でコメントアウト済み。
- **Terraform 完了後、常に手動で Ansible を実行する**（設定変更のみの場合も同様）。

### k3s-bootstrap.yml の再実行安全性
- 稼働中クラスタに対し inventory 全ホスト・無引数で再実行でき、差分があるものだけを適用する（差分なしなら 2 回目は changed=0）。`--limit` / タグ / `--start-at-task` で非冪等タスクを避ける運用はしない。
- 事前検査（何も変更する前に失敗する。`--limit` を付けても実行される）: `DISCORD_OPS_WEBHOOK_URL` が空でない（`infisical run` 配下の目印を兼ねる）、制御ノードの HEAD が `git fetch origin main` 直後の origin/main と一致し `gitops/manifests/prod/cloudflared` と `gitops/root.yaml` に未コミット変更がない、全ノードに既存 K3s トークンがあるか `K3S_TOKEN` がある、join 先と既存トークンの CA が一致する（不一致は旧クラスタの残骸なので `k3s-uninstall.sh` を促して停止）、bootstrap Secret が未作成/空/ラベル欠落なら対応する env がある。
- bootstrap Secret（`cloudflared-token` / `infisical-auth` / `aramakisai-infra-repo`）は既存の非空値（空白のみは空扱い）とラベルを保持・修復する。上書きは `-e rotate_bootstrap_secrets=true`（全件）か `-e '{"rotate_bootstrap_secrets": ["infisical-auth"]}'`（個別）のときだけ。`cloudflared-token` を更新したときは cloudflared を `rollout restart` する。`infisical-auth` の素材は K3s identity の `INFISICAL_CLIENT_ID` / `INFISICAL_CLIENT_SECRET`。値は `environment:` 経由で渡し、シェル文字列に埋め込まない。
- cloudflared は Deployment が存在しないとき（初回）だけ `kubectl apply` する。以降は ArgoCD が管理するため触らない（別 field manager との共同所有によるドリフトを避ける）。root.yaml と ArgoCD は stdin / URL を server-side apply（`--force-conflicts`）し、`kubectl diff --server-side` に差分があるときだけ適用する。ArgoCD は `argocd_version` 固定で、稼働中のイメージタグがそれより新しいか判定できない（digest・非 semver）場合は中断する。K3s インストーラは `k3s_version` のタグに固定した `install.sh` を使い、server 1 台ごとに etcd の readyz と Node Ready（Cilium 導入済みのとき）を待ってから次へ進む。
- Cilium は `helm list` / `helm get values` の chart バージョンと values が一致すれば `helm` を実行しない。values は `cilium_values` が正本。
- `--check --diff` で、K3s バージョン・Cilium・Secret 作成・マニフェスト差分が「changed」として見える。

### Directus schema PR の staging 事前検証 (ApplicationSet)
- **背景**: `gitops/apps/staging/directus.yaml` は `targetRevision: main` のため、staging は PR マージ後にしかスキーマを受け取れない。一方 infra PR のマージ前チェックリスト（`aramakisai-web/.github/workflows/directus-schema-sync.yml` が生成、`scripts/check_staging_gate.py` が必須 status check として強制）は「staging での確認」を要求しており、マージ前に検証不能な構造的デッドロックがあった。
- **解決**: `gitops/apps/staging/directus-schema-preview-appset.yaml` の ApplicationSet(`pullRequest` generator)が、open な `directus-schema-*` PR ごとに ephemeral Application `directus-schema-preview-<PR番号>` を自動生成し、PR ブランチの `gitops/manifests/staging/directus-schema-preview/`(schema-configmap・migrations-configmap・schema-apply-job のみの kustomize overlay)を実 staging DB に適用する。`kustomize.nameSuffix: "-pr-<PR番号>"` でリソース名をユニーク化し、main を追跡する `directus-staging` Application(Deployment/DB/Service 等を専有管理)とのリソース競合を回避している。PR が閉じられると生成物は自動削除される。
- **認証**: PR 一覧取得には `aramakisai-infra` への `pull-requests: read-only` のみを持つ専用 GitHub App を使用（`ARGOCD_APPLICATIONSET_GITHUB_APP_*`、既存の書き込み権限を持つ web→infra 用 App とは分離）。

### Directus 画像最適化・アップロード制限・配信 (issue #177)
- **箱と中身の分担**: Directus コンテナイメージ・K8s マニフェスト・env は `aramakisai-infra` 所有、スキーマ・カスタム migration・拡張 (`/directus/extensions` 配下) は `aramakisai-web` 所有。
- **アップロードサイズ上限**: `directus_permissions.validation` の `filesize` 条件は「権限評価 → ディスク書込 → `filesize` 更新」の順で処理されるため評価時点で値が未確定で機能しない。実効的な唯一の手段が env `FILES_MAX_UPLOAD_SIZE`（`gitops/manifests/{prod,staging}/directus/deployment.yaml`、全ロール共通で 50mb 固定。executive の PDF 添付が通る値かつ Cloudflare Free プラン上限100MBの内側という基準で決定）。
- **hook 拡張の配信経路**: Deployment に ConfigMap `directus-extensions`（`aramakisai-web` 側 CI が生成、optional: true）を `/directus/extensions/hooks` にマウントする経路のみ用意している。`migrations` 用の別 ConfigMap（`/directus/extensions/migrations`、schema-apply Job 専用マウント）と衝突しないよう別パスにしている。
- **配信時変換は使わない**: 用途別サイズ (サムネイル/カード/詳細) の出し分けは Directus の Storage Asset Presets ではなく Cloudflare Image Transformations（zone setting `image_resizing`）+ Cache Rule で行う（`terraform/cloudflare_directus_assets.tf`）。理由は prod が `replicas: 1` / `limits.memory: 512Mi` の単一 pod で、配信時変換の計算をエッジに逃がして origin 負荷をゼロにするため。
- **Cache Rule が必要な理由**: Directus の asset URL は `/assets/<uuid>` で拡張子を持たず、Cloudflare の既定キャッシュルール（拡張子ベース）の対象外になる。`api.aramakisai.com` / `stg-api.aramakisai.com` の `/assets/*` を明示的にキャッシュ対象にする Cache Rule (`cloudflare_ruleset`, phase `http_request_cache_settings`) が別途必要。

### apex のスキャナ遮断 (WAF カスタムルール)
- `terraform/cloudflare_waf_scanners.tf` (`cloudflare_ruleset`, phase `http_request_firewall_custom`) が、`aramakisai.com` (apex、Cloudflare Workers) への脆弱性スキャナを Worker 起動前に `block` する。Worker が 404 を返すだけの要求で起動回数と CPU 時間を消費するのを避けるため。
- 遮断対象は正規利用の無いものに限る:
  - 拡張子 `php/asp/aspx/jsp/sql/env/pem/key/yml/yaml/bak/old/zip/sqlite`
  - `/.well-known/` 以外のドットファイル (`/.env`・`/.git` 等)
  - 前方一致 `/wp-`・`/wordpress`・`/xmlrpc`・`/@fs/`・`/cgi-bin/`・`/phpmyadmin`・`/_debugbar/`・`/_profiler/`・`/flowise/`・`/api/fs/`・`/api/designer/`
  - 完全一致 `/graphql`・`/api/graphql`・`/v1/graphql`・`/server-status`・`/credentials`・`/secure`・`/backoffice`・`/read-document`・`/gcp-service.json`・`/service_account.json`・`/stripe.config.js`・`/config.json`・`/config.js`・`/runtime-config.js`・`/configuration.js`・`/openapi.json`・`/api/config`・`/api/env`・`/api/v1/settings`・`/api/inngest`・`/api/templates/preview`
  - `*.json`・`*.js` は manifest や Next.js チャンクがあるため拡張子では遮断しない。
  - `/2025/*` の旧 URL リダイレクトと正規ページ・`/api/{parking,signage,stamps}` には当たらない。
- 他ホスト (cms の `/api/graphql` 等) は正規利用があるため `http.host eq "aramakisai.com"` で限定する。
- Free プランはカスタムルール 5 件まで・regex 不可 (`matches` は Business 以上)。パターンは 1 ルールに `or` で束ねて枠を使い切らないようにしている。zone あたり entrypoint は 1 つなので、追加するルールはこの ruleset に足す。

### ホストOS自動更新・K3sバージョン追従の設計判断
- 自動再起動時刻は `os_auto_update_reboot_time_jst`（JST 03:30）を基準に、`groups['all']` 内の順序 × `os_auto_update_reboot_stagger_minutes`（30 分）ずつ後ろへずらす（先頭ノードは基準のまま）。ノードの OS は UTC のため、`Automatic-Reboot-Time` にはタイムゾーン指定が無く、UTC に換算した値 (`os_auto_update_host_reboot_time_utc`) を渡す。server 複数台の同時再起動による etcd クォーラム喪失を避けるため。30 分は 1 台の再起動・k3s の etcd 復帰・Pod 再スケジュールに十分な余裕として置いた値。
- ホストOSパッケージ更新は Debian 標準機能(`unattended-upgrades` + `apt-daily-upgrade.timer` + `Automatic-Reboot`)に完全委任し、Ansibleロール `os-auto-update` は設定ファイル配布と結果通知のみを担う(独自の適用/再起動ロジックは実装しない)。
- 自動適用の対象 origin は `-security`・`-updates` に加え、Debian 既定と同じポイントリリース (`origin=Debian,codename=${distro_codename},label=Debian`)。backports は対象外。
- Discord 通知は異常時のみ(平常時は無送信): 修正版が apt にあるのに未適用 / debsecan 失敗・未インストール / `reboot-required` が26時間以上残存。再起動の要否自体は通知せず `Automatic-Reboot` のノード毎ずらしに任せる。
- **既知の落とし穴**: Debian 13 (trixie) の `unattended-upgrades` 2.12 では `Unattended-Upgrade::Allowed-Origins` は非推奨のlegacyキー名で、実機では `get_allowed_origins_legacy()` 内でクラッシュする。正しいキー名は `Unattended-Upgrade::Origins-Pattern` で、security origin行は `"origin=Debian,codename=${distro_codename}-security,label=Debian-Security";` の形式(`-security` サフィックス必須)。実機検証(prod-node-1)で発見・修正済み。
- **既知の落とし穴**: Ansible `template` モジュール(Jinja2)でbashスクリプトを配布する際、bashのパラメータ展開 `${#変数名}`(文字列長取得)の `{#` がJinja2のコメント開始タグと誤認識され `Missing end of comment tag` エラーになる。文字列長取得は `wc -c` 等で代替する。
- Discord webhook通知は本文が2000文字を超えると送信が失敗する(`{"content": ["Must be 2000 or fewer in length."]}`)。`debsecan` 等の可変長コマンド出力を含める場合は要約(件数のみ)+最終メッセージのtruncateガードの二重対策が必要。
- K3sバージョン追従は検知(週次cron)・適用(workflow_dispatch、入力パラメータなし)を分離し、Gitコミット(`ansible/inventory/tailscale.yml` の `k3s_version` 変更PR)を承認の起点とすることで、シングルノード構成でのロールバック手段の限定さに対し人間承認を必須化している。

### Zitadel login v4.18 以降の PAT 必須化
login は起動時に認証情報を検証し、PAT が無い・拒否された・読めないときは `process.exit(1)` して CrashLoop する。
新規構築や DR 時は、`zitadel-bootstrap` が `kubectl exec -c login` で回収する PAT 経路が login の CrashLoop で使えない
可能性がある(loginコンテナが起動しないと exec できない)。この経路に依存する手順は要見直し。

## 監視スタック

Grafana Cloud は解約済みで使用しない。単一ノード (CX33) のメモリ予算内で収まる軽量な構成に置き換えている。クラスター内には Prometheus 等のメトリクス保存基盤を置かず、各コンポーネントが外部 SaaS または GitHub Actions 完結で完結する。

| コンポーネント | 役割 | 通知先 |
|--------------|------|--------|
| Netdata (child agent, `gitops/apps/prod/netdata.yaml`) | btop 相当の即時メトリクス可視化 (Netdata Cloud経由で閲覧) | なし (`[health]`/`[ml]` 無効、閲覧のみ) |
| Falco + Falcosidekick (`gitops/apps/prod/falco.yaml`) | eBPF ランタイム侵入検知 | Discord (`DISCORD_OPS_WEBHOOK_URL`) |
| UptimeRobot (`terraform/uptimerobot.tf`) | 公開エンドポイントの外形監視 | UptimeRobot 通知設定 |
| Healthchecks.io (`terraform/healthchecksio.tf`) | mailserver バックアップ (VolSync) の dead man's switch | Healthchecks.io 通知設定 |
| DR Trigger (`.github/workflows/dr-trigger.yml`, 5分毎cron) | Tailscale 疎通 + idp/argocd/webmail 複合検出によるノード障害判定 | Discord + `dr-incident` Issue (通知のみ。復旧は人が `dr-recovery.yml` を起動し Environment 承認) |
| Infra Health Check (`.github/workflows/infra-health-check.yml`, 15分毎cron) | CNPG WAL アーカイブ失敗 (`Cluster.status.conditions` の `ContinuousArchiving`)、全ノードのルートディスク使用率 (閾値 85%。`kubectl get nodes` の一覧を対象に、各ノードの kubelet `https://<node>:10250/stats/summary` を ClusterRole `gha-infra-health-check` の `nodes` get/list と `nodes/stats` get で読む。`INFRA_HEALTH_NODE_NAME` 指定時はそのノードのみ。Issue キーは `disk-<node>`) | Discord。状態は GitHub Issue (ラベル `infra-alert`) で管理し、解消時に自動クローズ |

| 運用ダッシュボード (`gitops/apps/prod/ops-dashboard.yaml`、`dash.aramakisai.com`) | 上記の各情報源 (Falco webhook・Kubernetes・メール・外部 SaaS の利用枠と期限) を collector が集約して admin に表示。開催日当日の監視画面 (`/admin/festival`) で項目を判定し、異常・回復を当日専用の Discord webhook へ通知する (評価ループの生存は Healthchecks.io `festival-monitor` で確認)。タイルの推移の表示のため、既存の collector の SQLite に 1 分値 (`festival_history`) を 24 時間分だけ持つ (時系列の保存基盤は置かない)。それ以外の情報源は閲覧用の集約画面で、通知系の代替ではない。ノードのディスク使用率は `dashboard.toml` の servers 全ノードの kubelet `https://<InternalIP>:10250/stats/summary` (`node.fs`) を ServiceAccount トークンと ServiceAccount の `ca.crt` (k3s の server CA で kubelet 提供証明書を検証できる) で読む。ClusterRole `ops-dashboard-collector` に `nodes/stats` get を持つ | Discord (`DISCORD_FESTIVAL_WEBHOOK_URL`、当日監視のみ)。Falcosidekick は Discord に加えて collector へも webhook 転送 |

Netdata・Falco はいずれもリソース予算 (requests/limits) を明示的に絞ってデプロイしている。値を変更する際は `make kubectl ARGS="top pod -n monitoring"` で実メモリを確認すること。

Netdata child は chart を `3.7.175` に固定し、`[db] db = dbengine` とし、保存先を hostPath で永続化されている `/var/lib/netdata/cache` へ移して (`[directories] cache`) ノードのディスクに履歴を残し (storage tier・保持期間は既定)、`[plugins]` で `netflow`・`scripts.d`・`network-viewer` を無効化している。dbengine はキャッシュ分のメモリを使うため、child の memory limit は 512Mi としている。chart のバージョンを上げる際は同梱プラグインの増減とメモリ増加を確認すること。

### 監視の誤検知除外設定 (Falco カスタムルール)
eBPF ランタイム侵入検知（Falco）において、コントロールプレーン連携やコンテナ固有の正常な動作によるアラート誤検知を回避するため、以下の除外ルール（`gitops/helm-values/prod/falco.yaml`）を適用している：
- **k8s API サーバーアクセス除外**: `argocd`、`authentik`、`cloudnative-pg-operator`、`netdata`、CNPG postgres ポッドのインスタンスマネージャ（`proc.name=manager`、PostgreSQL 16.8）、および `vaultwarden-rbac-sync`（`docker.io/alpine/k8s` イメージ、cronjob=`sync` / trigger receiver=`trigger-receiver`）による API 定常アクセスを除外。※`container.image.repository` はレジストリ接頭辞込み（`docker.io/alpine/k8s`）で一致させる必要があり、接頭辞を欠くと除外が無効化される点に注意。
- **k3s 再起動時の API 再接続除外**: k3s (API server) 再起動時は各コントローラが一斉に再接続し `Contact K8S API Server From Container` として発報される。`volsync`・`cert-manager`（controller/webhook/cainjector）・`external-secrets`・`ingress-nginx`・`argocd-dex`・`reloader`・`ops-dashboard` (collector、python イメージ) を namespace + イメージ（リポジトリ名、タグなし）の組で、CNPG instance manager は `prod` と `zitadel` の両 namespace で除外。namespace 単位の丸ごと除外はしない。
- **正常な `/etc` 配下書き込み除外**: `docker-mailserver`（起動時の設定再生成。`start-mailserver.sh`・`sort`・`bash` 等 多数プロセスから広範に書き込むため proc.name 列挙では漏れる。`docker.io/mailserver/docker-mailserver` イメージ単位で除外）、`cert-manager`（update-ca-certificates）による正常な `/etc` 内ファイルの書き込み・変更処理、および host 上の `k3s-server` による `/etc/rancher/k3s/k3s.yaml` の再生成（k3s 起動のたびに発生）を除外。cert-manager の除外は `proc.name` が 15 文字で切り詰められるため `proc.exepath`（`/usr/sbin/update-ca-certificates`）で比較する。host の自動更新で ca-certificates が更新される際は dpkg/apt の子孫（postinst・`update-ca-certificates`・`ldconfig`）が書き込むため、`container.id=host` かつ祖先 6 世代以内に `package_mgmt_binaries` がいる場合に限り、`/etc/ssl/certs/` 配下・`/etc/ca-certificates.conf*`・`/etc/ld.so.cache~` への書き込みだけを除外（`dpkg_descendant` macro）。
- **stdout/stdin ネットワークリダイレクト除外**: `authentik` server（gunicorn/dumb-init が worker 通信のため `dup3` でソケットへ張り替える正常動作）による `Redirect STDOUT/STDIN to Network Connection in Container` の発報を除外。

## Development Environment

### Required Tools & Rules
- `terraform >= 1.9`, `ansible >= 2.14`, `kubectl`, `tailscale` (SSH接続用), `gh` (2.87.0 以上。`make kube-login` が使う), `infisical` (Ansible と旧基盤の検証用), `uv`
- **Infisical が Single Source of Truth**。`.env` などのローカルファイルは無効化されており、`infisical run --` 経由で環境変数を注入する。

### Common Commands
```bash
# IaC 差分確認 / 適用 (事前に gcloud auth application-default login --scopes=openid,https://www.googleapis.com/auth/userinfo.email,https://www.googleapis.com/auth/cloud-platform,https://www.googleapis.com/auth/sqlservice.login,https://www.googleapis.com/auth/siteverification)
terraform -chdir=terraform plan
terraform -chdir=terraform apply

# Ansible 単体実行 / K3s アップデート
infisical run -- ansible-playbook -i ansible/inventory/tailscale.yml ansible/playbooks/k3s-bootstrap.yml
infisical run -- ansible-playbook -i ansible/inventory/tailscale.yml ansible/playbooks/k3s-bootstrap.yml -e "k3s_version=v1.36.3+k3s1"

# kubectl: 初回と 7 日ごとに証明書を発行してからコンテキスト aramakisai-prod で実行 (kubectl を直接叩かない)
make kube-login
make kubectl ARGS="get pods -A"

# K3s バージョン差分の手動確認 (通常は週次cronで自動実行)
# GitHub Actions の k3s-version-check.yml を workflow_dispatch で手動トリガー

# K3s アップグレード適用 (mainブランチの k3s_version を承認後に反映)
# GitHub Actions の k3s-upgrade.yml を workflow_dispatch で手動トリガー (入力パラメータなし)

# ホストOS自動更新の状態確認 (prod-node-1)
ssh root@prod-node-1 "systemctl status os-update-notify.timer; cat /var/run/reboot-required 2>/dev/null || echo 'reboot不要'"
```

### Infisical で管理するシークレット一覧
- **IaC & 認証**: `HCLOUD_TOKEN`, `CLOUDFLARE_API_TOKEN`, `TAILSCALE_OAUTH_CLIENT_ID`, `TAILSCALE_OAUTH_CLIENT_SECRET`, `TF_VAR_tailscale_api_key`, `TF_VAR_authentik_cf_client_id`, `TF_VAR_authentik_cf_client_secret`
- **Terraform 入力 (GCP Secret Manager `tf_TF_VAR_<name>`)**: `cf_server_tunnel_secret`, `tailscale_acl_owner_email`, `zitadel_cf_access_client_id`, `zitadel_cf_access_client_secret` ほか (`terraform/gcp_tf_inputs.tf` が読む。`zitadel_cf_*` は `terraform/access.tf` の Cloudflare Access 向け Zitadel OIDC IdP 登録用で、`ansible/roles/zitadel-bootstrap` が作成する cloudflare-access OIDC Application の発行値)
- **Ansible & 復旧**: `K3S_TOKEN`, `CLOUDFLARE_TUNNEL_TOKEN`, `CLOUDFLARE_TUNNEL_ID`, `INFISICAL_CLIENT_ID`, `INFISICAL_CLIENT_SECRET` (Infisical 読取用 CI identity。infisical-auth の素材も兼ねる), `ARGOCD_GITHUB_DEPLOY_KEY`, `CI_SSH_PRIVATE_KEY`, `TFC_API_TOKEN`, `TFC_WORKSPACE_ID`, `TAILSCALE_TAILNET` (復旧は `TAILSCALE_OAUTH_CLIENT_ID/SECRET` の書込権限付きクライアントを使用)
- **Cloudflare Access (E2E CI)**: `CF_ACCESS_CLIENT_ID`, `CF_ACCESS_CLIENT_SECRET`（`aramakisai-web` の Playwright E2E テストが Cloudflare Access の Authentik ログインを迂回するための Service Token。`terraform/access.tf` の `cloudflare_zero_trust_access_service_token.e2e_ci` が発行元。`aramakisai-web` 側 `staging-e2e-verification` spec が前提としていた secret 名と一致しており乖離なし）
- **アプリ用シークレット**:
  - **Authentik**: `AUTHENTIK_SECRET_KEY`, `AUTHENTIK_DB_PASSWORD`, `NOREPLY_SMTP_PASSWORD`（`noreply@aramakisai.com` 用 SMTP パスワード。Vaultwarden・Directus の SMTP 設定と mailserver の noreply passwd-file 生成でも同一キーを再利用） <!-- confidential:allow -->
  - **DMS**: `MAILSERVER_LDAP_BIND_PASSWORD`(Authentik LDAP 用、現在はどこからも参照しない), `MAILSERVER_DKIM_KEY`, `MAILSERVER_RESTIC_PASSWORD`, `B2_APPLICATION_KEY_ID`, `B2_APPLICATION_KEY`
  - **Directus**: `DIRECTUS_SECRET`, `DIRECTUS_ADMIN_EMAIL`, `DIRECTUS_ADMIN_PASSWORD`, `DIRECTUS_DB_PASSWORD`, `EMAIL_SMTP_PASSWORD`（Authentik の `NOREPLY_SMTP_PASSWORD` を再利用、新規キーなし）, `DIRECTUS_STAGING_SECRET`, `DIRECTUS_STAGING_ADMIN_EMAIL`, `DIRECTUS_STAGING_ADMIN_PASSWORD`, `DIRECTUS_STAGING_DB_PASSWORD`（staging 用）, `DIRECTUS_LICENSE_KEY`（Open Innovation Grant Key。prod/staging で同一キーを共有し `LICENSE_KEY` env に注入。5 activations枠を消費するため、DB復元先PUBLIC_URL変更時やインスタンス破棄前は要注意）。`directus-db` のメモリ制限は、通常稼働時は約60MiBだが、barman-cloud-backup や wal-archive などのバックアップ処理に伴うメモリスパイクで OOM クラッシュループするのを回避するため、制限を `512Mi` に設定。
  - **Alloy**: `LOKI_URL`, `LOKI_USERNAME`, `LOKI_PASSWORD`, `PROMETHEUS_REMOTE_WRITE_URL`, `PROMETHEUS_USERNAME`, `PROMETHEUS_PASSWORD`
  - **Roundcube**: `MAIL_OAUTH2_CLIENT_SECRET`（Authentik時代）, `MAIL_OAUTH2_CLIENT_SECRET_ZITADEL`, `ROUNDCUBE_OIDC_CLIENT_ID`（Zitadel OIDC App）, `ROUNDCUBE_DES_KEY`
  - **Presence Tracker**: `TF_VAR_authentik_room_presence_client_secret` (TF/ESO共用), `PRESENCE_AUTH_SECRET`, `PRESENCE_AUTHENTIK_API_TOKEN`, `PRESENCE_RESET_SECRET`, `PRESENCE_DISCORD_BOT_TOKEN`
  - **Vaultwarden**: `VAULTWARDEN_ADMIN_TOKEN`, `VAULTWARDEN_DB_PASSWORD`, `VAULTWARDEN_ORG_CREATION_USERS`, `VAULTWARDEN_OIDC_CLIENT_ID`, `VAULTWARDEN_OIDC_CLIENT_SECRET`, `VAULTWARDEN_RESTIC_REPOSITORY`, `VAULTWARDEN_RESTIC_PASSWORD`（SMTP は専用キーを持たず、Authentik の `NOREPLY_SMTP_PASSWORD` を再利用）
  - **Directus SSO**: `DIRECTUS_PROD_OIDC_CLIENT_SECRET`（prod 用 Authentik OIDC Client Secret）, `DIRECTUS_STG_OIDC_CLIENT_SECRET`（stg 用）。`DIRECTUS_PROD_OIDC_CLIENT_ID` / `DIRECTUS_STG_OIDC_CLIENT_ID` は `"directus-prod"` / `"directus-stg"` 固定でコードに直書き（変数なし）。
  - **Vaultwarden RBAC Sync**: `VAULTWARDEN_RBAC_SYNC_AUTHENTIK_API_TOKEN`（`PRESENCE_AUTHENTIK_API_TOKEN`と同パターン、`terraform/authentik_vaultwarden_rbac_sync.tf`で発行）, `VAULTWARDEN_RBAC_SYNC_SERVICE_ACCOUNT_CLIENT_ID`, `VAULTWARDEN_RBAC_SYNC_SERVICE_ACCOUNT_CLIENT_SECRET`（Vaultwarden専用サービスアカウントのPersonal API Key、手動ブートストラップ必須）, `TF_VAR_vaultwarden_rbac_sync_trigger_token`（Trigger Receiver共有ベアラートークン）, `DISCORD_OPS_WEBHOOK_URL`（既存キーを再利用、新規作成なし）
  - **os-k3s-auto-update**: 新規シークレットなし。既存 `DISCORD_OPS_WEBHOOK_URL` を再利用し、`ansible/roles/os-auto-update`(ホストOS更新結果通知)・`.github/workflows/k3s-version-check.yml`・`.github/workflows/k3s-upgrade.yml` の3箇所で新規に利用。
  - **ArgoCD ApplicationSet (directus-schema-preview)**: `ARGOCD_APPLICATIONSET_GITHUB_APP_ID`, `ARGOCD_APPLICATIONSET_GITHUB_APP_INSTALLATION_ID`, `ARGOCD_APPLICATIONSET_GITHUB_APP_PRIVATE_KEY`（aramakisai-infra への `pull-requests: read-only` のみを持つ専用 GitHub App。PR generator が open な `directus-schema-*` PR を検出するために使用）
  - **Zitadel**: `ZITADEL_MASTERKEY`, `ZITADEL_DB_PASSWORD`, `ZITADEL_LOGIN_SESSION_COOKIE_SECRET`（login v2 UIのセッションCookie署名鍵。32文字以上必須で、`openssl rand -base64 32`で生成する。ExternalSecret経由で`ZITADEL_SESSION_COOKIE_SECRET`としてloginコンテナへ渡す。未設定・32文字未満だとloginがreadyにならない）, `ZITADEL_LOGIN_CLIENT_PAT`（login v2 UIコンテナがZitadel APIを呼ぶためのmachine user `login-client`(IAM_LOGIN_CLIENT)のPAT。`ansible/playbooks/zitadel-login-client-pat.yml`が現行値の有効性を確認し、無効/未登録時のみ発行・登録する。FirstInstanceのPATファイル書き出しはインスタンス初期化時の一度きりのため、Pod再作成で失われないようInfisical→ExternalSecret経由で渡す）, `TF_VAR_zitadel_token`（project/role/application/action等のZitadelリソース管理はTerraform providerからAnsible(`ansible/roles/zitadel-bootstrap`のresourcesタスク)へ移行済み。このキーは元々Terraform provider用PATだったが、同一のPAT(machine user: `terraform-provider`, role: `IAM_OWNER`)をAnsible実行時にも`infisical run --env=prod`経由でそのまま再利用する）。RPアプリ側(CMS/Vaultwarden/Roundcube)のOIDC Client Secret・`DOVECOT_ZITADEL_AUTH_PAT`・`ZITADEL_INVITE_RECOVERY_SA_PAT`は、Ansible role初回実行時に新規発行されローカルファイルへ一時保存される値を手動登録する(想定キー名は`ansible/roles/zitadel-bootstrap/vars/resources.yml`の`infisical_hint`参照)。`ARGOCD_OIDC_CLIENT_ID_ZITADEL` / `ARGOCD_OIDC_CLIENT_SECRET_ZITADEL`(ArgoCD SSO用Zitadel OIDC App `argocd`。`ansible/playbooks/zitadel-oidc-apps.yml`がアプリ作成時に自動登録する。旧`ARGOCD_OIDC_CLIENT_SECRET`はauthentik時代の値として残す)

  - **ノード増減の検証 (staging の `/scaletest` フォルダ。prod には置かない)**: `SCALETEST_HCLOUD_TOKEN`（検証専用 Hetzner プロジェクトの Read & Write トークン）, `SCALETEST_TS_CLIENT_ID`, `SCALETEST_TS_CLIENT_SECRET`（検証専用 Tailscale OAuth クライアント。`tag:scaletest` 限定）, `SCALETEST_TAILNET`, `K3S_TOKEN`（検証クラスタ専用のランダム値。prod の同名キーとは別）
  - **運用ダッシュボード (ops-dashboard)**: portal 用 `OPS_PORTAL_OIDC_CLIENT_ID`, `OPS_PORTAL_OIDC_CLIENT_SECRET`（`zitadel-bootstrap` が自動登録）, `OPS_PORTAL_COOKIE_SECRET`（32 バイトのランダム値）, `PORTAL_NOTION_URL`, `PORTAL_GOOGLE_DRIVE_URL`, `PORTAL_DISCORD_URL`（内部向けリンクの URL。空ならそのリンクだけ非表示）。collector 用 `OPS_ZITADEL_READER_PAT`, `OPS_FALCO_WEBHOOK_TOKEN`（Falcosidekick から collector への webhook 認証。falcosidekick 側の ExternalSecret も同キーを参照）, `OPS_HCLOUD_READ_TOKEN`, `OPS_CLOUDFLARE_READ_TOKEN`, `OPS_GITHUB_APP_ID`, `OPS_GITHUB_APP_INSTALLATION_ID`, `OPS_GITHUB_APP_PRIVATE_KEY`, `OPS_TFC_TOKEN`, `OPS_NETDATA_API_TOKEN`, `OPS_TAILSCALE_OAUTH_CLIENT_ID`, `OPS_TAILSCALE_OAUTH_CLIENT_SECRET`, `OPS_UPTIMEROBOT_READONLY_KEY`, `OPS_HEALTHCHECKS_READONLY_KEY`。当日監視用 `DISCORD_FESTIVAL_WEBHOOK_URL`（当日専用の通知先。他の送信元と共用しない）, `HEALTHCHECKS_FESTIVAL_MONITOR_PING_URL`（`terraform output healthchecksio_festival_monitor_ping_url` を登録）, `SIGNAGE_QUAKE_STATUS_TOKEN`（地震リレー `/status` の読み取り。web 側リレーの secrets-file と共用。`openssl rand -hex 32`）, `OPS_PARKING_HEALTH_TOKEN`（駐車場の判定状態の読み取り。`collector-secrets` に渡す。`openssl rand -hex 32`）, `OPS_SIGNAGE_ACCESS_CLIENT_ID`, `OPS_SIGNAGE_ACCESS_CLIENT_SECRET`（collector 用 Access サービストークン。`terraform output` で取り出して登録）、`OPS_FESTIVAL_PRIVATE_THRESHOLDS`（公開しない閾値を JSON のオブジェクトで 1 つにまとめた値）。mailserver の mail-agent 用 `OPS_MAIL_AGENT_TOKEN`（collector と共有）。Hetzner Object Storage の利用量取得には既存の `HETZNER_OS_ACCESS_KEY_ID` / `HETZNER_OS_SECRET_ACCESS_KEY` を、Cloudflare・Netdata の利用量取得には既存の `TF_VAR_cloudflare_account_id` / `TF_VAR_netdata_space_id` を再利用する

#### 手動発行する資格情報 (ops-dashboard)
Terraform・Ansible で発行できないため、各サービスの管理画面で発行し infisical CLI で prod のルートパスに登録した。値を端末出力・リポジトリ・会話ログに残さない。ローテーションは同じ方法で再発行して同じキーを上書きする。

| 資格情報 | 権限 | 所有アカウント | Infisical キー | ローテーション |
|----------|------|----------------|----------------|----------------|
| Hetzner Cloud API トークン | プロジェクトの Read | インフラ運用の Hetzner プロジェクト | `OPS_HCLOUD_READ_TOKEN` | 期限なし。担当者交代時・漏洩疑い時 |
| Cloudflare アカウント API トークン | Billing Read、Account Analytics Read、Access: Audit Logs Read、Cloudflare Tunnel Read、Zone: Analytics Read (aramakisai.com) | aramakisai の Cloudflare アカウント所有 (個人に紐づかない) | `OPS_CLOUDFLARE_READ_TOKEN` | 有効期限 1 年。期限前に再発行し `dashboard.toml` の `credentials` の期限日も更新 |
| GitHub App `aramakisai-ops-dashboard` | Repository: Actions/Pull requests/Issues/Metadata read、Organization: Administration read。`aramakisai-infra`・`aramakisai-web` のみにインストール。Webhook 無効 | aramakisai organization 所有 | `OPS_GITHUB_APP_ID`, `OPS_GITHUB_APP_INSTALLATION_ID`, `OPS_GITHUB_APP_PRIVATE_KEY` | 秘密鍵は期限なし。担当者交代時・漏洩疑い時に再生成。インストールトークンは ESO が 30 分ごとに更新 |
| HCP Terraform organization トークン | organization トークン (Explorer と subscription の GET のみ使用) | aramakisai organization | `OPS_TFC_TOKEN` | 有効期限 12 か月。期限前に再発行し `dashboard.toml` の期限日も更新 |
| Netdata Cloud API トークン | `scope:grafana-plugin` | Netdata space を所有する運用アカウント | `OPS_NETDATA_API_TOKEN` | 期限なし。所有アカウント引き継ぎ時に再発行 |
| Tailscale OAuth クライアント | `devices:core:read`, `users:read` (タグなし。Terraform 用とは別に発行) | aramakisai の tailnet | `OPS_TAILSCALE_OAUTH_CLIENT_ID`, `OPS_TAILSCALE_OAUTH_CLIENT_SECRET` | 期限なし。担当者交代時・漏洩疑い時 |
| UptimeRobot Read-Only API キー | get 系のみ | aramakisai の UptimeRobot アカウント | `OPS_UPTIMEROBOT_READONLY_KEY` | 期限なし。担当者交代時・漏洩疑い時 |
| Healthchecks.io 読み取り専用 API キー | プロジェクトの read-only | aramakisai の Healthchecks.io プロジェクト | `OPS_HEALTHCHECKS_READONLY_KEY` | 期限なし。担当者交代時・漏洩疑い時 |
| Cloudflare Access サービストークン `collector_signage_stats` | `aramakisai.com/api/signage/stats` だけを宛先にした Access アプリの non_identity ポリシー (`/api/signage/notify`・`/ws` は通さない)。Terraform (`terraform/access.tf`) で発行するが、出力値は手動で登録する | aramakisai の Cloudflare アカウント | `OPS_SIGNAGE_ACCESS_CLIENT_ID`, `OPS_SIGNAGE_ACCESS_CLIENT_SECRET` | 有効期間 8760h (30 日前から `create_before_destroy` で更新)。再発行後に `dashboard.toml` の `credentials` の期限日も更新 |

### Commit Protection & Coding Standards
- **パス漏洩防止**: pre-commit フック `scripts/check-confidential-info.py` がローカル絶対パスや非許可メールのコミットをブロック。
- **メールアドレス命名規則**:
  - プロジェクト関連のサンプル: `<username>@aramakisai.invalid`
  - 一般外部ドメインのサンプル: `<username>@example.invalid`
  - 実設定で必要な実アドレスは、行末に `# confidential:allow` (MDは `<!-- confidential:allow -->`) を付与。

---
_Document standards and patterns, not every dependency_
