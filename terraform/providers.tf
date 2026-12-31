terraform {
  required_version = ">= 1.11"

  required_providers {
    hcloud = {
      source  = "hetznercloud/hcloud"
      version = "~> 1.50"
    }
    tailscale = {
      source  = "tailscale/tailscale"
      version = "~> 0.29"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 4.0"
    }
    null = {
      source  = "hashicorp/null"
      version = "~> 3.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    uptimerobot = {
      source  = "uptimerobot/uptimerobot"
      version = "~> 1.8"
    }
    healthchecksio = {
      source  = "kristofferahl/healthchecksio"
      version = "~> 1.6"
    }
    google = {
      source  = "hashicorp/google"
      version = "~> 8.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
    netdata = {
      source  = "netdata/netdata"
      version = "~> 0.6"
    }
  }

  # HCP Terraform は state の保存だけに使う (ワークスペースは local 実行)。
  # 認証情報は GCP Secret Manager (ADC) から読む。
  cloud {
    organization = "aramakisai"
    workspaces {
      name = "aramakisai-infra"
    }
  }
}

# provider ブロックの ephemeral はリソースを参照できないため、プロジェクトとシークレット ID を直接指定する
ephemeral "google_secret_manager_secret_version" "provider" {
  for_each = toset([
    "CLOUDFLARE_API_TOKEN",
    "HCLOUD_TOKEN",
    "TAILSCALE_OAUTH_CLIENT_ID",
    "TAILSCALE_OAUTH_CLIENT_SECRET",
    "TF_VAR_uptimerobot_api_key",
    "TF_VAR_healthchecksio_api_key",
    "TF_VAR_netdata_api_token",
  ])

  project = var.gcp_project_id
  secret  = "tf_${each.key}"
}

provider "hcloud" {
  token = ephemeral.google_secret_manager_secret_version.provider["HCLOUD_TOKEN"].secret_data
}

provider "tailscale" {
  oauth_client_id     = ephemeral.google_secret_manager_secret_version.provider["TAILSCALE_OAUTH_CLIENT_ID"].secret_data
  oauth_client_secret = ephemeral.google_secret_manager_secret_version.provider["TAILSCALE_OAUTH_CLIENT_SECRET"].secret_data
}

provider "cloudflare" {
  api_token = ephemeral.google_secret_manager_secret_version.provider["CLOUDFLARE_API_TOKEN"].secret_data
}

provider "null" {}

provider "random" {}


provider "uptimerobot" {
  api_key = ephemeral.google_secret_manager_secret_version.provider["TF_VAR_uptimerobot_api_key"].secret_data
}

provider "google" {
  region = var.gcp_region
}

# Site Verification API はユーザーの ADC からの呼び出しに quota project の明示を要求する。
# 既定の provider で上書きすると Billing API 等もこのプロジェクトの API 有効化が必要になるため、所有確認だけに使う
provider "google" {
  alias                 = "siteverification"
  region                = var.gcp_region
  user_project_override = true
  billing_project       = var.gcp_project_id
  # 既定の scope には siteverification が無く、CI の SA の impersonate トークンには明示が要る (ユーザーの ADC はログイン時の scope を使う)
  scopes = [
    "https://www.googleapis.com/auth/cloud-platform",
    "https://www.googleapis.com/auth/userinfo.email",
    "https://www.googleapis.com/auth/siteverification",
  ]
}

provider "healthchecksio" {
  api_key = ephemeral.google_secret_manager_secret_version.provider["TF_VAR_healthchecksio_api_key"].secret_data
}

provider "netdata" {
  auth_token = ephemeral.google_secret_manager_secret_version.provider["TF_VAR_netdata_api_token"].secret_data
}
