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

トークンは Cloudflare Zero Trust の Tunnel 画面のインストール用コマンド、または `terraform output -raw server_tunnel_token` で取得する。Tunnel 画面でトークンを再発行 (Refresh / Rotate) しない (Terraform の定義と一致しなくなる)。`cloudflared service install` は使わない (旧 `cloudflared.service` を上書きする)。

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

公開 URL が 530 / 1016 のときは、cloudflared が Tunnel に接続できていない。上から順に確認する。

## ホスト名を追加するとき

1. Coolify でアプリにホスト名を設定する
2. `terraform/tunnel.tf` の `server` に ingress を、`terraform/dns.tf` に proxied CNAME (`${cloudflare_zero_trust_tunnel_cloudflared.server.id}.cfargotunnel.com`) を追加して PR を出す
3. マージ後に `terraform apply` し、上の確認コマンドで 200 を確かめる

Coolify の管理画面 (8000 番) と 8080 番は Tunnel に載せない (サーバーを操作できる画面が公開される)。

## 移行の記録 (2026-12)

手作業で作成した Tunnel `aramakisai-server` を #477 で Terraform 管理の `aramakisai-server-v2` に置き換えた。DNS の切り替え (`allow_overwrite`) が新しい cloudflared の起動より先に他の変更とまとめて apply され、bot が 530 で停止した。新しい cloudflared を起動して復旧した。

教訓: 別サーバー側の起動が必要な DNS 変更は、サーバー側の準備が済んでから PR をマージする。`-target` による段階的な apply を前提にしない (通常運用では `-target` なしでまとめて apply する)。

旧 Tunnel の cloudflared (`cloudflared.service`) は停止・無効化済み。旧 Tunnel 本体は Cloudflare 上で別途削除する。
