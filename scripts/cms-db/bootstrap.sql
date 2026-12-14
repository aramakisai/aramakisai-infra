-- データベースごとに 1 回、運用者が connect.sh 経由で実行する。再実行しても同じ状態に収束する。
--   scripts/cms-db/connect.sh postgres -v db=payload -v owner=<owner ロール> \
--     -v connect_roles=<ロール>,<ロール>,... -f scripts/cms-db/bootstrap.sql
-- 接続先は対象 DB の CONNECT 整理に巻き込まれない postgres DB にする。
-- IAM DB ユーザー名は `@` や `.` を含むため、すべて識別子としてクォートして展開する。
-- テーブル・シーケンスの GRANT は毎デプロイの migrate ジョブが行う。
\set ON_ERROR_STOP on

ALTER DATABASE :"db" OWNER TO :"owner";
REVOKE CONNECT, TEMPORARY ON DATABASE :"db" FROM PUBLIC;

-- connect_roles はカンマ区切り
SELECT format('GRANT CONNECT ON DATABASE %I TO %I', :'db', r)
FROM unnest(string_to_array(:'connect_roles', ',')) AS r
\gexec
