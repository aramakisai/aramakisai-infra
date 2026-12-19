# apex (aramakisai.com) への脆弱性スキャナを Worker 起動前に遮断する WAF カスタムルール。
# Worker は未知パスに 404 を返すだけで、起動回数と CPU 時間を消費する。
#
# expression は API 側で正規化されて恒常 diff にならないよう、heredoc を 1 行に畳んでいる。
#
# zone あたり http_request_firewall_custom フェーズの entrypoint ruleset は 1 つのみ。
# Free プランはカスタムルール 5 件までなので、パターンは 1 ルールに or で束ねて枠を節約する。
# 他ホスト (cms の /api/graphql や webmail の .php など) は正規利用があり得るため、
# 必ず http.host で apex に限定する。
#
# /2025 は Worker が旧 WordPress サーバーへリバースプロキシしている。/wp-* は旧サイトの正規ページが無く、
# リダイレクト対象にもなっていない。
# /2025/wp-admin/ と /2025/wp-login.php だけは .php 遮断から除外する。
# この 2 パスは Cloudflare Access (access.tf の aramakisai_2025_wp_admin) で保護済みで、
# 許可されたユーザー以外は WAF に到達する前に Access で止まるため。xmlrpc.php 等の他の /2025/*.php は遮断のまま。
resource "cloudflare_ruleset" "waf_block_scanners" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "default" # zone phase entrypoint の name は固定
  kind    = "zone"
  phase   = "http_request_firewall_custom"

  rules {
    description = "apex への脆弱性スキャナ (.php/.env/.git/wp-*/xmlrpc/graphql/設定ファイル名等) を遮断"
    action      = "block"
    enabled     = true
    expression = replace(trimspace(<<-EOT
      (http.host eq "aramakisai.com") and not (
        starts_with(http.request.uri.path, "/2025/wp-admin/")
        or http.request.uri.path eq "/2025/wp-login.php"
      ) and (
        lower(http.request.uri.path.extension) in {"php" "asp" "aspx" "jsp" "sql" "env" "pem" "key" "yml" "yaml" "bak" "old" "zip" "sqlite"}
        or (http.request.uri.path contains "/." and not starts_with(http.request.uri.path, "/.well-known/"))
        or starts_with(http.request.uri.path, "/wp-")
        or starts_with(http.request.uri.path, "/wordpress")
        or starts_with(http.request.uri.path, "/xmlrpc")
        or starts_with(http.request.uri.path, "/@fs/")
        or starts_with(http.request.uri.path, "/cgi-bin/")
        or starts_with(http.request.uri.path, "/phpmyadmin")
        or starts_with(http.request.uri.path, "/_debugbar/")
        or starts_with(http.request.uri.path, "/_profiler/")
        or starts_with(http.request.uri.path, "/flowise/")
        or starts_with(http.request.uri.path, "/api/fs/")
        or starts_with(http.request.uri.path, "/api/designer/")
        or http.request.uri.path in {"/api/graphql" "/graphql" "/v1/graphql" "/server-status" "/credentials" "/secure" "/backoffice" "/read-document" "/gcp-service.json" "/service_account.json" "/stripe.config.js" "/config.json" "/config.js" "/runtime-config.js" "/configuration.js" "/openapi.json" "/api/config" "/api/env" "/api/v1/settings" "/api/inngest" "/api/templates/preview"}
      )
    EOT
    ), "/\\s+/", " ")
  }
}
