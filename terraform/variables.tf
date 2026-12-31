# ============================================================
# Hetzner Cloud
# ============================================================

variable "hcloud_location" {
  description = "Hetzner データセンターロケーション (fsn1/nbg1/hel1)"
  type        = string
  default     = "fsn1"
}

variable "hcloud_image" {
  description = "ノードのベース OS イメージ"
  type        = string
  default     = "debian-13"
}

# ============================================================
# Tailscale
# ============================================================

variable "tailscale_tailnet" {
  description = "Tailnet 名 (Tailscale admin console の Organization name)"
  type        = string
  default     = "aramakisai.com"
}

variable "tailscale_tags" {
  description = "Tailscale ノードに付与する ACL タグ (tag: prefix 込みで指定)"
  type        = list(string)
  default     = ["tag:k3s-node"]
}

variable "tailscale_api_key" {
  description = "Tailscale API キー (null_resource の Tailscale ポーリングで使用)"
  type        = string
  sensitive   = true
  default     = ""
  # 環境変数 TF_VAR_tailscale_api_key または TAILSCALE_API_KEY から設定
}

# ============================================================
# Cloudflare
# ============================================================

# ============================================================
# Cloudflare Access × Authentik OIDC
# ============================================================

variable "authentik_cf_client_id" {
  description = "Authentik OIDC Client ID (Cloudflare Access IdP 登録用)"
  type        = string
  sensitive   = true
  default     = ""
  # Authentik はクラスター上で動くため初回 apply 時は空でよい
  # Authentik セットアップ後に HCP Terraform ワークスペースで設定して再 apply する
}

variable "authentik_cf_client_secret" {
  description = "Authentik OIDC Client Secret"
  type        = string
  sensitive   = true
  default     = ""
  # 同上
}

# ============================================================
# Authentik IaC
# ============================================================

variable "authentik_url" {
  description = "Authentik API Endpoint URL"
  type        = string
  default     = "https://idp.aramakisai.com"
}

variable "authentik_token" {
  description = "Authentik Admin API Token"
  type        = string
  sensitive   = true
  default     = ""
}

variable "discord_client_id" {
  description = "Discord OAuth2 Client ID"
  type        = string
  default     = ""
}

variable "discord_client_secret" {
  description = "Discord OAuth2 Client Secret"
  type        = string
  sensitive   = true
  default     = ""
}

variable "roundcube_oauth2_client_secret" {
  description = "Roundcube OAuth2 Client Secret (aramakisai-mail)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "argocd_oidc_client_secret" {
  description = "ArgoCD OIDC Client Secret (argocd)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "authentik_room_presence_client_secret" {
  description = "Room Presence Tracker OIDC Client Secret (aramakisai-room-presence)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "vaultwarden_oidc_client_secret" {
  description = "Vaultwarden OIDC Client Secret (vaultwarden)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "cloudflare_access_redirect_uris" {
  description = "Cloudflare Access OIDC Redirect URIs"
  type        = list(string)
  # team domain は Cloudflare Zero Trust Organization の auth_domain (Access > Settings > Custom Pages 等で確認)
  # `curl -H "Authorization: Bearer $CF_TOKEN" https://api.cloudflare.com/client/v4/accounts/<account_id>/access/organizations` で取得可能
  default = ["https://summer-smoke-c298.cloudflareaccess.com/cdn-cgi/access/callback"]
}

variable "discord_guild_id" {
  description = "Discord Server/Guild ID to sync roles and membership from"
  type        = string
  default     = ""
}

variable "mailserver_ldap_bind_password" {
  description = "LDAP Bind Password for DMS service account"
  type        = string
  sensitive   = true
  default     = ""
}

variable "cms_prod_oidc_client_secret" {
  description = "Payload CMS prod OIDC Client Secret (cms-prod)"
  type        = string
  sensitive   = true
  default     = ""
}


variable "vaultwarden_rbac_sync_trigger_token" {
  description = "vaultwarden-rbac-sync Trigger Receiver共有ベアラートークン (Authentik側のExpression Policy/Webhookに埋め込む)"
  type        = string
  sensitive   = true
  default     = ""
}

# ============================================================
# Cloudflare Access × Zitadel OIDC
# ============================================================
#
# project/role/application/action等のZitadelリソース管理主体はterraform-provider-zitadel
# (gRPC専用)からAnsible経由のv2 Management API(HTTP/JSON)へ移行した(design.md
# 「Zitadel Provider Access Path」参照)。Cloudflare Access用OIDC Applicationは
# ansible/roles/zitadel-bootstrap(tasks/_oidc_app.yml)が作成し、client_id/secretは
# Zitadelが作成時に一度だけ返す値のためterraform側では発行できない
# (authentik時代のauthentik_cf_client_id/authentik_cf_client_secretと同じ、
# チキンエッグ問題の回避パターン)。初回applyはdefault=""のまま実行し、Ansible実行後に
# HCP Terraformワークスペースへ設定して再applyする。

# ============================================================
# Observability SaaS (UptimeRobot / Healthchecks.io / Netdata Cloud)
# ============================================================

# ============================================================
# GCP (CMS 基盤)
# ============================================================

variable "gcp_region" {
  description = "GCP リソースのリージョン"
  type        = string
  default     = "asia-northeast1"
}

variable "gcp_project_id" {
  description = "CMS 基盤の GCP プロジェクト ID"
  type        = string
  default     = "aramakisai-home-page"
}

variable "gcp_billing_account_name" {
  description = "課金アカウントの表示名 (data source で ID を引く)"
  type        = string
  default     = "請求先アカウント"
}

variable "gcp_operators_group" {
  description = "運用者グループのメールアドレス (roles/owner と Cloud SQL の DB ユーザー)"
  type        = string
  default     = "system@aramakisai.com"
}

variable "gcp_committee_group" {
  description = "委員全員のグループのメールアドレス (CMS の Google ログインの所属判定)。グループは管理コンソールで作る"
  type        = string
  default     = "committee@aramakisai.com"
}

variable "cms_staging_image" {
  description = "cms-staging サービスの初回イメージ (GHCR の main 最新を digest 固定)。作成後は CI が更新する"
  type        = string
  default     = "ghcr.io/aramakisai/aramakisai-cms@sha256:2ccf7790e4156ce5014ee6b47c307e8b53507166ca97dbbdd4d7d7a0196b5308"
}

variable "cms_staging_migrate_image" {
  description = "cms-staging-migrate ジョブの初回イメージ (GHCR の main 最新の migrate イメージを digest 固定)。作成後は CI が更新する"
  type        = string
  default     = "ghcr.io/aramakisai/aramakisai-cms-migrate@sha256:3a0d6d91fcf21ff54e320b031e9a3a91a60b5d2090152f36362d2dcaca5ac056"
}

variable "cms_prod_image" {
  description = "cms-prod サービスの初回イメージ (aramakisai-web の main の commit 4442f056 のビルドを digest 固定)。作成後は CI が更新する"
  type        = string
  default     = "ghcr.io/aramakisai/aramakisai-cms@sha256:3396ea78f1d9f62b60896824d430e8b0438b616de0a4de5ec9064f83580d2c12"
}

variable "cms_prod_migrate_image" {
  description = "cms-prod-migrate ジョブの初回イメージ (aramakisai-web の main の commit 4442f056 の migrate ビルドを digest 固定)。作成後は CI が更新する"
  type        = string
  default     = "ghcr.io/aramakisai/aramakisai-cms-migrate@sha256:64e82c44208cb927e4abd45ef408f8e72c44fa3c4ef6cd2ecae60f022da83d3e"
}

variable "signage_google_account" {
  description = "サイネージ端末が Cloudflare Access にログインする専用 Google アカウント (委員全員のグループには入れない)"
  type        = string
  default     = "signage@aramakisai.com"
}
