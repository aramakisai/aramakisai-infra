# Implementation Plan

本計画は design.md の「切替の順序」の段 P0〜P6 に沿って並べる。大タスク 1 が P0、2 が P1、3 が P2、4 が PW、5 が P3、6 が P4、7 が P5、8 が P6 の (1)、9 が P6 の (2) に対応する。各段のゲートは、その段の最後のタスクの完了状態として書く。ゲートを満たすまで次の段の本番反映(マージ・apply・デプロイ)に進まない。コードの作成だけは、`(P)` の付いたタスクで先に進めてよい。

- **リポジトリの区別**: aramakisai-web(CMS)の作業は見出しの末尾に `(aramakisai-web)` を付ける。付いていないタスクは aramakisai-infra の作業。
- **手作業・本番操作**: Workspace 管理コンソールの操作、Secret Manager への値の登録、本番への手元実行(playbook・`terraform apply`)、本番での送信確認は見出しの末尾に `[手作業]` または `[本番操作]` を付ける。
- **自動適用**: `terraform/**` の作成・更新だけの PR はマージで `terraform-apply.yml` が適用する。削除を含む PR は手元で plan を確認して apply する。
- **公開リポジトリへの配慮**: 成果物・コミット・PR 本文・検証記録に、認証ユーザーの氏名・アドレス、シークレット値、送信件数、内部 URL、ホームパスを書かない。Secret Manager の確認はキー名と版だけを表示し、値を表示しない。
- **対象外**: restic のバックアップ、Hetzner Object Storage の mailserver のプレフィックス、Healthchecks.io の `mailserver_backup` は削除済みのため扱わない。

---

- [ ] 1. P0: Workspace 側のメール設定を整える

- [ ] 1.1 管理用エイリアスを付け、受信の前提を整える [手作業]
  - ライセンスユーザー 1 名に、エイリアス `noreply@`・`postmaster@`・`abuse@`・`admin@`・`webmaster@`・`administrator@`・`www@`・`postmastar@`・`webmastar@` を追加する。既に Workspace のユーザー・グループとして存在するアドレスはエイリアスを作らずそのまま使う
  - 部署アドレス(`pr@`・`planning@`・`accounting@`・`booth@`・`stage@`・`general-affairs@`)、`ops-reports@`、委員の個人用アドレスは作らない
  - このユーザーの組織部門で POP・IMAP のアクセスを無効にする
  - 完了状態: 管理コンソールで 9 つの管理用アドレスがライセンスユーザーに紐づき、部署・個人のアドレスが存在しない
  - _Requirements: 2.1, 5.3, 6.2, 6.3_

- [ ] 1.2 (P) Google の DKIM 鍵を生成する [手作業]
  - 「アプリ > Google Workspace > Gmail > メールの認証」で aramakisai.com の鍵を鍵長 2048・セレクタ `google` で生成する。「認証を開始」は 2.2 で行う
  - 完了状態: 管理コンソールに `google._domainkey` の TXT の値(`v=DKIM1; k=rsa; p=...`)が表示され、2.1 で使える
  - _Boundary: WorkspaceMailSettings_
  - _Requirements: 1.2, 1.3_

- [ ] 1.3 (P) SMTP リレーのルールと認証ユーザーの 2 段階認証を設定する [手作業]
  - 「Gmail > ルーティング > SMTP リレーサービス」を最上位の組織部門に追加する。許可する送信者「自分のドメインのアドレスのみ」、「SMTP 認証を必須にする」、「TLS 暗号化を必須にする」。IP 制限は使わない
  - 認証ユーザー(1.1 のライセンスユーザーの本名アドレス)で 2 段階認証プロセスを有効にする。アプリパスワードは器ができた後の 3.2 で発行する
  - 完了状態: 管理コンソールに上記条件のリレールールがあり、認証ユーザーがアプリパスワードを発行できる状態である
  - _Boundary: WorkspaceMailSettings_
  - _Requirements: 2.2_

- [ ] 2. P1: SPF と Google の DKIM を公開する

- [ ] 2.1 SPF に Google を加え、Google の DKIM 公開鍵を DNS に追加する
  - SPF を `v=spf1 mx include:_spf.google.com -all` に更新する(DMS が送信を続ける間 `mx` を残す)
  - `google._domainkey` の TXT を 1.2 の値で新設する(単一値で書き、`proxied = false`)。コメントは現状を書き、Stalwart・DMS の記載を足さない
  - 作成・更新だけの PR としてマージし、自動適用させる
  - 完了状態: `terraform-apply.yml` の plan が SPF の更新と DKIM の作成だけで、適用が成功している
  - _Requirements: 1.1, 1.2, 1.5_

- [ ] 2.2 DKIM の認証を開始し、P1 のゲートを確かめる [手作業]
  - `dig +short TXT aramakisai.com` と `dig +short TXT google._domainkey.aramakisai.com` で値を確かめる
  - 管理コンソールで「認証を開始」する(有効になるまで最大 48 時間。P3 のゲートの DKIM 確認はこれを待つ)
  - 完了状態(ゲート): dig で SPF の `include:_spf.google.com` と DKIM の TXT が返り、管理コンソールの DKIM が認証中または認証済みである。満たさない間は 3 以降に進まない
  - _Requirements: 1.3, 1.4_

- [ ] 3. P2: `cms-prod` の受け入れ準備をする

- [ ] 3.1 `cms-prod` に移行用の SMTP の env を足し、リレー用シークレットの器を作る
  - `cms-prod` に `SMTP_PORT=587`・`SMTP_USER=noreply@aramakisai.com`・`SMTP_PASSWORD`(参照先 `prod_NOREPLY_SMTP_PASSWORD`、`latest`)を追加する。`SMTP_HOST` は DMS のまま
  - Secret Manager に `prod_SMTP_RELAY_USER`・`prod_SMTP_RELAY_PASSWORD` を読み取り主体 `cms-prod-runtime` で追加する(値は持たない)。ステージングには SMTP の env を渡さない
  - 作成・更新だけの PR としてマージし、自動適用させる
  - 完了状態(ゲート): apply が成功し、`cms-prod` の新しいリビジョンが起動して配信している(旧コードは新しい env を読まない)
  - _Requirements: 2.3, 3.3_

- [ ] 3.2 アプリパスワードを発行し、リレーの認証情報を登録する [手作業] [本番操作]
  - 認証ユーザーでアプリパスワードを発行する
  - 認証ユーザーのアドレスとアプリパスワードを、それぞれ `prod_SMTP_RELAY_USER`・`prod_SMTP_RELAY_PASSWORD` に `gcloud secrets versions add` で登録する(標準入力から渡し、値をシェル履歴・ログに残さない)
  - 完了状態: `gcloud secrets versions list` で両シークレットに有効な版があることを、キー名と版だけで確認できる
  - _Requirements: 2.3_

- [ ] 4. PW: CMS が SMTP の設定を env から読むようにする

- [ ] 4.1 (P) env から転送設定を作る処理と単体テストを追加する (aramakisai-web)
  - `SMTP_HOST` が無ければ未設定として返し(コンソール出力のアダプタになる)、あれば `SMTP_PORT`・`SMTP_USER`・`SMTP_PASSWORD` を必須とし、欠落や正の整数でないポートは例外にする
  - 465 は暗黙の TLS、それ以外は STARTTLS を必須にし、TLS の検証名を指定しない。EHLO 名は `CMS_PUBLIC_URL` のホスト名
  - 接続の使い回し(1 本)、再キューの上限 2、各タイムアウト 10,000 ms を現行どおり持つ。認証情報をログに出さない
  - 値は引数の env から読む(既存の `readPurgeConfig` と同じ形)
  - 単体テストで、未設定、587、465、必須の欠落、不正なポート、EHLO 名、`tls` を含まないこと、pool・再キュー上限・タイムアウトの値を確かめる
  - コードの作成は 1〜3 と並行してよい。デプロイは 4.3
  - 完了状態: 単体テストがすべて通る
  - _Boundary: CmsSmtpTransport_
  - _Requirements: 2.2, 3.1_

- [ ] 4.2 CMS の設定を新しい転送設定に置き換え、関連するテストと運用文書を直す (aramakisai-web)
  - Payload の設定から接続先・ポート・認証ユーザー・TLS 検証名の直書きを外し、4.1 の結果を使う。差出人 `noreply@aramakisai.com`・差出人名「荒牧祭実行委員会広報部」は設定に直書きのまま残す
  - 招待の結合テストで、`NOREPLY_SMTP_PASSWORD` の設定を `SMTP_PORT`・`SMTP_USER`・`SMTP_PASSWORD` の設定に置き換える
  - 本番で `SMTP_HOST` が未設定なら招待を失敗として記録する既存の処理は変更しない
  - CMS の運用文書の SMTP の env とシークレットの記載をリレーの最終形に更新する
  - 完了状態: 招待の結合テスト(送信失敗の記録、本番で `SMTP_HOST` 未設定なら失敗を含む)と CMS の既存テスト・型検査・ビルドが通る
  - _Requirements: 3.1, 3.2, 3.5_

- [ ] 4.3 CMS を `cms-prod` へデプロイし、DMS への接続を確かめる (aramakisai-web) [本番操作]
  - 4.1・4.2 の PR をマージし、`cms-ci.yml` で `cms-prod` へデプロイする。3.1 の env が入る前にデプロイすると起動時に例外で止まるため、3.1 の完了後に行う
  - 完了状態(ゲート): 新しいリビジョンが起動し、Cloud Logging の起動ログに `Error verifying Nodemailer transport.` が出ない(DMS へ接続している)
  - _Depends: 3.1_
  - _Requirements: 3.1, 3.3_

- [ ] 5. P3: `cms-prod` の送信をリレーへ切り替える

- [ ] 5.1 `cms-prod` の SMTP の env をリレー向けに切り替え、運用の記録を書く
  - 前提: 2.2 のゲートを満たし、3.2 で両シークレットに版がある
  - `SMTP_HOST=smtp-relay.gmail.com` にし、`SMTP_USER`・`SMTP_PASSWORD` の参照先を `prod_SMTP_RELAY_USER`・`prod_SMTP_RELAY_PASSWORD` に変え、`NOREPLY_SMTP_PASSWORD` の env を外す。シークレット `prod_NOREPLY_SMTP_PASSWORD` は切り戻し先として残す
  - steering の tech.md に「メール(Google Workspace)」の節を設け、Workspace の設定項目、Terraform 管理外であること、アプリパスワードの失効条件と再発行の手順、認証ユーザーを替える手順、新しい Secret Manager のキー名を書く(認証ユーザーの氏名・アドレスは書かない)
  - 作成・更新だけの PR としてマージし、自動適用させる
  - 完了状態: apply が成功し、新しいリビジョンの起動ログに `Error verifying Nodemailer transport.` が出ない
  - _Depends: 2.2, 3.2, 4.3_
  - _Requirements: 1.4, 2.2, 2.3, 3.3_

- [ ] 5.2 運用者の端末からリレーでテスト送信する [本番操作]
  - `prod_SMTP_RELAY_USER`・`prod_SMTP_RELAY_PASSWORD` を値を表示せずに環境変数へ展開し、`smtp-relay.gmail.com:587` へ STARTTLS で、`noreply@aramakisai.com` から運用者が受信できるアドレス宛てに 1 通送る
  - 完了状態: 受信ヘッダーが `spf=pass`・`dkim=pass header.d=aramakisai.com`・`dmarc=pass` である(DKIM が未反映なら 2.2 の認証開始の反映を待って再送する)
  - _Requirements: 1.3, 2.2, 2.4_

- [ ] 5.3 本番 CMS の招待を E2E で確かめる [本番操作]
  - 運用者が受信できるアドレスを学生団体として招待し、Cloud Scheduler の `cms-prod-run-jobs` によるジョブ実行を待つ
  - 確認後、招待したユーザーを削除する
  - 完了状態(ゲート): 招待の `invite_status` が `sent` になり、受信した招待メールのヘッダーが `dmarc=pass` で、テスト用ユーザーが残っていない
  - _Requirements: 2.4, 3.4_

- [ ] 6. (P) P4: Vaultwarden のメール送信を止め、autoconfig の撤去に備える
  - Vaultwarden の Deployment から `SMTP_HOST`・`SMTP_PORT`・`SMTP_SECURITY`・`SMTP_USERNAME`・`SMTP_FROM`・`SMTP_PASSWORD` を、ExternalSecret から `SMTP_PASSWORD` の項目を削除する
  - `autoconfig` の Application に `resources-finalizer.argocd.argoproj.io` を付ける(他の 3 つの Application は付与済み)
  - steering の vaultwarden-rbac.md の SMTP の制約の行を、Vaultwarden はメールを送らない旨に更新する
  - Zitadel の削除タスクはこの PR に入れない(8 で扱う)
  - 1 の完了後なら 2〜5 と並行してよい。PR をマージして ArgoCD に同期させる
  - 完了状態(ゲート): Vaultwarden の Pod の env に `SMTP_HOST` が無く、ArgoCD の `autoconfig` の Application に finalizer がある
  - _Boundary: VaultwardenMailStop, DmsDecommission_
  - _Depends: 1.1_
  - _Requirements: 4.2_

- [ ] 7. P5: MX を Workspace へ付け替える

- [ ] 7.1 MX を Google の受信サーバーへ更新する
  - 前提: 5.3 と 6 のゲートを満たしている(noreply を使う送信元がリレー経由か送信停止済み。Zitadel は 8 まで DMS で送る)
  - MX を `smtp.google.com`・優先度 1 へ値の更新で付け替える(削除と追加に分けない)
  - 作成・更新だけの PR としてマージし、自動適用させる
  - 完了状態: apply が成功し、`dig +short MX aramakisai.com` が `1 smtp.google.com.` を返す
  - _Depends: 5.3, 6_
  - _Requirements: 4.1, 6.1, 6.4_

- [ ] 7.2 Workspace での受信を確かめ、24 時間待つ [本番操作]
  - 外部のメールアドレスから postmaster@ と admin@ へテストメールを送る
  - 完了状態(ゲート): 両方のテストメールがライセンスユーザーに届き、MX の更新から 24 時間が経過している。満たさない間は 8 以降に進まない
  - _Requirements: 5.3, 6.1, 6.2_

- [ ] 8. P6 (1): Zitadel のメール関連リソースを削除する

- [ ] 8.1 (P) Zitadel のメール関連リソースを冪等に削除するタスクと単独 playbook を作る
  - SMTP の Email Provider(description `aramakisai-noreply-smtp`、無効化してから削除。無効済みの 400 を許容)、human user `noreply@aramakisai.com`、machine user `dovecot-lua-auth`、OIDC アプリ `roundcube` を検索し、あれば削除し、無ければ何もしない
  - 最後に有効な Email Provider に該当が無いことを assert する(404 も成功として扱う)。`zitadel_admin_pat` が解決できなければ assert で止める
  - 削除対象の定義を vars に置き、SMTP 設定・noreply user・`roundcube` アプリ・`dovecot-lua-auth` の作成側の定義を消す
  - 一括の resources タスクの手順 8・9 をこの削除タスクの呼び出し 1 つに置き換え、SMTP 設定と noreply user の旧タスク・旧単独 playbook を削除し、machine user の PAT タスクの冒頭コメントから dovecot の言及を外す
  - 単独 playbook `zitadel-mail-absent.yml` から呼べるようにする
  - コードの作成は 7 以前と並行してよいが、マージは 7.2 のゲートの後(先にマージすると一括実行で DMS の submission 認証が依存するリソースが消える)
  - 完了状態: `ansible-playbook --syntax-check` が新しい playbook と一括の playbook の両方で通り、`pr-validation.yml` の ansible-lint が通る
  - _Boundary: ZitadelMailRetirement_
  - _Requirements: 4.2, 4.4_

- [ ] 8.2 削除タスクをマージし、本番で実行する [本番操作]
  - 7.2 のゲートの後に 8.1 の PR をマージする
  - main をチェックアウトし、`infisical run --env=prod -- env ZITADEL_EXTERNAL_DOMAIN=idp.aramakisai.com ansible-playbook -i ansible/inventory/tailscale.yml ansible/playbooks/zitadel-mail-absent.yml` を実行する。続けて 2 回目を実行する
  - 完了状態(ゲート): 1 回目で該当リソースが削除され、2 回目は削除が起きずに成功し、Zitadel の `GET /admin/v1/email` に該当の Provider が無い
  - _Depends: 7.2_
  - _Requirements: 4.1, 4.2_

- [ ] 9. P6 (2): DMS と付随物を撤去し、メール関連 DNS を最終形にする

- [ ] 9.1 (P) DMS・Roundcube・autoconfig・nginx-ingress の GitOps 定義を削除する
  - 4 つの Application とそのマニフェストのディレクトリを削除する(PVC は finalizer と `local-path` の `reclaimPolicy: Delete` により prune で消え、メールデータは移行せず破棄される)
  - Falco の docker-mailserver の除外条件を削除する(cert-manager・k3s の除外は残す)。ops-dashboard のポータルから Webmail のリンクを削除する
  - reloader・volsync の Application、cert-manager の ClusterIssuer、namespace の `privileged-movers` の、mailserver を理由にしたコメントを現状(Vaultwarden 等)に直す。値と部品自体は残す
  - k3s-bootstrap の playbook の sync-wave の説明コメントから mailserver を外す
  - 完了状態: リポジトリ内の GitOps 定義と k3s-bootstrap に mailserver・roundcube・autoconfig・nginx-ingress への参照が残らず、ArgoCD の prune 対象が 4 つの Application とその配下だけであることを差分で確かめてある
  - _Boundary: DmsDecommission_
  - _Requirements: 4.3, 4.4_

- [ ] 9.2 (P) DMS 向けの DNS・逆引き・ファイアウォール・Tunnel・監視と旧シークレットを Terraform から削除する
  - DNS: mail の A・AAAA、mail の SPF、`mail._domainkey`、webmail、autoconfig、autodiscover、SRV 4 件を削除し、SPF を `v=spf1 include:_spf.google.com -all` にする。MX・`google._domainkey`・DMARC・TLS-RPT は残す。コメントを現状(Workspace)に直す
  - 逆引き(`mail_ipv4`・`mail_ipv6`)を削除する
  - ファイアウォールのメール用ポート(25・587・465・143・993・443)の rule、Tunnel の webmail の ingress、UptimeRobot の `webmail`・`autoconfig`・`mail_tcp` を削除する
  - シークレット `prod_NOREPLY_SMTP_PASSWORD` を削除する
  - Healthchecks.io の見出しコメント、出力 `prod_node_1_ipv6` の説明、Access の webmail のコメント行、WAF の webmail の `.php` の記載を現状に直す
  - 完了状態: 手元の `terraform plan` の削除・更新が上記の一覧と一致し、それ以外の差分が無い(`tailscale_tailnet_key.k3s_nodes` の置換は既知の差分)
  - _Boundary: MailDnsRecords, CmsProdSmtpWiring_
  - _Requirements: 4.4, 5.1, 5.2, 5.4_

- [ ] 9.3 (P) DR スクリプトとテストからメールの処理を削除する
  - `dr-trigger.sh` の監視対象から webmail を外す(外さないと webmail の撤去で障害と誤判定する)
  - `recovery.sh` から webmail の確認、`MAIL_DNS_ADDRS`・`update_mail_dns`・`repair_mail_tls` を削除する(9.2 で消すリソースを `-target` に持つため同じ PR で消す)
  - `dr-k3d-fullstack.sh` の mailserver のリストア手順、`dr-local-test.sh` の mailserver の確認を削除する
  - `test-dr-recovery-logic.sh` から削除した関数のテストを外し、mailserver を例にした固定値を置き換える。`test-volsync-restore.sh` の mailserver 前提の疎通確認を削除する
  - 完了状態: `scripts/test-dr-recovery-logic.sh` が通り、DR スクリプトに mail・webmail への参照が残らない
  - _Boundary: DmsDecommission_
  - _Requirements: 4.4_

- [ ] 9.4 (P) 運用ドキュメントから DMS の記載を削除し、メールの構成を現状に直す
  - steering の tech.md・dr.md・structure.md のメールの構成・シークレット・DR の記載を更新する(5.1 で書いた「メール(Google Workspace)」の節は残す)
  - README の「デプロイされるサービス」から DMS・Roundcube を削除し、CLAUDE.md の mailserver データのリストアの記載を削除する
  - `docs/dr-runbook.md` の mailserver のリストア手順、`docs/idp-outage-runbook.md` の Roundcube の行、`docs/node-scaling-runbook.md` の mailserver の停止区間、`docs/ops-dashboard-runbook.md` の mailserver の PVC の記載を削除し、`docs/templates/mailserver-restore.yaml` を削除する
  - 完了状態: 上記の文書に DMS・Roundcube・autoconfig を稼働中とする記載が残らない(S-6 の範囲として design が残すと決めた箇所を除く)
  - _Boundary: DmsDecommission_
  - _Requirements: 4.4_

- [ ] 9.5 撤去の PR をマージし、Terraform を手元で適用して最終形を確かめる [本番操作]
  - 前提: 8.2 のゲートを満たしている
  - 9.1〜9.4 を 1 つの PR にまとめてマージし、ArgoCD の prune を確かめる
  - 削除を含むため `terraform-apply.yml` は適用しない。手元で plan を確認し、`terraform apply` を実行する
  - 完了状態(ゲート): ArgoCD に 4 つの Application が無く、`terraform plan` が差分なし(既知の差分を除く)、dig で mail・webmail・autoconfig・autodiscover・SRV・`mail._domainkey` が返らず、MX・SPF・`google._domainkey`・DMARC・TLS-RPT が design の最終形である
  - _Depends: 8.2_
  - _Requirements: 4.3, 4.4, 5.1, 5.2, 5.3, 5.4_
