-- payload_refresh に復元した本番データの users をマスクする。
--   psql -1 -q -v ON_ERROR_STOP=1 -d payload_refresh -f mask.sql
-- 単一トランザクションで実行し、列検査に落ちれば何も変更しない。
-- ログに件数や値を出さないため -q で実行する (公開リポジトリの Actions ログ)。

DO $$
DECLARE
  -- Payload の users コレクションの現行の列。列が増えたらマスク要否を判断してここへ足す
  expected text[] := ARRAY[
    'id', 'authentik_sub', 'google_sub', 'role', 'invite_status', 'invite_sent_at', 'invite_error',
    'invite_claimed_job', 'activated_at', 'updated_at', 'created_at', 'email',
    'reset_password_token', 'reset_password_expiration', 'salt', 'hash',
    'login_attempts', 'lock_until'
  ];
  unknown_cols text;
BEGIN
  SELECT string_agg(column_name, ', ' ORDER BY column_name) INTO unknown_cols
  FROM information_schema.columns
  WHERE table_schema = 'public' AND table_name = 'users' AND column_name <> ALL (expected);

  IF unknown_cols IS NOT NULL THEN
    RAISE EXCEPTION 'users に未知の列があるためマスクを中止する (mask.sql の期待列とマスク対象を更新する): %', unknown_cols;
  END IF;
END
$$;

UPDATE public.users SET
  email = 'user-' || id || '@aramakisai.invalid',
  hash = NULL,
  salt = NULL,
  reset_password_token = NULL,
  reset_password_expiration = NULL,
  authentik_sub = NULL,
  google_sub = NULL,
  invite_error = NULL;

TRUNCATE public.users_sessions;
