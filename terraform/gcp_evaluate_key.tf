# Cloudflare Access の External Evaluation の応答を署名する鍵。公開鍵は CMS が JWKS で配る。
# 秘密鍵は state にも載る (design の Security Considerations)
resource "tls_private_key" "access_eval" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "google_secret_manager_secret_version" "access_eval_private_key" {
  secret = google_secret_manager_secret.this["prod_ACCESS_EVAL_PRIVATE_KEY"].id
  # CMS は PKCS#8 の PEM を読む
  secret_data = tls_private_key.access_eval.private_key_pem_pkcs8
}
