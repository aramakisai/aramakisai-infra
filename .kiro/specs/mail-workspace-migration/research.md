# Research & Design Decisions

## Summary
- **Feature**: `mail-workspace-migration`
- **Discovery Scope**: Complex Integration（外部 SaaS の Google Workspace と、Terraform・GitOps・Ansible・aramakisai-web の 4 系統にまたがる切替と撤去）
- **Key Findings**:
  - SMTP リレーの「Require SMTP Authentication」は Workspace ユーザーのメールアドレスとパスワードで認証する。2025-05-01 以降 Workspace は通常のパスワードによる SMTP の基本認証を受け付けず、例外はアプリパスワード（2 段階認証プロセスが必須）だけ。認証ユーザーはライセンスユーザーの本名アドレス、パスワードはそのユーザーのアプリパスワードになる。
  - Cloud Run の送信元 IP は固定されないため、リレーの IP 制限は使えない。SMTP 認証と TLS 必須で守る。エンベロープ送信者が自ドメインならリレーは書き換えないため、`noreply@aramakisai.com` の SPF が `include:_spf.google.com` で pass し、DKIM の成否に関係なく DMARC は SPF の整合で pass する。
  - Cloudflare は 255 文字を超える TXT を 255 文字ごとの文字列に自動分割して返す（現行の 2048 bit の DMS の DKIM レコードが単一値の Terraform 定義のまま 2 文字列で公開されていることを dig で確認）。Google の 2048 bit の DKIM も単一値で定義できる。

## Research Log

### Google SMTP リレーの認証と設定
- **Context**: R2.2・R2.3。認証ユーザーにエイリアスを使えるか、アプリパスワードが要るか。
- **Sources Consulted**:
  - Route outgoing SMTP relay messages through Google（Workspace 管理者ヘルプ）
  - Send email from a printer, scanner, or app（同）
  - Transition from less secure apps to OAuth（同）
  - Sign in with app passwords（Gmail ヘルプ）
- **Findings**:
  - 設定は管理コンソールの「アプリ > Google Workspace > Gmail > ルーティング > SMTP リレーサービス」。最上位の組織部門でだけ設定でき、Gmail 設定の管理者権限が要る。反映は最大 24 時間。
  - 項目: 許可する送信者（「自分のドメインの登録済みの Apps ユーザーのみ」「自分のドメインのアドレスのみ」「任意のアドレス（非推奨）」）、認証（「指定した IP アドレスからのメールのみ受け入れる」「SMTP 認証を必須にする」。併用可）、暗号化（「TLS 暗号化を必須にする」）。
  - 「SMTP 認証を必須にする」は TLS 接続が前提で、ユーザーの Google Workspace のメールアドレスとパスワードで認証する。TLS なしでは SMTP 認証を使えない。TLS ありの接続先は `smtp-relay.gmail.com:587`。
  - MAIL FROM が登録済みユーザーなら、そのユーザーに Gmail を含むライセンスが要る。
  - 上限: ユーザーあたり 24 時間で 10,000 通・一意の宛先 10,000、1 トランザクションの宛先 100。上限はエンベロープ送信者で数える。
  - EHLO/HELO にはドメイン名やサーバー名などの一意の識別子を使い、`localhost` 等の汎用値を避けるよう推奨している。
  - エンベロープ送信者が自ドメインでない場合だけ `postmaster@<ドメイン>` に書き換える。
  - 2025-05-01 以降、IMAP・SMTP 等はレガシーパスワード（基本認証）で使えない。例外はアプリパスワード。アプリパスワードは 2 段階認証プロセスが有効なアカウントでだけ作れ、Google アカウントのパスワードを変えると取り消される。16 桁。
  - エイリアスを認証ユーザーに使えるという記載はない。認証はユーザーのアドレスで行うと書かれている。
  - 版（Business Standard）の可否は上記ページ本文に記載がない。requirements の前提（Business Standard で利用可）を採用する。
- **Implications**: 認証ユーザーはライセンスユーザーの本名アドレス、パスワードはアプリパスワード。差出人（From・エンベロープ）は `noreply@aramakisai.com`。リレーは From を書き換えない（`smtp.gmail.com` は認証ユーザーに書き換える）ため、`smtp-relay.gmail.com` を使う。認証ユーザーのアドレスは担当者を特定しうるため Secret Manager に置き、リポジトリに書かない。アプリパスワードは本人のパスワード変更で失効するため、運用手順に再発行を書く。

### DMARC の整合（Return-Path と DKIM）
- **Context**: R2.4。DMARC が p=reject のため、リレー経由で pass する根拠が要る。
- **Sources Consulted**: 上記リレーのヘルプ、Set up DKIM（Workspace 管理者ヘルプ）
- **Findings**:
  - エンベロープ送信者が自ドメインならリレーは書き換えない。CMS はエンベロープ送信者に From と同じ `noreply@aramakisai.com` を使う（nodemailer の既定）。
  - Google の送信 IP は `_spf.google.com` に含まれるため、SPF に `include:_spf.google.com` を足せば SPF が pass し、エンベロープのドメインが From と一致して SPF 整合が取れる。
  - 独自の DKIM 鍵で「認証を開始」した後は、Google が自ドメインの鍵で署名する。リレー経由のメールが独自鍵で署名されるという明記は公式ヘルプに見当たらない。
- **Implications**: DMARC は SPF の整合だけで pass する。DKIM の整合は受信ヘッダー（`Authentication-Results` の `dkim=pass header.d=aramakisai.com`）で実測して確かめる。

### Google の DKIM
- **Context**: R1.2・R1.3。
- **Sources Consulted**: Set up DKIM、Troubleshoot DKIM issues（Workspace 管理者ヘルプ）、Cloudflare DNS record types
- **Findings**:
  - 管理コンソールの「アプリ > Google Workspace > Gmail > メールの認証」で鍵を生成する。鍵長は 2048（DNS が対応していれば推奨）か 1024、セレクタの既定は `google`。DNS に TXT を追加してから「認証を開始」を押す。追加後、認証が有効になるまで最大 48 時間。
  - 2048 bit の鍵は 255 文字の文字列 1 つに入らない。DNS 側で複数の文字列に分ける必要がある。
  - Cloudflare の公式ページには自動分割の記載がない。ただし現行の `cloudflare_record.dkim`（2048 bit、Terraform では単一値）は公開 DNS で 2 文字列に分割されて返ることを dig で確認した。
- **Implications**: `google._domainkey` を鍵長 2048 で、Terraform に単一値で定義する。公開鍵は秘密ではないため、既存の DMS の DKIM と同じく dns.tf に直接書く。

### Google の MX
- **Context**: R6.1。
- **Sources Consulted**: Set up MX records for Google Workspace（Workspace 管理者ヘルプ）
- **Findings**: 値は `smtp.google.com`、優先度 1 の 1 件。`aspmx` で始まる旧 5 件の組も引き続き使えるが、新規は 1 件の値。切り替え時は他の MX を消す。
- **Implications**: `cloudflare_record.mx` の値と優先度をその場で更新する（作り直しにならない）。

### Zitadel の Email Provider の削除
- **Context**: R4.2。Ansible の冪等性。
- **Sources Consulted**: ZITADEL API リファレンス（RemoveEmailProvider、DeactivateEmailProvider）、`ansible/roles/zitadel-bootstrap/tasks/_smtp_config.yml`
- **Findings**:
  - `DELETE /admin/v1/email/{id}` で削除、`POST /admin/v1/email/{id}/_deactivate` で無効化できる。有効な Provider を削除できるかはリファレンスに記載がない。
  - 既存タスクは description `aramakisai-noreply-smtp` の一致で既存 Provider を特定し、作成・更新・有効化する。収束先が「存在する」だけで、「存在しない」への収束がない。単独 playbook（`zitadel-smtp.yml`・`zitadel-noreply-user.yml`）で呼ぶ構成。
  - noreply の human user・`dovecot-lua-auth` machine user・`roundcube` OIDC アプリは docker-mailserver（Dovecot の認証委譲と Roundcube のログイン）のためだけにある。
- **Implications**: 「存在しない」へ収束するタスクに置き換える。無効化してから削除する順にすれば、有効なまま削除できない実装でも通る。検索で見つからなければ何もしないため、再実行しても同じ結果になる。

### docker-mailserver の撤去とデータ
- **Context**: R4.3・R4.4。PVC が消えるか。restic のバックアップは切替前に削除済み。
- **Sources Consulted**: `gitops/apps/root.yaml`・`gitops/apps/prod/{mailserver,roundcube,autoconfig,nginx-ingress}.yaml`、k3s v1.36.3+k3s1 の `manifests/local-storage.yaml`、`gitops/manifests/prod/mailserver/pvc.yaml`
- **Findings**:
  - `root` は `gitops/apps` を recurse し prune 有効。`mailserver`・`roundcube`・`nginx-ingress` の Application は `resources-finalizer.argocd.argoproj.io` を持ち、Application の削除で配下のリソース（PVC を含む）も消える。`autoconfig` は finalizer を持たず、Application を消しても配下のリソースが残る。
  - StorageClass `local-path` は `reclaimPolicy: Delete`（k3s v1.36.3+k3s1 の同梱マニフェスト）。PVC の削除で PV とノード上のディレクトリが消える。
  - restic のバックアップ（ReplicationSource・バックアップ監視の CronJob と RBAC・restic 用の ExternalSecret）は GitOps から削除済み。Hetzner Object Storage の `<RESTIC_REPOSITORY_BASE>/mailserver` のプレフィックスと Healthchecks.io の `mailserver_backup` も切替前に削除済み。
  - `nginx-ingress` の利用者は `autoconfig` の Ingress だけ。`reloader` は Vaultwarden・ops-dashboard も使う。`volsync` は Vaultwarden も使う。prod namespace の `privileged-movers` も Vaultwarden の mover（root 実行）が要る。cert-manager の Certificate は mail と autoconfig だけだが、cert-manager は外部へポートを開けないクラスタの共通部品。
  - 稼働中のクラスタでの確認は tailnet 未接続のためできていない。上記はリポジトリと k3s のタグのソースによる。
- **Implications**: `autoconfig` に finalizer を先に付けてから Application を消す。メールデータは PVC だけで、ArgoCD の prune で破棄する（R4.3）。cert-manager は K3s とともに S-6 で撤去する。

### CMS の送信経路と検証
- **Context**: R3.1〜R3.5。
- **Sources Consulted**: `aramakisai-web/cms/src/payload.config.ts`、`cms/src/auth/invitation.ts`、`cms/src/auth/forgot-password.ts`、`@payloadcms/email-nodemailer@3.88.0` の `dist/index.js`、`terraform/gcp_run.tf`、`.kiro/specs/gcp-cms-platform/design.md`
- **Findings**:
  - アダプタは起動時に `transport.verify()` を呼び、失敗時だけ `Error verifying Nodemailer transport.` を出す（成功時のログはない）。送信は `transport.sendMail` で、From は `defaultFromName <defaultFromAddress>`。
  - 招待は `sendInvitation` ジョブ経由で送られる。`cms-prod` は `CMS_JOBS_AUTORUN=false` で、ジョブの実行経路は Cloud Scheduler の `cms-prod-run-jobs`（`terraform/gcp_scheduler.tf`）が毎分 `cms-prod` の `/api/jobs/run` を呼ぶ形で提供されている（aramakisai-web の spec `cms-jobs-cloud-run`、完了済み）。
  - forgot-password は同期送信だが、OIDC 有効時の実行委員と招待送信済み・未有効化の出展者には送らない。
  - ステージングには SMTP の値を渡さない（gcp-cms-platform の決定）。
- **Implications**: 転送設定は env から作る関数に切り出し、単体テストで確かめる。本番の送信経路の確認は、起動時の verify の失敗ログがないことと、P3 のゲートでの招待の実送信（運用者が受信できるアドレスを招待 → `invite_status=sent` と受信ヘッダーの `dmarc=pass` を確認 → そのユーザーを削除）で行う。転送設定には現行の `maxRequeues: 2`（未設定だと nodemailer の smtp-pool が無制限に再キューし送信が終わらない）・pool・タイムアウトを引き継ぐ。

## Architecture Pattern Evaluation

| Option | Description | Strengths | Risks / Limitations | Notes |
|--------|-------------|-----------|---------------------|-------|
| 段階的切替（採用） | DNS の追加 → CMS 切替 → 他システムの送信停止 → MX 付け替え → 撤去の順に、段ごとに PR とゲートを置く | 各段を単独で戻せる。DMS 撤去の直前まで DMS へ戻れる | PR が段の数だけ要る | 削除を含む Terraform は手元 apply になる |
| 一括切替 | 1 つの PR で DNS・CMS・撤去を同時に行う | PR が少ない | SPF/DKIM 未反映のまま送ると p=reject で拒否される。戻す先の DMS が同時に消える | 不採用 |

## Design Decisions

### Decision: リレーの認証情報を新しいシークレットに置く
- **Context**: R2.3・R3.3。既存の `prod_NOREPLY_SMTP_PASSWORD` は DMS の noreply のパスワード。
- **Alternatives Considered**:
  1. 既存の `prod_NOREPLY_SMTP_PASSWORD` に新しいバージョンとしてアプリパスワードを足す
  2. `prod_SMTP_RELAY_USER`・`prod_SMTP_RELAY_PASSWORD` を新設する
- **Selected Approach**: 2。
- **Rationale**: `cms-prod` は `latest` を起動時に読む。1 では値を入れた時点から、切替前の DMS 向けリビジョンのコールドスタートが認証に失敗する。2 なら env の参照先の切り替えだけで切替・切り戻しができる。認証ユーザーのアドレスも担当者を特定しうるため秘匿する。
- **Trade-offs**: シークレットが 2 つ増え、DMS 撤去時に旧キーを 1 つ消す。
- **Follow-up**: DMS 撤去の PR で `prod_NOREPLY_SMTP_PASSWORD` を削除する。

### Decision: 許可する送信者は「自分のドメインのアドレスのみ」
- **Context**: リレーの設定。
- **Alternatives Considered**: 「登録済みの Apps ユーザーのみ」／「自分のドメインのアドレスのみ」
- **Selected Approach**: 「自分のドメインのアドレスのみ」＋「SMTP 認証を必須にする」＋「TLS 暗号化を必須にする」。IP 制限は使わない。
- **Rationale**: エイリアスが「登録済みユーザー」に数えられるかは公式ヘルプに記載がない。SMTP 認証必須で第三者の利用は防げる。Cloud Run の送信元 IP は固定されない。
- **Trade-offs**: 認証情報が漏れた場合、自ドメインの任意の差出人で送れる。アプリパスワードの取り消しで止める。

### Decision: Zitadel のメール関連リソースを「存在しない」へ収束させる
- **Context**: R4.2・R4.4。
- **Alternatives Considered**:
  1. 定義を消すだけで Zitadel 上のリソースは残す
  2. 一度だけ手で削除する
  3. 削除を冪等なタスクにして role に置く
- **Selected Approach**: 3。SMTP の Email Provider、noreply の human user、`dovecot-lua-auth` machine user、`roundcube` OIDC アプリを、検索して見つかったときだけ削除する。
- **Rationale**: 1 は定義のない資格情報（noreply のパスワード、Dovecot 用の PAT）が残る。2 は手順がコードに残らない。3 は再実行で同じ状態になり、`resources.yml` の一括実行でも作り直さない。
- **Trade-offs**: 削除用の API 呼び出しが増える。

### Decision: restic のバックアップは切替前に削除済みで、本 spec の対象外
- **Context**: R4.3。Hetzner Object Storage 自体の撤去は S-6。
- **Selected Approach**: ReplicationSource 等の GitOps 定義、`<RESTIC_REPOSITORY_BASE>/mailserver` のプレフィックス、Healthchecks.io の `mailserver_backup` は切替前に削除済み。P6 の対象は PVC のデータ（ArgoCD の prune）だけ。
- **Rationale**: メールデータは破棄する方針で、バックアップも先に消えている。
- **Trade-offs**: DMS をデータ付きで戻せない（データは破棄する方針のため許容）。

### Decision: 管理用アドレスを Workspace のエイリアスにし、部署・ops-reports は作らない
- **Context**: R6.2・R6.3。現行 DMS のアドレス（`gitops/manifests/prod/mailserver/configmap.yaml:311-330`）のうち何を引き継ぐか。
- **Selected Approach**: `noreply@`・`postmaster@`・`abuse@`・`admin@`・`webmaster@`・`administrator@`・`www@`・`postmastar@`・`webmastar@` をライセンスユーザーのエイリアスにする。部署アドレス（`pr@`・`planning@`・`accounting@`・`booth@`・`stage@`・`general-affairs@`）と `ops-reports@` は作らない。既に Workspace のユーザー・グループとして存在するアドレスはエイリアスを作らずそのまま使う。
- **Rationale**: `admin@aramakisai.com` は cert-manager の ACME 登録メール（`gitops/manifests/prod/cert-manager/cluster-issuer.yaml:17`）や外部サービスの登録先で、受信先を失うと通知・パスワードリセットが bounce する。`postmastar@`・`webmastar@` は外部に出回っている綴り。ops-reports@ の取り込み先（ops-dashboard）は DMS とともに止まる。
- **Trade-offs**: 部署アドレス宛てのメールは届かなくなる（requirements の決定）。

## Risks & Mitigations
- アプリパスワードの失効（認証ユーザーのパスワード変更・アプリパスワードの取り消し）で招待が送れなくなる — 招待の失敗は CMS の `invite_status=failed` と起動時の verify の失敗ログに出る。tech.md に再発行と Secret Manager への登録手順を書く。
- DKIM の「認証を開始」前は Google の既定ドメインで署名される — DMARC は SPF の整合で pass するため拒否されない。切替の前提条件に DKIM の公開を置き、受信ヘッダーで `d=aramakisai.com` を確かめる。
- MX の切替後にキャッシュされた旧 MX へ届くメールは失われる — MX の更新から 24 時間は DMS を止めない。DMS のデータは破棄する方針のため、残ったメールは移さない。
- DMS の撤去後は DMS へ戻れない — 撤去の前に、リレーの認証と DMARC pass をテスト送信で確かめる。
- Zitadel・Vaultwarden の招待・パスワードリセットのメールが届かなくなる — requirements で受け入れ済み（それぞれ google-login-rbac・S-6 で撤去）。
- 部署の ML アドレス（`@aramakisai.com`）宛てのメールは MX の切替後に届かなくなる — requirements の決定（部署の連絡は大学の Google Workspace、転送しない）の帰結。

## References
- [Route outgoing SMTP relay messages through Google](https://knowledge.workspace.google.com/admin/gmail/advanced/route-outgoing-smtp-relay-messages-through-google) — リレーの設定項目・ポート・上限・EHLO・エンベロープの書き換え
- [Send email from a printer, scanner, or app](https://knowledge.workspace.google.com/admin/gmail/send-email-from-a-printer-scanner-or-app) — `smtp.gmail.com` との違い、アプリパスワード
- [Transition from less secure apps to OAuth](https://knowledge.workspace.google.com/admin/sync/transition-from-less-secure-apps-to-oauth) — SMTP の基本認証の終了とアプリパスワードの例外
- [Sign in with app passwords](https://support.google.com/mail/answer/185833) — 2 段階認証プロセス必須、パスワード変更で取り消し
- [Set up DKIM](https://knowledge.workspace.google.com/admin/security/set-up-dkim) — 鍵長・セレクタ・認証の開始・反映時間
- [Troubleshoot DKIM issues](https://knowledge.workspace.google.com/admin/security/troubleshoot-dkim-issues) — 2048 bit の鍵の TXT 分割
- [Set up MX records for Google Workspace](https://knowledge.workspace.google.com/admin/domains/set-up-mx-records-for-google-workspace) — `smtp.google.com` 優先度 1
- [Cloudflare DNS record types](https://developers.cloudflare.com/dns/manage-dns-records/reference/dns-record-types/) — TXT のサイズ上限
- [ZITADEL RemoveEmailProvider](https://zitadel.com/docs/apis/resources/admin/admin-service-remove-email-provider) — `DELETE /admin/v1/email/{id}`
- [ZITADEL DeactivateEmailProvider](https://zitadel.com/docs/apis/resources/admin/admin-service-deactivate-email-provider) — 無効化
- [k3s v1.36.3+k3s1 manifests/local-storage.yaml](https://github.com/k3s-io/k3s/blob/v1.36.3%2Bk3s1/manifests/local-storage.yaml) — `local-path` の `reclaimPolicy: Delete`
