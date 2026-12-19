#!/usr/bin/env bash
# 運用者本人の ADC (gcloud auth application-default login) で Cloud SQL Auth Proxy (v2) を --auto-iam-authn 付きで起動し、
# 運用者グループ経由の IAM DB ユーザー(本人のアカウント)で psql を開く。
# 使い方: connect.sh [データベース名(既定 payload)] [psql の追加引数...]
set -euo pipefail

project="${CMS_GCP_PROJECT:-aramakisai-home-page}"
region="${CMS_GCP_REGION:-asia-northeast1}"
instance="${CMS_SQL_INSTANCE:-cms}"
port="${CMS_PROXY_PORT:-15432}"
db="${1:-payload}"
[ $# -gt 0 ] && shift

account="$(gcloud config get-value account 2>/dev/null)"
[ -n "$account" ] || { echo "gcloud auth login が必要" >&2; exit 1; }

# --auto-iam-authn は --gcloud-auth と併用できず、ADC (gcloud auth application-default login) を使う
proxy_log="$(mktemp)"
cloud-sql-proxy --auto-iam-authn --port "$port" \
  "${project}:${region}:${instance}" >"$proxy_log" 2>&1 &
proxy_pid=$!
trap 'kill "$proxy_pid" 2>/dev/null || true; rm -f "$proxy_log"' EXIT

# 起動に失敗した Auth Proxy を待ち続けないよう、待機中も生存を確認する
for _ in $(seq 1 50); do
  pg_isready -q -h 127.0.0.1 -p "$port" && break
  kill -0 "$proxy_pid" 2>/dev/null || { echo "Auth Proxy の起動に失敗" >&2; cat "$proxy_log" >&2; exit 1; }
  sleep 0.2
done

PGSSLMODE=disable psql -h 127.0.0.1 -p "$port" -U "$account" -d "$db" "$@"
