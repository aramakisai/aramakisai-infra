# Google ログイン ランブック

CMS と Cloudflare Access のログインは Google を IdP とする。所属の判定は委員全員のグループ `committee@aramakisai.com` への直接メンバーかどうかで行う。このうち Terraform で管理できない Google 側の構成の作成手順と設定値をまとめる。シークレットの値はこの文書に書かない。

## 全体の順序

1. 本文書の手作業 (管理コンソール・Google Cloud コンソール) を行う
2. Terraform の変更を main にマージし、自動 apply で Secret Manager のシークレット (器) を作る (`prod_GOOGLE_CLIENT_ID`、`prod_GOOGLE_CLIENT_SECRET`、`tf_TF_VAR_access_google_client_id`、`tf_TF_VAR_access_google_client_secret`)
3. 4 つのシークレットに値を手で登録する
4. Access の Terraform (IdP とポリシー) を適用する。`tf_TF_VAR_access_google_client_*` は Terraform が読むだけで、値が無いと plan が 404 で失敗するため、登録後に行う

## 管理コンソール

### 委員全員のグループ

- `committee@aramakisai.com` を Google グループとして作る
- 参加は招待のみにし、外部メンバーを許可する
- 委員は直接メンバーとして追加する。入れ子のグループは判定されない
- サイネージ端末用の専用アカウントは入れない

### Groups Reader の割り当て

- 管理コンソールの「アカウント」→「管理者ロール」→ Groups Reader →「管理者の割り当て」で、サービスアカウント `cms-prod-runtime@<GCP プロジェクト ID>.iam.gserviceaccount.com` を割り当てる
- Groups Reader の権限範囲は、すべてのグループ・セキュリティグループのみ・セキュリティグループ以外のみ、のどれかで、特定のグループには限定できない (<https://knowledge.workspace.google.com/admin/users/prebuilt-administrator-roles>)。`committee@aramakisai.com` はセキュリティグループにしないため、「セキュリティグループ以外のみ」を選べる。Groups Reader 以外のロールは割り当てない
- 割り当てから反映まで数分は Directory API が 403 を返す。その間は CMS のログインが「時間をおいて再度お試しください」になる

### サイネージ端末用アカウント

- 専用の Google アカウント `signage@aramakisai.com` を作る (個人のアカウントを流用しない。Terraform の変数 `signage_google_account` の既定値と一致させる)
- 委員全員のグループには入れない。Access のサイネージ用ポリシーが、このメールアドレスだけを許可する
- 認証情報は運用者の共有パスワードマネージャに保管する

## Google Cloud コンソール (プロジェクト: CMS の GCP プロジェクト)

### OAuth 同意画面

- ユーザーの種類は External、公開ステータスは In production にする
- スコープは `openid`・`email`・`profile` だけにする。非機密スコープだけを使うアプリは、アプリの確認 (verification) の完了が必須ではない (<https://support.google.com/cloud/answer/13463073>)。アプリ名・ロゴを同意画面に出す場合だけブランド確認が要る。Google Cloud コンソールの同意画面で、3 つのスコープが非機密と表示されることを確かめる

### OAuth クライアント (2 つ)

種類は「ウェブ アプリケーション」。

| 用途 | 承認済みのリダイレクト URI |
|---|---|
| CMS 用 | `https://cms.aramakisai.com/api/auth/google/callback` |
| Access 用 | `https://summer-smoke-c298.cloudflareaccess.com/cdn-cgi/access/callback` |

作成時に表示される client ID と secret を、次のシークレットに登録する。値はシェルの履歴と画面に残さない (標準入力から渡す)。

| 用途 | client ID | client secret |
|---|---|---|
| CMS 用 (本番 CMS が実行時に読む) | `prod_GOOGLE_CLIENT_ID` | `prod_GOOGLE_CLIENT_SECRET` |
| Access 用 (Terraform が読む) | `tf_TF_VAR_access_google_client_id` | `tf_TF_VAR_access_google_client_secret` |

```bash
gcloud secrets versions add <シークレット ID> --data-file=-
```

## 運用

- 委員の追加・削除は、グループの直接メンバーの追加・削除で行う
- CMS が待機から起きた直後は、Access のログインが一度拒否されることがある。ログインし直す
