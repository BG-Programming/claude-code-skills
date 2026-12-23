#!/usr/bin/env bash
# 백업 파일을 새 데이터베이스에 복구한다. 이미 있는 데이터베이스는 고치거나 지우지 않는다.
# 사용법: bash restore.sh <설정 파일> <백업 파일> [새 데이터베이스 이름]
set -euo pipefail

CONF="${1:-}"
DUMP="${2:-}"
if [ ! -f "$CONF" ] || [ ! -f "$DUMP" ]; then
  echo "사용법: bash restore.sh <설정 파일> <백업 파일> [새 데이터베이스 이름]" >&2
  exit 2
fi
# shellcheck source=/dev/null
. "$CONF"
: "${DB_NAME:?설정 파일에 DB_NAME 이 없습니다}"
TARGET="${3:-restore_check_$(date +%Y%m%d_%H%M%S)}"
[[ "$TARGET" =~ ^[a-z_][a-z0-9_]{0,62}$ ]] || { echo "새 데이터베이스 이름은 영문 소문자 · 숫자 · _ 만 쓸 수 있습니다" >&2; exit 2; }
[ "$TARGET" != "$DB_NAME" ] || { echo "중단: 원본 데이터베이스에는 복구하지 않습니다" >&2; exit 1; }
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
  echo "FAIL 백업 파일에서 원본의 인코딩을 읽지 못했습니다: $DUMP. 아무것도 만들지 않았습니다." >&2
  exit 1
fi

# 서비스 계정(DB_USER)이 복구한 데이터베이스를 그대로 쓸 수 있도록 소유자를 정한다.
# - superuser 로 복구 : 백업에 적힌 소유자를 그대로 살린다. 이 서버에 없는 계정이 있으면 살리지 못한다.
# - 그 밖의 계정      : DB_USER 로 전환해서(SET ROLE) 복구해, 모두 DB_USER 소유가 된다.
ask() { psql -w -X -q -At -v ON_ERROR_STOP=1 -v u="${DB_USER:-}" -d postgres; }
OWNER=""; ROLE=""; NOTE=""; ARGS=(--no-owner)
INFO="$(ask <<< "SELECT rolsuper, current_setting('server_version_num')::int >= 160000 FROM pg_roles WHERE rolname = current_user;")" \
  || { echo "FAIL 데이터베이스 서버에 접속하지 못했습니다. 아무것도 만들지 않았습니다." >&2; exit 1; }
HAS_USER="$(ask <<< "SELECT 1 FROM pg_roles WHERE rolname = :'u';")"
if [ "${INFO%|*}" = "t" ]; then
  if [ -n "$HAS_USER" ]; then OWNER="$DB_USER"; fi
  MISSING=""
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    if [ -z "$(psql -w -X -q -At -v n="$name" -d postgres <<< "SELECT to_regrole(:'n');")" ]; then MISSING="$MISSING $name"; fi
  done <<< "$(pg_restore -s -f /dev/stdout "$DUMP" | sed -n 's/^ALTER .* OWNER TO \(.*\);$/\1/p' | sort -u)"
  if [ -z "$MISSING" ]; then ARGS=(); else NOTE="이 서버에 없는 계정이 있어 원래 소유자를 살리지 못했습니다:$MISSING"; fi
elif [ -n "${DB_USER:-}" ] && [ "$RESTORE_USER" != "$DB_USER" ]; then
  # PostgreSQL 16 부터는 구성원이어도 SET 권한이 있어야 전환할 수 있다.
  if [ "${INFO#*|}" = "t" ]; then PRIV="SET"; else PRIV="MEMBER"; fi
  if [ -z "$HAS_USER" ]; then
    NOTE="이 서버에 $DB_USER 계정이 없습니다"
  elif [ "$(ask <<< "SELECT pg_has_role(:'u', '$PRIV');")" = "t" ]; then
    OWNER="$DB_USER"; ROLE="$DB_USER"; ARGS+=(--role="$DB_USER")
  else
    NOTE="$RESTORE_USER 계정이 $DB_USER 계정으로 전환할 권한이 없습니다. create-restore-user.sh 를 다시 실행하세요"
  fi
fi

# superuser 만 만들 수 있는 것이 백업에 있으면 미리 알린다.
# RDS 같은 관리형 데이터베이스의 관리자 계정은 superuser 가 아니어도 만들 수 있는 것이 있으므로 멈추지는 않는다.
NEED_SUPER=""
if [ "${INFO%|*}" != "t" ]; then
  SUPER_EXT="$(ask <<< "SELECT name FROM pg_available_extensions a JOIN pg_available_extension_versions v USING (name) WHERE v.version = a.default_version AND v.superuser AND NOT v.trusted;")"
  while IFS= read -r name; do
    if [ -n "$name" ] && grep -qxF -- "$name" <<< "$SUPER_EXT"; then NEED_SUPER="$NEED_SUPER, 확장 $name"; fi
  done <<< "$(pg_restore -l "$DUMP" | sed -n 's/^[0-9]*; [0-9]* [0-9]* EXTENSION - \([^ ]*\) *$/\1/p')"
  while IFS= read -r name; do
    if [ -n "$name" ]; then NEED_SUPER="$NEED_SUPER, publication $name"; fi
  done <<< "$(pg_restore -s -f /dev/stdout "$DUMP" | sed -n -e 's/^CREATE PUBLICATION \(.*\) FOR ALL .*WITH (publish.*/\1/p' -e 's/^ALTER PUBLICATION \(.*\) ADD TABLES IN SCHEMA .*;$/\1/p' | sort -u)"
  if pg_restore -l "$DUMP" | grep -E '^[0-9]+; [0-9]+ [0-9]+ EVENT TRIGGER ' > /dev/null; then NEED_SUPER="$NEED_SUPER, 이벤트 트리거"; fi
  NEED_SUPER="${NEED_SUPER#, }"
  if [ -n "$NEED_SUPER" ]; then echo "WARN 관리자(superuser)만 만들 수 있는 것이 백업에 있어 복구가 실패할 수 있습니다: $NEED_SUPER" >&2; fi
fi

# 같은 이름이 이미 있으면 CREATE DATABASE 가 실패하고 여기서 멈춘다.
if ! psql -w -X -q -v ON_ERROR_STOP=1 -v o="$OWNER" -d postgres <<< "CREATE DATABASE \"$TARGET\" WITH ${OWNER:+OWNER = :\"o\" }TEMPLATE = template0 $OPTIONS;"; then
  echo "FAIL 새 데이터베이스를 만들지 못했습니다. 권한 문제라면 create-restore-user.sh 로 복구용 계정을 만드세요." >&2
  exit 1
fi
echo "새 데이터베이스를 만들었습니다: $TARGET ($OPTIONS)"
if ! pg_restore -w --exit-on-error --no-acl ${ARGS[@]+"${ARGS[@]}"} -d "$TARGET" "$DUMP"; then
  echo "FAIL 복구하지 못했습니다. 만들다 만 데이터베이스 $TARGET 이 남아 있습니다." >&2
  if [ -n "$NEED_SUPER" ]; then echo "     관리자(superuser) 계정이 필요할 수 있습니다: $NEED_SUPER" >&2; fi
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
  echo "OK 복구했습니다. 테이블별 데이터 수 (복구한 것 / 지금 원본):"
  COMPARED="$(awk -F '\t' '
    NR == FNR { if (NF == 2) { now[$1] = $2 }; next }    # 탭이 없는 줄은 서버의 경고다
    NF == 2 { all++; seen[$1] = 1; o = ($1 in now) ? now[$1] : "없음"; d = (o != $2); diff += d
              print "  " $1 " : " $2 " / " o (d ? "  <- 다름" : "") }
    END { for (t in now) if (!(t in seen)) { all++; diff++; print "  " t " : 없음 / " now[t] "  <- 다름" }
          if (all == 0) print "테이블이 없습니다"
          else if (diff == 0) print "테이블 " all "개 모두 원본과 같음"
          else print "테이블 " all "개 중 " diff "개가 다름 (백업 뒤에 원본이 바뀐 만큼은 다를 수 있습니다)" }
  ' <(printf '%s\n' "$ORIGINAL") <(printf '%s\n' "$RESTORED"))"
  sed '$d' <<< "$COMPARED"
  COMPARED="${COMPARED##*$'\n'}"
else
  echo "OK 복구했습니다. 테이블별 데이터 수:"
  awk -F '\t' 'NF == 2 { print "  " $1 " : " $2 }' <<< "$RESTORED"
  COMPARED="하지 못함 ($(awk '!/\t/ && NF { print; exit }' <<< "$ORIGINAL"))"
fi

# 어디에 복구했는지 사용자가 바로 볼 수 있게 마지막에 정리해 보여 준다.
echo
echo "[복구 결과]"
echo "  백업 파일 : $(realpath "$DUMP")"
echo "  복구한 곳 : 새 데이터베이스 $TARGET (${PGHOST:-이 서버}:${PGPORT:-5432})"
if [ -n "$NOTE" ]; then
  echo "  소유자    : ${PGUSER:-지금 계정} (데이터 확인용입니다. ${DB_USER:-서비스} 계정으로는 테이블을 읽지 못할 수 있습니다)"
  echo "              $NOTE"
elif [ "${#ARGS[@]}" -eq 0 ]; then
  echo "  소유자    : 원본과 같음"
else
  echo "  소유자    : ${OWNER:-${PGUSER:-지금 계정}}"
fi
echo "  행 수 비교 : $COMPARED"
echo "  원본      : $DB_NAME (바꾸지 않았습니다)"
echo "  열어 보기 : ${PGPASSFILE:+PGPASSFILE=$PGPASSFILE }psql${PGHOST:+ -h $PGHOST}${PGPORT:+ -p $PGPORT}${PGUSER:+ -U ${ROLE:-$PGUSER}} -d $TARGET"
