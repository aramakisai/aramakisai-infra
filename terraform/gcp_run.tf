locals {
  # DB_USER は SA のメールから .gserviceaccount.com を除いたもの (gcp_sql.tf の IAM DB ユーザー名)
  cms_staging_db_env = {
    CLOUD_SQL_INSTANCE = google_sql_database_instance.cms.connection_name
    DB_NAME            = "payload_staging"
  }

  cms_staging_storage_env = {
    S3_ENDPOINT = "https://${local.tf_inputs.cloudflare_account_id}.r2.cloudflarestorage.com"
    S3_REGION   = "auto"
    S3_BUCKET   = "aramakisai-cms-media-staging"
    S3_PREFIX   = "payload-uploads"
  }

  # version latest はローテーションで Terraform の変更を要しないため
  cms_staging_runtime_secrets = {
    PAYLOAD_SECRET       = "staging_PAYLOAD_SECRET"
    S3_ACCESS_KEY_ID     = "staging_S3_ACCESS_KEY_ID"
    S3_SECRET_ACCESS_KEY = "staging_S3_SECRET_ACCESS_KEY"
  }
}

locals {
  cms_prod_db_env = {
    CLOUD_SQL_INSTANCE = google_sql_database_instance.cms.connection_name
    DB_NAME            = "payload"
  }

  cms_prod_storage_env = {
    S3_ENDPOINT = "https://${local.tf_inputs.cloudflare_account_id}.r2.cloudflarestorage.com"
    S3_REGION   = "auto"
    S3_BUCKET   = "aramakisai-cms-media"
    S3_PREFIX   = "payload-uploads"
  }

  # AUTHENTIK_* は旧イメージに戻せるよう残す (値は Zitadel の OIDC クライアント)
  cms_prod_runtime_secrets = {
    PAYLOAD_SECRET                      = "prod_PAYLOAD_SECRET"
    S3_ACCESS_KEY_ID                    = "prod_S3_ACCESS_KEY_ID"
    S3_SECRET_ACCESS_KEY                = "prod_S3_SECRET_ACCESS_KEY"
    CLOUDFLARE_PURGE_TOKEN              = "prod_CLOUDFLARE_PURGE_TOKEN"
    SIGNAGE_NOTIFY_ACCESS_CLIENT_ID     = "prod_SIGNAGE_NOTIFY_ACCESS_CLIENT_ID"
    SIGNAGE_NOTIFY_ACCESS_CLIENT_SECRET = "prod_SIGNAGE_NOTIFY_ACCESS_CLIENT_SECRET"
    NOREPLY_SMTP_PASSWORD               = "prod_NOREPLY_SMTP_PASSWORD"
    AUTHENTIK_CLIENT_ID                 = "prod_CMS_PROD_OIDC_CLIENT_ID"
    AUTHENTIK_CLIENT_SECRET             = "prod_CMS_PROD_OIDC_CLIENT_SECRET"
    GOOGLE_CLIENT_ID                    = "prod_GOOGLE_CLIENT_ID"
    GOOGLE_CLIENT_SECRET                = "prod_GOOGLE_CLIENT_SECRET"
    ACCESS_EVAL_PRIVATE_KEY             = "prod_ACCESS_EVAL_PRIVATE_KEY"
  }
}

resource "google_cloud_run_v2_service" "cms_staging" {
  project             = google_project.cms.project_id
  name                = "cms-staging"
  location            = var.gcp_region
  ingress             = "INGRESS_TRAFFIC_ALL"
  deletion_protection = true
  # 公開は cms-dev のドメインマッピング経由のみ (Cloudflare Access を迂回させない)
  default_uri_disabled = true
  # 組織ポリシー iam.allowedPolicyMemberDomains が allUsers への run.invoker 付与を拒否するため、
  # 呼び出し時の IAM 検査を切って公開する
  invoker_iam_disabled = true

  # 最大数はリビジョン単位でなくサービス単位で効かせる (デプロイ中の新旧リビジョンの重なりを含めて接続数を抑える)
  scaling {
    min_instance_count = 0
    max_instance_count = 1
  }

  template {
    service_account = google_service_account.cms["cms-staging-runtime"].email

    containers {
      image = var.cms_staging_image

      resources {
        limits = {
          cpu    = "1"
          memory = "512Mi"
        }
        cpu_idle          = true
        startup_cpu_boost = true
      }

      dynamic "env" {
        for_each = merge(local.cms_staging_db_env, local.cms_staging_storage_env, {
          DB_USER          = trimsuffix(google_service_account.cms["cms-staging-runtime"].email, ".gserviceaccount.com")
          DB_POOL_MAX      = "5"
          NODE_ENV         = "production"
          CMS_PUBLIC_URL   = "https://cms-dev.aramakisai.com"
          CMS_CORS_ORIGINS = "https://cms-dev.aramakisai.com"

          CF_ACCESS_TEAM_DOMAIN = "summer-smoke-c298.cloudflareaccess.com"
          CF_ACCESS_AUD         = cloudflare_zero_trust_access_application.cms_dev.aud
        })
        content {
          name  = env.key
          value = env.value
        }
      }

      dynamic "env" {
        for_each = local.cms_staging_runtime_secrets
        content {
          name = env.key
          value_source {
            secret_key_ref {
              secret  = google_secret_manager_secret.this[env.value].secret_id
              version = "latest"
            }
          }
        }
      }

      startup_probe {
        period_seconds    = 5
        failure_threshold = 36
        timeout_seconds   = 5
        http_get {
          path = "/api/health"
        }
      }

      readiness_probe {
        period_seconds    = 10
        failure_threshold = 3
        timeout_seconds   = 5
        http_get {
          path = "/api/health"
        }
      }

      liveness_probe {
        period_seconds    = 10
        failure_threshold = 12
        timeout_seconds   = 5
        http_get {
          path = "/api/health"
        }
      }
    }
  }

  lifecycle {
    ignore_changes = [
      template[0].containers[0].image,
      template[0].labels["commit-sha"],
      template[0].labels["client"],
      template[0].labels["client_version"],
      template[0].labels["goog-terraform-provisioned"],
      client,
      client_version,
      traffic,
    ]
  }

  depends_on = [
    google_project_service.apis,
    google_secret_manager_secret_iam_member.accessor,
    google_project_iam_member.cloudsql_client,
  ]
}

resource "google_cloud_run_v2_service_iam_member" "cms_staging_deployer" {
  project  = google_cloud_run_v2_service.cms_staging.project
  location = google_cloud_run_v2_service.cms_staging.location
  name     = google_cloud_run_v2_service.cms_staging.name
  role     = "roles/run.developer"
  member   = "serviceAccount:${google_service_account.cms["cms-staging-deployer"].email}"
}

resource "google_cloud_run_v2_job" "cms_staging_migrate" {
  project             = google_project.cms.project_id
  name                = "cms-staging-migrate"
  location            = var.gcp_region
  deletion_protection = true

  template {
    task_count = 1

    template {
      service_account = google_service_account.cms["cms-staging-migrator"].email
      max_retries     = 0
      timeout         = "900s"

      containers {
        image = var.cms_staging_migrate_image

        dynamic "env" {
          for_each = merge(local.cms_staging_db_env, {
            DB_USER         = trimsuffix(google_service_account.cms["cms-staging-migrator"].email, ".gserviceaccount.com")
            DB_POOL_MAX     = "2"
            DB_RUNTIME_ROLE = trimsuffix(google_service_account.cms["cms-staging-runtime"].email, ".gserviceaccount.com")
            DB_READER_ROLES = ""
          })
          content {
            name  = env.key
            value = env.value
          }
        }

        env {
          name = "PAYLOAD_SECRET"
          value_source {
            secret_key_ref {
              secret  = google_secret_manager_secret.this["staging_PAYLOAD_SECRET"].secret_id
              version = "latest"
            }
          }
        }
      }
    }
  }

  lifecycle {
    ignore_changes = [
      template[0].template[0].containers[0].image,
      template[0].labels["commit-sha"],
      template[0].labels["client"],
      template[0].labels["client_version"],
      client,
      client_version,
    ]
  }

  depends_on = [
    google_project_service.apis,
    google_secret_manager_secret_iam_member.accessor,
    google_project_iam_member.cloudsql_client,
  ]
}

# gcloud run jobs execute --wait は実行の完了待ちで run.executions.get / run.operations.get を使う。
# jobsExecutor (run.jobs.run) には含まれないため viewer を併せて付ける
resource "google_cloud_run_v2_job_iam_member" "cms_staging_migrate_refresh" {
  for_each = toset(["roles/run.jobsExecutor", "roles/run.viewer"])

  project  = google_cloud_run_v2_job.cms_staging_migrate.project
  location = google_cloud_run_v2_job.cms_staging_migrate.location
  name     = google_cloud_run_v2_job.cms_staging_migrate.name
  role     = each.key
  member   = "serviceAccount:${google_service_account.cms["cms-staging-refresh"].email}"
}

resource "google_cloud_run_v2_job_iam_member" "cms_staging_migrate_deployer" {
  project  = google_cloud_run_v2_job.cms_staging_migrate.project
  location = google_cloud_run_v2_job.cms_staging_migrate.location
  name     = google_cloud_run_v2_job.cms_staging_migrate.name
  role     = "roles/run.developer"
  member   = "serviceAccount:${google_service_account.cms["cms-staging-deployer"].email}"
}

resource "google_cloud_run_v2_service" "cms_prod" {
  project             = google_project.cms.project_id
  name                = "cms-prod"
  location            = var.gcp_region
  ingress             = "INGRESS_TRAFFIC_ALL"
  deletion_protection = true
  # invoker_iam_disabled で公開されるため、run.app の URL を開けたままにすると migrate 後の空の users 表に
  # 誰でも初回管理者を作れる。デプロイ・migrate・リハーサルは run.app の URL を使わない
  default_uri_disabled = true
  # 組織ポリシー iam.allowedPolicyMemberDomains が allUsers への run.invoker 付与を拒否するため、
  # 呼び出し時の IAM 検査を切って公開する
  invoker_iam_disabled = true

  # 最大数はリビジョン単位でなくサービス単位で効かせる (デプロイ中の新旧リビジョンの重なりを含めて接続数を抑える)
  scaling {
    min_instance_count = 0
    max_instance_count = 2
  }

  template {
    service_account = google_service_account.cms["cms-prod-runtime"].email

    containers {
      image = var.cms_prod_image

      resources {
        limits = {
          cpu    = "1"
          memory = "512Mi"
        }
        cpu_idle          = true
        startup_cpu_boost = true
      }

      dynamic "env" {
        for_each = merge(local.cms_prod_db_env, local.cms_prod_storage_env, {
          DB_USER          = trimsuffix(google_service_account.cms["cms-prod-runtime"].email, ".gserviceaccount.com")
          DB_POOL_MAX      = "5"
          NODE_ENV         = "production"
          CMS_PUBLIC_URL   = "https://cms.aramakisai.com"
          CMS_CORS_ORIGINS = "https://aramakisai.com"
          CMS_JOBS_INVOKER = google_service_account.cms["cms-prod-scheduler"].email

          CLOUDFLARE_ZONE_ID   = local.tf_inputs.cloudflare_zone_id
          SIGNAGE_NOTIFY_URL   = "https://aramakisai.com/api/signage/notify"
          AUTHENTIK_ISSUER_URL = "https://idp.aramakisai.com"
          SMTP_HOST            = "mail.aramakisai.com"

          GOOGLE_COMMITTEE_GROUP = var.gcp_committee_group
          CF_ACCESS_TEAM_DOMAIN  = "summer-smoke-c298.cloudflareaccess.com"
          STAFF_CALLBACK_URLS = join(",", [
            "https://aramakisai.com/staff/auth/callback",
            "https://dev.aramakisai.com/staff/auth/callback",
            "https://aramakisai-web-dev.aramakisai.workers.dev/staff/auth/callback",
          ])
        })
        content {
          name  = env.key
          value = env.value
        }
      }

      dynamic "env" {
        for_each = local.cms_prod_runtime_secrets
        content {
          name = env.key
          value_source {
            secret_key_ref {
              secret  = google_secret_manager_secret.this[env.value].secret_id
              version = "latest"
            }
          }
        }
      }

      startup_probe {
        period_seconds    = 5
        failure_threshold = 36
        timeout_seconds   = 5
        http_get {
          path = "/api/health"
        }
      }

      readiness_probe {
        period_seconds    = 10
        failure_threshold = 3
        timeout_seconds   = 5
        http_get {
          path = "/api/health"
        }
      }

      liveness_probe {
        period_seconds    = 10
        failure_threshold = 12
        timeout_seconds   = 5
        http_get {
          path = "/api/health"
        }
      }
    }
  }

  lifecycle {
    ignore_changes = [
      template[0].containers[0].image,
      template[0].labels["commit-sha"],
      template[0].labels["client"],
      template[0].labels["client_version"],
      template[0].labels["goog-terraform-provisioned"],
      client,
      client_version,
      traffic,
    ]
  }

  depends_on = [
    google_project_service.apis,
    google_secret_manager_secret_iam_member.accessor,
    google_project_iam_member.cloudsql_client,
  ]
}

resource "google_cloud_run_v2_service_iam_member" "cms_prod_deployer" {
  project  = google_cloud_run_v2_service.cms_prod.project
  location = google_cloud_run_v2_service.cms_prod.location
  name     = google_cloud_run_v2_service.cms_prod.name
  role     = "roles/run.developer"
  member   = "serviceAccount:${google_service_account.cms["cms-prod-deployer"].email}"
}

resource "google_cloud_run_v2_job" "cms_prod_migrate" {
  project             = google_project.cms.project_id
  name                = "cms-prod-migrate"
  location            = var.gcp_region
  deletion_protection = true

  template {
    task_count = 1

    template {
      service_account = google_service_account.cms["cms-prod-migrator"].email
      max_retries     = 0
      timeout         = "900s"

      containers {
        image = var.cms_prod_migrate_image

        dynamic "env" {
          for_each = merge(local.cms_prod_db_env, {
            DB_USER         = trimsuffix(google_service_account.cms["cms-prod-migrator"].email, ".gserviceaccount.com")
            DB_POOL_MAX     = "2"
            DB_RUNTIME_ROLE = trimsuffix(google_service_account.cms["cms-prod-runtime"].email, ".gserviceaccount.com")
            DB_READER_ROLES = join(",", [
              for sa in ["cms-db-export", "cms-staging-refresh"] :
              trimsuffix(google_service_account.cms[sa].email, ".gserviceaccount.com")
            ])
          })
          content {
            name  = env.key
            value = env.value
          }
        }

        env {
          name = "PAYLOAD_SECRET"
          value_source {
            secret_key_ref {
              secret  = google_secret_manager_secret.this["prod_PAYLOAD_SECRET"].secret_id
              version = "latest"
            }
          }
        }
      }
    }
  }

  lifecycle {
    ignore_changes = [
      template[0].template[0].containers[0].image,
      template[0].labels["commit-sha"],
      template[0].labels["client"],
      template[0].labels["client_version"],
      client,
      client_version,
    ]
  }

  depends_on = [
    google_project_service.apis,
    google_secret_manager_secret_iam_member.accessor,
    google_project_iam_member.cloudsql_client,
  ]
}

resource "google_cloud_run_v2_job_iam_member" "cms_prod_migrate_deployer" {
  project  = google_cloud_run_v2_job.cms_prod_migrate.project
  location = google_cloud_run_v2_job.cms_prod_migrate.location
  name     = google_cloud_run_v2_job.cms_prod_migrate.name
  role     = "roles/run.developer"
  member   = "serviceAccount:${google_service_account.cms["cms-prod-deployer"].email}"
}


resource "google_cloud_run_domain_mapping" "cms_dev" {
  project  = google_project.cms.project_id
  location = var.gcp_region
  name     = "cms-dev.aramakisai.com"

  metadata {
    namespace = google_project.cms.project_id
  }

  spec {
    route_name = google_cloud_run_v2_service.cms_staging.name
  }

  depends_on = [google_site_verification_web_resource.aramakisai_com]
}

resource "google_cloud_run_domain_mapping" "cms_prod" {
  project  = google_project.cms.project_id
  location = var.gcp_region
  name     = "cms.aramakisai.com"

  metadata {
    namespace = google_project.cms.project_id
  }

  spec {
    route_name = google_cloud_run_v2_service.cms_prod.name
  }

  depends_on = [google_site_verification_web_resource.aramakisai_com]
}
