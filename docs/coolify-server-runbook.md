# 別サーバー (Coolify) 運用手順

K3s クラスタの外にある Coolify サーバー `aramakisai-server` の公開経路の手順。Discord bot (`arachan-bot.aramakisai.com`) を Coolify で動かしている。

## 管理範囲

| 対象 | 管理方法 |
|---|---|
| Tunnel `aramakisai-server-v2` と ingress | Terraform (`terraform/tunnel.tf` の `server`) |
| DNS `arachan-bot` | Terraform (`terraform/dns.tf` の `arachan_bot`) |
| Tunnel シークレット | GCP Secret Manager の `tf_TF_VAR_cf_server_tunnel_secret` |
| サーバー本体・Coolify・cloudflared の常駐 | このリポジトリの管理外 (手作業)。設定は本書に記録する |

## 経路

Cloudflare → Tunnel `aramakisai-server-v2` → サーバー上の cloudflared → `http://localhost:80` (Coolify の Traefik `coolify-proxy`) → ホスト名でアプリのコンテナへ振り分け。

cloudflared はコンテナではなくホストで動かすため、`localhost` で Traefik に届く。

## cloudflared

- systemd ユニット: `cloudflared-v2.service` (`/etc/systemd/system/cloudflared-v2.service`)
- トークン: `/etc/cloudflared/aramakisai-server-v2.env` (`TUNNEL_TOKEN=...`、パーミッション 600)。リポジトリ・チャット・Discord に貼らない
- メトリクス: `127.0.0.1:20242` (`/ready` が 200 なら接続済み)
- 自動更新は無効 (`--no-autoupdate`)。cloudflared を更新したら `sudo systemctl restart cloudflared-v2` を実行する

トークンは Cloudflare Zero Trust の Tunnel 画面のインストール用コマンド、または `terraform output -raw server_tunnel_token` で取得する。Tunnel 画面でトークンを再発行 (Refresh / Rotate) しない (Terraform の定義と一致しなくなる)。`cloudflared service install` は使わない (`cloudflared-v2.service` とは別のユニット `cloudflared.service` を扱うため)。

## 状態の確認

```bash
# サーバー上
systemctl is-active cloudflared-v2
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:20242/ready
curl -s -o /dev/null -w '%{http_code}\n' -H "Host: arachan-bot.aramakisai.com" http://localhost:80/
sudo journalctl -u cloudflared-v2 --no-pager | tail -20

# どこからでも
curl -s -o /dev/null -w '%{http_code}\n' https://arachan-bot.aramakisai.com/
```

公開 URL がエラーを返すときは、番号で切り分ける。

| エラー | 状態 | 確認すること |
|---|---|---|
| 530 / 1033 | cloudflared が Tunnel に接続できていない | `cloudflared-v2` の稼働、`/ready`、ログ |
| 530 / 1016 | DNS の CNAME 先を解決できない | DNS レコードの向き先と、Tunnel `aramakisai-server-v2` の存在 |
| 502 | Tunnel は接続済みだが、cloudflared から Traefik に届かない | `coolify-proxy` の稼働 (`docker ps --filter name=coolify-proxy`) と `localhost:80` の応答 |

## ホスト名を追加するとき

1. Coolify でアプリにホスト名を設定し、サーバー上で `cloudflared-v2` の `/ready` と、`Host` ヘッダーに新しいホスト名を付けた `http://localhost:80/` がどちらも 200 を返すことを確かめる
2. `terraform/tunnel.tf` の `server` に ingress を、`terraform/dns.tf` に proxied CNAME (`${cloudflare_zero_trust_tunnel_cloudflared.server.id}.cfargotunnel.com`) を追加して PR を出す
3. 1 の確認が済んでからマージする。マージすると `terraform-apply.yml` が自動で適用するため、サーバー側の準備が済んでいないとエラーのまま公開される (削除・置換を含む plan は自動適用されないので、内容を確認して手元で `terraform apply` する)
4. 新しいホスト名の公開 URL が 200 を返すことを確かめる

Coolify の管理画面 (8000 番) と 8080 番は Tunnel に載せない (サーバーを操作できる画面が公開される)。
