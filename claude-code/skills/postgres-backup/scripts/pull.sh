#!/usr/bin/env bash
# 다른 서버에서 만든 백업 파일을 이 컴퓨터로 가져온다. 서버의 파일은 읽기만 한다.
# 이미 가져온 파일은 덮어쓰지 않는다. 서버의 파일이 바뀌거나 지워져도 여기 있는 파일은 그대로 남는다.
# 사용법: bash pull.sh <설정 파일>
set -euo pipefail
umask 077

CONF="${1:-}"
if [ ! -f "$CONF" ]; then
  echo "$(date '+%F %T') FAIL 설정 파일을 찾지 못했습니다: ${CONF:-(없음)}. 사용법: bash pull.sh <설정 파일>" >&2
  exit 2
fi
# shellcheck source=/dev/null
. "$CONF"

: "${DB_NAME:?설정 파일에 DB_NAME 이 없습니다}"
: "${PULL_FROM:?설정 파일에 PULL_FROM 이 없습니다}"
: "${PULL_DIR:?설정 파일에 PULL_DIR 이 없습니다}"
PULL_KEEP_DAYS="${PULL_KEEP_DAYS:-90}"
PULL_KEEP_MIN="${PULL_KEEP_MIN:-3}"
PULL_MAX_AGE="${PULL_MAX_AGE:-2}"
[[ "$DB_NAME" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "DB_NAME 은 영문 · 숫자 · _ · - 만 쓸 수 있습니다" >&2; exit 2; }
[[ "$PULL_FROM" =~ ^[^-:/][^:/]*:.+$ ]] || { echo "PULL_FROM 은 서버:폴더 형식이어야 합니다" >&2; exit 2; }
[[ "$PULL_DIR" = /* ]] || { echo "PULL_DIR 은 / 로 시작하는 전체 경로여야 합니다" >&2; exit 2; }
[[ "$PULL_KEEP_DAYS" =~ ^[0-9]+$ && "$PULL_KEEP_MIN" =~ ^[1-9][0-9]*$ && "$PULL_MAX_AGE" =~ ^[1-9][0-9]*$ ]] \
  || { echo "PULL_KEEP_DAYS 는 0 이상, PULL_KEEP_MIN 과 PULL_MAX_AGE 는 1 이상의 숫자여야 합니다" >&2; exit 2; }
# 비밀번호를 묻지 않는다. 처음 접속하는 서버는 거절하므로 먼저 한 번 직접 접속해 서버를 확인해 둔다.
SSH="ssh -o BatchMode=yes -o ConnectTimeout=20"
if [ -n "${PULL_SSH_KEY:-}" ]; then
  [ -f "$PULL_SSH_KEY" ] && [[ "$PULL_SSH_KEY" != *\'* ]] || { echo "PULL_SSH_KEY 파일을 찾지 못했습니다: $PULL_SSH_KEY" >&2; exit 2; }
  SSH="$SSH -o IdentitiesOnly=yes -i '$PULL_SSH_KEY'"
fi
if [ -n "${PG_BIN:-}" ]; then PATH="$PG_BIN:$PATH"; fi
for c in rsync ssh pg_restore flock; do
  command -v "$c" > /dev/null || { echo "$(date '+%F %T') FAIL $c 이(가) 없습니다" >&2; exit 2; }
done

mkdir -p "$PULL_DIR" || { echo "$(date '+%F %T') FAIL 폴더를 만들지 못했습니다: $PULL_DIR" >&2; exit 1; }
LOG="$PULL_DIR/$DB_NAME.pull.log"
log() { echo "$(date '+%F %T') $*" | tee -a "$LOG"; }

exec 9>"$PULL_DIR/.$DB_NAME.pull.lock"
flock -n 9 || { log "FAIL 다른 가져오기가 실행 중입니다"; exit 1; }

# 임시 폴더에 받아 확인한 뒤에만 정식 폴더로 옮긴다. 잠금을 얻었으므로 남아 있는 임시 폴더는 쓰는 중이 아니다.
TMP="$PULL_DIR/.$DB_NAME.incoming"
rm -rf -- "$TMP"
mkdir "$TMP"
trap 'code=$?; rm -rf -- "$TMP"; if [ "$code" -ne 0 ]; then log "FAIL 가져오기를 마치지 못했습니다 (종료 코드 $code)"; fi' EXIT

# 이름이 맞는 파일만 받는다. 링크와 폴더는 받지 않는다. 같은 파일이 이미 있으면(--compare-dest) 다시 받지 않는다.
D='[0-9]'; D8="$D$D$D$D$D$D$D$D"; D6="$D$D$D$D$D$D"
if ! rsync -t --dirs --no-links --chmod=F600,D700 --compare-dest="$PULL_DIR" -e "$SSH" \
  --include="/${DB_NAME}_${D8}_${D6}.dump" --exclude='*' -- "${PULL_FROM%/}/" "$TMP/" 2> >(tee -a "$LOG" >&2); then
  log "서버에서 파일을 받지 못했습니다 ($PULL_FROM)"
  exit 1
fi

NEW=0; BAD=0
while IFS= read -r f; do
  name="$(basename "$f")"
  if [ -e "$PULL_DIR/$name" ]; then
    log "WARN 서버의 파일이 이미 가져온 파일과 다릅니다. 가져온 파일을 그대로 둡니다: $name"
    BAD=$((BAD + 1))
  elif pg_restore -f /dev/null "$f" 2> >(tee -a "$LOG" >&2); then
    mv -n -- "$f" "$PULL_DIR/$name"
    log "OK $PULL_DIR/$name ($(du -h "$PULL_DIR/$name" | cut -f1))"
    NEW=$((NEW + 1))
  else
    log "WARN 끝까지 읽히지 않아 보관하지 않았습니다. 파일이 깨졌거나 이 컴퓨터의 pg_restore 버전이 서버보다 낮습니다: $name"
    BAD=$((BAD + 1))
  fi
done < <(find "$TMP" -maxdepth 1 -type f -name '*.dump' | sort)

list() {
  find "$PULL_DIR" -maxdepth 1 -type f -regextype posix-extended \
    -regex ".*/${DB_NAME}_[0-9]{8}_[0-9]{6}\.dump" | sort -r
}
mapfile -t FILES < <(list)
LATEST="${FILES[0]:-}"

# 서버의 백업이 멈췄는지 여기서 알 수 있다. 파일 이름의 날짜로 판단한다.
STALE=""
if [ -z "$LATEST" ]; then
  STALE="가져온 백업 파일이 하나도 없습니다. 서버의 폴더와 DB_NAME 을 확인하세요"
else
  stamp="${LATEST%.dump}"; stamp="${stamp: -15}"
  limit="$(date -d "$PULL_MAX_AGE days ago" +%Y%m%d_%H%M%S)"
  if [[ "$stamp" < "$limit" ]]; then STALE="가장 최근 백업이 ${PULL_MAX_AGE}일보다 오래됐습니다. 서버의 백업이 멈췄는지 확인하세요"; fi
fi

# 문제가 있을 때는 오래된 파일도 지우지 않는다. 최근 PULL_KEEP_MIN 개는 날짜와 상관없이 남긴다.
if [ -z "$STALE" ] && [ "$BAD" -eq 0 ]; then
  for old in "${FILES[@]:$PULL_KEEP_MIN}"; do
    if [ -n "$(find "$old" -mtime "+$PULL_KEEP_DAYS")" ]; then
      rm -f -- "$old"
      log "DELETE $old"
    fi
  done
fi
mapfile -t FILES < <(list)

echo
echo "[가져오기 결과]"
echo "  데이터베이스 : $DB_NAME"
echo "  가져온 곳    : $PULL_FROM"
echo "  새로 받음    : ${NEW}개$([ "$BAD" -eq 0 ] || echo ", 문제 있음 ${BAD}개")"
echo "  보관 중      : $PULL_DIR (${#FILES[@]}개)"
echo "  최근 백업    : ${LATEST:-없음}"
echo "  실행 기록    : $LOG"
if [ -n "$STALE" ]; then log "FAIL $STALE"; fi
if [ -n "$STALE" ] || [ "$BAD" -ne 0 ]; then trap - EXIT; rm -rf -- "$TMP"; exit 1; fi
