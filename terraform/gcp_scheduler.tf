resource "google_cloud_scheduler_job" "cms_prod_run_jobs" {
  project          = google_project.cms.project_id
  name             = "cms-prod-run-jobs"
  region           = var.gcp_region
  schedule         = "* * * * *"
  time_zone        = "Asia/Tokyo"
  attempt_deadline = "180s"

  # 次の分の呼び出しが再試行を兼ねる
  retry_config {
    retry_count = 0
  }

  # cms-prod は invoker IAM を使わないため SA にロールは要らない。トークンは CMS 側が検証する
  http_target {
    http_method = "POST"
    uri         = "https://cms.aramakisai.com/api/jobs/run"

    oidc_token {
      service_account_email = google_service_account.cms["cms-prod-scheduler"].email
      audience              = "https://cms.aramakisai.com/api/jobs/run"
    }
  }

  depends_on = [google_project_service.apis]
}
