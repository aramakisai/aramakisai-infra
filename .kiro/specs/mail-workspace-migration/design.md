# Design Document

## Overview
**Purpose**: aramakisai.com のメールを docker-mailserver（DMS）から委員会 Google Workspace（Business Standard）へ移す。自動送信の差出人 `noreply@aramakisai.com` は Workspace の SMTP リレー経由で送り、SPF・DKIM・DMARC を通す。aramakisai.com 宛ての受信は Workspace の管理用エイリアス（noreply@・postmaster@・abuse@・admin@・webmaster@・administrator@・www@・postmastar@・webmastar@）だけで受ける。

**Users**: 本番 CMS（Cloud Run `cms-prod`）の招待メールを受け取る出展者と実行委員、DMARC・TLS-RPT のレポートと bounce を読むインフラ担当者。

**Impact**: DMS・Roundcube・autoconfig と、それらのための DNS・逆引き・ファイアウォール・Tunnel 経路・監視・DR 処理を撤去する。Zitadel と Vaultwarden はメールを送らなくなる（パスワードリセット・招待等）。MX の切替後、DMS にあった部署の ML アドレス（pr@・planning@・accounting@・booth@・stage@・general-affairs@）宛てのメールは届かない（部署の連絡は大学の Google Workspace に移る）。ops-reports@ 経由の ops-dashboard の DMARC・TLS-RPT の取り込みは止まる。

### Goals
- `cms-prod` の招待メールを SMTP リレー経由で送り、受信側で DMARC pass になる
- 送信を切り替える前に SPF と Google の DKIM を公開する
- DMS を止める前に、noreply を使う全システムがリレー経由になるかメール送信を止めている
- DMS とその付随物の定義、DMS を指す DNS・逆引き、メールデータ（PVC）を残さない

### Non-Goals
- 委員の個人用・部署用の @aramakisai.com アドレス、部署メールの転送
- Zitadel・Vaultwarden・Authentik・K3s・Hetzner・Infisical の撤去と、Infisical のキーの削除（S-6 legacy-infra-decommission、Zitadel は google-login-rbac の後）
- 監視の移行（S-5 cloud-monitoring-migration）、CMS のジョブ実行経路（aramakisai-web の cms-jobs-cloud-run）
- ops-dashboard の mail・DMARC・fail2ban の表示の撤去（S-6）

## Boundary Commitments

### This Spec Owns
- aramakisai.com のメール関連 DNS（MX・SPF・DKIM・DMARC・TLS-RPT・mail・webmail・autoconfig・autodiscover・SRV）と `mail.aramakisai.com` の逆引き
- Workspace 側のメール設定（エイリアス、DKIM、SMTP リレーのルール、認証ユーザーのアプリパスワード）。Terraform 管理外として steering の tech.md に記録する
- CMS の SMTP 転送設定（aramakisai-web `cms/src/lib/smtp-transport.ts`・`payload.config.ts`）と、`cms-prod` への SMTP の env とシークレットの受け渡し
- Secret Manager の `prod_SMTP_RELAY_USER`・`prod_SMTP_RELAY_PASSWORD`（新設）と `prod_NOREPLY_SMTP_PASSWORD` の削除
- Zitadel のメール関連リソース（SMTP の Email Provider、noreply の human user、`dovecot-lua-auth` machine user、`roundcube` OIDC アプリ）を消す Ansible タスク
- Vaultwarden の SMTP 設定の削除
- DMS・Roundcube・autoconfig・nginx-ingress の ArgoCD Application とマニフェスト、Falco の DMS 用除外、ファイアウォールのメール用ポート、Tunnel の webmail 経路、DMS 用の UptimeRobot・Healthchecks.io の監視、DR スクリプトのメール処理、メールデータ（PVC）
- 上記に対応する運用ドキュメント（steering、README、CLAUDE.md、docs、aramakisai-web の `docs/cms-operations.md`）の記載

### Out of Boundary
- Authentik の SMTP 設定と定義（replicas 0 で停止中。`gitops/helm-values/prod/authentik.yaml`・`terraform/*.tf.disabled`・`terraform/variables.tf` の `roundcube_oauth2_client_secret`・`mailserver_ldap_bind_password`・`scripts/deploy.sh`）。S-6 で K3s とともに撤去する
- Infisical のキー（`NOREPLY_SMTP_PASSWORD`・`MAILSERVER_*`・`DOVECOT_ZITADEL_AUTH_PAT`・`ROUNDCUBE_*`・`OPS_MAIL_AGENT_TOKEN`・`HEALTHCHECKS_MAILSERVER_BACKUP_PING_URL` 等）の削除。Infisical の利用終了とともに S-6 で行う
- cert-manager・reloader・volsync（他の用途があるか、K3s の共通部品）。S-6 で K3s とともに撤去する
- ops-dashboard の collector の mail-agent 取り込みと表示、`intrusion-response.yml` のキー一覧、`docs/cms-gcp-runbook.md` の Infisical 棚卸し表、`zitadel-cutover` role と Zitadel の切替・切り戻しの runbook（S-6・google-login-rbac）
- Hetzner Object Storage のバケット自体（S-6）
- ステージングの CMS への SMTP の値（渡さない。gcp-cms-platform の決定）
- ops-dashboard の collector の `festival/catalog.py:964` の `infra.fail2ban.internal`（`notify=True`）は `mail.fail2ban`（mail-agent）に依存する。DMS の撤去後は mail-agent が止まり、この項目は更新されなくなる。撤去は S-6 の範囲で、本 spec ではコードを変更しない

### Allowed Dependencies
- Google Workspace（委員会の組織。ライセンスユーザー 1 名の Gmail、管理コンソールの Gmail 設定の管理者権限）
- Cloudflare provider `~> 4.0`・hcloud provider（既存）、HCP Terraform のワークスペース（state のみ）、`terraform-apply.yml`（作成・更新は自動適用、削除を含む plan は手元 apply）
- gcp-cms-platform が作成した `cms-prod`・Secret Manager・`cms-prod-runtime` SA。aramakisai-web の `cms-ci.yml` による `cms-prod` へのデプロイ
- ArgoCD の App of Apps（`root` の prune）、Ansible の `zitadel-bootstrap` role（`infisical run --env=prod` で実行）

### Revalidation Triggers
- `cms-prod` の SMTP の env 名（`SMTP_HOST`・`SMTP_PORT`・`SMTP_USER`・`SMTP_PASSWORD`）やシークレット ID の変更 → aramakisai-web の CMS と cms-jobs-cloud-run（ジョブ実行時も同じ env を使う）
- SPF・DKIM・DMARC の値の変更 → aramakisai.com を差出人にする全送信元（Workspace のユーザーを含む）
- MX の変更 → Workspace の受信、DMARC・TLS-RPT のレポート受信
- 認証ユーザーの変更・アプリパスワードの再発行 → `prod_SMTP_RELAY_USER`・`prod_SMTP_RELAY_PASSWORD` の更新と `cms-prod` の再起動（新しいリビジョン）

## Architecture

### Existing Architecture Analysis
- 送信: `cms-prod` は `SMTP_HOST=mail.aramakisai.com`（`terraform/gcp_run.tf:297`）で DMS の 587 へ接続する。CMS はポート 587・認証ユーザー `noreply@aramakisai.com`・TLS 検証名 `mail.aramakisai.com` を直書きしている（`aramakisai-web/cms/src/payload.config.ts:69-90`）。パスワードは `prod_NOREPLY_SMTP_PASSWORD`（`terraform/gcp_secrets.tf:10`、`gcp_run.tf:44`）。
- Zitadel は DMS の 465 へ送る Email Provider を持つ（`ansible/roles/zitadel-bootstrap/vars/resources.yml:143-153`、`tasks/_smtp_config.yml`）。Vaultwarden は DMS の 587 へ送る（`gitops/manifests/prod/vaultwarden/deployment.yaml:96-114`）。
- DNS は `terraform/dns.tf`: mail の AAAA・A（:110・:119）、逆引き（:129・:135）、MX（:142、`mail.aramakisai.com` 優先度 10）、SPF（:153、`v=spf1 mx -all`）、mail の SPF（:193）、DMARC（:203、p=reject、rua・ruf は postmaster@）、DKIM `mail._domainkey`（:216）、TLS-RPT（:229、rua は postmaster@）、webmail（:244）、autoconfig（:254）、autodiscover（:264）、SRV 4 件（:277・:291・:305・:319）。
- 受信: DMS が全宛先を受け、postmaster@ 等のエイリアスと ops-reports@ を DMS 内で処理する。

### Architecture Pattern & Boundary Map

```mermaid
graph LR
    subgraph GCP
        CmsProd[cms-prod]
        SecretMgr[Secret Manager]
    end
    subgraph Workspace
        Relay[smtp-relay.gmail.com]
        Inbox[Licensed user mailbox]
    end
    subgraph Cloudflare
        Dns[aramakisai.com DNS]
    end
    Receiver[External receiver]
    Sender[External sender]
    SecretMgr --> CmsProd
    CmsProd -->|587 STARTTLS SMTP AUTH| Relay
    Relay --> Receiver
    Receiver -->|SPF DKIM DMARC lookup| Dns
    Sender -->|MX lookup| Dns
    Sender --> Inbox
    Receiver -->|DMARC TLSRPT reports to postmaster| Inbox
```

**Architecture Integration**:
- Selected pattern: 段階的切替。各段を独立した PR とゲートにし、DMS 撤去の直前まで DMS へ戻せる状態を保つ（比較は `research.md`）
- Domain boundaries: DNS は Terraform、Workspace の設定は管理コンソール（Terraform 管理外を tech.md に記録）、CMS の転送設定は aramakisai-web、受け渡しは infra の Terraform
- Existing patterns preserved: Secret Manager の ID 規則 `<scope>_<KEY>` と `latest` 参照、DNS の公開鍵の直書き（既存の DMS の DKIM と同じ）、Zitadel の Ansible タスクの単独 playbook 呼び出し、GitOps の Git コミット経由の変更
- New components rationale: `smtp-transport.ts` は env から転送設定を作り単体テストできるようにするため（既存の `readPurgeConfig` と同じ形）。`_mail_absent.yml` は Zitadel のメール関連リソースを冪等に消すため
- Steering compliance: マニフェストにシークレットを書かない、Infisical に新しいキーを置かない、クラスタへ直接 `kubectl` で変更しない

### Technology Stack

| Layer | Choice / Version | Role in Feature | Notes |
|-------|------------------|-----------------|-------|
| 送信・受信 | Google Workspace Business Standard、`smtp-relay.gmail.com:587`、MX `smtp.google.com` | noreply の送信、管理用エイリアスの受信 | 管理コンソールで設定（Terraform 管理外） |
| CMS | Payload 3.88.0、`@payloadcms/email-nodemailer` 3.88.0（nodemailer） | 招待メールの送信 | 転送設定を env から作る |
| 実行環境 | Cloud Run `cms-prod`、Secret Manager | env とシークレットの受け渡し | 既存 |
| DNS・IaC | Terraform、Cloudflare provider `~> 4.0`、hcloud provider | メール関連 DNS、逆引き、ファイアウォール | 既存。新しい provider なし |
| 構成管理 | Ansible `zitadel-bootstrap` role、ArgoCD | Zitadel のリソース削除、DMS の撤去 | 既存 |

## File Structure Plan

### Directory Structure
```
aramakisai-infra/
├── terraform/
│   ├── dns.tf               # SPF・DKIM(google)・MX の更新、DMS 向けレコードと逆引きの削除
│   ├── gcp_run.tf           # cms-prod の SMTP の env とシークレット参照
│   ├── gcp_secrets.tf       # prod_SMTP_RELAY_USER・prod_SMTP_RELAY_PASSWORD の新設、prod_NOREPLY_SMTP_PASSWORD の削除
│   ├── firewall.tf          # メール用ポート(25・587・465・143・993・443)の rule 削除
│   ├── tunnel.tf            # webmail の ingress 削除
│   ├── uptimerobot.tf       # webmail・autoconfig・mail_tcp の監視削除
│   ├── healthchecksio.tf    # 見出しコメント(:2)の「mailserver バックアップ生存確認」を現状に更新(festival_monitor は残す)
│   ├── outputs.tf           # prod_node_1_ipv6 の説明(:2)から mail を外す
│   ├── access.tf            # webmail のコメント行(:40)の削除
│   └── cloudflare_waf_scanners.tf  # コメント(:8)の「webmail の .php」の記載の削除
├── ansible/
│   ├── roles/zitadel-bootstrap/
│   │   ├── tasks/_mail_absent.yml       # 新規: メール関連リソースを検索して削除
│   │   ├── tasks/_smtp_config.yml       # 削除
│   │   ├── tasks/_noreply_smtp_user.yml # 削除
│   │   ├── tasks/resources.yml          # 手順 8・9 を _mail_absent.yml の呼び出し 1 つに置き換え(P6 (1) の PR。P4 に入れない)
│   │   ├── tasks/_machine_user_pat.yml  # 冒頭コメント(:3)の dovecot の旧定義への言及を削除
│   │   └── vars/resources.yml           # zitadel_smtp_config・zitadel_noreply_smtp_user・roundcube アプリ・dovecot-lua-auth を削除し、削除対象の定義を追加
│   └── playbooks/
│       ├── zitadel-mail-absent.yml      # 新規: _mail_absent を単独で実行
│       ├── zitadel-smtp.yml             # 削除
│       └── zitadel-noreply-user.yml     # 削除
├── gitops/
│   ├── apps/prod/{mailserver,roundcube,autoconfig,nginx-ingress}.yaml  # 削除(autoconfig は先に finalizer を付ける)
│   ├── apps/prod/{reloader,volsync}.yaml                               # mailserver を理由にしたコメントの更新
│   ├── manifests/prod/{mailserver,roundcube,autoconfig}/               # ディレクトリごと削除
│   ├── manifests/prod/vaultwarden/{deployment,external-secret}.yaml    # SMTP の env と SMTP_PASSWORD の削除
│   ├── manifests/prod/namespace-config/namespace.yaml                  # privileged-movers の理由を Vaultwarden に更新(値は維持)
│   ├── manifests/prod/cert-manager/cluster-issuer.yaml                 # mail を理由にしたコメントの更新
│   ├── manifests/prod/ops-dashboard/portal/links.yaml                  # Webmail のリンク削除
│   └── helm-values/prod/falco.yaml                                     # docker-mailserver の除外条件の削除
├── .github/scripts/
│   ├── dr-trigger.sh        # 監視対象から webmail を削除
│   ├── recovery.sh          # webmail の確認、MAIL_DNS_ADDRS・update_mail_dns・repair_mail_tls の削除
│   ├── dr-k3d-fullstack.sh  # mailserver のリストア手順の削除
│   └── dr-local-test.sh     # mailserver の確認の削除
├── scripts/
│   ├── test-dr-recovery-logic.sh   # 削除した関数のテストの削除、mailserver を例にした固定値の置き換え
│   └── test-volsync-restore.sh     # mailserver 前提の疎通確認の削除
├── docs/
│   ├── dr-runbook.md               # mailserver のリストア手順の削除
│   ├── templates/mailserver-restore.yaml  # 削除
│   ├── idp-outage-runbook.md       # Roundcube の行(:15)の削除
│   ├── node-scaling-runbook.md     # mailserver の停止区間の記載の削除
│   └── ops-dashboard-runbook.md    # mailserver の PVC の記載の削除
├── .kiro/steering/{tech,dr,structure}.md  # メールの構成・シークレット・DR の記載の更新
├── .kiro/steering/vaultwarden-rbac.md     # SMTP の制約の行(:102)の更新(Vaultwarden はメールを送らない)
├── README.md                       # デプロイされるサービスから DMS・Roundcube を削除
└── CLAUDE.md                       # mailserver データのリストアの記載の削除

aramakisai-web/
├── cms/src/lib/smtp-transport.ts       # 新規: env から nodemailer の転送設定を作る
├── cms/src/lib/smtp-transport.test.ts  # 新規: 単体テスト
├── cms/src/payload.config.ts           # 直書きの転送設定を smtp-transport の呼び出しに置き換え
├── cms/src/auth/invitation.int.test.ts # :384-385 付近で SMTP_PORT・SMTP_USER・SMTP_PASSWORD を設定する(NOREPLY_SMTP_PASSWORD の設定を置き換える)
└── docs/cms-operations.md              # SMTP の env とシークレットの記載をリレーに更新
```

### Modified Files
- `ansible/playbooks/k3s-bootstrap.yml` — sync-wave の説明コメントから mailserver を外す（:452）

## System Flows

### 切替の順序

```mermaid
graph TB
    P0[P0 Workspace setup] --> P1[P1 SPF include and Google DKIM]
    P1 --> G1{SPF and DKIM published and DKIM started}
    G1 --> P2[P2 cms-prod env prep]
    P2 --> PW[PW CMS code deploy]
    PW --> P3[P3 cms-prod switch to relay]
    P3 --> G3{Relay test send DMARC pass}
    P0 --> P4[P4 Vaultwarden mail stop]
    G3 --> P5[P5 MX to Workspace]
    P4 --> P5
    P5 --> G5{Mail to postmaster and admin arrives in Workspace and 24h passed}
    G5 --> P6Z[P6 step1 Zitadel mail resources absent]
    P6Z --> P6[P6 step2 DMS decommission and DNS cleanup]
```

| 段 | 変更 | 適用 | ゲート（次へ進む条件） | ロールバック |
|----|------|------|------------------------|--------------|
| P0 | Workspace: ライセンスユーザーにエイリアス `noreply@`・`postmaster@`・`abuse@`・`admin@`・`webmaster@`・`administrator@`・`www@`・`postmastar@`・`webmastar@` を追加（いずれかが既に Workspace のユーザー・グループとして存在する場合はエイリアスを作らずそのまま使う）、DKIM の鍵を生成（2048、セレクタ `google`）、認証ユーザーの 2 段階認証プロセスとアプリパスワード、SMTP リレーのルール、アプリパスワードと認証ユーザーを Secret Manager に登録 | 管理コンソール、`gcloud secrets versions add`（シークレットの器は P2 で作る。登録は P2 の apply 後） | — | エイリアス・ルールの削除 |
| P1 | SPF を `v=spf1 mx include:_spf.google.com -all`、`google._domainkey` を追加 → 管理コンソールで「認証を開始」 | PR マージで自動適用（更新・作成） | dig で SPF の include と DKIM の TXT が返る（R1.4）、管理コンソールの DKIM が認証中 | PR の revert |
| P2 | `cms-prod` に `SMTP_PORT=587`・`SMTP_USER=noreply@aramakisai.com`・`SMTP_PASSWORD`（参照先 `prod_NOREPLY_SMTP_PASSWORD`）を追加、`prod_SMTP_RELAY_USER`・`prod_SMTP_RELAY_PASSWORD` の器を作成 | 自動適用 | 新しいリビジョンが起動する（旧コードは新しい env を読まない） | PR の revert |
| PW | aramakisai-web: CMS が `SMTP_PORT`・`SMTP_USER`・`SMTP_PASSWORD` を読み、TLS 検証名を固定しない | `cms-ci.yml` が `cms-prod` へデプロイ | 起動ログに `Error verifying Nodemailer transport.` が出ない（DMS へ接続） | 前のイメージへ戻す（`docs/cms-gcp-runbook.md` のロールバック） |
| P3 | `SMTP_HOST=smtp-relay.gmail.com`、`SMTP_USER`・`SMTP_PASSWORD` を `prod_SMTP_RELAY_USER`・`prod_SMTP_RELAY_PASSWORD` の参照に変更、`NOREPLY_SMTP_PASSWORD` の env を削除 | 自動適用 | 起動ログに verify の失敗がない（R3.3）。運用者の端末からのテスト送信で受信ヘッダーが `spf=pass`・`dkim=pass header.d=aramakisai.com`・`dmarc=pass`（R2.4）。招待の E2E（運用者が受信できるアドレスを招待 → `invite_status=sent` と受信ヘッダーの `dmarc=pass` を確認 → そのユーザーを削除。R3.4） | PR の revert（P2 の値で DMS へ戻る） |
| P4 | Vaultwarden の SMTP の env を削除、`autoconfig` の Application に finalizer を付ける | PR マージ（ArgoCD） | Vaultwarden の Pod に `SMTP_HOST` がない（R4.2）、`autoconfig` の Application に finalizer がある | PR の revert |
| P5 | MX を `smtp.google.com` 優先度 1 へ更新 | 自動適用（その場の更新） | 外部から postmaster@ と admin@ 宛てのテストメールが Workspace に届く（R6.1・R6.2）。更新から 24 時間経過 | PR の revert（DMS がまだ受信できる） |
| P6 | (1) Zitadel の削除タスク（`_mail_absent.yml`・`zitadel-mail-absent.yml`、`tasks/resources.yml` の手順 8・9 の置き換え、`vars/resources.yml` の削除）の PR をマージし、`zitadel-mail-absent.yml` を実行して Zitadel のメール関連リソースを削除。(2) DMS・Roundcube・autoconfig・nginx-ingress の撤去と付随物の削除、DMS 向け DNS・逆引き・ファイアウォールの rule・Tunnel の webmail・監視の削除、SPF を `v=spf1 include:_spf.google.com -all`、`prod_NOREPLY_SMTP_PASSWORD` の削除 | (1) PR マージ後に playbook の手元実行（本番操作のため実行ごとに確認）。(2) PR マージ（ArgoCD の prune）＋ Terraform の手元 apply（削除を含むため） | (1) の後: Zitadel の `GET /admin/v1/email` に該当の Provider がない（R4.2）。(2) の後: ArgoCD に 4 つの Application がない、`terraform plan` が差分なし、dig で mail・webmail・autoconfig・autodiscover・SRV・`mail._domainkey` が返らない | (1) は MX 切替後で DMS は使われないため戻さない。(2) のデータは戻らない（破棄が要件）。定義は Git の履歴から再作成できる |

- restic のバックアップは切替前に停止・削除済み。ReplicationSource・バックアップ監視の CronJob と RBAC・restic 用の ExternalSecret は GitOps から削除済みで、`<RESTIC_REPOSITORY_BASE>/mailserver` と Healthchecks.io の `mailserver_backup` も削除済み。
- P4 は P0 の後ならいつでもよい。Zitadel の削除タスクの PR（`resources.yml` の手順 8・9 の置き換えと vars の削除を含む）は P4 に入れず、P6 の (1) でマージして実行する。README の標準コマンド `zitadel-resources.yml` は一括実行で、P4 でマージすると DMS の submission 認証が依存する noreply user・`dovecot-lua-auth` と Roundcube のアプリが切替前に消える。Zitadel の SMTP 設定も同時に消し、R4.2 は (2) の前に満たす。
- P1 の後、DKIM の「認証を開始」が有効になるまで最大 48 時間かかる。P3 のゲートの DKIM 確認はそれを待つ。DMARC は SPF の整合で pass するため、DKIM が未反映でも拒否はされない。
- P6 の ArgoCD の prune は finalizer により PVC まで消し、`local-path` の `reclaimPolicy: Delete` でノード上のデータも消える（R4.3）。
- 削除を含む Terraform は `terraform-apply.yml` が自動適用しないため、手元で plan を確認して apply する。

## Requirements Traceability

| Requirement | Summary | Components | Interfaces | Flows |
|-------------|---------|------------|------------|-------|
| 1.1 | SPF が Google を許可 | MailDnsRecords | `cloudflare_record.spf` | P1 |
| 1.2 | Google の DKIM 公開鍵 | MailDnsRecords | `cloudflare_record.dkim_google` | P1 |
| 1.3 | Google が aramakisai.com で署名 | WorkspaceMailSettings | DKIM の認証開始 | P1、P3 のゲート |
| 1.4 | 未公開ならリレーへ切り替えない | CutoverGates | P1 のゲート | P1→P2 |
| 1.5 | メール DNS を Terraform で管理 | MailDnsRecords | `terraform/dns.tf` | 全段 |
| 2.1 | noreply@ がエイリアス | WorkspaceMailSettings | エイリアス | P0 |
| 2.2 | リレーへ SMTP 認証で接続 | CmsSmtpTransport、WorkspaceMailSettings | `SmtpTransportConfig` | P3 |
| 2.3 | 認証情報は Secret Manager | CmsProdSmtpWiring | `prod_SMTP_RELAY_USER`・`prod_SMTP_RELAY_PASSWORD` | P0、P3 |
| 2.4 | 受信側で DMARC pass | MailDnsRecords、WorkspaceMailSettings、CutoverGates | 受信ヘッダー | P3 のゲート |
| 3.1 | 接続先・ポート・ユーザーを env から、TLS 検証名を固定しない | CmsSmtpTransport | `readSmtpTransport` | PW |
| 3.2 | 差出人と差出人名を維持 | CmsSmtpTransport | `nodemailerAdapter` の引数 | PW |
| 3.3 | cms-prod が設定と認証情報を受け取る | CmsProdSmtpWiring | Cloud Run の env | P2、P3 |
| 3.4 | 招待がリレー経由で届く | CmsSmtpTransport、CutoverGates | 招待の実送信 | P3 のゲート |
| 3.5 | 本番で接続先未設定なら失敗 | CmsSmtpTransport（既存の `invitation.ts:119-121`） | `attemptSend` | 既存テスト |
| 4.1 | DMS 停止時に送信元が移行済み | CutoverGates | P3・P4 のゲート | P5→P6 |
| 4.2 | Zitadel・Vaultwarden が SMTP を持たない | ZitadelMailRetirement、VaultwardenMailStop | `_mail_absent.yml`、Deployment の env | P4、P6 (1) |
| 4.3 | メールデータを移さず破棄 | DmsDecommission | ArgoCD の prune。restic のバックアップは切替前に停止・削除済み | P6 |
| 4.4 | DMS と付随物の定義を持たない | DmsDecommission | File Structure Plan の削除一覧 | P6 |
| 5.1 | DMS を指すレコードを残さない | MailDnsRecords | dns.tf の削除 | P6 |
| 5.2 | SPF が `mx` を許可しない | MailDnsRecords | `cloudflare_record.spf` | P6 |
| 5.3 | DMARC・TLS-RPT のレポート先が Workspace で受信できる | MailDnsRecords、WorkspaceMailSettings | rua・ruf は postmaster@（エイリアス） | P0、P5 |
| 5.4 | 逆引きを残さない | MailDnsRecords | `hcloud_rdns` の削除 | P6 |
| 6.1 | MX が Workspace | MailDnsRecords | `cloudflare_record.mx` | P5 |
| 6.2 | 管理用アドレス（noreply@・postmaster@・abuse@・admin@・webmaster@・administrator@・www@・postmastar@・webmastar@）がエイリアス | WorkspaceMailSettings | エイリアス | P0 |
| 6.3 | 部署・個人のアドレスを作らない | WorkspaceMailSettings | 作成対象を管理用エイリアスに限り、部署・個人のアドレスは作らない | P0 |
| 6.4 | MX が Workspace でなければ DMS の MX を消さない | CutoverGates | MX は値の更新で付け替える（削除と追加に分けない） | P5 |

## Components and Interfaces

| Component | Domain/Layer | Intent | Req Coverage | Key Dependencies | Contracts |
|-----------|--------------|--------|--------------|------------------|-----------|
| MailDnsRecords | DNS（Terraform） | メール関連の DNS と逆引き | 1.1, 1.2, 1.5, 2.4, 5.1, 5.2, 5.3, 5.4, 6.1 | Cloudflare provider (P0) | State |
| WorkspaceMailSettings | Workspace（管理コンソール） | エイリアス・DKIM・リレー・アプリパスワード | 1.3, 2.1, 2.2, 2.4, 5.3, 6.2, 6.3 | 管理者権限 (P0) | State |
| CmsSmtpTransport | aramakisai-web CMS | env から転送設定を作る | 2.2, 3.1, 3.2, 3.4, 3.5 | nodemailer (P0) | Service |
| CmsProdSmtpWiring | GCP（Terraform） | cms-prod へ env とシークレットを渡す | 2.3, 3.3 | Secret Manager (P0)、cms-prod (P0) | State |
| ZitadelMailRetirement | Ansible | Zitadel のメール関連リソースの削除 | 4.2, 4.4 | Zitadel API (P0) | Batch |
| VaultwardenMailStop | GitOps | Vaultwarden の SMTP 設定の削除 | 4.2 | ArgoCD (P0) | State |
| DmsDecommission | GitOps・Terraform・スクリプト | DMS と付随物・データの撤去 | 4.3, 4.4 | ArgoCD (P0) | Batch |
| CutoverGates | 運用（tasks の手順） | 段ごとの前提条件の確認 | 1.4, 2.4, 3.4, 4.1, 6.4 | 上記すべて | — |

CutoverGates はファイルを持たない。tasks.md の各段の完了条件として実装する。

### DNS

#### MailDnsRecords

| Field | Detail |
|-------|--------|
| Intent | aramakisai.com のメール関連レコードと逆引きの最終形と途中形 |
| Requirements | 1.1, 1.2, 1.5, 2.4, 5.1, 5.2, 5.3, 5.4, 6.1 |

**Responsibilities & Constraints**
- 最終形（P6 の後）:

| リソース | name | type | 値 |
|----------|------|------|----|
| `cloudflare_record.mx` | `@` | MX | `smtp.google.com`、priority 1 |
| `cloudflare_record.spf` | `@` | TXT | `v=spf1 include:_spf.google.com -all` |
| `cloudflare_record.dkim_google`（新規） | `google._domainkey` | TXT | 管理コンソールが生成した `v=DKIM1; k=rsa; p=...`（2048 bit、単一値。Cloudflare が 255 文字ごとに分割して公開する） |
| `cloudflare_record.dmarc` | `_dmarc` | TXT | 変更なし（p=reject、rua・ruf は postmaster@） |
| `cloudflare_record.smtp_tls` | `_smtp._tls` | TXT | 変更なし（rua は postmaster@） |

- 途中形: P1〜P5 の SPF は `v=spf1 mx include:_spf.google.com -all`（DMS が送信を続ける間 `mx` を残す）。P5 で MX が Google になると `mx` は DMS を許可しなくなるが、P5〜P6 (1) の間に DMS 経由で送る Zitadel のメールは `mail._domainkey` の DKIM 整合で DMARC を通るため実害はない。`mx` は P6 (2) で外す。lookup は `mx` 1 と `_spf.google.com` 配下を合わせても上限 10 を超えない。
- 削除（P6）: `mail_prod_node_1`・`mail_prod_node_1_ipv4`・`spf_mail`・`dkim`（`mail._domainkey`）・`webmail`・`autoconfig`・`autodiscover`・`srv_imaps`・`srv_imap`・`srv_submissions`・`srv_submission`、`hcloud_rdns.mail_ipv4`・`mail_ipv6`。逆引きの削除で Hetzner の既定値に戻る。
- コメントは現状（Workspace）を書き、「Stalwart」「DMS」の記載を残さない。
- 全レコード `proxied = false`。

**Implementation Notes**
- Integration: MX・SPF の変更はその場の更新のため自動適用される。P6 の削除は手元 apply。`recovery.sh` の `MAIL_DNS_ADDRS` は削除するリソースを `-target` に持つため、P6 の同じ PR で消す。
- Validation: `dig +short MX/TXT` で各段の値を確認する。
- Risks: DKIM の値の貼り間違い — 管理コンソールの DKIM の状態と受信ヘッダーの `dkim=pass` で確かめる。

### Workspace

#### WorkspaceMailSettings

| Field | Detail |
|-------|--------|
| Intent | Terraform で管理できない Workspace 側のメール設定 |
| Requirements | 1.3, 2.1, 2.2, 2.4, 5.3, 6.2, 6.3 |

**Responsibilities & Constraints**
- ライセンスユーザー 1 名（Gmail を含むライセンス）にエイリアス `noreply@`・`postmaster@`・`abuse@`・`admin@`・`webmaster@`・`administrator@`・`www@`・`postmastar@`・`webmastar@` を付ける。いずれかが既に Workspace のユーザー・グループとして存在する場合は、エイリアスを作らずそのまま使う。
- 作らないアドレス: 部署アドレス `pr@`・`planning@`・`accounting@`・`booth@`・`stage@`・`general-affairs@`、`ops-reports@`（ops-dashboard の取り込みは DMS の廃止とともに止まる）。
- `admin@aramakisai.com` は cert-manager の ACME 登録メール（`gitops/manifests/prod/cert-manager/cluster-issuer.yaml:17`）や外部サービスの登録先に使われており、受信先を失うと通知・パスワードリセットが bounce するためエイリアスにする。`postmastar@`・`webmastar@` は外部に出回っている綴りのため残す。
- DKIM: 「アプリ > Google Workspace > Gmail > メールの認証」で鍵長 2048・セレクタ `google` を生成し、P1 の DNS 公開後に「認証を開始」する。
- SMTP リレー（「アプリ > Google Workspace > Gmail > ルーティング > SMTP リレーサービス」、最上位の組織部門）: 許可する送信者「自分のドメインのアドレスのみ」、「SMTP 認証を必須にする」、「TLS 暗号化を必須にする」。IP 制限は使わない（Cloud Run の送信元 IP が固定されないため）。
- リレー認証ユーザー（管理用エイリアスを受けるライセンスユーザー）の組織部門で、POP・IMAP のアクセスを無効にする（リレーの SMTP 認証には不要）。
- 認証ユーザー: ライセンスユーザーの本名アドレス。2 段階認証プロセスを有効にし、アプリパスワードを発行する。アドレスとアプリパスワードはそれぞれ `prod_SMTP_RELAY_USER`・`prod_SMTP_RELAY_PASSWORD` に登録する。
- 記録先: `.kiro/steering/tech.md` に「メール（Google Workspace）」の節を設け、上記の設定項目、Terraform 管理外であること、アプリパスワードの失効条件（本人のパスワード変更・取り消し）と再発行の手順（新しいアプリパスワードを `gcloud secrets versions add` で登録し、`cms-prod` の新しいリビジョンを起動する）、認証ユーザーを替えるときの手順（エイリアスを新しいユーザーへ移し替える、新しいユーザーでアプリパスワードを再発行する、`prod_SMTP_RELAY_USER`・`prod_SMTP_RELAY_PASSWORD` を更新して `cms-prod` の新しいリビジョンを起動する）を書く。認証ユーザーの氏名・アドレスは書かない。

**Implementation Notes**
- Risks: アプリパスワードの失効で送信が止まる — 招待の `invite_status=failed` と起動時の verify の失敗ログで気付ける。送信上限（ユーザーあたり 24 時間で宛先 10,000）は招待の量に対して十分。

### CMS（aramakisai-web）

#### CmsSmtpTransport

| Field | Detail |
|-------|--------|
| Intent | env から nodemailer の転送設定を作り、未設定ならメール送信を無効にする |
| Requirements | 2.2, 3.1, 3.2, 3.4, 3.5 |

**Responsibilities & Constraints**
- `SMTP_HOST` があれば `SMTP_PORT`・`SMTP_USER`・`SMTP_PASSWORD` を必須とし、欠ければ起動時に例外で止める。`SMTP_HOST` がなければ `undefined` を返し、Payload のコンソール出力のアダプタになる（ローカル・ステージング）。
- TLS: 465 は暗黙の TLS（`secure: true`）、それ以外は STARTTLS を必須（`requireTLS: true`）。TLS の検証名は指定せず、接続先のホスト名で検証する。
- EHLO 名は `CMS_PUBLIC_URL` のホスト名（本番は `cms.aramakisai.com`）。未設定なら nodemailer の既定。
- 接続の使い回し（`pool: true`・`maxConnections: 1`）、再キューの上限（`maxRequeues: 2`）、タイムアウト（`connectionTimeout`・`greetingTimeout`・`socketTimeout` 各 10,000 ms）は現行（`payload.config.ts:69-90`）どおり。`maxRequeues` は未設定だと nodemailer の smtp-pool が無制限に再キューし送信が終わらないため維持する。`cms/src/auth/invitation.ts` の `BEFORE_SEND_MESSAGES`（:24）がこの上限に達したメッセージを送信前の失敗の分類に使う。
- 差出人 `noreply@aramakisai.com`・差出人名「荒牧祭実行委員会広報部」は `payload.config.ts` の `nodemailerAdapter` の引数に残す（env にしない。3.2）。
- 本番で `SMTP_HOST` が未設定なら招待を失敗として記録する処理は既存（`cms/src/auth/invitation.ts:119-121`、テスト `invitation.int.test.ts:201` 付近）。変更しない。

**Dependencies**
- Inbound: `payload.config.ts` — アダプタの生成 (P0)
- External: nodemailer（`@payloadcms/email-nodemailer` 3.88.0 経由）— 起動時の `verify()` と送信 (P0)

**Contracts**: Service [x]

##### Service Interface
```typescript
interface SmtpEnv {
  readonly SMTP_HOST?: string;
  readonly SMTP_PORT?: string;
  readonly SMTP_USER?: string;
  readonly SMTP_PASSWORD?: string;
  readonly CMS_PUBLIC_URL?: string;
}

interface SmtpTransportConfig {
  readonly host: string;
  readonly port: number;
  readonly secure: boolean;
  readonly requireTLS: boolean;
  readonly name?: string;
  readonly auth: { readonly user: string; readonly pass: string };
  readonly pool: true;
  readonly maxConnections: 1;
  readonly maxRequeues: 2;
  readonly connectionTimeout: number;
  readonly greetingTimeout: number;
  readonly socketTimeout: number;
}

// SMTP_HOST 未設定なら undefined。SMTP_HOST があり他が欠ける・SMTP_PORT が正の整数でないなら throw
function readSmtpTransport(env: SmtpEnv): SmtpTransportConfig | undefined;
```
- Preconditions: なし（env を引数で受け、テストで差し替えられる）
- Postconditions: 返り値に TLS の検証名（`tls.servername`）を含まない
- Invariants: 認証情報をログに出さない

**Implementation Notes**
- Integration: `payload.config.ts:28` の `smtpHost` と `:69-90` の直書きを `readSmtpTransport(process.env)` の結果に置き換える。値は `readPurgeConfig(env = process.env)` と同じく引数の `env` から読む（`cms/src/env.ts` の `optionalEnv`・`requireEnv` は `process.env` を直接読むため使わない）。
- Validation: `smtp-transport.test.ts` で、未設定→`undefined`、587→`secure: false`・`requireTLS: true`、465→`secure: true`、必須の欠落と不正なポート→例外、`CMS_PUBLIC_URL` から EHLO 名、`tls` を含まないこと、`pool: true`・`maxConnections: 1`・`maxRequeues: 2`・各タイムアウト 10,000 ms の値、を確かめる。
- Risks: P2 の env が入る前に PW をデプロイすると起動時に例外で止まる — P2 の後に PW を行う（切替の順序表）。

### GCP

#### CmsProdSmtpWiring

| Field | Detail |
|-------|--------|
| Intent | `cms-prod` に SMTP の env とシークレットを渡す |
| Requirements | 2.3, 3.3 |

**Responsibilities & Constraints**
- 最終形（P3 の後）の `cms-prod` の env:

| env | 種類 | 値・参照先 |
|-----|------|------------|
| `SMTP_HOST` | 通常 | `smtp-relay.gmail.com` |
| `SMTP_PORT` | 通常 | `587` |
| `SMTP_USER` | secret | `prod_SMTP_RELAY_USER`（`latest`） |
| `SMTP_PASSWORD` | secret | `prod_SMTP_RELAY_PASSWORD`（`latest`） |

- `local.secrets`（`gcp_secrets.tf`）に `prod_SMTP_RELAY_USER`・`prod_SMTP_RELAY_PASSWORD` を読み取り主体 `cms-prod-runtime` で追加する。値は運用者が `gcloud secrets versions add` で登録する（Terraform は値を持たない）。
- 途中形（P2）は「切替の順序」の P2 の行のとおり。`prod_NOREPLY_SMTP_PASSWORD` は P6 で削除する（P3 の切り戻し先として残す）。
- ステージング（`cms-staging`）には SMTP の env を渡さない。

**Implementation Notes**
- Integration: env の追加・変更は Cloud Run の新しいリビジョンになり、`terraform-apply.yml` が自動適用する。シークレットの削除（P6）は手元 apply。
- Validation: P3 の後、Cloud Logging で新しいリビジョンに `Error verifying Nodemailer transport.` がないことを確かめる。
- Risks: シークレットの値が未登録のまま P3 を適用すると起動に失敗する — P3 の前提に「P0 で両シークレットに版がある」を置く（`gcloud secrets versions list` でキー名と版だけを確認し、値は表示しない）。

### Zitadel

#### ZitadelMailRetirement

| Field | Detail |
|-------|--------|
| Intent | Zitadel のメール関連リソースを冪等に削除する |
| Requirements | 4.2, 4.4 |

**Responsibilities & Constraints**
- 削除対象（`vars/resources.yml` の `zitadel_mail_absent` に定義）:

| 種類 | 特定方法 | 削除の API |
|------|----------|------------|
| SMTP の Email Provider | `POST /admin/v1/email/_search` の description `aramakisai-noreply-smtp` | `POST /admin/v1/email/{id}/_deactivate`（無効済みの 400 を許容）→ `DELETE /admin/v1/email/{id}` |
| human user | userName `noreply@aramakisai.com`（既存の `_noreply_smtp_user.yml` と同じ検索） | `DELETE /v2/users/{userId}` |
| machine user | userName `dovecot-lua-auth` | `DELETE /v2/users/{userId}` |
| OIDC アプリ | プロジェクト内のアプリ名 `roundcube`（既存の `_oidc_app.yml` と同じ `apps/_search`） | `DELETE /management/v1/projects/{projectId}/apps/{appId}` |

- 見つからなければ何もしない。最後に `GET /admin/v1/email` を読み、該当の Provider が有効でないことを assert する（有効な Provider がないとき API は 404 を返すため、404 も成功として扱う）。
- `tasks/resources.yml` の手順 8・9 をこのタスクの呼び出しに置き換え、一括実行でも作り直さない。この置き換えと `vars/resources.yml` の削除は P6 の (1) と同じ PR で行い、P4 ではマージしない。
- 単独の `playbooks/zitadel-mail-absent.yml` から呼べる（既存の単独 playbook と同じ構成。出展団体 CSV の再投入を避けるため）。
- 実行は `infisical run --env=prod -- env ZITADEL_EXTERNAL_DOMAIN=idp.aramakisai.com ansible-playbook -i ansible/inventory/tailscale.yml ansible/playbooks/zitadel-mail-absent.yml`（`ZITADEL_EXTERNAL_DOMAIN` は本番で必須。未指定だとインスタンスを解決できない）。本番の変更のため実行ごとに確認を取る。

**Contracts**: Batch [x]

##### Batch / Job Contract
- Trigger: P6 の (1)。P5 のゲートを満たした後、このタスクの PR をマージし、DMS 撤去の PR をマージする前に運用者が手元で実行
- Input / validation: `zitadel_admin_pat`（既存の解決方法）。未解決なら assert で止める
- Output / destination: Zitadel 上で上記リソースが存在しない状態
- Idempotency & recovery: 2 回目の実行は削除を行わず成功する。途中で失敗したら再実行する

**Implementation Notes**
- Validation: 1 回目で削除、2 回目で削除なし（`changed=0` 相当）を確かめる。
- Risks: Provider の削除後、Zitadel はメールを送れずに通知の処理を失敗として扱う。requirements で受け入れ済み。

### GitOps

#### VaultwardenMailStop
- `deployment.yaml` から `SMTP_HOST`・`SMTP_PORT`・`SMTP_SECURITY`・`SMTP_USERNAME`・`SMTP_FROM`・`SMTP_PASSWORD` を、`external-secret.yaml` から `SMTP_PASSWORD` の項目を削除する。`SMTP_HOST` がなければ Vaultwarden はメール送信を無効にする。Requirements: 4.2。

#### DmsDecommission

| Field | Detail |
|-------|--------|
| Intent | DMS と付随物の定義・データを撤去する |
| Requirements | 4.3, 4.4 |

**Responsibilities & Constraints**
- P4 で `gitops/apps/prod/autoconfig.yaml` に `resources-finalizer.argocd.argoproj.io` を付け、ArgoCD に反映させる（finalizer なしで Application を消すと配下のリソースが残るため）。
- P6 で File Structure Plan の削除・更新を 1 つの PR で行う。`nginx-ingress` は autoconfig の Ingress だけのために動いており、公開の 443 を開けているため一緒に撤去する。cert-manager・reloader・volsync・namespace の `privileged-movers` は Vaultwarden 等が使う、またはクラスタの共通部品のため残す（コメントだけ直す）。
- Falco: `known_etc_writer` 等の docker-mailserver の除外条件を削除する。cert-manager・k3s の除外は残す。
- DR: `dr-trigger.sh` の監視対象から webmail を外す（外さないと webmail の撤去で障害と誤判定する）。`recovery.sh` のメール用の処理と、それを検証するテストを削除する。
- 監視: UptimeRobot の `webmail`・`autoconfig`・`mail_tcp` を削除する。Healthchecks.io の `mailserver_backup` と出力は既に存在せず、`healthchecksio.tf:2` の見出しコメントだけを現状に直す。他の監視の移行は S-5。
- restic: ReplicationSource 等は GitOps から削除済みで、`<RESTIC_REPOSITORY_BASE>/mailserver` も削除済み。P6 の対象外。

**Contracts**: Batch [x]

##### Batch / Job Contract
- Trigger: P6 の (1) の後の PR マージ（ArgoCD の prune）と Terraform の手元 apply
- Input / validation: ArgoCD の prune の対象が 4 つの Application とその配下だけであることを、マージ前の差分で確かめる。`terraform plan` の削除が File Structure Plan の一覧と一致することを確かめる
- Output / destination: Application・PVC・PV・DNS・逆引き・ファイアウォールの rule・Tunnel の経路・監視がない状態
- Idempotency & recovery: ArgoCD・Terraform は再実行で同じ状態に収束する。

## Error Handling

### Error Strategy
- 送信の失敗は CMS の既存の扱い（招待を `failed` と理由付きで記録、ジョブの `retries: 2`）に任せ、本 spec は新しい再試行を足さない。
- 設定の欠落は起動時に止める（`SMTP_HOST` があるのに `SMTP_PORT`・`SMTP_USER`・`SMTP_PASSWORD` がない）。リレーへの認証失敗は起動を止めず、`Error verifying Nodemailer transport.` のログと送信時の失敗になる（アダプタの既定の挙動）。

### Error Categories and Responses
- 認証失敗（535）: アプリパスワードの失効。再発行して Secret Manager に登録し、新しいリビジョンを起動する（tech.md の手順）。
- 送信者の拒否（550 系）: リレーのルール（許可する送信者・エイリアス）を確認する。
- 受信側の DMARC 拒否: SPF の include と DKIM の公開・認証開始を確認する。P3 の前のゲートで防ぐ。

### Monitoring
- 本 spec で新しい監視は足さない。起動時の verify の失敗と招待の失敗は Cloud Logging に出る（アラートは S-5）。DMARC 集約レポートは postmaster@ のエイリアスで Workspace に届く。

## Testing Strategy

- Unit: `smtp-transport.test.ts`（未設定、587、465、必須の欠落、不正なポート、EHLO 名、`tls` を含まない、`maxRequeues`・pool・タイムアウトの値）
- Integration: 既存の `invitation.int.test.ts`（送信失敗の記録、本番で `SMTP_HOST` 未設定なら失敗）が通ること。`scripts/test-dr-recovery-logic.sh` がメール処理の削除後に通ること
- Ansible: `zitadel-mail-absent.yml` を 2 回実行し、2 回目に削除が起きないこと
- Terraform: 各 PR の `terraform plan` が、その段の変更（更新・作成・削除の一覧）と一致すること
- E2E（本番の受け入れ確認）:
  - P3: 運用者の端末から、`prod_SMTP_RELAY_USER`・`prod_SMTP_RELAY_PASSWORD` を環境変数に展開し（値は表示しない）、`smtp-relay.gmail.com:587` へ STARTTLS で `noreply@aramakisai.com` から運用者が受信できるアドレス宛てに 1 通送る。受信ヘッダーで `spf=pass`・`dkim=pass header.d=aramakisai.com`・`dmarc=pass` を確かめる（2.2・2.4）
  - P3（3.4）: ジョブの実行経路は Cloud Scheduler の `cms-prod-run-jobs`（`terraform/gcp_scheduler.tf`、毎分 `cms-prod` の `/api/jobs/run` を呼ぶ）。運用者が受信できるアドレスを学生団体として招待し、`invite_status=sent` と受信ヘッダーの `dmarc=pass` を確かめてから、そのユーザーを削除する
  - P5: 外部のメールアドレスから postmaster@ と admin@ へ送り、Workspace のライセンスユーザーに届くこと（6.1・6.2）
  - P6: dig で削除対象のレコードが返らず、MX・SPF・DKIM・DMARC・TLS-RPT が最終形であること（5.1〜5.4）

## Security Considerations
- 認証ユーザーのアドレスとアプリパスワードは Secret Manager だけに置き、Terraform の定義・リポジトリ・ログに出さない。読み取り主体は `cms-prod-runtime` と運用者（`roles/owner`）だけ。
- リレーは SMTP 認証と TLS を必須にする。
- アプリパスワードが漏れると、任意の自ドメイン差出人での送信に加え、そのメールボックス（admin@ 等の受信）の読み取りと、admin@ を登録先とする外部サービスのパスワードリセット経由の乗っ取りが可能になる。対処は、管理コンソールでのアプリパスワードの取り消し、認証ユーザーのパスワード変更、`prod_SMTP_RELAY_PASSWORD` の更新（再発行したアプリパスワードを登録し、`cms-prod` の新しいリビジョンを起動する）。
- 撤去で、DMS 用に公開していたポート（25・587・465・143・993・443）と Zitadel の noreply ユーザー・Dovecot 用 PAT がなくなる。
- 公開リポジトリのため、設計・コミット・PR に認証ユーザーの氏名・アドレスや送信件数を書かない。
