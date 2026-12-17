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

variable "ssh_public_key" {
  description = "ノードに登録する SSH 公開鍵 (cat ~/.ssh/id_ed25519.pub)"
  type        = string
}

variable "ci_ssh_public_key" {
  description = "GitHub Actions CI 専用の SSH 公開鍵 (k3s-upgrade/dr-recovery workflow用)"
  type        = string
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

variable "tailscale_acl_owner_email" {
  description = "tailnet policy の tagOwners に記載する個人アカウント (tag:aramakisai / tag:ci の owner)"
  type        = string
  sensitive   = true
  # 公開リポジトリにメールアドレスを置かないため Infisical の TF_VAR_tailscale_acl_owner_email から注入する
}

# ============================================================
# Cloudflare
# ============================================================

variable "cloudflare_zone_id" {
  description = "aramakisai.com の Cloudflare Zone ID"
  type        = string
}

variable "cloudflare_account_id" {
  description = "Cloudflare アカウント ID"
  type        = string
}

variable "cf_tunnel_secret" {
  description = "Cloudflare Tunnel のシークレット (openssl rand -base64 32 で生成)"
  type        = string
  sensitive   = true
}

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
# K3s
# ============================================================

variable "k3s_token" {
  description = "K3s クラスタ参加トークン (openssl rand -hex 32 で生成)"
  type        = string
  sensitive   = true
  # 環境変数 TF_VAR_k3s_token で渡す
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

variable "zitadel_cf_access_client_id" {
  description = "Zitadel OIDC Client ID (Cloudflare Access IdP登録用、cloudflare-accessアプリ)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "zitadel_cf_access_client_secret" {
  description = "Zitadel OIDC Client Secret (同上)"
  type        = string
  sensitive   = true
  default     = ""
}

# ============================================================
# Observability SaaS (UptimeRobot / Healthchecks.io / Netdata Cloud)
# ============================================================

variable "uptimerobot_api_key" {
  description = "UptimeRobot API キー (UptimeRobot ダッシュボード → My Settings → API Settings で発行)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "healthchecksio_api_key" {
  description = "Healthchecks.io API キー (Healthchecks.io → Settings → API Access で発行)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "netdata_api_token" {
  description = "Netdata Cloud API トークン (scope:all、Netdata Cloud → Space Settings → API Tokens で発行)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "netdata_space_id" {
  description = "Netdata Cloud Space ID (Netdata Cloud コンソールで作成済みの Space を指定)"
  type        = string
  default     = ""
}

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

variable "cf_server_tunnel_secret" {
  description = "別サーバー (Coolify) 用 Cloudflare Tunnel のシークレット (openssl rand -base64 32 で生成)"
  type        = string
  sensitive   = true
}
