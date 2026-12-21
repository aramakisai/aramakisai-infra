# Cloud Run ドメインマッピングのマネージド証明書は、Google が /.well-known/acme-challenge/* を HTTP で取りに来る。
# proxied のままだと Access のリダイレクトと、証明書の無い origin への HTTPS 接続 (525) で届かないため、
# このパスに限り Cloudflare → origin を HTTP にし、Access の保護から外す。公開されるのは検証トークンだけ。
# zone あたり http_config_settings フェーズの entrypoint ruleset は 1 つのみ。
resource "cloudflare_ruleset" "cert_challenge_path" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "default" # zone phase entrypoint の name は固定
  kind    = "zone"
  phase   = "http_config_settings"

  rules {
    description = "cms・cms-dev の証明書検証パスを origin へ HTTP で届ける"
    action      = "set_config"
    enabled     = true
    expression  = "http.host in {\"cms.aramakisai.com\" \"cms-dev.aramakisai.com\"} and starts_with(http.request.uri.path, \"/.well-known/acme-challenge/\")"

    action_parameters {
      ssl = "flexible"
    }
  }
}

# cms_dev アプリより具体的なパスのため優先される。local.access_applications には相乗りさせない
resource "cloudflare_zero_trust_access_application" "cms_dev_cert_challenge" {
  account_id       = local.tf_inputs.cloudflare_account_id
  name             = "cms-dev (cert challenge)"
  domain           = "cms-dev.aramakisai.com/.well-known/acme-challenge/*"
  type             = "self_hosted"
  session_duration = "24h"
}

resource "cloudflare_zero_trust_access_policy" "bypass_cms_dev_cert_challenge" {
  account_id     = local.tf_inputs.cloudflare_account_id
  application_id = cloudflare_zero_trust_access_application.cms_dev_cert_challenge.id
  name           = "Bypass cert challenge"
  precedence     = 1
  decision       = "bypass"

  include {
    everyone = true
  }
}
