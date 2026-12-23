#!/usr/bin/env bash
# 백업 파일을 새 데이터베이스에 복구한다. 이미 있는 데이터베이스는 고치거나 지우지 않는다.
# 사용법: bash restore.sh <설정 파일> <백업 파일> [새 데이터베이스 이름]
set -euo pipefail

CONF="${1:-}"
DUMP="${2:-}"
if [ ! -f "$CONF" ] || [ ! -f "$DUMP" ]; then
  echo "사용법: bash restore.sh <설정 파일> <백업 파일> [새 데이터베이스 이름]" >&2
  echo "Usage: bash restore.sh <settings file> <backup file> [new database name]" >&2
  exit 2
fi
# shellcheck source=/dev/null
. "$CONF"
# 메시지 언어. 설정 파일의 MSG_LANG 이 en 이면 영어, 없거나 ko 면 한국어로 보여 준다. t "한국어" "English"
MSG_LANG="${MSG_LANG:-ko}"
t() { if [ "$MSG_LANG" = "en" ]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }
: "${DB_NAME:?$(t "설정 파일에 DB_NAME 이 없습니다" "DB_NAME is missing from the settings file")}"
TARGET="${3:-restore_check_$(date +%Y%m%d_%H%M%S)}"
[[ "$TARGET" =~ ^[a-z_][a-z0-9_]{0,62}$ ]] || { echo "$(t "새 데이터베이스 이름은 영문 소문자 · 숫자 · _ 만 쓸 수 있습니다" "the new database name may only contain lowercase letters, digits and _")" >&2; exit 2; }
[ "$TARGET" != "$DB_NAME" ] || { echo "$(t "중단: 원본 데이터베이스에는 복구하지 않습니다" "Stopped: this does not restore into the original database")" >&2; exit 1; }
if [ -n "${PG_BIN:-}" ]; then PATH="$PG_BIN:$PATH"; fi
# 비밀번호는 설정 파일과 같은 폴더의 .pgpass 에서 읽는다. 없으면 PostgreSQL 의 기본 위치(~/.pgpass)를 쓴다.
PGPASS="$(dirname "$(realpath "$CONF")")/.pgpass"
if [ -f "$PGPASS" ]; then export PGPASSFILE="$PGPASS"; fi
if [ -n "${DB_HOST:-}" ]; then export PGHOST="$DB_HOST"; fi
if [ -n "${DB_PORT:-}" ]; then export PGPORT="$DB_PORT"; fi
# 서비스 계정에는 보통 데이터베이스를 만들 권한이 없다. 권한이 있는 계정을 RESTORE_USER 로 따로 적을 수 있다.
RESTORE_USER="${RESTORE_USER:-${DB_USER:-}}"
if [ -n "$RESTORE_USER" ]; then export PGUSER="$RESTORE_USER"; fi

# 원본 데이터베이스의 인코딩과 로캘을 백업 파일에서 읽는다.
# 서버 기본값으로 만들면 기본 인코딩에 없는 글자(한글 등)를 복구하지 못한다.
# -f - 는 PostgreSQL 11 이하에서 "-" 라는 파일을 만들므로 /dev/stdout 으로 적는다.
OPTIONS="$(pg_restore -C -s -f /dev/stdout "$DUMP" | sed -n 's/^CREATE DATABASE .* WITH TEMPLATE = template0 \(ENCODING = .*\);$/\1/p')"
OPTIONS="${OPTIONS%%$'\n'*}"
OPTIONS="${OPTIONS%% TABLESPACE = *}"
if [ -z "$OPTIONS" ]; then
  echo "FAIL $(t "백업 파일에서 원본의 인코딩을 읽지 못했습니다: $DUMP. 아무것도 만들지 않았습니다." "could not read the encoding of the original from the backup file: $DUMP. Nothing was created.")" >&2
  exit 1
fi

# 서비스 계정(DB_USER)이 복구한 데이터베이스를 그대로 쓸 수 있도록 소유자를 정한다.
# - superuser 로 복구 : 백업에 적힌 소유자를 그대로 살린다. 이 서버에 없는 계정이 있으면 살리지 못한다.
# - 그 밖의 계정      : DB_USER 로 전환해서(SET ROLE) 복구해, 모두 DB_USER 소유가 된다.
ask() { psql -w -X -q -At -v ON_ERROR_STOP=1 -v u="${DB_USER:-}" -d postgres; }
OWNER=""; ROLE=""; NOTE=""; ARGS=(--no-owner)
INFO="$(ask <<< "SELECT rolsuper, current_setting('server_version_num')::int >= 160000 FROM pg_roles WHERE rolname = current_user;")" \
  || { echo "FAIL $(t "데이터베이스 서버에 접속하지 못했습니다. 아무것도 만들지 않았습니다." "could not connect to the database server. Nothing was created.")" >&2; exit 1; }
HAS_USER="$(ask <<< "SELECT 1 FROM pg_roles WHERE rolname = :'u';")"
if [ "${INFO%|*}" = "t" ]; then
  if [ -n "$HAS_USER" ]; then OWNER="$DB_USER"; fi
  MISSING=""
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    if [ -z "$(psql -w -X -q -At -v n="$name" -d postgres <<< "SELECT to_regrole(:'n');")" ]; then MISSING="$MISSING $name"; fi
  done <<< "$(pg_restore -s -f /dev/stdout "$DUMP" | sed -n 's/^ALTER .* OWNER TO \(.*\);$/\1/p' | sort -u)"
  if [ -z "$MISSING" ]; then ARGS=(); else NOTE="$(t "이 서버에 없는 계정이 있어 원래 소유자를 살리지 못했습니다" "The original owners could not be kept because these accounts are not on this server"):$MISSING"; fi
elif [ -n "${DB_USER:-}" ] && [ "$RESTORE_USER" != "$DB_USER" ]; then
  # PostgreSQL 16 부터는 구성원이어도 SET 권한이 있어야 전환할 수 있다.
  if [ "${INFO#*|}" = "t" ]; then PRIV="SET"; else PRIV="MEMBER"; fi
  if [ -z "$HAS_USER" ]; then
    NOTE="$(t "이 서버에 $DB_USER 계정이 없습니다" "This server has no account $DB_USER")"
  elif [ "$(ask <<< "SELECT pg_has_role(:'u', '$PRIV');")" = "t" ]; then
    OWNER="$DB_USER"; ROLE="$DB_USER"; ARGS+=(--role="$DB_USER")
  else
    NOTE="$(t "$RESTORE_USER 계정이 $DB_USER 계정으로 전환할 권한이 없습니다. create-restore-user.sh 를 다시 실행하세요" "$RESTORE_USER does not have the privilege to switch to $DB_USER. Run create-restore-user.sh again")"
  fi
fi

# superuser 만 만들 수 있는 것이 백업에 있으면 미리 알린다.
# RDS 같은 관리형 데이터베이스의 관리자 계정은 superuser 가 아니어도 만들 수 있는 것이 있으므로 멈추지는 않는다.
NEED_SUPER=""
if [ "${INFO%|*}" != "t" ]; then
  SUPER_EXT="$(ask <<< "SELECT name FROM pg_available_extensions a JOIN pg_available_extension_versions v USING (name) WHERE v.version = a.default_version AND v.superuser AND NOT v.trusted;")"
  while IFS= read -r name; do
    if [ -n "$name" ] && grep -qxF -- "$name" <<< "$SUPER_EXT"; then NEED_SUPER="$NEED_SUPER, $(t "확장" "extension") $name"; fi
  done <<< "$(pg_restore -l "$DUMP" | sed -n 's/^[0-9]*; [0-9]* [0-9]* EXTENSION - \([^ ]*\) *$/\1/p')"
  while IFS= read -r name; do
    if [ -n "$name" ]; then NEED_SUPER="$NEED_SUPER, publication $name"; fi
  done <<< "$(pg_restore -s -f /dev/stdout "$DUMP" | sed -n -e 's/^CREATE PUBLICATION \(.*\) FOR ALL .*WITH (publish.*/\1/p' -e 's/^ALTER PUBLICATION \(.*\) ADD TABLES IN SCHEMA .*;$/\1/p' | sort -u)"
  if pg_restore -l "$DUMP" | grep -E '^[0-9]+; [0-9]+ [0-9]+ EVENT TRIGGER ' > /dev/null; then NEED_SUPER="$NEED_SUPER, $(t "이벤트 트리거" "event trigger")"; fi
  NEED_SUPER="${NEED_SUPER#, }"
  if [ -n "$NEED_SUPER" ]; then echo "WARN $(t "관리자(superuser)만 만들 수 있는 것이 백업에 있어 복구가 실패할 수 있습니다" "the restore may fail because the backup contains things only a superuser can create"): $NEED_SUPER" >&2; fi
fi

# 같은 이름이 이미 있으면 CREATE DATABASE 가 실패하고 여기서 멈춘다.
if ! psql -w -X -q -v ON_ERROR_STOP=1 -v o="$OWNER" -d postgres <<< "CREATE DATABASE \"$TARGET\" WITH ${OWNER:+OWNER = :\"o\" }TEMPLATE = template0 $OPTIONS;"; then
  echo "FAIL $(t "새 데이터베이스를 만들지 못했습니다. 권한 문제라면 create-restore-user.sh 로 복구용 계정을 만드세요." "could not create the new database. If it is a privilege problem, create a restore account with create-restore-user.sh.")" >&2
  exit 1
fi
echo "$(t "새 데이터베이스를 만들었습니다" "Created a new database"): $TARGET ($OPTIONS)"
if ! pg_restore -w --exit-on-error --no-acl ${ARGS[@]+"${ARGS[@]}"} -d "$TARGET" "$DUMP"; then
  echo "FAIL $(t "복구하지 못했습니다. 만들다 만 데이터베이스 $TARGET 이 남아 있습니다." "the restore did not work. The half-made database $TARGET is still there.")" >&2
  if [ -n "$NEED_SUPER" ]; then echo "     $(t "관리자(superuser) 계정이 필요할 수 있습니다" "A superuser account may be needed"): $NEED_SUPER" >&2; fi
  exit 1
fi

# 테이블마다 "이름<탭>행 수"를 출력한다. 데이터는 읽기만 한다. 구조를 바꾸는 작업이 테이블을 잡고 있으면 10초만 기다린다.
count_rows() {
  psql -w -X -q -v ON_ERROR_STOP=1 -v r="$2" -d "$1" -At -F $'\t' <<'SQL'
SET default_transaction_read_only = on;
SET lock_timeout = '10s';
SELECT format('SET ROLE %I', :'r') WHERE :'r' <> ''
\gexec
SELECT format('SELECT %L, count(*) FROM %I.%I', schemaname || '.' || tablename, schemaname, tablename)
FROM pg_tables WHERE schemaname NOT IN ('pg_catalog', 'information_schema')
ORDER BY schemaname, tablename
\gexec
SQL
}
RESTORED="$(count_rows "$TARGET" "${ROLE:-$RESTORE_USER}")"
# 원본은 서비스 계정으로 센다. 다른 서버에 복구했으면 원본이 없을 수 있으므로, 세지 못해도 복구는 성공이다.
if ORIGINAL="$(PGUSER="${DB_USER:-${PGUSER:-$(id -un)}}" count_rows "$DB_NAME" "" 2>&1)"; then
  echo "OK $(t "복구했습니다. 테이블별 데이터 수 (복구한 것 / 지금 원본):" "restored. Rows per table (restored / original now):")"
  COMPARED="$(awk -F '\t' -v en="$([ "$MSG_LANG" != "en" ] || echo 1)" '
    BEGIN { none = en ? "none" : "없음"; mark = en ? "  <- differs" : "  <- 다름" }
    NR == FNR { if (NF == 2) { now[$1] = $2 }; next }    # 탭이 없는 줄은 서버의 경고다
    NF == 2 { all++; seen[$1] = 1; o = ($1 in now) ? now[$1] : none; d = (o != $2); diff += d
              print "  " $1 " : " $2 " / " o (d ? mark : "") }
    END { for (t in now) if (!(t in seen)) { all++; diff++; print "  " t " : " none " / " now[t] mark }
          if (all == 0) print en ? "there are no tables" : "테이블이 없습니다"
          else if (diff == 0) print en ? "all tables match the original (" all ")" : "테이블 " all "개 모두 원본과 같음"
          else print en ? diff " of " all " tables differ (changes made to the original after the backup can cause this)" : "테이블 " all "개 중 " diff "개가 다름 (백업 뒤에 원본이 바뀐 만큼은 다를 수 있습니다)" }
  ' <(printf '%s\n' "$ORIGINAL") <(printf '%s\n' "$RESTORED"))"
  sed '$d' <<< "$COMPARED"
  COMPARED="${COMPARED##*$'\n'}"
else
  echo "OK $(t "복구했습니다. 테이블별 데이터 수:" "restored. Rows per table:")"
  awk -F '\t' 'NF == 2 { print "  " $1 " : " $2 }' <<< "$RESTORED"
  COMPARED="$(t "하지 못함" "not done") ($(awk '!/\t/ && NF { print; exit }' <<< "$ORIGINAL"))"
fi

# 어디에 복구했는지 사용자가 바로 볼 수 있게 마지막에 정리해 보여 준다.
echo
t "[복구 결과]" "[Restore result]"; echo
ME="${PGUSER:-$(t "지금 계정" "current account")}"
echo "  $(t "백업 파일 :" "Backup file :") $(realpath "$DUMP")"
echo "  $(t "복구한 곳 : 새 데이터베이스" "Restored to : new database") $TARGET (${PGHOST:-$(t "이 서버" "this server")}:${PGPORT:-5432})"
if [ -n "$NOTE" ]; then
  echo "  $(t "소유자    : $ME (데이터 확인용입니다. ${DB_USER:-서비스} 계정으로는 테이블을 읽지 못할 수 있습니다)" "Owner       : $ME (for checking data only. ${DB_USER:-The service account} may not be able to read the tables)")"
  echo "              $NOTE"
elif [ "${#ARGS[@]}" -eq 0 ]; then
  echo "  $(t "소유자    : 원본과 같음" "Owner       : same as the original")"
else
  echo "  $(t "소유자    :" "Owner       :") ${OWNER:-$ME}"
fi
echo "  $(t "행 수 비교 :" "Row counts  :") $COMPARED"
echo "  $(t "원본      : $DB_NAME (바꾸지 않았습니다)" "Original    : $DB_NAME (not changed)")"
echo "  $(t "열어 보기 :" "Open it     :") ${PGPASSFILE:+PGPASSFILE=$PGPASSFILE }psql${PGHOST:+ -h $PGHOST}${PGPORT:+ -p $PGPORT}${PGUSER:+ -U ${ROLE:-$PGUSER}} -d $TARGET"
