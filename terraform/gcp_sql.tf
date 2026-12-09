resource "google_sql_database_instance" "cms" {
  project             = google_project.cms.project_id
  name                = "cms"
  region              = var.gcp_region
  database_version    = "POSTGRES_16"
  deletion_protection = true

  settings {
    edition           = "ENTERPRISE"
    tier              = "db-f1-micro"
    availability_type = "ZONAL"
    disk_type         = "PD_SSD"
    disk_size         = 10
    disk_autoresize   = true

    # authorized_networks を置かない公開 IP。TRUSTED_CLIENT_CERTIFICATE_REQUIRED により
    # コネクタ・Auth Proxy 以外の接続は拒否される
    ip_configuration {
      ipv4_enabled = true
      ssl_mode     = "TRUSTED_CLIENT_CERTIFICATE_REQUIRED"
    }

    database_flags {
      name  = "cloudsql.iam_authentication"
      value = "on"
    }

    backup_configuration {
      enabled                        = true
      point_in_time_recovery_enabled = true
      transaction_log_retention_days = 7

      backup_retention_settings {
        retained_backups = 14
      }
    }

    maintenance_window {
      day          = 2
      hour         = 15
      update_track = "stable"
    }
  }

  depends_on = [google_project_service.apis]
}

resource "google_sql_database" "cms" {
  for_each = toset(["payload", "payload_staging", "payload_refresh"])

  project  = google_project.cms.project_id
  instance = google_sql_database_instance.cms.name
  name     = each.key
}

# IAM DB ユーザー名は SA のメールから .gserviceaccount.com を除いたもの。
# database_roles の対象ロールは先に存在している必要があるため、所属を持つ側は別リソースにして depends_on で順序を付ける
resource "google_sql_user" "service_account" {
  for_each = setsubtract(local.cms_db_service_accounts, ["cms-staging-refresh"])

  project  = google_project.cms.project_id
  instance = google_sql_database_instance.cms.name
  name     = trimsuffix(google_service_account.cms[each.key].email, ".gserviceaccount.com")
  type     = "CLOUD_IAM_SERVICE_ACCOUNT"
}

resource "google_sql_user" "staging_refresh" {
  project  = google_project.cms.project_id
  instance = google_sql_database_instance.cms.name
  name     = trimsuffix(google_service_account.cms["cms-staging-refresh"].email, ".gserviceaccount.com")
  type     = "CLOUD_IAM_SERVICE_ACCOUNT"

  database_roles = [google_sql_user.service_account["cms-staging-migrator"].name]
}

# bootstrap.sql の ALTER DATABASE ... OWNER TO に、新 owner のロールへの SET ROLE が要る
resource "google_sql_user" "operators" {
  project  = google_project.cms.project_id
  instance = google_sql_database_instance.cms.name
  name     = var.gcp_operators_group
  type     = "CLOUD_IAM_GROUP"

  database_roles = [
    "cloudsqlsuperuser",
    google_sql_user.service_account["cms-prod-migrator"].name,
    google_sql_user.service_account["cms-staging-migrator"].name,
    google_sql_user.staging_refresh.name,
  ]
}
