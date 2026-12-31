# provider 以外で使う Terraform の入力。値は Secret Manager の tf_TF_VAR_<name> に登録する。
data "google_secret_manager_secret_version" "tf_inputs" {
  for_each = toset([
    "cloudflare_account_id",
    "cloudflare_zone_id",
    "ssh_public_key",
    "ci_ssh_public_key",
    "netdata_space_id",
    "cf_tunnel_secret",
    "cf_server_tunnel_secret",
    "tailscale_acl_owner_email",
    "zitadel_cf_access_client_id",
    "zitadel_cf_access_client_secret",
    "access_google_client_id",
    "access_google_client_secret",
  ])

  project = var.gcp_project_id
  secret  = "tf_TF_VAR_${each.key}"
}

locals {
  tf_input_sensitive_keys = ["cf_tunnel_secret", "cf_server_tunnel_secret", "tailscale_acl_owner_email", "zitadel_cf_access_client_id", "zitadel_cf_access_client_secret", "access_google_client_id", "access_google_client_secret"]

  # 三項演算子は片方の分岐が sensitive だと結果全体を sensitive にするため、マップを分けてから merge する。
  # 非機密の値を sensitive にすると既存リソースに sensitive 化だけの差分が出る
  tf_inputs = merge(
    {
      for k, v in data.google_secret_manager_secret_version.tf_inputs : k => nonsensitive(v.secret_data)
      if !contains(local.tf_input_sensitive_keys, k)
    },
    {
      for k, v in data.google_secret_manager_secret_version.tf_inputs : k => v.secret_data
      if contains(local.tf_input_sensitive_keys, k)
    },
  )
}
