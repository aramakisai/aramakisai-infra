output "prod_node_1_ipv6" {
  description = "prod-node-1 のパブリック IPv6 アドレス (mail.aramakisai.com AAAA)"
  value       = hcloud_server.nodes["prod-node-1"].ipv6_address
}

output "tailscale_auth_key" {
  description = "Tailscale auth key (機密情報 / apply 直後のみ必要)"
  value       = tailscale_tailnet_key.k3s_nodes.key
  sensitive   = true
}

output "tunnel_id" {
  description = "Cloudflare Tunnel ID (gitops マニフェスト等で参照)"
  value       = cloudflare_zero_trust_tunnel_cloudflared.main.id
}

output "tunnel_token" {
  description = "Cloudflare Tunnel トークン (cloudflared 起動に必要 / 機密情報)"
  value       = cloudflare_zero_trust_tunnel_cloudflared.main.tunnel_token
  sensitive   = true
}

output "healthchecksio_mailserver_backup_ping_url" {
  description = "Healthchecks.io mailserver-backup check の ping URL (Infisical の HEALTHCHECKS_MAILSERVER_BACKUP_PING_URL へ反映 / 機密情報)"
  value       = healthchecksio_check.mailserver_backup.ping_url
  sensitive   = true
}

output "healthchecksio_festival_monitor_ping_url" {
  description = "Healthchecks.io festival-monitor check の ping URL (Infisical の HEALTHCHECKS_FESTIVAL_MONITOR_PING_URL へ反映 / 機密情報)"
  value       = healthchecksio_check.festival_monitor.ping_url
  sensitive   = true
}

output "netdata_room_id" {
  description = "Netdata Cloud aramakisai-prod Room ID (Infisical の NETDATA_CLAIM_ROOMS へ反映)"
  value       = netdata_room.prod.id
}


output "pages_project_subdomain" {
  description = "Cloudflare Pages 自動割り当てサブドメイン (<project>.pages.dev)"
  value       = cloudflare_pages_project.aramakisai_web.subdomain
}

output "e2e_service_token_client_id" {
  description = "aramakisai-web E2E CI Service Token の client_id (apply後にInfisicalのCF_ACCESS_CLIENT_IDへ手動反映 / 機密情報)"
  value       = cloudflare_zero_trust_access_service_token.e2e_ci.client_id
  sensitive   = true
}

output "e2e_service_token_client_secret" {
  description = "aramakisai-web E2E CI Service Token の client_secret (apply後にInfisicalのCF_ACCESS_CLIENT_SECRETへ手動反映 / 機密情報)"
  value       = cloudflare_zero_trust_access_service_token.e2e_ci.client_secret
  sensitive   = true
}

output "signage_notify_service_token_client_id" {
  description = "サイネージ通知用 Service Token の client_id (apply後にInfisicalのSIGNAGE_NOTIFY_ACCESS_CLIENT_IDへ反映 / 機密情報)"
  value       = cloudflare_zero_trust_access_service_token.signage_notify.client_id
  sensitive   = true
}

output "signage_notify_service_token_client_secret" {
  description = "サイネージ通知用 Service Token の client_secret (apply後にInfisicalのSIGNAGE_NOTIFY_ACCESS_CLIENT_SECRETへ反映 / 機密情報)"
  value       = cloudflare_zero_trust_access_service_token.signage_notify.client_secret
  sensitive   = true
}

output "collector_signage_stats_service_token_client_id" {
  description = "当日監視 collector 用 Service Token の client_id (apply後にInfisicalのOPS_SIGNAGE_ACCESS_CLIENT_IDへ反映 / 機密情報)"
  value       = cloudflare_zero_trust_access_service_token.collector_signage_stats.client_id
  sensitive   = true
}

output "collector_signage_stats_service_token_client_secret" {
  description = "当日監視 collector 用 Service Token の client_secret (apply後にInfisicalのOPS_SIGNAGE_ACCESS_CLIENT_SECRETへ反映 / 機密情報)"
  value       = cloudflare_zero_trust_access_service_token.collector_signage_stats.client_secret
  sensitive   = true
}

# Hetzner Object Storage は hcloud provider 非対応のため手動管理
# バケット名: aramakisai-backups
# output "object_storage_bucket" {
#   description = "Hetzner Object Storage バケット名"
#   value       = hcloud_object_storage_bucket.backups.name
# }

output "stamps_d1_database_id" {
  description = "D1 aramakisai-stamps (本番) の database_id (frontend/wrangler.toml へ反映)"
  value       = cloudflare_d1_database.stamps.id
}

output "stamps_dev_d1_database_id" {
  description = "D1 aramakisai-stamps-dev の database_id (frontend/wrangler.toml の env.dev へ反映)"
  value       = cloudflare_d1_database.stamps_dev.id
}

output "server_tunnel_token" {
  description = "別サーバー (Coolify) 用 Cloudflare Tunnel トークン (cloudflared 起動に必要 / 機密情報)"
  value       = cloudflare_zero_trust_tunnel_cloudflared.server.tunnel_token
  sensitive   = true
}
