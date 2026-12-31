locals {
  # シークレット ID (<scope>_<KEY>) => secretAccessor を付ける主体。
  # web-ci・web-ci-pr は WIF プール (principalSet)、それ以外は cms SA。空は運用者 (roles/owner) だけが読む。
  # ステージング系 SA には prod_* を付けない
  secrets = {
    prod_PAYLOAD_SECRET                      = ["cms-prod-runtime", "cms-prod-migrator"]
    prod_CLOUDFLARE_PURGE_TOKEN              = ["cms-prod-runtime"]
    prod_SIGNAGE_NOTIFY_ACCESS_CLIENT_ID     = ["cms-prod-runtime"]
    prod_SIGNAGE_NOTIFY_ACCESS_CLIENT_SECRET = ["cms-prod-runtime"]
    prod_NOREPLY_SMTP_PASSWORD               = ["cms-prod-runtime"]
    prod_CMS_PROD_OIDC_CLIENT_ID             = ["cms-prod-runtime"]
    prod_CMS_PROD_OIDC_CLIENT_SECRET         = ["cms-prod-runtime"]
    prod_GOOGLE_CLIENT_ID                    = ["cms-prod-runtime"]
    prod_GOOGLE_CLIENT_SECRET                = ["cms-prod-runtime"]
    prod_ACCESS_EVAL_PRIVATE_KEY             = ["cms-prod-runtime"]
    prod_S3_ACCESS_KEY_ID                    = ["cms-prod-runtime"]
    prod_S3_SECRET_ACCESS_KEY                = ["cms-prod-runtime"]

    staging_PAYLOAD_SECRET       = ["cms-staging-runtime", "cms-staging-migrator"]
    staging_S3_ACCESS_KEY_ID     = ["cms-staging-runtime"]
    staging_S3_SECRET_ACCESS_KEY = ["cms-staging-runtime"]

    ops_EXPORT_S3_ACCESS_KEY_ID                    = ["cms-db-export"]
    ops_EXPORT_S3_SECRET_ACCESS_KEY                = ["cms-db-export"]
    ops_REFRESH_PROD_MEDIA_S3_ACCESS_KEY_ID        = ["cms-staging-refresh"]
    ops_REFRESH_PROD_MEDIA_S3_SECRET_ACCESS_KEY    = ["cms-staging-refresh"]
    ops_REFRESH_STAGING_MEDIA_S3_ACCESS_KEY_ID     = ["cms-staging-refresh"]
    ops_REFRESH_STAGING_MEDIA_S3_SECRET_ACCESS_KEY = ["cms-staging-refresh"]

    ci_CLOUDFLARE_API_TOKEN         = ["web-ci", "web-ci-pr"]
    ci_STAFF_OIDC_CLIENT_SECRET     = ["web-ci", "web-ci-pr"]
    ci_STAMP_SIGNING_SECRET         = ["web-ci"]
    ci_GH_APP_ID                    = ["web-ci"]
    ci_GH_APP_PRIVATE_KEY           = ["web-ci"]
    ci_STAMP_SIGNING_SECRET_STAGING = ["web-ci-pr"]
    ci_CF_ACCESS_CLIENT_ID          = ["web-ci-pr"]
    ci_CF_ACCESS_CLIENT_SECRET      = ["web-ci-pr"]
    ci_CMS_DEV_ACCESS_CLIENT_ID     = ["web-ci-pr"]
    ci_CMS_DEV_ACCESS_CLIENT_SECRET = ["web-ci-pr"]

    tf_CLOUDFLARE_API_TOKEN                   = []
    tf_HCLOUD_TOKEN                           = []
    tf_TAILSCALE_OAUTH_CLIENT_ID              = []
    tf_TAILSCALE_OAUTH_CLIENT_SECRET          = []
    tf_TF_VAR_cf_server_tunnel_secret         = []
    tf_TF_VAR_cf_tunnel_secret                = []
    tf_TF_VAR_healthchecksio_api_key          = []
    tf_TF_VAR_netdata_api_token               = []
    tf_TF_VAR_tailscale_acl_owner_email       = []
    tf_TF_VAR_uptimerobot_api_key             = []
    tf_TF_VAR_zitadel_cf_access_client_id     = []
    tf_TF_VAR_zitadel_cf_access_client_secret = []
    tf_TF_VAR_access_google_client_id         = []
    tf_TF_VAR_access_google_client_secret     = []
    tf_TF_VAR_cloudflare_account_id           = []
    tf_TF_VAR_cloudflare_zone_id              = []
    tf_TF_VAR_ssh_public_key                  = []
    tf_TF_VAR_ci_ssh_public_key               = []
    tf_TF_VAR_netdata_space_id                = []
    tf_TFC_API_TOKEN                          = []
  }

  secret_readers = merge([
    for id, readers in local.secrets : {
      for r in readers : "${id}/${r}" => { secret = id, reader = r }
    }
  ]...)
}

resource "google_secret_manager_secret" "this" {
  for_each = local.secrets

  project   = google_project.cms.project_id
  secret_id = each.key

  replication {
    user_managed {
      replicas {
        location = var.gcp_region
      }
    }
  }

  depends_on = [google_project_service.apis]
}

resource "google_secret_manager_secret_iam_member" "accessor" {
  for_each = local.secret_readers

  project   = google_project.cms.project_id
  secret_id = google_secret_manager_secret.this[each.value.secret].secret_id
  role      = "roles/secretmanager.secretAccessor"
  member = try(local.wif_pools[each.value.reader].sa, "") == null ? (
    "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github[each.value.reader].name}/*"
    ) : (
    "serviceAccount:${google_service_account.cms[each.value.reader].email}"
  )
}
