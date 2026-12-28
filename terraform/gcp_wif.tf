locals {
  # GitHub の数値 ID。名前の付け替え・同名リポジトリの再作成での乗っ取りを防ぐため、条件には名前でなく ID を使う
  github_owner_id = "280745886"
  github_repo_ids = {
    web   = "1285207443"
    infra = "1234302830"
  }

  web_wf   = "aramakisai/aramakisai-web/.github/workflows"
  infra_wf = "aramakisai/aramakisai-infra/.github/workflows"

  # プール名 => 対象リポジトリ・追加条件・impersonate する SA (SA を使わないプールは null)
  wif_pools = {
    cms-prod-deploy = {
      repo = "web"
      sa   = "cms-prod-deployer"
      condition = join(" && ", [
        "assertion.job_workflow_ref == '${local.web_wf}/cms-ci.yml@refs/heads/main'",
        "assertion.ref == 'refs/heads/main'",
        "assertion.event_name in ['push','workflow_dispatch']",
      ])
    }
    cms-staging-deploy = {
      repo = "web"
      sa   = "cms-staging-deployer"
      condition = join(" && ", [
        "assertion.job_workflow_ref.startsWith('${local.web_wf}/cms-ci.yml@')",
        "assertion.event_name == 'pull_request'",
      ])
    }
    web-ci = {
      repo = "web"
      sa   = null
      condition = join(" && ", [
        "assertion.job_workflow_ref in ['${local.web_wf}/frontend-ci.yml@refs/heads/main','${local.web_wf}/bus-timetable-update.yml@refs/heads/main']",
        "assertion.ref == 'refs/heads/main'",
        "assertion.event_name in ['push','schedule','workflow_dispatch']",
      ])
    }
    web-ci-pr = {
      repo = "web"
      sa   = null
      condition = join(" && ", [
        "assertion.job_workflow_ref.startsWith('${local.web_wf}/frontend-ci.yml@')",
        "(assertion.event_name == 'pull_request' || (assertion.ref == 'refs/heads/dev' && assertion.event_name == 'push'))",
      ])
    }
    cms-db-export = {
      repo = "infra"
      sa   = "cms-db-export"
      condition = join(" && ", [
        "assertion.job_workflow_ref == '${local.infra_wf}/cms-db-export.yml@refs/heads/main'",
        "assertion.event_name in ['schedule','workflow_dispatch']",
      ])
    }
    cms-staging-refresh = {
      repo = "infra"
      sa   = "cms-staging-refresh"
      condition = join(" && ", [
        "assertion.job_workflow_ref == '${local.infra_wf}/cms-staging-refresh.yml@refs/heads/main'",
        "assertion.event_name == 'workflow_dispatch'",
        "assertion.environment == 'cms-staging-refresh'",
      ])
    }
    terraform-apply = {
      repo = "infra"
      sa   = "terraform-apply"
      condition = join(" && ", [
        "assertion.job_workflow_ref == '${local.infra_wf}/terraform-apply.yml@refs/heads/main'",
        "assertion.ref == 'refs/heads/main'",
        "assertion.event_name in ['push','workflow_dispatch']",
      ])
    }
  }
}

resource "google_iam_workload_identity_pool" "github" {
  for_each = local.wif_pools

  project                   = google_project.cms.project_id
  workload_identity_pool_id = each.key
  display_name              = each.key

  depends_on = [google_project_service.apis]
}

resource "google_iam_workload_identity_pool_provider" "github" {
  for_each = local.wif_pools

  project                            = google_project.cms.project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.github[each.key].workload_identity_pool_id
  workload_identity_pool_provider_id = "github"
  display_name                       = "github"

  attribute_mapping = {
    "google.subject"       = "assertion.sub"
    "attribute.repository" = "assertion.repository"
  }
  attribute_condition = join(" && ", [
    "assertion.repository_owner_id == '${local.github_owner_id}'",
    "assertion.repository_id == '${local.github_repo_ids[each.value.repo]}'",
    each.value.condition,
  ])

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

resource "google_service_account_iam_member" "wif_impersonate" {
  for_each = { for k, v in local.wif_pools : k => v if v.sa != null }

  service_account_id = google_service_account.cms[each.value.sa].name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github[each.key].name}/*"
}
