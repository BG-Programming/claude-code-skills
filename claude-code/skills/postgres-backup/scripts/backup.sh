#!/usr/bin/env bash
# PostgreSQL 데이터베이스 하나를 백업한다. 데이터베이스의 내용은 읽기만 한다.
# 사용법: bash backup.sh <설정 파일>
set -euo pipefail
umask 077

CONF="${1:-}"
if [ ! -f "$CONF" ]; then
  echo "$(date '+%F %T') FAIL 설정 파일을 찾지 못했습니다 / settings file not found: ${CONF:--}. 사용법 / Usage: bash backup.sh <설정 파일 / settings file>" >&2
  exit 2
fi
# shellcheck source=/dev/null
. "$CONF"
# 메시지 언어. 설정 파일의 MSG_LANG 이 en 이면 영어, 없거나 ko 면 한국어로 보여 준다. t "한국어" "English"
MSG_LANG="${MSG_LANG:-ko}"
t() { if [ "$MSG_LANG" = "en" ]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }

: "${DB_NAME:?$(t "설정 파일에 DB_NAME 이 없습니다" "DB_NAME is missing from the settings file")}"
: "${BACKUP_DIR:?$(t "설정 파일에 BACKUP_DIR 이 없습니다" "BACKUP_DIR is missing from the settings file")}"
KEEP_DAYS="${KEEP_DAYS:-14}"
KEEP_MIN="${KEEP_MIN:-3}"
COPY_TO="${COPY_TO:-}"
[[ "$DB_NAME" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "$(t "DB_NAME 은 영문 · 숫자 · _ · - 만 쓸 수 있습니다" "DB_NAME may only contain letters, digits, _ and -")" >&2; exit 2; }
[[ "$BACKUP_DIR" = /* ]] || { echo "$(t "BACKUP_DIR 은 / 로 시작하는 전체 경로여야 합니다" "BACKUP_DIR must be a full path starting with /")" >&2; exit 2; }
[[ "$KEEP_DAYS" =~ ^[0-9]+$ && "$KEEP_MIN" =~ ^[1-9][0-9]*$ ]] || { echo "$(t "KEEP_DAYS 는 0 이상, KEEP_MIN 은 1 이상의 숫자여야 합니다" "KEEP_DAYS must be a number of 0 or more, and KEEP_MIN 1 or more")" >&2; exit 2; }
if [ -n "${PG_BIN:-}" ]; then PATH="$PG_BIN:$PATH"; fi
# 비밀번호는 설정 파일과 같은 폴더의 .pgpass 에서 읽는다. 없으면 PostgreSQL 의 기본 위치(~/.pgpass)를 쓴다.
PGPASS="$(dirname "$(realpath "$CONF")")/.pgpass"
if [ -f "$PGPASS" ]; then export PGPASSFILE="$PGPASS"; fi
if [ -n "${DB_HOST:-}" ]; then export PGHOST="$DB_HOST"; fi
if [ -n "${DB_PORT:-}" ]; then export PGPORT="$DB_PORT"; fi
if [ -n "${DB_USER:-}" ]; then export PGUSER="$DB_USER"; fi

mkdir -p "$BACKUP_DIR" || { echo "$(date '+%F %T') FAIL $(t "백업 폴더를 만들지 못했습니다" "could not create the backup folder"): $BACKUP_DIR" >&2; exit 1; }
LOG="$BACKUP_DIR/$DB_NAME.log"
log() { echo "$(date '+%F %T') $*" | tee -a "$LOG"; }

# 앞선 백업이 아직 끝나지 않았으면 겹쳐 실행하지 않는다.
exec 9>"$BACKUP_DIR/.$DB_NAME.lock"
flock -n 9 || { log "FAIL $(t "다른 백업이 실행 중입니다" "another backup is running")"; exit 1; }

# 강제 종료나 정전으로 만들다 만 파일이 남아 있으면 지운다. 잠금을 얻었으므로 지금 쓰고 있는 파일이 아니다.
find "$BACKUP_DIR" -maxdepth 1 -type f -regextype posix-extended \
  -regex ".*/${DB_NAME}_[0-9]{8}_[0-9]{6}\.dump\.partial" -delete

FILE="$BACKUP_DIR/${DB_NAME}_$(date +%Y%m%d_%H%M%S).dump"
PART="$FILE.partial"
trap 'code=$?; rm -f "$PART"; if [ "$code" -ne 0 ]; then log "FAIL $(t "백업 실패 (종료 코드 $code)" "backup failed (exit code $code)")"; fi' EXIT

# -w: 비밀번호를 묻지 않는다(.pgpass 사용). 자동 실행이 입력을 기다리며 멈추지 않게 한다.
pg_dump -w -Fc -f "$PART" -d "$DB_NAME" 2> >(tee -a "$LOG" >&2)
# 끝까지 읽히는 파일일 때만 정식 이름을 준다. --list 는 앞부분의 목록만 읽어서 중간에 잘린 파일을 찾지 못한다.
pg_restore -f /dev/null "$PART" 2> >(tee -a "$LOG" >&2)
mv "$PART" "$FILE"
log "OK $FILE ($(du -h "$FILE" | cut -f1))"

# 새 백업이 성공한 뒤에만 오래된 파일을 지운다. 최근 KEEP_MIN 개는 날짜와 상관없이 남긴다.
mapfile -t FILES < <(find "$BACKUP_DIR" -maxdepth 1 -type f -regextype posix-extended \
  -regex ".*/${DB_NAME}_[0-9]{8}_[0-9]{6}\.dump" | sort -r)
for old in "${FILES[@]:$KEEP_MIN}"; do
  if [ -n "$(find "$old" -mtime "+$KEEP_DAYS")" ]; then
    rm -f -- "$old"
    log "DELETE $old"
  fi
done

# 어디에 저장했는지 사용자가 바로 볼 수 있게 마지막에 정리해 보여 준다.
summary() {
  echo
  t "[백업 결과]" "[Backup result]"; echo
  echo "  $(t "데이터베이스 :" "Database         :") $DB_NAME (${PGHOST:-$(t "이 서버" "this server")}:${PGPORT:-5432})"
  echo "  $(t "저장한 파일  :" "Saved file       :") $FILE ($(du -h "$FILE" | cut -f1))"
  echo "  $(t "다른 곳 복사 :" "Copied elsewhere :") $1"
  echo "  $(t "실행 기록    :" "Log              :") $LOG"
}

COPIED="$(t "안 함" "no")"
if [ -n "$COPY_TO" ]; then
  if rsync -a -e "ssh -o BatchMode=yes" -- "$FILE" "$COPY_TO/" 2> >(tee -a "$LOG" >&2); then
    log "COPY $COPY_TO"
    COPIED="$COPY_TO/$(basename "$FILE")"
  else
    # 서버 안의 백업은 이미 만들어졌다. 백업 실패와 구분되게 적는다.
    trap - EXIT
    log "FAIL $(t "다른 곳으로 복사하지 못했습니다 ($COPY_TO). 이 서버의 백업 파일은 남아 있습니다" "could not copy to the other place ($COPY_TO). The backup file on this server is still there")"
    summary "$(t "실패" "failed") ($COPY_TO)"
    exit 1
  fi
fi
summary "$COPIED"
