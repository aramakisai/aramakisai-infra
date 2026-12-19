# HTTP -> HTTPS の転送。cms・cms-dev はドメインマッピング (Google 側が HTTP を扱う) のため対象外。
# zone の Always Use HTTPS は、この転送を apply して HTTP の 301 を確かめてから別途オフにする
# (HTTPS 転送が無い時間を作らない)。
# zone あたり http_request_dynamic_redirect フェーズの entrypoint ruleset は 1 つのみ。
resource "cloudflare_ruleset" "https_redirect" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "default" # zone phase entrypoint の name は固定
  kind    = "zone"
  phase   = "http_request_dynamic_redirect"

  rules {
    description = "cms・cms-dev 以外の HTTP を HTTPS へ転送"
    action      = "redirect"
    enabled     = true
    expression  = "not ssl and not (http.host in {\"cms.aramakisai.com\" \"cms-dev.aramakisai.com\"})"

    action_parameters {
      from_value {
        status_code           = 301
        preserve_query_string = true

        target_url {
          expression = "concat(\"https://\", http.host, http.request.uri.path)"
        }
      }
    }
  }
}
