#!/usr/bin/env bash
# 복구할 때만 쓰는 계정 restore_user 를 만든다. 새 데이터베이스를 만들 권한과 DB_USER 로 전환할 권한을 주고, 관리자 권한은 주지 않는다.
# 전환할 권한은 복구한 데이터베이스의 소유자를 DB_USER 로 만드는 데 쓴다. 그래야 서비스가 그대로 접속해 쓸 수 있다.
# 비밀번호는 무작위로 만들어 설정 파일과 같은 폴더의 .pgpass 에 저장하고, 설정 파일에 RESTORE_USER 를 적는다.
# 사용법: bash create-restore-user.sh <설정 파일>    (터미널에서 직접 실행한다. sudo 비밀번호를 물을 수 있다)
set -euo pipefail
umask 077

ROLE="restore_user"
CONF="${1:-}"
[ -f "$CONF" ] || { echo "사용법: bash create-restore-user.sh <설정 파일>" >&2; exit 2; }
CONF="$(realpath "$CONF")"
HERE="$(cd "$(dirname "$0")" && pwd)"
[ -f "$HERE/set-password.sh" ] || { echo "같은 폴더에 set-password.sh 가 없습니다: $HERE" >&2; exit 2; }
# shellcheck source=/dev/null
. "$CONF"
: "${DB_NAME:?설정 파일에 DB_NAME 이 없습니다}"
: "${DB_USER:?설정 파일에 DB_USER 가 없습니다}"
if [ -n "${RESTORE_USER:-}" ] && [ "$RESTORE_USER" != "$ROLE" ]; then
  echo "이미 복구용 계정이 정해져 있습니다: $RESTORE_USER ($CONF)"
  exit 0
fi
HOST="${DB_HOST:-}"
PORT="${DB_PORT:-5432}"
case "$HOST" in
  localhost|127.0.0.1|::1) ;;
  ""|/*) echo "중단: 설정 파일의 DB_HOST 가 localhost 일 때만 쓸 수 있습니다" >&2; exit 2 ;;
  *) echo "중단: 데이터베이스가 다른 서버($HOST)에 있습니다. 그 서버의 관리자 계정을 RESTORE_USER 로 쓰세요" >&2; exit 2 ;;
esac
if [ -n "${PG_BIN:-}" ]; then PATH="$PG_BIN:$PATH"; fi
# 비밀번호는 설정 파일과 같은 폴더의 .pgpass 에서 읽는다. 없으면 PostgreSQL 의 기본 위치(~/.pgpass)를 쓴다.
PGPASS="$(dirname "$(realpath "$CONF")")/.pgpass"
if [ -f "$PGPASS" ]; then export PGPASSFILE="$PGPASS"; fi
PSQL="$(command -v psql)" || { echo "psql 이 없습니다" >&2; exit 2; }

# postgres 사용자는 지금 폴더를 읽지 못할 수 있으므로 / 에서 실행한다.
admin() { (cd / && sudo -u postgres "$PSQL" -X -q -At -v ON_ERROR_STOP=1 -p "$PORT" -d postgres "$@"); }
# 계정이 새 데이터베이스를 만들 수 있으면 t 를 출력한다. 비밀번호는 .pgpass 에서 읽는다.
can_create() {
  "$PSQL" -w -X -q -At -h "$HOST" -p "$PORT" -U "$1" -d "$2" \
    -c "SELECT rolcreatedb OR rolsuper FROM pg_roles WHERE rolname = current_user" 2>/dev/null || true
}
# restore_user 가 DB_USER 로 전환할 수 있으면 t 를 출력한다. PostgreSQL 16 부터는 SET 권한이 따로 있다.
can_switch() {
  "$PSQL" -w -X -q -At -v u="$DB_USER" -h "$HOST" -p "$PORT" -U "$ROLE" -d postgres 2>/dev/null <<'SQL' || true
SELECT pg_has_role(:'u', CASE WHEN current_setting('server_version_num')::int >= 160000 THEN 'SET' ELSE 'MEMBER' END);
SQL
}
# INHERIT FALSE : 평소에는 DB_USER 의 권한을 쓰지 않고, 복구하면서 전환할 때만 쓴다.
grant_switch() {
  if [ "$(can_switch)" = "t" ]; then return 0; fi
  echo "$ROLE 계정에 $DB_USER 계정으로 전환할 권한을 줍니다. 서버의 sudo 비밀번호를 물을 수 있습니다."
  admin -v u="$DB_USER" <<SQL || true
SELECT current_setting('server_version_num')::int >= 160000 AS v16
\\gset
\\if :v16
GRANT :"u" TO $ROLE WITH INHERIT FALSE, SET TRUE;
\\else
GRANT :"u" TO $ROLE;
\\endif
SQL
  [ "$(can_switch)" = "t" ] || { echo "FAIL $DB_USER 계정으로 전환할 권한을 주지 못했습니다. 복구는 되지만 소유자가 $ROLE 이 됩니다" >&2; exit 1; }
}
write_conf() {
  if [ -n "${RESTORE_USER:-}" ]; then return 0; fi
  if [ -n "$(tail -c 1 "$CONF")" ]; then echo >> "$CONF"; fi
  echo "RESTORE_USER=\"$ROLE\"    # 복구할 때만 쓰는 계정" >> "$CONF"
}
summary() {
  echo
  echo "[복구용 계정]"
  echo "  계정      : $ROLE ($HOST:$PORT)"
  echo "  권한      : 새 데이터베이스 만들기, $DB_USER 계정으로 전환하기"
  echo "  비밀번호  : ${PGPASSFILE:-$PGPASS} 에 저장했습니다"
  echo "  설정 파일 : $CONF (RESTORE_USER 를 적었습니다)"
}

if [ "$(can_create "$DB_USER" "$DB_NAME")" = "t" ]; then
  echo "$DB_USER 계정으로 이미 복구할 수 있습니다. 복구용 계정을 만들지 않았습니다."
  exit 0
fi
# 다른 데이터베이스를 설정할 때 이미 만들었으면 그 계정을 그대로 쓴다.
if [ "$(can_create "$ROLE" postgres)" = "t" ]; then
  write_conf
  grant_switch
  summary
  exit 0
fi

command -v sudo > /dev/null || { echo "sudo 가 없습니다. 서버 관리자에게 복구용 계정을 만들어 달라고 하세요" >&2; exit 2; }
id postgres > /dev/null 2>&1 || { echo "이 서버에 postgres 사용자가 없습니다. 데이터베이스가 Docker 등에서 돌고 있는지 확인하세요" >&2; exit 2; }

echo "PostgreSQL 관리자 권한으로 $ROLE 계정을 만듭니다. 서버의 sudo 비밀번호를 물을 수 있습니다."
EXISTS="$(admin -c "SELECT 1 FROM pg_roles WHERE rolname = '$ROLE'")" || { echo "FAIL 관리자 권한으로 접속하지 못했습니다. 아무것도 바꾸지 않았습니다" >&2; exit 1; }
if [ -n "$EXISTS" ]; then
  echo "중단: $ROLE 계정이 이미 있지만 저장된 비밀번호로 쓸 수 없습니다. 계정은 바꾸지 않았습니다." >&2
  echo "비밀번호를 안다면 설정 파일에 RESTORE_USER=\"$ROLE\" 를 적고 set-password.sh --restore 로 저장하세요." >&2
  exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PASSWORD="$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n')"
[ "${#PASSWORD}" -eq 48 ] || { echo "FAIL 비밀번호를 만들지 못했습니다" >&2; exit 1; }
# 비밀번호가 명령줄과 서버 로그에 남지 않도록 표준 입력으로 보내고, 이 접속의 로그를 끈다.
# 쿼리 통계 확장(pg_stat_statements)도 문장을 그대로 저장하므로 함께 끈다. 확장이 없는 서버에서는 아무 일도 하지 않는다.
admin <<SQL
SET log_statement = 'none';
SET log_min_duration_statement = -1;
SET log_min_error_statement = 'panic';
SET pg_stat_statements.track_utility = off;
CREATE ROLE $ROLE LOGIN CREATEDB NOINHERIT PASSWORD '$PASSWORD';
SQL

# 접속을 확인한 뒤에만 설정 파일을 고친다.
{ cat "$CONF"; printf '\nRESTORE_USER="%s"\n' "$ROLE"; } > "$TMP/conf"
printf 'RESTORE_PASSWORD=%s\n' "$PASSWORD" > "$TMP/env"
if ! DB_BACKUP_PGPASS="$PGPASS" bash "$HERE/set-password.sh" --restore "$TMP/conf" "$TMP/env" RESTORE_PASSWORD; then
  if admin -c "DROP ROLE $ROLE"; then
    echo "FAIL 새 계정으로 접속하지 못해, 방금 만든 $ROLE 계정을 지웠습니다. 설정 파일은 바꾸지 않았습니다" >&2
  else
    echo "FAIL 새 계정으로 접속하지 못했습니다. 방금 만든 $ROLE 계정이 남아 있습니다. 설정 파일은 바꾸지 않았습니다" >&2
  fi
  exit 1
fi
write_conf
grant_switch
summary
