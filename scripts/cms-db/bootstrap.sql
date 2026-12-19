-- データベースごとに 1 回、運用者が connect.sh 経由で実行する。再実行しても同じ状態に収束する。
--   scripts/cms-db/connect.sh postgres -v db=payload -v owner=<owner ロール> \
--     -v connect_roles=<ロール>,<ロール>,... -v operators_group=<運用者グループ> -f scripts/cms-db/bootstrap.sql
-- 接続先は対象 DB の CONNECT 整理に巻き込まれない postgres DB にする。
-- IAM DB ユーザー名は `@` や `.` を含むため、すべて識別子としてクォートして展開する。
-- テーブル・シーケンスの GRANT は毎デプロイの migrate ジョブが行う。
\set ON_ERROR_STOP on

-- PG16 の DB owner 変更は実行ロール自身の CREATEDB を要求し継承されない。CREATEDB を持つ運用者グループのロールに切り替える
SET ROLE :"operators_group";
ALTER DATABASE :"db" OWNER TO :"owner";
REVOKE CONNECT, TEMPORARY ON DATABASE :"db" FROM PUBLIC;

-- connect_roles はカンマ区切り (前後の空白は除く)。owner と一覧以外の CONNECT は取り消す
SELECT format('REVOKE CONNECT ON DATABASE %I FROM %I', :'db', r.rolname)
FROM pg_database d
CROSS JOIN LATERAL aclexplode(d.datacl) a
JOIN pg_roles r ON r.oid = a.grantee
WHERE d.datname = :'db' AND a.privilege_type = 'CONNECT'
  AND r.rolname <> :'owner'
  AND r.rolname NOT IN (SELECT btrim(x) FROM unnest(string_to_array(:'connect_roles', ',')) AS x)
\gexec

SELECT format('GRANT CONNECT ON DATABASE %I TO %I', :'db', btrim(r))
FROM unnest(string_to_array(:'connect_roles', ',')) AS r
\gexec
