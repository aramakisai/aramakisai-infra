# Requirements Document

## Introduction
docker-mailserver を廃止し、aramakisai.com のメール送信を委員会 Google Workspace（Business Standard）へ寄せる。CMS など自動送信の差出人 noreply@aramakisai.com は Workspace の SMTP リレー経由で送り、送信ドメイン認証（SPF・DKIM・DMARC）を通る状態を保つ。aramakisai.com 宛ての受信は委員会 Workspace で postmaster@ 等の管理用アドレスだけを受ける。docker-mailserver 前提のメール関連 DNS とレポート先を整理し、メールサーバーのデータは移行せず破棄する。

## Project Description (Input)
インフラ簡略化の一部。Hetzner・K3s を廃止し、Zitadel・docker-mailserver・CloudNativePG・CMS の Docker ホスティングを外部サービスへ移す。目的は、他の人が運用できる基盤、統合された監視、統合されたダッシュボードでのアプリ管理、簡単な引き継ぎ、Web サイトだけを考えればよい環境。期限は 2027-03-31。GCP を採用（asia-northeast1）。公開 Web サイト（Next.js on Cloudflare Workers）と DNS は Cloudflare のまま。CDN（Cloudflare プロキシ）を使わない判断はしない。GCP リソースは既存 aramakisai-infra の Terraform（HCP Terraform）で管理。CMS の GCP 移行は 2027 年度の年度切替より先に行う。

## S-3 mail-workspace-migration（aramakisai-infra）
docker-mailserver を廃止し、メールを委員会 Google Workspace（Business Standard）へ寄せる。
- 委員の個人用 @aramakisai.com メールボックスは作らない（個人の連絡は大学アドレス）
- noreply: ライセンスユーザーのエイリアス noreply@aramakisai.com から SMTP リレー（smtp-relay.gmail.com、SMTP 認証、認証情報は Secret Manager）。SMTP リレーは Business Standard で利用可
- 切替順序: noreply をリレーに向ける前に SPF（include:_spf.google.com）と Google の DKIM を設定する（現行 SPF は mx -all、DMARC は p=reject）
- CMS の SMTP 設定（payload.config.ts の直書き）をリレー向けに改修
- 部署のアドレス（現行は個人メールボックスで SMTP 認証し From を ML にして送信）からの送信方法: 未決定
- メール関連 DNS（MX・DKIM・SRV・autoconfig 等）と DMARC/TLS-RPT のレポート先の整理
- 旧データ（メールサーバーのメール）は破棄
- 既存の考慮漏れ指摘: G-3、G-4、G-14

## Boundary Context
- **In scope**: noreply@aramakisai.com の SMTP リレー化、SPF と Google の DKIM の設定、MX の委員会 Workspace への付け替えと管理用アドレス（postmaster@・abuse@ 等）のエイリアス化、Zitadel・Vaultwarden のメール送信の停止、CMS の SMTP 設定のリレー向け改修と本番 CMS（Cloud Run の `cms-prod`）への設定の受け渡し、メール関連 DNS と DMARC・TLS-RPT のレポート先の整理、docker-mailserver の廃止とメールデータの破棄
- **Out of scope**: 委員の個人用 @aramakisai.com メールボックス（作らない）、部署の連絡（大学の Google Workspace に相乗りする。pr@ 等の @aramakisai.com の部署アドレスは作らず、転送もしない）、Hetzner・K3s・Zitadel・Vaultwarden 等の撤去（S-6 legacy-infra-decommission）、Healthchecks.io 等の監視の移行（S-5 cloud-monitoring-migration）
- **Adjacent expectations**:
  - gcp-cms-platform の本番切替時点の `cms-prod` は既存の docker-mailserver で送信し、本 spec が SMTP リレーへ切り替える。ステージングの CMS には SMTP の値を渡さない（gcp-cms-platform の決定）
  - 現行の docker-mailserver の noreply は CMS 以外（Zitadel・Vaultwarden）の送信にも使われている。両者はリレーへ切り替えずメール送信を止める。Zitadel は google-login-rbac、Vaultwarden は S-6 で撤去されるまでの間、パスワードリセット・招待等のメールを送らない
  - ops-reports@ 宛てのレポートを ops-dashboard が取り込む仕組みは docker-mailserver の廃止とともに止まる（ops-dashboard の撤去は S-6）
- **Dependencies**: gcp-cms-platform で作成済みの `cms-prod` と Secret Manager の器。gcp-cms-platform の完了は待たない

## Requirements

### Requirement 1: 送信ドメイン認証の事前設定
**Objective:** As a インフラ担当者, I want noreply をリレーに向ける前に Google からの送信を SPF と DKIM で認証できる状態にしたい, so that DMARC（p=reject）で noreply のメールが拒否されない

#### Acceptance Criteria
1. The aramakisai.com の SPF レコード shall Google Workspace の送信元（`include:_spf.google.com`）を許可する
2. The aramakisai.com の DNS shall Google Workspace が署名に使う DKIM 公開鍵を公開する
3. The Google Workspace shall aramakisai.com を差出人とするメールに aramakisai.com の DKIM 署名を付ける
4. If SPF の Google 許可または Google の DKIM 公開鍵が DNS に公開されていない, then インフラ担当者 shall noreply の送信をリレーへ切り替えない
5. The メール関連 DNS レコード shall aramakisai-infra の Terraform で管理される

### Requirement 2: noreply の SMTP リレー送信
**Objective:** As a 委員会, I want noreply@aramakisai.com からのメールを Workspace の SMTP リレーで送りたい, so that docker-mailserver なしで自動送信を続けられる

#### Acceptance Criteria
1. The noreply@aramakisai.com shall Workspace のライセンスユーザーのエイリアスとして存在する
2. When 送信元システムが noreply@aramakisai.com を差出人として送信する, the 送信元システム shall smtp-relay.gmail.com へ SMTP 認証付きで接続する
3. The SMTP リレーの認証情報 shall GCP Secret Manager に保存され、リポジトリとログに値が出ない
4. When noreply@aramakisai.com からリレー経由で外部宛に送信する, the 受信側 shall DMARC 判定を pass とする

### Requirement 3: CMS の SMTP 設定のリレー対応
**Objective:** As a 委員会の CMS 利用者, I want 招待メールが Cloud Run 上の本番 CMS から届くようにしたい, so that gcp-cms-platform の本番切替後も招待が止まらない

#### Acceptance Criteria
1. The CMS shall SMTP の接続先・ポート・認証ユーザーをソースに直書きせず、実行環境の設定から読み、TLS の検証名を接続先と別の値に固定しない
2. The CMS shall 差出人を noreply@aramakisai.com、差出人名を現行の「荒牧祭実行委員会広報部」のまま送信する
3. The `cms-prod` shall SMTP リレーへの接続に必要な設定と Secret Manager の認証情報を受け取る
4. When `cms-prod` でユーザーを招待する, the CMS shall 招待メールを SMTP リレー経由で送信する
5. While 本番（`NODE_ENV=production`）で SMTP の接続先が未設定である, the CMS shall 招待メールを送信失敗として扱う

### Requirement 4: docker-mailserver の廃止とデータの破棄
**Objective:** As a インフラ担当者, I want docker-mailserver を廃止したい, so that メールサーバーの運用をなくす

#### Acceptance Criteria
1. When docker-mailserver を停止する, the noreply を差出人とする送信元システム shall すでに SMTP リレー経由で送信している、またはメール送信を停止済みである
2. When docker-mailserver を停止する, the Zitadel と Vaultwarden shall SMTP の送信設定を持たない
3. The docker-mailserver のメールデータ shall Workspace へ移行されずに破棄される
4. When docker-mailserver を廃止した, the aramakisai-infra shall docker-mailserver とその付随物（Webmail 等）の定義を持たない

### Requirement 5: メール関連 DNS とレポート先の整理
**Objective:** As a インフラ担当者, I want docker-mailserver 前提の DNS とレポート先を整理したい, so that 廃止したサーバーを指すレコードや受け手のないレポート先が残らない

#### Acceptance Criteria
1. When docker-mailserver を廃止した, the aramakisai.com の DNS shall docker-mailserver を指すレコード（MX・mail・DKIM（`mail._domainkey`）・SRV・autoconfig・autodiscover・webmail 等）を残さない
2. When docker-mailserver を廃止した, the aramakisai.com の SPF レコード shall docker-mailserver（`mx`）を送信元として許可しない
3. The DMARC と TLS-RPT のレポート先（rua・ruf）shall 廃止後も委員会 Workspace で受信できるアドレスを指す
4. The 逆引き（rDNS）設定 shall 廃止したサーバーのために残されない

### Requirement 6: aramakisai.com 宛ての受信
**Objective:** As a インフラ担当者, I want aramakisai.com 宛ての管理用アドレスを委員会 Workspace で受けたい, so that DMARC・TLS-RPT のレポートや bounce、postmaster@ 宛ての連絡を docker-mailserver なしで受け取れる

#### Acceptance Criteria
1. The aramakisai.com の MX shall 委員会 Google Workspace の受信サーバーを指す
2. The postmaster@aramakisai.com と abuse@aramakisai.com shall 委員会 Workspace のライセンスユーザーのエイリアスとして受信できる
3. The 委員会 Workspace shall 部署アドレス（pr@・planning@ 等）と委員の個人用アドレスを作らない
4. If MX が委員会 Workspace を指していない, then インフラ担当者 shall docker-mailserver を指す MX を削除しない
