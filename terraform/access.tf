# ============================================================
# Cloudflare Access: Zitadel OIDC IdP 登録
#
# client_id/client_secretはlocal.tf_inputs.zitadel_cf_access_client_id/secretを参照する
# (ansible/roles/zitadel-bootstrap が cloudflare-access OIDC Applicationを作成し、
# 発行されたclient_id/secretをInfisicalへ登録する。project/role/application管理が
# Ansible側へ移ったため、authentik時代のauthentik_cf_client_id/secretと同じ
# チキンエッグ回避パターンに戻った。variables.tf参照)。
# ============================================================

resource "cloudflare_zero_trust_access_identity_provider" "zitadel" {
  account_id = local.tf_inputs.cloudflare_account_id
  name       = "Zitadel"
  type       = "oidc"

  config {
    client_id     = local.tf_inputs.zitadel_cf_access_client_id
    client_secret = local.tf_inputs.zitadel_cf_access_client_secret

    # Zitadel標準OIDCエンドポイント (v2 API、instance固定パス)
    auth_url  = "https://idp.aramakisai.com/oauth/v2/authorize"
    token_url = "https://idp.aramakisai.com/oauth/v2/token"
    certs_url = "https://idp.aramakisai.com/oauth/v2/keys"

    scopes = ["openid", "email", "profile"]
  }
}

resource "cloudflare_zero_trust_access_identity_provider" "google" {
  account_id = local.tf_inputs.cloudflare_account_id
  name       = "Google"
  type       = "google"

  config {
    client_id     = local.tf_inputs.access_google_client_id
    client_secret = local.tf_inputs.access_google_client_secret
  }
}

# ============================================================
# Cloudflare Access Applications
#
# 保護対象:
#   aramakisai-web.aramakisai.workers.dev       Workers.dev 既定URL (本番は aramakisai.com 経由)
#                                                誤って外部に晒さないよう Zitadel OIDC で保護
#   aramakisai-web-dev.aramakisai.workers.dev   env.dev worker (aramakisai-web-dev) の
#                                                Workers.dev 既定URL。dev.aramakisai.com custom
#                                                domain とは別に自動生成されるため個別に保護要
#
# 非保護 (自前認証あり):
#   webmail.aramakisai.com   Roundcube が IdP OAuth2 で保護 (本番切替はtask9.4、現状はauthentik)
#                            CF Access を重ねると二重認証になるため除外
#   argocd.aramakisai.com    ArgoCD 自前認証 (admin / IdP SSO) で保護
# ============================================================

resource "cloudflare_zero_trust_access_application" "aramakisai_web_workers_dev" {
  account_id = local.tf_inputs.cloudflare_account_id
  name       = "aramakisai-web (workers.dev)"
  # wrangler versions upload が発行するPRプレビューURLはバージョンID由来の
  # ラベルがデプロイごとに変わるため、完全一致では捕捉できない。
  # 基底URL (aramakisai-web.aramakisai.workers.dev) は workers_dev = false により
  # 実体がなく、保護対象に含めると認証後のコールバックが404へ落ちる
  domain           = "*-aramakisai-web.aramakisai.workers.dev"
  type             = "self_hosted"
  session_duration = "24h"

  destinations {
    type = "public"
    uri  = "*-aramakisai-web.aramakisai.workers.dev"
  }

  auto_redirect_to_identity = true
  allowed_idps              = [cloudflare_zero_trust_access_identity_provider.zitadel.id]
}

resource "cloudflare_zero_trust_access_application" "aramakisai_web_dev" {
  account_id       = local.tf_inputs.cloudflare_account_id
  name             = "aramakisai-web (dev)"
  domain           = "dev.aramakisai.com"
  type             = "self_hosted"
  session_duration = "24h"

  auto_redirect_to_identity = true
  allowed_idps              = [cloudflare_zero_trust_access_identity_provider.zitadel.id]
}

resource "cloudflare_zero_trust_access_application" "aramakisai_web_dev_workers_dev" {
  account_id       = local.tf_inputs.cloudflare_account_id
  name             = "aramakisai-web-dev (workers.dev)"
  domain           = "aramakisai-web-dev.aramakisai.workers.dev"
  type             = "self_hosted"
  session_duration = "24h"

  auto_redirect_to_identity = true
  allowed_idps              = [cloudflare_zero_trust_access_identity_provider.zitadel.id]
}

# ステージング CMS。Cloud Run のドメインマッピングには Cloudflare を経由しない到達経路があるため、
# CMS 側でも Cf-Access-Jwt-Assertion を検証する (design の StagingAccessGuard)
resource "cloudflare_zero_trust_access_application" "cms_dev" {
  account_id       = local.tf_inputs.cloudflare_account_id
  name             = "cms-dev"
  domain           = "cms-dev.aramakisai.com"
  type             = "self_hosted"
  session_duration = "24h"

  auto_redirect_to_identity = true
  allowed_idps              = [cloudflare_zero_trust_access_identity_provider.zitadel.id]
}

# サイネージの画面とAPIを認証済みの端末に限る。外部の要求をWorkerの前で止め、
# Workersのリクエスト数とCMSの負荷を抑える。公式サイトの他のパスは保護しない。
# 端末はブラウザでログインし、セッションは上限の730hにして開催前日の再ログインで開催期間をまたぐ。
# /api/signage/pin は /api/signage 配下のため同じアプリに含まれる
resource "cloudflare_zero_trust_access_application" "aramakisai_signage" {
  account_id       = local.tf_inputs.cloudflare_account_id
  name             = "aramakisai-web (signage)"
  domain           = "aramakisai.com/signage"
  type             = "self_hosted"
  session_duration = "730h"

  destinations {
    type = "public"
    uri  = "aramakisai.com/signage"
  }

  destinations {
    type = "public"
    uri  = "aramakisai.com/api/signage"
  }

  auto_redirect_to_identity = true
  allowed_idps              = [cloudflare_zero_trust_access_identity_provider.zitadel.id]
}

# 当日監視の collector がサイネージハブの接続数 (/api/signage/stats) を読むための専用アプリ。
# collector のトークンを aramakisai_signage に許可すると notify・ws まで通るため分ける。
# 宛先がより長い /api/signage/stats を持つ本アプリが優先されることは実測で確かめる
resource "cloudflare_zero_trust_access_application" "aramakisai_signage_stats" {
  account_id       = local.tf_inputs.cloudflare_account_id
  name             = "aramakisai-web (signage stats)"
  domain           = "aramakisai.com/api/signage/stats"
  type             = "self_hosted"
  session_duration = "24h"

  destinations {
    type = "public"
    uri  = "aramakisai.com/api/signage/stats"
  }

  allowed_idps = [cloudflare_zero_trust_access_identity_provider.zitadel.id]
}

# 旧 2025 年版 WordPress (Worker が /2025 へリバースプロキシ) の管理画面とログイン画面を許可ユーザーに限る。
# WAF は同パスの .php 遮断を除外している (cloudflare_waf_scanners.tf)。
# destinations を使うと domain が自動では含まれない (API エラー 12130) ため、両方を明示列挙する
resource "cloudflare_zero_trust_access_application" "aramakisai_2025_wp_admin" {
  account_id       = local.tf_inputs.cloudflare_account_id
  name             = "aramakisai-web (2025 wp-admin)"
  domain           = "aramakisai.com/2025/wp-admin"
  type             = "self_hosted"
  session_duration = "24h"

  destinations {
    type = "public"
    uri  = "aramakisai.com/2025/wp-admin"
  }

  destinations {
    type = "public"
    uri  = "aramakisai.com/2025/wp-login.php"
  }

  auto_redirect_to_identity = true
  allowed_idps              = [cloudflare_zero_trust_access_identity_provider.google.id]
}

# ============================================================
# Cloudflare Access Policies
# ============================================================

locals {
  access_applications = {
    aramakisai_web_workers_dev     = cloudflare_zero_trust_access_application.aramakisai_web_workers_dev.id
    aramakisai_web_dev             = cloudflare_zero_trust_access_application.aramakisai_web_dev.id
    aramakisai_web_dev_workers_dev = cloudflare_zero_trust_access_application.aramakisai_web_dev_workers_dev.id
    cms_dev                        = cloudflare_zero_trust_access_application.cms_dev.id
    aramakisai_signage             = cloudflare_zero_trust_access_application.aramakisai_signage.id
  }

  access_google_applications = {
    aramakisai_2025_wp_admin = cloudflare_zero_trust_access_application.aramakisai_2025_wp_admin.id
  }
}

resource "cloudflare_zero_trust_access_policy" "allow_zitadel" {
  for_each = local.access_applications

  account_id     = local.tf_inputs.cloudflare_account_id
  application_id = each.value
  name           = "Allow via Zitadel"
  precedence     = 1
  decision       = "allow"

  include {
    login_method = [cloudflare_zero_trust_access_identity_provider.zitadel.id]
  }
}

# Google でログインし、かつ External Evaluation (本番 CMS が委員全員のグループの直接メンバーか判定) が true の人だけを通す。
# include は OR、require は AND のため、login_method を include、判定を require に置く
resource "cloudflare_zero_trust_access_policy" "allow_google" {
  for_each = local.access_google_applications

  account_id     = local.tf_inputs.cloudflare_account_id
  application_id = each.value
  name           = "Allow via Google"
  precedence     = 1
  decision       = "allow"

  include {
    login_method = [cloudflare_zero_trust_access_identity_provider.google.id]
  }

  require {
    external_evaluation {
      evaluate_url = "https://cms.aramakisai.com/api/access/evaluate"
      keys_url     = "https://cms.aramakisai.com/api/access/keys"
    }
  }
}

# サイネージ端末の専用アカウントは委員全員のグループに入れないため External Evaluation を通らない。
# 人間向けの allow_google とは別の allow として OR で併用する
resource "cloudflare_zero_trust_access_policy" "allow_signage_account" {
  account_id     = local.tf_inputs.cloudflare_account_id
  application_id = cloudflare_zero_trust_access_application.aramakisai_signage.id
  name           = "Allow Signage Account"
  precedence     = 2
  decision       = "allow"

  include {
    email = [var.signage_google_account]
  }

  require {
    login_method = [cloudflare_zero_trust_access_identity_provider.google.id]
  }
}

# ============================================================
# Cloudflare Access: E2E CI 専用 Service Token
#
# aramakisai-web リポジトリの Playwright E2E テストが
# Authentik ログインを経由せず aramakisai-web.aramakisai.workers.dev
# へ非対話アクセスするための専用トークン。
# duration/min_days_for_renewal + create_before_destroy で
# ローテーション時の瞬断を避ける。
# ============================================================

resource "cloudflare_zero_trust_access_service_token" "e2e_ci" {
  account_id           = local.tf_inputs.cloudflare_account_id
  name                 = "aramakisai-web E2E CI"
  duration             = "8760h"
  min_days_for_renewal = 30

  lifecycle {
    create_before_destroy = true
  }
}

# ============================================================
# Cloudflare Access: E2E Service Token 用 non_identity Policy
#
# decision = "non_identity" は既存の allow_zitadel (decision = "allow")
# と共存できないため独立リソースとして追加。
# local.access_applications の for_each には相乗りさせず、
# aramakisai_web_workers_dev application_id を直接参照する
# (将来 local.access_applications に他アプリが追加されても
#  この E2E バイパスが意図せず継承されないようにするため)。
# ============================================================

resource "cloudflare_zero_trust_access_policy" "allow_e2e_service_token" {
  account_id     = local.tf_inputs.cloudflare_account_id
  application_id = cloudflare_zero_trust_access_application.aramakisai_web_workers_dev.id
  name           = "Allow E2E Service Token"
  precedence     = 2
  decision       = "non_identity"

  include {
    service_token = [cloudflare_zero_trust_access_service_token.e2e_ci.id]
  }
}

# ============================================================
# Cloudflare Access: サイネージ通知専用 Service Token
#
# CMSが保存時に /api/signage/notify へPOSTするための非対話トークン。
# e2e_ci は workers.dev のアプリにしか許可されておらず、用途ごとに分ければ
# 失効や更新が互いに影響しないため使い回さない。
# 期限の30日前以降の apply で create_before_destroy により作り直される。
# ============================================================

resource "cloudflare_zero_trust_access_service_token" "signage_notify" {
  account_id           = local.tf_inputs.cloudflare_account_id
  name                 = "aramakisai-web signage notify"
  duration             = "8760h"
  min_days_for_renewal = 30

  lifecycle {
    create_before_destroy = true
  }
}

# CMS の保存時通知 (/api/signage/notify) だけを Service Token に開く。
# aramakisai_signage (/api/signage 配下) のポリシーにトークンを入れると /api/signage 全体を
# 通してしまうため、より具体的なパスのアプリで分離する (Access は最長一致のアプリを選ぶ)
resource "cloudflare_zero_trust_access_application" "aramakisai_signage_notify" {
  account_id       = local.tf_inputs.cloudflare_account_id
  name             = "aramakisai-web (signage notify)"
  domain           = "aramakisai.com/api/signage/notify"
  type             = "self_hosted"
  session_duration = "24h"

  destinations {
    type = "public"
    uri  = "aramakisai.com/api/signage/notify"
  }
}

# local.access_applications の for_each には相乗りさせない
# (他アプリへ意図せずバイパスが広がるのを避けるため)
resource "cloudflare_zero_trust_access_policy" "allow_signage_notify_service_token" {
  account_id     = local.tf_inputs.cloudflare_account_id
  application_id = cloudflare_zero_trust_access_application.aramakisai_signage_notify.id
  name           = "Allow Signage Notify Service Token"
  precedence     = 1
  decision       = "non_identity"

  include {
    service_token = [cloudflare_zero_trust_access_service_token.signage_notify.id]
  }
}

# ============================================================
# Cloudflare Access: 当日監視 collector 専用 Service Token
#
# /api/signage/stats だけを読む。signage_notify と同じ有効期間・更新・作り直しの順序。
# ============================================================

resource "cloudflare_zero_trust_access_service_token" "collector_signage_stats" {
  account_id           = local.tf_inputs.cloudflare_account_id
  name                 = "aramakisai-web collector signage stats"
  duration             = "8760h"
  min_days_for_renewal = 30

  lifecycle {
    create_before_destroy = true
  }
}

# このアプリには allow_zitadel を付けない (人間のログインを通さずトークンだけを許可する)
resource "cloudflare_zero_trust_access_policy" "allow_collector_signage_stats_service_token" {
  account_id     = local.tf_inputs.cloudflare_account_id
  application_id = cloudflare_zero_trust_access_application.aramakisai_signage_stats.id
  name           = "Allow Collector Signage Stats Service Token"
  precedence     = 1
  decision       = "non_identity"

  include {
    service_token = [cloudflare_zero_trust_access_service_token.collector_signage_stats.id]
  }
}

# ============================================================
# Cloudflare Access: cms-dev プレビュー用 Service Token
#
# プレビュー・dev の Worker がサーバー側でステージング CMS を取得するためのトークン。
# 値は Secret Manager へ書き込み、web の CI が読む。
# ============================================================

resource "cloudflare_zero_trust_access_service_token" "cms_dev_preview" {
  account_id           = local.tf_inputs.cloudflare_account_id
  name                 = "aramakisai-web cms-dev preview"
  duration             = "8760h"
  min_days_for_renewal = 30

  lifecycle {
    create_before_destroy = true
  }
}

# local.access_applications の for_each には相乗りさせない
# (人の allow_zitadel と non_identity は別ポリシーで、トークンを他アプリへ広げないため)
resource "cloudflare_zero_trust_access_policy" "allow_cms_dev_preview_service_token" {
  account_id     = local.tf_inputs.cloudflare_account_id
  application_id = cloudflare_zero_trust_access_application.cms_dev.id
  name           = "Allow cms-dev Preview Service Token"
  precedence     = 2
  decision       = "non_identity"

  include {
    service_token = [cloudflare_zero_trust_access_service_token.cms_dev_preview.id]
  }
}

# secret_data_wo は state に残らず差分も出ないため、トークンの作り直しは
# secret_data_wo_version の変化で伝える。トークン ID から導いた整数を渡し、
# 作り直しのたびに新しいバージョンを追加する
resource "google_secret_manager_secret_version" "cms_dev_access" {
  for_each = {
    ci_CMS_DEV_ACCESS_CLIENT_ID     = cloudflare_zero_trust_access_service_token.cms_dev_preview.client_id
    ci_CMS_DEV_ACCESS_CLIENT_SECRET = cloudflare_zero_trust_access_service_token.cms_dev_preview.client_secret
  }

  secret                 = google_secret_manager_secret.this[each.key].id
  secret_data_wo         = each.value
  secret_data_wo_version = parseint(substr(sha1(cloudflare_zero_trust_access_service_token.cms_dev_preview.id), 0, 7), 16)
}

resource "google_secret_manager_secret_version" "signage_notify_access" {
  for_each = {
    prod_SIGNAGE_NOTIFY_ACCESS_CLIENT_ID     = cloudflare_zero_trust_access_service_token.signage_notify.client_id
    prod_SIGNAGE_NOTIFY_ACCESS_CLIENT_SECRET = cloudflare_zero_trust_access_service_token.signage_notify.client_secret
  }

  secret                 = google_secret_manager_secret.this[each.key].id
  secret_data_wo         = each.value
  secret_data_wo_version = parseint(substr(sha1(cloudflare_zero_trust_access_service_token.signage_notify.id), 0, 7), 16)
}

resource "google_secret_manager_secret_version" "e2e_ci_access" {
  for_each = {
    ci_CF_ACCESS_CLIENT_ID     = cloudflare_zero_trust_access_service_token.e2e_ci.client_id
    ci_CF_ACCESS_CLIENT_SECRET = cloudflare_zero_trust_access_service_token.e2e_ci.client_secret
  }

  secret                 = google_secret_manager_secret.this[each.key].id
  secret_data_wo         = each.value
  secret_data_wo_version = parseint(substr(sha1(cloudflare_zero_trust_access_service_token.e2e_ci.id), 0, 7), 16)
}
