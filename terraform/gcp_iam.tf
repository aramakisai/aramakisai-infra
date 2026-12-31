locals {
  cms_service_accounts = toset([
    "cms-prod-runtime",
    "cms-prod-migrator",
    "cms-prod-deployer",
    "cms-prod-scheduler",
    "cms-staging-runtime",
    "cms-staging-migrator",
    "cms-staging-deployer",
    "cms-db-export",
    "cms-staging-refresh",
    "terraform-apply",
  ])

  # Cloud SQL に IAM DB ユーザーとして接続する SA (deployer は DB に入らない)
  cms_db_service_accounts = toset([
    "cms-prod-runtime",
    "cms-prod-migrator",
    "cms-staging-runtime",
    "cms-staging-migrator",
    "cms-db-export",
    "cms-staging-refresh",
  ])
}

# SA キーは発行しない。GitHub からは Workload Identity、Cloud Run からは実行 SA で認証する
resource "google_service_account" "cms" {
  for_each = local.cms_service_accounts

  project      = google_project.cms.project_id
  account_id   = each.key
  display_name = each.key

  depends_on = [google_project_service.apis]
}

# 組織の organizationViewer と課金アカウントの billing.viewer も必要だが、運用者グループと同じく Terraform 外で付与する
resource "google_project_iam_member" "terraform_apply_owner" {
  project = google_project.cms.project_id
  role    = "roles/owner"
  member  = "serviceAccount:${google_service_account.cms["terraform-apply"].email}"
}

# Cloud SQL の接続権限はインスタンス単位に絞れないため、ステージング系にも付く。
# DB 単位の分離は DB 側の CONNECT で行う
resource "google_project_iam_member" "cloudsql_client" {
  for_each = local.cms_db_service_accounts

  project = google_project.cms.project_id
  role    = "roles/cloudsql.client"
  member  = "serviceAccount:${google_service_account.cms[each.key].email}"
}

resource "google_project_iam_member" "cloudsql_instance_user" {
  for_each = local.cms_db_service_accounts

  project = google_project.cms.project_id
  role    = "roles/cloudsql.instanceUser"
  member  = "serviceAccount:${google_service_account.cms[each.key].email}"
}

# deployer が実行 SA として Cloud Run のサービス・ジョブを作るための権限。
# 環境をまたがない対応にする
resource "google_service_account_iam_member" "deployer_acts_as" {
  for_each = {
    "prod-runtime"     = { deployer = "cms-prod-deployer", target = "cms-prod-runtime" }
    "prod-migrator"    = { deployer = "cms-prod-deployer", target = "cms-prod-migrator" }
    "staging-runtime"  = { deployer = "cms-staging-deployer", target = "cms-staging-runtime" }
    "staging-migrator" = { deployer = "cms-staging-deployer", target = "cms-staging-migrator" }
  }

  service_account_id = google_service_account.cms[each.value.target].name
  role               = "roles/iam.serviceAccountUser"
  member             = "serviceAccount:${google_service_account.cms[each.value.deployer].email}"
}
