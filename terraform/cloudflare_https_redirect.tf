# HTTP -> HTTPS の転送。cms-dev はドメインマッピング (Google 側が HTTP を扱う) のため対象外。
# cms は本番切替で DNS をドメインマッピングへ変えるまで旧 CMS を指すため、切替と同じ apply で除外に加える。
# zone あたり http_request_dynamic_redirect フェーズの entrypoint ruleset は 1 つのみ。
resource "cloudflare_ruleset" "https_redirect" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "default" # zone phase entrypoint の name は固定
  kind    = "zone"
  phase   = "http_request_dynamic_redirect"

  rules {
    description = "cms-dev 以外の HTTP を HTTPS へ転送"
    action      = "redirect"
    enabled     = true
    expression  = "not ssl and http.host ne \"cms-dev.aramakisai.com\""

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

# Always Use HTTPS は zone 全体の設定でホスト単位にできず、オンだと cms・cms-dev の HTTP も転送され
# Google のマネージド証明書の HTTP 検証が通らないため、オフにして上の転送ルールに任せる
resource "cloudflare_zone_settings_override" "always_use_https" {
  zone_id = local.tf_inputs.cloudflare_zone_id

  settings {
    always_use_https = "off"
  }
}
