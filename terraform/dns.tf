locals {
  # Cloudflare Tunnel への CNAME ターゲット
  tunnel_cname = "${cloudflare_zero_trust_tunnel_cloudflared.main.id}.cfargotunnel.com"
}

# ArgoCD UI
resource "cloudflare_record" "argocd" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "argocd"
  value   = local.tunnel_cname
  type    = "CNAME"
  proxied = true
  comment = "ArgoCD UI (Cloudflare Tunnel)"
}

# Authentik IdP
resource "cloudflare_record" "idp" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "idp"
  value   = local.tunnel_cname
  type    = "CNAME"
  proxied = true
  comment = "Authentik IdP (Cloudflare Tunnel)"
}

# Production フロントエンド (Cloudflare Workers Custom Domain)
# apex ドメインは cloudflare_workers_domain.aramakisai_web_prod (下部の
# Workers Custom Domains セクション) が DNS/ルーティングを自動処理するため、
# ここに CNAME レコードは作成しない。

# Staging フロントエンドは廃止 — PR ごとの wrangler versions upload preview URL (*.workers.dev) を使用

# 旧 2025 年版サイトの origin。Worker が resolveOverride でこのホストの IP へ接続する。
# 旧サーバーは Host: aramakisai.com の HTTPS にだけ 2025 年版を返すため、直接アクセスでは使えない。
# zone の SSL モードは Full のため、旧サーバーの証明書が期限切れでも接続できる。
resource "cloudflare_record" "origin_2025" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "origin-2025"
  value   = "114.184.247.100"
  type    = "A"
  proxied = true
  comment = "旧2025年版サイトの origin (Worker resolveOverride 用)"
}

# Room Presence Tracker (実行委員室 在室管理)
resource "cloudflare_record" "presence" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "presence"
  value   = local.tunnel_cname
  type    = "CNAME"
  proxied = true
  comment = "Room Presence Tracker (Cloudflare Tunnel)"
}

# Vaultwarden (Password Manager)
resource "cloudflare_record" "vault" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "vault"
  value   = local.tunnel_cname
  type    = "CNAME"
  proxied = true
  comment = "Vaultwarden (Cloudflare Tunnel)"
}

# 実行委員ポータル・運用ダッシュボード
resource "cloudflare_record" "dash" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "dash"
  value   = local.tunnel_cname
  type    = "CNAME"
  proxied = true
  comment = "実行委員ポータル・運用ダッシュボード (Cloudflare Tunnel)"
}

# 旧 Directus API。Directus 本体は撤去済みで Tunnel ingress も持たないが、
# payload-cms-migration 5.4 の旧 URL リダイレクト (cloudflare_cms_media_redirects.tf) が
# api.aramakisai.com/assets/<uuid> の 9 件を CMS media URL へ転送するために
# レコード自体は残す
resource "cloudflare_record" "api" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "api"
  value   = local.tunnel_cname
  type    = "CNAME"
  proxied = true
  comment = "旧 Directus API (5.4 の旧 URL リダイレクトのみ、Tunnel ingress は撤去済み)"
}

# Production CMS (Payload)
resource "cloudflare_record" "cms" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "cms"
  value   = "ghs.googlehosted.com"
  type    = "CNAME"
  proxied = true
  comment = "Payload CMS (Cloud Run ドメインマッピング)"
}

# ============================================================
# Stalwart メールサーバー
# ============================================================

# mail.aramakisai.com → prod-node-1 のみ (A + AAAA)
#
# StatefulSet は hostNetwork を使用しており、Pod が稼働するノードのみがポート
# 25/587/465/143/993/443 に応答する。StatefulSet は prod-node-1 に固定
# (statefulset.yaml の nodeSelector: kubernetes.io/hostname: prod-node-1) して
# あるため、DNS も prod-node-1 の IP 1 件のみを指定する。
#
# proxied = false: Cloudflare プロキシは SMTP/IMAP を中継できない
resource "cloudflare_record" "mail_prod_node_1" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "mail"
  value   = hcloud_server.nodes["prod-node-1"].ipv6_address
  type    = "AAAA"
  proxied = false
  comment = "Stalwart mail IPv6 (prod-node-1 固定)"
}

resource "cloudflare_record" "mail_prod_node_1_ipv4" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "mail"
  value   = hcloud_server.nodes["prod-node-1"].ipv4_address
  type    = "A"
  proxied = false
  comment = "Stalwart mail IPv4 (prod-node-1 固定)"
}

# PTR (rDNS): Hetzner が管理する逆引き DNS。外部 MTA がスパム判定に使用する。
resource "hcloud_rdns" "mail_ipv4" {
  server_id  = hcloud_server.nodes["prod-node-1"].id
  ip_address = hcloud_server.nodes["prod-node-1"].ipv4_address
  dns_ptr    = "mail.aramakisai.com"
}

resource "hcloud_rdns" "mail_ipv6" {
  server_id  = hcloud_server.nodes["prod-node-1"].id
  ip_address = hcloud_server.nodes["prod-node-1"].ipv6_address
  dns_ptr    = "mail.aramakisai.com"
}

# MX レコード: aramakisai.com のメールを mail.aramakisai.com に転送
resource "cloudflare_record" "mx" {
  zone_id  = local.tf_inputs.cloudflare_zone_id
  name     = "@"
  value    = "mail.aramakisai.com"
  type     = "MX"
  priority = 10
  proxied  = false
  comment  = "Stalwart MX record"
}

# SPF (ドメイン全体): MX で許可されたサーバーからの送信を許可
resource "cloudflare_record" "spf" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "@"
  value   = "v=spf1 mx -all"
  type    = "TXT"
  proxied = false
  comment = "SPF record"
}

# Google のドメイン所有確認 (Cloud Run ドメインマッピング用)。
# cms-dev 等は CNAME で同名に TXT を置けないため、親ドメインの apex で確認する
data "google_site_verification_token" "aramakisai_com" {
  provider            = google.siteverification
  type                = "INET_DOMAIN"
  identifier          = "aramakisai.com"
  verification_method = "DNS_TXT"
}

resource "cloudflare_record" "google_site_verification" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "@"
  value   = data.google_site_verification_token.aramakisai_com.token
  type    = "TXT"
  proxied = false
  comment = "Google Site Verification (Cloud Run ドメインマッピング)"
}

resource "google_site_verification_web_resource" "aramakisai_com" {
  provider = google.siteverification
  site {
    type       = data.google_site_verification_token.aramakisai_com.type
    identifier = data.google_site_verification_token.aramakisai_com.identifier
  }
  verification_method = data.google_site_verification_token.aramakisai_com.verification_method

  depends_on = [cloudflare_record.google_site_verification]
}

# SPF (mail サブドメイン): mail.aramakisai.com 自体からの送信を許可
resource "cloudflare_record" "spf_mail" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "mail"
  value   = "v=spf1 a -all"
  type    = "TXT"
  proxied = false
  comment = "SPF record for mail subdomain (Stalwart)"
}

# DMARC: SPF/DKIM 失敗時は reject、集計・フォレンジックレポートを postmaster@ に送信
resource "cloudflare_record" "dmarc" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "_dmarc"
  value   = "v=DMARC1; p=reject; rua=mailto:postmaster@aramakisai.com; ruf=mailto:postmaster@aramakisai.com" # confidential:allow
  type    = "TXT"
  proxied = false
  comment = "DMARC record"
}

# ============================================================
# DKIM 署名鍵 (DMS 用)
# ============================================================

resource "cloudflare_record" "dkim" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "mail._domainkey"
  value   = "v=DKIM1; h=sha256; k=rsa; p=MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA5B0r+Gw8taECJlZrSjeqpu7ofGRvKguAY03NgLIOdRctFfX95Dn0/IF+ujCGPC7u5qFaPw/AomifYmuZ9f4+eNtQCu3IkJdLiF1SEQHgfWZKezPGmeH+Bd7VyvjkVCJZe2KJNiN4HNc0pCXRt437mSr2xid1pug4niUUe3wiwDveio75+tOpAxdP4sbgmd6/RJbtKhSF/cZ1HCKe/yEjN59a3f1ebzOtJTGImEbz6jvb8IB7U3F82tBKaCSpp11jl8P3Z+SmmcPG278D4E5o2/W0YpwDkqxafMzhqH2yG4LR9spoq4szxQaExHpYeg2pJZU9w5KzpR+0zi5U7WM0AQIDAQAB"
  type    = "TXT"
  proxied = false
  comment = "DKIM public key TXT record for DMS"
}

# ============================================================
# SMTP TLS レポート
# ============================================================

resource "cloudflare_record" "smtp_tls" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "_smtp._tls"
  value   = "v=TLSRPTv1; rua=mailto:postmaster@aramakisai.com" # confidential:allow
  type    = "TXT"
  proxied = false
  comment = "SMTP TLS reporting (RFC 8460)"
}

# ============================================================
# メールクライアント自動設定 (autoconfig / autodiscover)
# ============================================================

# Roundcube Webmail: https://webmail.aramakisai.com
# Roundcube 自身が Authentik OAuth2 で保護 → Tunnel → roundcube Pod
resource "cloudflare_record" "webmail" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "webmail"
  value   = local.tunnel_cname
  type    = "CNAME"
  proxied = true
  comment = "Roundcube Webmail (Cloudflare Tunnel)"
}

# Thunderbird 系: https://autoconfig.aramakisai.com/mail/config-v1.1.xml
resource "cloudflare_record" "autoconfig" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "autoconfig"
  value   = "mail.aramakisai.com"
  type    = "CNAME"
  proxied = false
  comment = "Thunderbird autoconfig (Stalwart)"
}

# Outlook 系: https://autodiscover.aramakisai.com/autodiscover/autodiscover.xml
resource "cloudflare_record" "autodiscover" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "autodiscover"
  value   = "mail.aramakisai.com"
  type    = "CNAME"
  proxied = false
  comment = "Outlook autodiscover (Stalwart)"
}

# ============================================================
# SRV レコード (メールクライアント自動設定)
# ============================================================

resource "cloudflare_record" "srv_imaps" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "_imaps._tcp"
  type    = "SRV"
  proxied = false
  data {
    priority = 0
    weight   = 1
    port     = 993
    target   = "mail.aramakisai.com"
  }
  comment = "IMAPS SRV (Mailserver)"
}

resource "cloudflare_record" "srv_imap" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "_imap._tcp"
  type    = "SRV"
  proxied = false
  data {
    priority = 0
    weight   = 1
    port     = 143
    target   = "mail.aramakisai.com"
  }
  comment = "IMAP SRV (Mailserver)"
}

resource "cloudflare_record" "srv_submissions" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "_submissions._tcp"
  type    = "SRV"
  proxied = false
  data {
    priority = 0
    weight   = 1
    port     = 465
    target   = "mail.aramakisai.com"
  }
  comment = "SMTPS SRV (Mailserver)"
}

resource "cloudflare_record" "srv_submission" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "_submission._tcp"
  type    = "SRV"
  proxied = false
  data {
    priority = 0
    weight   = 1
    port     = 587
    target   = "mail.aramakisai.com"
  }
  comment = "SMTP Submission SRV (Mailserver)"
}

# ============================================================
# Workers Custom Domains
# ============================================================

# NOTE: このリポジトリがpinしているCloudflareプロバイダ(~> 4.0, 実体4.52.8)には
#       cloudflare_workers_custom_domain は存在しない(v5系以降のリソース名。
#       `terraform providers schema -json` で実際にスキーマを確認して判明)。
#       4.x系での正しいリソース名は cloudflare_workers_domain。
#       Cloudflare側で自動的にDNS/ルーティングを処理するため、同名のcloudflare_record
#       (CNAME) リソースは別途作成しないこと。
#
#       environment引数について: これはCloudflareのWorkers Services API上の環境名であり、
#       aramakisai-web側 wrangler.toml の `[env.dev]` (Wranglerが独自にworker名を
#       aramakisai-web-devへ変えるだけの仕組み)とは無関係な別概念。実際に
#       `GET /accounts/{id}/workers/services/aramakisai-web-dev` を叩いて確認したところ、
#       modern wrangler deploy でデプロイされたWorkerは常に "production" という単一の
#       環境のみを持つ(cloudflare/terraform-provider-cloudflare#5618 が指す既知の懸念と同種)。
#       そのため environment には "dev" ではなく "production" を指定する。
#       【代替手順】
#       もし apply 時に失敗する場合は、一旦このリソースをコメントアウトし、
#       Cloudflare ダッシュボード (Workers & Pages > 対象Worker > Triggers > Custom Domains)
#       から手動で `dev.aramakisai.com` を追加した上で、
#       `terraform import cloudflare_workers_domain.aramakisai_web_dev <account_id>/dev.aramakisai.com`
#       を実行して state に取り込むこと。

resource "cloudflare_workers_domain" "aramakisai_web_dev" {
  account_id  = local.tf_inputs.cloudflare_account_id
  zone_id     = local.tf_inputs.cloudflare_zone_id
  hostname    = "dev.aramakisai.com"
  service     = "aramakisai-web-dev"
  environment = "production"
}

# Production フロントエンド (aramakisai.com apex)
# apex ドメインは Terraform 管理外のまま旧サイト (レンタルサーバー) へ向いていたが、
# これにより aramakisai.com を Workers 本番デプロイ (aramakisai-web, main ブランチ
# push で自動デプロイ) へ切り替える。
resource "cloudflare_workers_domain" "aramakisai_web_prod" {
  account_id  = local.tf_inputs.cloudflare_account_id
  zone_id     = local.tf_inputs.cloudflare_zone_id
  hostname    = "aramakisai.com"
  service     = "aramakisai-web"
  environment = "production"
}

# シフト管理アプリ (aramakisai-shifuto リポジトリ, wrangler deploy)
resource "cloudflare_workers_domain" "aramakisai_shifuto" {
  account_id  = local.tf_inputs.cloudflare_account_id
  zone_id     = local.tf_inputs.cloudflare_zone_id
  hostname    = "shift.aramakisai.com"
  service     = "aramakisai-shifuto"
  environment = "production"
}

# 唐揚げ注文アプリ (karaage-order リポジトリ, CI で wrangler deploy)
resource "cloudflare_workers_domain" "karaage_order" {
  account_id  = local.tf_inputs.cloudflare_account_id
  zone_id     = local.tf_inputs.cloudflare_zone_id
  hostname    = "karaage.aramakisai.com"
  service     = "karaage-order"
  environment = "production"
}

# ============================================================
# 別サーバー (Coolify) 用 Tunnel のホスト名
# ============================================================

# Discord bot。手作業で作成した既存レコードは allow_overwrite で上書きして切り替える
resource "cloudflare_record" "arachan_bot" {
  zone_id         = local.tf_inputs.cloudflare_zone_id
  name            = "arachan-bot"
  value           = "${cloudflare_zero_trust_tunnel_cloudflared.server.id}.cfargotunnel.com"
  type            = "CNAME"
  proxied         = true
  allow_overwrite = true
  comment         = "Discord bot (別サーバー用 Cloudflare Tunnel)"
}

# 唐揚げ注文アプリの API。Coolify でアプリが起動してから apply する
resource "cloudflare_record" "karaage_api" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "karaage-api"
  value   = "${cloudflare_zero_trust_tunnel_cloudflared.server.id}.cfargotunnel.com"
  type    = "CNAME"
  proxied = true
  comment = "唐揚げ注文アプリ API (別サーバー用 Cloudflare Tunnel)"
}

# Staging CMS (Cloud Run ドメインマッピング)
resource "cloudflare_record" "cms_dev" {
  zone_id = local.tf_inputs.cloudflare_zone_id
  name    = "cms-dev"
  value   = "ghs.googlehosted.com"
  type    = "CNAME"
  proxied = true
  comment = "Staging CMS (Cloud Run ドメインマッピング)"
}
