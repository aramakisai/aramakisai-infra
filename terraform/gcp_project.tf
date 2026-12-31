data "google_organization" "this" {
  domain = "aramakisai.com"
}

data "google_billing_account" "this" {
  display_name = var.gcp_billing_account_name
  open         = true
}

import {
  to = google_project.cms
  id = var.gcp_project_id
}

resource "google_project" "cms" {
  project_id      = var.gcp_project_id
  name            = "aramakisai home page"
  org_id          = data.google_organization.this.org_id
  billing_account = data.google_billing_account.this.id

  deletion_policy = "PREVENT"
}

resource "google_project_service" "apis" {
  for_each = toset([
    "run.googleapis.com",
    "sqladmin.googleapis.com",
    "secretmanager.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "sts.googleapis.com",
    "siteverification.googleapis.com",
    "cloudresourcemanager.googleapis.com",
    # 委員全員のグループの所属判定 (Directory API members.get)
    "admin.googleapis.com",
    # サービスアカウントでの課金アカウント参照は、SA のプロジェクトでの有効化が要る
    "cloudbilling.googleapis.com",
    "cloudscheduler.googleapis.com",
  ])

  project            = google_project.cms.project_id
  service            = each.key
  disable_on_destroy = false
}

# 個人アカウントには付与せず、運用者の増減はグループのメンバーで行う
resource "google_project_iam_member" "operators_owner" {
  project = google_project.cms.project_id
  role    = "roles/owner"
  member  = "group:${var.gcp_operators_group}"
}
