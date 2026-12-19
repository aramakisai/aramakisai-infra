# frontend (OpenNext on Workers) の ISR incremental cache。
# location は作成後に変更できないため、Workers の実行拠点に近い apac に固定する。
resource "cloudflare_r2_bucket" "aramakisai_web_cache" {
  account_id = local.tf_inputs.cloudflare_account_id
  name       = "aramakisai-web-cache"
  location   = "APAC"
}

# 公開アクセスと r2.dev は有効化しない (provider 4.x ではバケットの既定が非公開)。
# S3 互換キーとエクスポート用バケットのライフサイクルルールはダッシュボードで設定する。
resource "cloudflare_r2_bucket" "cms" {
  for_each = toset([
    "aramakisai-cms-media",
    "aramakisai-cms-media-staging",
    "aramakisai-cms-db-exports",
    "aramakisai-web-archive",
  ])

  account_id = local.tf_inputs.cloudflare_account_id
  name       = each.key
  location   = "APAC"
}
