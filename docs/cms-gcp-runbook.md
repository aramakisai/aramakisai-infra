# CMS GCP 基盤 ランブック

## シークレットの棚卸し

Infisical の全環境の全キーを、Secret Manager へ移す・設定値にする・移さない、のいずれかに分けた。Secret Manager へ移すキーの一覧は `terraform/gcp_secrets.tf` の `for_each` が正本で、ID は `<scope>_<KEY>` (scope は `prod`・`staging`・`ci`・`tf`・`ops`)。ここには移さないキーと設定値にするキーを、名前と理由だけ記す。

### 利用箇所の区分と切替先

| 区分 | 切替先 |
|---|---|
| CMS の実行時 | Cloud Run の secret env (Secret Manager) |
| GitHub Actions (web) | Workload Identity 連携で Secret Manager から取得。main で動くものは `web-ci` プール、PR と dev への push は `web-ci-pr` プール |
| GitHub Actions (infra) | 旧基盤用は切り替えずに旧基盤とともに止める。新設のワークフローは各プールの SA で取得 |
| Terraform の実行 | 運用者の ADC で Secret Manager から取得 |
| 手元の運用作業 | `gcloud secrets versions access` |
| 他リポジトリ | 利用なし |

### 設定値にするキー

Terraform の変数、Cloud Run の env、web のワークフローの env またはリポジトリの設定ファイルに置く。

| キー | 理由 |
|---|---|
| `CLOUDFLARE_ACCOUNT_ID`, `TF_VAR_cloudflare_account_id` | Cloudflare アカウント ID。識別子であり資格情報ではない |
| `TF_VAR_cloudflare_zone_id` | Cloudflare zone ID。CMS の CLOUDFLARE_ZONE_ID は design で通常の env |
| `TF_VAR_netdata_space_id` | Netdata space ID。識別子 |
| `TAILSCALE_TAILNET` | tailnet 名。variables.tf に既定値あり |
| `TF_VAR_ssh_public_key`, `TF_VAR_ci_ssh_public_key` | SSH 公開鍵 |
| `NEXT_PUBLIC_CMS_URL`, `NEXT_PUBLIC_SITE_URL`, `NEXT_PUBLIC_GA_MEASUREMENT_ID` | ブラウザへ配信される公開値。web のワークフローの env |
| `STAFF_OIDC_CLIENT_ID` | OIDC クライアント ID。wrangler.toml の [vars] に既にある |

### 移さないキー

Infisical の終了とともに参照されなくなる。

| キー | 理由 |
|---|---|
| `ARGOCD_GITHUB_DEPLOY_KEY`, `ARGOCD_OIDC_CLIENT_ID_ZITADEL`, `ARGOCD_OIDC_CLIENT_SECRET`, `ARGOCD_OIDC_CLIENT_SECRET_ZITADEL`, `CI_SSH_PRIVATE_KEY`, `CLOUDFLARE_TUNNEL_ID`, `CLOUDFLARE_TUNNEL_TOKEN`, `DISCORD_FESTIVAL_WEBHOOK_URL`, `DISCORD_OPS_WEBHOOK_URL`, `DOVECOT_ZITADEL_AUTH_PAT`, `HEALTHCHECKS_FESTIVAL_MONITOR_PING_URL`, `HEALTHCHECKS_MAILSERVER_BACKUP_PING_URL`, `HETZNER_OS_ACCESS_KEY_ID`, `HETZNER_OS_REGION`, `HETZNER_OS_SECRET_ACCESS_KEY`, `K3S_TOKEN`, `LOKI_PASSWORD`, `LOKI_URL`, `LOKI_USERNAME`, `MAIL_OAUTH2_CLIENT_SECRET`, `MAIL_OAUTH2_CLIENT_SECRET_ZITADEL`, `MAILSERVER_DKIM_PRIVATE_KEY`, `MAILSERVER_LDAP_BIND_PASSWORD`, `MAILSERVER_RESTIC_PASSWORD`, `NETDATA_CLAIM_ROOMS`, `NETDATA_CLAIM_TOKEN`, `OPS_CLOUDFLARE_READ_TOKEN`, `OPS_FALCO_WEBHOOK_TOKEN`, `OPS_FESTIVAL_PRIVATE_THRESHOLDS`, `OPS_GITHUB_APP_ID`, `OPS_GITHUB_APP_INSTALLATION_ID`, `OPS_GITHUB_APP_PRIVATE_KEY`, `OPS_HCLOUD_READ_TOKEN`, `OPS_HEALTHCHECKS_READONLY_KEY`, `OPS_MAIL_AGENT_TOKEN`, `OPS_NETDATA_API_TOKEN`, `OPS_PORTAL_COOKIE_SECRET`, `OPS_PORTAL_OIDC_CLIENT_ID`, `OPS_PORTAL_OIDC_CLIENT_SECRET`, `OPS_SIGNAGE_ACCESS_CLIENT_ID`, `OPS_SIGNAGE_ACCESS_CLIENT_SECRET`, `OPS_TAILSCALE_OAUTH_CLIENT_ID`, `OPS_TAILSCALE_OAUTH_CLIENT_SECRET`, `OPS_TFC_TOKEN`, `OPS_UPTIMEROBOT_READONLY_KEY`, `OPS_ZITADEL_READER_PAT`, `PORTAL_DISCORD_URL`, `PORTAL_GOOGLE_DRIVE_URL`, `PORTAL_NOTION_URL`, `PRESENCE_AUTH_SECRET`, `PROMETHEUS_PASSWORD`, `PROMETHEUS_REMOTE_WRITE_URL`, `PROMETHEUS_USERNAME`, `RESTIC_REPOSITORY_BASE`, `ROUNDCUBE_DES_KEY`, `ROUNDCUBE_OIDC_CLIENT_ID`, `STALWART_CF_API_TOKEN`, `TFC_API_TOKEN`, `TFC_WORKSPACE_ID`, `TF_VAR_authentik_room_presence_client_secret`, `TF_VAR_discord_client_id`, `TF_VAR_discord_client_secret`, `TF_VAR_discord_guild_id`, `TF_VAR_vaultwarden_rbac_sync_trigger_token`, `TF_VAR_zitadel_token`, `VAULTWARDEN_ADMIN_TOKEN`, `VAULTWARDEN_DB_PASSWORD`, `VAULTWARDEN_OIDC_CLIENT_ID`, `VAULTWARDEN_OIDC_CLIENT_ID_ZITADEL`, `VAULTWARDEN_OIDC_CLIENT_SECRET`, `VAULTWARDEN_OIDC_CLIENT_SECRET_ZITADEL`, `VAULTWARDEN_ORG_CREATION_USERS`, `VAULTWARDEN_ORG_KEY`, `VAULTWARDEN_RBAC_SYNC_AUTHENTIK_API_TOKEN`, `VAULTWARDEN_RESTIC_PASSWORD`, `VAULTWARDEN_SA_CLIENT_ID`, `VAULTWARDEN_SA_CLIENT_SECRET`, `ZITADEL_DB_PASSWORD`, `ZITADEL_INVITE_RECOVERY_SA_PAT`, `ZITADEL_LOGIN_CLIENT_PAT`, `ZITADEL_LOGIN_SESSION_COOKIE_SECRET`, `ZITADEL_MASTERKEY`, `ARGOCD_ROOM_PRESENCE_DEPLOY_KEY` | 旧基盤専用 (K3s 上の ESO・Ansible・旧基盤 CI だけが読む) |
| `AUTHENTIK_DB_PASSWORD`, `AUTHENTIK_LDAP_OUTPOST_TOKEN`, `AUTHENTIK_SECRET_KEY`, `AUTHENTIK_TOKEN`, `STUDENT_EXHIBITOR_EMAIL_STAGE_ID`, `STUDENT_EXHIBITOR_RECOVERY_AUTHENTIK_TOKEN`, `TF_VAR_authentik_cf_client_id`, `TF_VAR_authentik_cf_client_secret`, `TF_VAR_cms_prod_oidc_client_secret`, `TF_VAR_vaultwarden_oidc_client_secret` | Authentik 時代 (Terraform の変数は宣言のみで参照なし、または Authentik 定義専用) |
| `ARGOCD_APPLICATIONSET_GITHUB_APP_ID`, `ARGOCD_APPLICATIONSET_GITHUB_APP_INSTALLATION_ID`, `ARGOCD_APPLICATIONSET_GITHUB_APP_PRIVATE_KEY`, `CLAUDE_TEST_ROTATE_CHECK`, `GDRIVE_FOLDER_ID`, `GOOGLE_SERVICE_ACCOUNT_JSON`, `RESEND_API_KEY`, `ROUNDCUBE_OAUTH2_CLIENT_SECRET`, `SIGNAGE_ZITADEL_USERNAME`, `SIGNAGE_ZITADEL_PASSWORD` | 参照なし (infra・web のどちらにも利用箇所なし) |
| `INFISICAL_CLIENT_ID`, `INFISICAL_CLIENT_SECRET`, `INFISICAL_PROJECT_ID` | Infisical 自身の認証 (終了時に GitHub Secrets から削除) |
| `PAYLOAD_DB_PASSWORD`, `PAYLOAD_APP_DB_PASSWORD` | DB は IAM 認証でパスワードを廃止 |
| `CMS_S3_ACCESS_KEY_ID`, `CMS_S3_SECRET_ACCESS_KEY` | Hetzner Object Storage 用。R2 の新規キーに置き換える |
| `SIGNAGE_QUAKE_TOKEN`, `SIGNAGE_QUAKE_STATUS_TOKEN`, `DISCORD_QUAKE_WEBHOOK_URL` | 緊急地震速報 |
| `OPS_PARKING_HEALTH_TOKEN`, `GEMINI_API_KEY` | 駐車場 |
| `K3S_TOKEN`, `SCALETEST_HCLOUD_TOKEN`, `SCALETEST_TAILNET`, `SCALETEST_TS_CLIENT_ID`, `SCALETEST_TS_CLIENT_SECRET` | ノード増減の検証 (旧基盤 K3s の検証用) |
| `TF_VAR_tailscale_api_key` | Terraform の参照はコメント内のみ (変数は既定値が空)。旧基盤 CI が使う |

## 本番移行(旧 K3s の CMS から Cloud Run `cms-prod` へ)

停止を伴う一回限りの作業。実行者は運用者グループのメンバー。手元接続は `scripts/cms-db/connect.sh`(本人の ADC で Auth Proxy を `--auto-iam-authn` 付きで起動し、本人の IAM DB ユーザーで psql を開く)。

### 開始条件

- リハーサル(CNPG の `payload` のダンプを `payload` へ復元して行数を比較し、migrate ジョブを実行し、メディアを R2 へコピーして比較した結果)が成功し、所要時間が記録されている。リハーサルの後は「`payload` を空にする」手順で `payload` を空に戻してある。
- 停止時間帯を利用者へ告知済み。停止時間は「旧 CMS の停止から証明書の発行まで」で、証明書の待機上限(下記)を含めて見積もる。
- `payload` が空である(下記「`payload` を空にする」の確認で `\dt public.*` が 0 行)。
- 手元の作業ディレクトリ(ホーム外の一時ディレクトリ)を作ってある: `work="$(mktemp -d)"`。本番の dump とハッシュの控えはここにだけ置く。

他 spec の完了は待たない。Cloud Run の CMS はジョブを実行しない(`CMS_JOBS_AUTORUN=false`)ため、cms-jobs-cloud-run が入るまで、招待メールの送信と画像のエッジキャッシュの purge はキューに残る。その間に差し替え・削除・非公開化した画像は、エッジに最長 30 日残りうる。

### 手順

0. 旧 CMS の応答ハッシュを取る。移行前から存在する media の ID を数件選び、下記「media のハッシュの取得」で `"$work/media-hash-old.txt"` に保存する(手順 1 で旧 CMS を止める前に行う)。
1. GitOps のコミットで `cms`・`cms-worker` の replicas を 0 にし、ArgoCD の sync で書き込みを止める。
2. CNPG の `payload` をダンプする。primary の Pod は `make kubectl ARGS="get pods -n prod -l cnpg.io/instanceRole=primary -o name"` で調べる。
   `make kubectl ARGS="exec -n prod <primary Pod> -- pg_dump --format=custom -d payload" > "$work/payload.dump"`(出力はリダイレクトで受ける)。`make kubectl` の exec は接続が切れて途中で終わることがある。終了コードが 0 になるまで取り直し、`pg_restore --list "$work/payload.dump" > /dev/null` が成功することを確かめる。
3. Auth Proxy を起動して `payload` へ復元する。本人の ADC(`gcloud auth application-default login`)で入る。
   ```bash
   cloud-sql-proxy --auto-iam-authn --port 15432 aramakisai-home-page:asia-northeast1:cms &
   proxy_pid=$!
   # pg_isready -h 127.0.0.1 -p 15432 が成功するまで待つ
   migrator=cms-prod-migrator@aramakisai-home-page.iam # confidential:allow
   docker run --rm --network host -v "$work:/work:ro" -e PGSSLMODE=disable postgres:16 \
     pg_restore -h 127.0.0.1 -p 15432 -U "$(gcloud config get-value account)" -d payload \
     --no-owner --no-privileges --exit-on-error --single-transaction \
     --role="$migrator" /work/payload.dump
   ```
   `pg_restore` はサーバーと同じメジャー 16 を使う。17 以降のクライアントは PG16 が受け付けない設定(`transaction_timeout`)を出力して失敗するため、手元のクライアントが 16 でなければ上のように `postgres:16` のイメージで実行する。Auth Proxy は ADC で起動する(`--token` は `--auto-iam-authn` と併用できない)。
   `--role` は DB の owner(`cms-prod-migrator` の DB ユーザー名)。失敗したら切り戻す(`--single-transaction` のため `payload` は空のまま)。
4. 行数を比較する(下記)。不一致なら切り戻す。
5. メディアを同期する。Hetzner Object Storage の `payload-uploads/` 配下を、`parking-snapshots/` を除き同じキーで R2 `aramakisai-cms-media` へコピーし、オブジェクト数とサイズの合計を比較する。
6. migrate ジョブのイメージを更新して実行する(migrate → GRANT → ANALYZE)。イメージの digest は、aramakisai-web の main の最新ビルドの GHCR digest(`aramakisai-cms-migrate` と `aramakisai-cms`)を確認して使う。
   ```bash
   gcloud run jobs update cms-prod-migrate --region asia-northeast1 --image <migrate digest>
   gcloud run jobs execute cms-prod-migrate --region asia-northeast1 --wait
   ```
   失敗したら切り戻す。
7. `cms-prod` に runner イメージをデプロイする。`<sha>` は digest のビルドのコミット。
   ```bash
   gcloud run deploy cms-prod --region asia-northeast1 --image <runner digest> --labels commit-sha=<sha>
   ```
8. `cms.aramakisai.com` のドメインマッピングを作成し、DNS を Cloudflare Tunnel からドメインマッピングへ切り替える。これらを 1 つの Terraform コミットにまとめ、同じコミットで `cms.aramakisai.com` を証明書検証パスの設定(`cloudflare_cert_challenge_path.tf`)と HTTPS 転送の除外(`cloudflare_https_redirect.tf`)に加えて apply する。
9. マネージド証明書の発行を待つ(待機上限は下記)。`cms-prod` は作成時から `default_uri_disabled = true` で、run.app の URL は使えない。
10. 証明書の発行後に確認する: ログイン・管理画面の更新・サイネージ通知、手順 0 と同じ ID と方法で新 CMS の応答の SHA-256 を `"$work/media-hash-new.txt"` に取り、`diff "$work/media-hash-old.txt" "$work/media-hash-new.txt"` が空であること。
11. 6.2 の完了後に、ステージング更新(`cms-staging-refresh.yml`、手順は下記)を実行し、その後で aramakisai-web のデプロイジョブと参照先変更の PR をマージする。
12. 切り戻し期間が終わったら、`kill "$proxy_pid"` で Auth Proxy を止め、`rm -rf -- "$work"` で dump とハッシュの控えを削除する。

### media のハッシュの取得

`/api/media/serve/<id>/original` は実ファイルへの 302 を返し、302 も実ファイルもエッジに最長 30 日キャッシュされる。転送先を辿らないと空の本文のハッシュになり、キャッシュを避けないと切替後も旧 CMS の応答を比べることになる。転送先の URL にはクエリが付いているため、毎回変わる値を `&` でつなぐ。

```bash
media_hash() { # 使い方: media_hash <出力ファイル> <id>...
  local out="$1" base=https://cms.aramakisai.com bust id url sep
  shift
  bust="$(date +%s%N)"
  : > "$out"
  for id in "$@"; do
    url="$(curl -fsS -o /dev/null -w '%{redirect_url}' "$base/api/media/serve/$id/original?v=$bust")"
    [ -n "$url" ] || { echo "id=$id: 転送先が無い" >&2; return 1; }
    case "$url" in *\?*) sep='&' ;; *) sep='?' ;; esac
    curl -fsS -D "$work/media-headers" -o "$work/media-body" "$url${sep}v=$bust" || return 1
    grep -i '^cf-cache-status' "$work/media-headers"   # HIT でないこと
    echo "$id $(sha256sum < "$work/media-body" | cut -d' ' -f1)" >> "$out"
  done
  rm -f "$work/media-headers" "$work/media-body"
}
```

### 行数比較

移行元と移行先で全テーブルの行数を同じ SQL で取って比較する。件数の値は記録に残さず、一致・不一致だけを記録する。

```sql
-- 実行前に \set ON_ERROR_STOP on。両方の DB で同じ出力になる
SELECT format('SELECT %L AS t, count(*) AS n FROM %I.%I', relname, schemaname, relname)
FROM pg_stat_user_tables
ORDER BY schemaname, relname
\gexec
```

- 移行元(CNPG): 上の SQL を保存したファイルを標準入力に渡す。
  `make kubectl ARGS="exec -i -n prod <primary Pod> -- psql -d payload" < rowcount.sql > "$work/rows-old.txt"`
- 移行先: `scripts/cms-db/connect.sh payload < rowcount.sql > "$work/rows-new.txt"`

`diff "$work/rows-old.txt" "$work/rows-new.txt"` が空であることを確認する。

### `payload` を空にする

リハーサルの後と、切り戻しの後に行う。運用者の手元から `scripts/cms-db/connect.sh payload` で入り、owner ロールで `public` スキーマを作り直す。

```sql
SELECT current_database();  -- payload であること。違えば中止する
\set ON_ERROR_STOP on
BEGIN;
SET ROLE "cms-prod-migrator@aramakisai-home-page.iam"; -- # confidential:allow
DROP SCHEMA public CASCADE;
CREATE SCHEMA public;
COMMIT;
\dt public.*   -- 0 行であること
```

スキーマは owner(`cms-prod-migrator`)の所有になる。runtime・reader への権限は、次の migrate ジョブの GRANT が付け直す。

### 証明書の待機上限

マネージド証明書は、ドメインマッピングの作成から発行まで、検証パスが届かない構成で約 19.5 時間(検証パスを Access から外す前の約 18 時間の未発行を含む)、検証パスを通した後は約 1 時間かかった。本番(2026-12-21)は DNS の切替から約 7 分で発行された。発行後も配信に反映されるまで約 4 分間 525 が続いたため、発行の確認だけでなく `https://cms.aramakisai.com/api/health` が 200 を返すことまで確認する。公式の最長は 24 時間。

- 待機上限は DNS 切替から 3 時間とする。通る構成での最長の実測(約 1 時間)に余裕を持たせた値で、全面停止を許容できる上限として置く。
- 上限を超えても発行されなければ、下記の切り戻しを行う。この時点で Cloud SQL への書き込みは無く、データの損失はない。
- 待機中は `gcloud beta run domain-mappings describe --domain cms.aramakisai.com --region asia-northeast1` の `CertificateProvisioned` を確認する。`CertificatePending` が続くときは `/.well-known/acme-challenge/` が Access や HTTPS 転送に遮られていないことを確認する。
- マネージド証明書は更新される。更新時期に発行状態を再確認し、確認日をここに記録する。

### 応答時間の記録

切替直後(2026-12-21)に、国内の手元の回線から Cloudflare 経由で `cms.aramakisai.com` を各 10 回測った。すべて 200。インスタンスが起動済みの状態の値で、0 からの起動時間は測っていない。

| 対象 | 中央値 | 最大 |
|---|---|---|
| `/api/health`(キャッシュなし) | 0.20 秒 | 0.31 秒 |
| 公開 JSON(キャッシュミス) | 0.39 秒 | 0.51 秒 |
| 公開 JSON(キャッシュヒット) | 0.06 秒 | 0.19 秒 |
| メディア(キャッシュミス) | 0.61 秒 | 0.64 秒 |
| メディア(キャッシュヒット) | 0.09 秒 | 0.10 秒 |
| 管理画面のログインページ | 0.32 秒 | 0.55 秒 |

ロードバランサへの切替が必要な遅さは無いため、ドメインマッピングのまま使う。

### 切り戻しの判断基準

| 段階 | 判断 | 戻し方 |
|---|---|---|
| DNS 切替前(手順 1〜7)で復元・行数・migrate・デプロイのいずれかが失敗 | 切り戻す | DNS は Tunnel のまま、`cms`・`cms-worker` の replicas を戻すコミットを sync する。「`payload` を空にする」で再実行できる状態に戻す |
| DNS 切替後、証明書が待機上限を超えて未発行 | 切り戻す | 手順 8 の Terraform のコミットを丸ごと revert して apply し、`cms`・`cms-worker` の replicas を戻すコミットを sync する。Cloud SQL への書き込みが無いので損失なし |
| DNS 切替後、証明書発行後に不具合 | 書込みの有無で判断する | 下記 |

切り戻しは「手順 8 の Terraform のコミットを丸ごと revert して apply」と定義する。DNS(Tunnel へ戻る)・HTTPS 転送の除外・証明書検証パスの設定がまとめて戻る。DNS 切替後に不具合が出た場合、これで旧 CMS に戻るが、切替後に Cloud SQL の `payload` へ書かれたデータは旧 DB に無い。次のとおり判断する。

- 切替後に書込み(記事・メディア・ユーザー・招待の更新)が一件も無いことを、`cms-prod` のログと `payload` の更新日時で確認できる場合は、DNS を戻して旧 CMS を再開する。
- 書込みが有る場合は、旧 CMS へ戻さず `cms-prod` を修正して進める。

上の表と判断は、K3s に旧 CMS のマニフェストがある間だけ使える。旧 CMS の Deployment・Service・Tunnel の経路は削除済みのため、`cms.aramakisai.com` の現在の戻し方は次の「ロールバック」(直前のリビジョンへ戻す)だけである。CNPG の `directus-db` は切替時点のデータと日次バックアップを持つが、切替後の書込みは入っていない。

## ロールバック(`update-traffic`)

`cms-prod` のイメージとトラフィックは CI と運用者が持ち、Terraform は `image`・`traffic`・リビジョンのラベルを `ignore_changes` にしている。直前のリビジョンへ戻すには、稼働中のコミットと戻し先のリビジョンを確認してからトラフィックを付け替える。

```bash
# 稼働中のリビジョンとコミットの確認
gcloud run services describe cms-prod --region asia-northeast1 \
  --format='value(status.traffic)'
gcloud run revisions list --service cms-prod --region asia-northeast1 \
  --format='table(name,metadata.labels.commit-sha,metadata.creationTimestamp)'

# 戻し先のリビジョンへ 100% 付け替える
gcloud run services update-traffic cms-prod --region asia-northeast1 \
  --to-revisions <戻し先のリビジョン>=100
```

限界:

- DB のスキーマは戻らない。migrate ジョブは前進のみで、戻し先のリビジョンが新しいスキーマと互換でなければ動かない。互換性が無い場合は、スキーマを戻さずに修正版をデプロイする。
- トラフィックを特定のリビジョンへ固定している間、次のデプロイまで新しいリビジョンへは自動で切り替わらない。
- Terraform の変更で新しいリビジョンができても、旧リビジョンへ固定中は反映されない。トラフィックが最新リビジョン宛てのときだけ、Terraform の変更(env・secret・scaling の変更)がそのまま反映される。ロールバック中に Terraform で env を変える場合は、固定を解いて最新リビジョンへ戻す(`--to-latest`)か、次のデプロイで反映する。
- secret の `latest` の更新は、更新後に起動するインスタンスから反映される。戻し先のリビジョンも同じ `latest` を読む。

## 手元接続と Google ログイン障害時の SQL 手順

Google ログインが使えないとき、運用者は `scripts/cms-db/connect.sh payload` で `payload` に入り、`users` のロール変更とアカウント作成を SQL で行う。運用者グループは owner ロール(`cms-prod-migrator`)に所属するため DML ができる。

- 実行委員の緊急用ローカルアカウントは作らない。`CMS_BREAKGLASS_*` 等の資格情報は保管しない。
- SQL で変えた `role` は、次回の OIDC ログインで IdP 側の値に上書きされる。恒久的な変更には使えない。
- SQL は Payload の hook・検証を通らない。対象列を明示し、変更前後の SELECT で結果を確認する。
- 列の構成は変わりうる。先に `\d users` で列を確認し、この手順の列名と一致しなければ手順を更新してから実行する。
- 操作は 1 トランザクションで行い、変更後の SELECT が意図どおりのときだけ `COMMIT` する。

### ロールを変更する

`role` の値は `executive`・`student_exhibitor`。

```sql
BEGIN;
SELECT id, email, role FROM users WHERE lower(email) = lower('<対象のメールアドレス>');  -- 1 行であること
UPDATE users SET role = '<executive|student_exhibitor>', updated_at = now()
WHERE lower(email) = lower('<対象のメールアドレス>');
SELECT id, email, role FROM users WHERE lower(email) = lower('<対象のメールアドレス>');  -- 変更後を確認
COMMIT;
```

### アカウントを作成する

作成後に本人が Google ログインできる状態になれば、ログイン時に外部 IdP の ID(`authentik_sub` 等)が設定される。`NOT NULL` で既定値の無い列が `\d users` にあれば、その列も指定する。

```sql
BEGIN;
SELECT id, email, role FROM users WHERE lower(email) = lower('<メールアドレス>');  -- 0 行であること
INSERT INTO users (email, role, created_at, updated_at)
VALUES ('<メールアドレス>', '<executive|student_exhibitor>', now(), now());
SELECT id, email, role, authentik_sub FROM users WHERE lower(email) = lower('<メールアドレス>');  -- 1 行で authentik_sub が NULL
COMMIT;
```

## ステージング更新の事前告知

ステージング CMS(`cms-staging`、`cms-dev.aramakisai.com`)は更新中も動くが、`payload_staging` は `pg_restore` の完了まで不完全になる。共有環境の利用者(web の開発者・frontend のプレビューを使う人)へ、更新の前に次を伝える。

- 更新を始める時刻と、完了の目安。
- 更新中はステージングのデータが欠ける・古いまま、またはエラーになりうること。
- 更新後は、ステージングで行った編集が本番の複製で置き換わること。ユーザーの `email` はマスクされ、パスワード・外部 IdP の ID・ログインセッションは空になるため、更新後は再ログインが要ること。

手順:

1. 上記を告知する。
2. `gh workflow run cms-staging-refresh.yml --repo aramakisai/aramakisai-infra`(`workflow_dispatch` のみ、main のみ)を起動する。
3. Environment `cms-staging-refresh` の reviewer(team `infra`)が承認すると始まる。
4. 完了後、`payload_refresh` が空であることを確認する(`scripts/cms-db/connect.sh payload_refresh` で `\dt public.*` が 0 行)。失敗した場合もワークフローが `payload_refresh` を空にする。`payload_staging` が中途半端なときは再実行で回復する。
