resource "cloudflare_zero_trust_tunnel_cloudflared" "main" {
  account_id = local.tf_inputs.cloudflare_account_id
  name       = "aramakisai-k3s"
  secret     = base64encode(local.tf_inputs.cf_tunnel_secret)
}

resource "cloudflare_zero_trust_tunnel_cloudflared_config" "main" {
  account_id = local.tf_inputs.cloudflare_account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.main.id

  config {
    # Roundcube Webmail
    # Roundcube 自身が Authentik OAuth2 (oauth_login_redirect) で認証するため CF Access は不要
    # port 443 をファイアウォールで開放せずに webmail を提供するための経路
    ingress_rule {
      hostname = "webmail.aramakisai.com"
      service  = "http://roundcube.prod.svc.cluster.local:80"
    }

    # ArgoCD UI
    ingress_rule {
      hostname = "argocd.aramakisai.com"
      service  = "https://argocd-server.argocd.svc.cluster.local:443"
      origin_request {
        no_tls_verify = true # ArgoCD は内部で自己署名証明書を使用
      }
    }

    # Zitadel IdP: login v2 UIはZitadel公式ドキュメント(reverse proxy設定例)通り
    # /ui/v2/login配下のみ別コンテナ(login, port 3000)、それ以外は全てAPI(port 8080)。
    # path指定ルールは先勝ちのため、より具体的なpath指定ルールを先に、無指定の
    # フォールバック(8080)を最後に置く必要がある
    ingress_rule {
      hostname = "idp.aramakisai.com"
      path     = "^/ui/v2/login.*"
      service  = "http://zitadel.zitadel.svc.cluster.local:3000"
    }

    ingress_rule {
      hostname = "idp.aramakisai.com"
      service  = "http://zitadel.zitadel.svc.cluster.local:8080"
    }

    # Staging フロントエンド
    ingress_rule {
      hostname = "stg.aramakisai.com"
      service  = "http://frontend.staging.svc.cluster.local:80"
    }

    # api.aramakisai.com への ingress rule は持たない。5.4 の旧 URL リダイレクトで
    # カバーされないパスは fallback (404) に落ちる想定 (Directus 本体は撤去済み)

    # Room Presence Tracker (実行委員室 在室管理)
    ingress_rule {
      hostname = "presence.aramakisai.com"
      service  = "http://room-presence.prod.svc.cluster.local:3000"
    }

    # Vaultwarden (Password Manager)
    ingress_rule {
      hostname = "vault.aramakisai.com"
      service  = "http://vaultwarden.prod.svc.cluster.local:80"
    }

    # 実行委員ポータル・運用ダッシュボード (oauth2-proxy + nginx が Zitadel で認証する)
    ingress_rule {
      hostname = "dash.aramakisai.com"
      service  = "http://portal.ops-dashboard.svc.cluster.local:80"
    }

    # フォールバック (いずれのホスト名にもマッチしない場合)
    ingress_rule {
      service = "http_status:404"
    }
  }
}

# ============================================================
# 別サーバー (Coolify) 用 Tunnel
#
# 手作業で作成した aramakisai-server の置き換え。
# K3s 用の main とは接続元が異なるため Tunnel を分ける
# (同じトークンを使うと main 宛の通信がこのサーバーにも振り分けられる)。
# ============================================================

resource "cloudflare_zero_trust_tunnel_cloudflared" "server" {
  account_id = local.tf_inputs.cloudflare_account_id
  name       = "aramakisai-server-v2"
  secret     = base64encode(local.tf_inputs.cf_server_tunnel_secret)
}

resource "cloudflare_zero_trust_tunnel_cloudflared_config" "server" {
  account_id = local.tf_inputs.cloudflare_account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.server.id

  config {
    # Discord bot。Coolify の Traefik がホスト名を見てコンテナへ振り分ける
    # cloudflared はホストに直接インストールして動かすため localhost で届く
    ingress_rule {
      hostname = "arachan-bot.aramakisai.com"
      service  = "http://localhost:80"
    }

    # 唐揚げ注文アプリの API (karaage-order リポジトリの server/)。ページは karaage.aramakisai.com の Worker が配信する
    ingress_rule {
      hostname = "karaage-api.aramakisai.com"
      service  = "http://localhost:80"
    }

    ingress_rule {
      service = "http_status:404"
    }
  }
}
