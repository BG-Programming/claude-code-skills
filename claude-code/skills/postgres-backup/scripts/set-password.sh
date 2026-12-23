#!/usr/bin/env bash
# 데이터베이스 비밀번호를 설정 파일과 같은 폴더의 .pgpass 에 저장한다. 접속에 성공한 비밀번호만 저장하고, 화면에는 출력하지 않는다.
# 직접 입력:        bash set-password.sh [--restore] <설정 파일>
# .env 에서 옮기기: bash set-password.sh [--restore] <설정 파일> <.env 파일> <비밀번호 변수 이름>
# 변수 값이 postgres://계정:비밀번호@주소/DB 형식(DATABASE_URL 등)이면 그 안의 비밀번호만 꺼낸다.
# --restore 를 붙이면 DB_USER 대신 RESTORE_USER 의 비밀번호를 저장한다.
set -euo pipefail
umask 077

usage() {
  echo "사용법: bash set-password.sh [--restore] <설정 파일> [<.env 파일> <비밀번호 변수 이름>]" >&2
  echo "Usage: bash set-password.sh [--restore] <settings file> [<.env file> <password variable name>]" >&2
  exit 2
}
# 주소 안에서 %40 처럼 바꿔 적은 글자를 되돌린다.
urldecode() {
  local s="$1" out="" c
  while [[ "$s" =~ ^([^%]*)%([0-9A-Fa-f]{2})(.*)$ ]]; do
    printf -v c '%b' "\\x${BASH_REMATCH[2]}"
    out+="${BASH_REMATCH[1]}$c"; s="${BASH_REMATCH[3]}"
  done
  printf '%s' "$out$s"
}
RESTORE=""
if [ "${1:-}" = "--restore" ]; then RESTORE=1; shift; fi
[ "$#" -eq 1 ] || [ "$#" -eq 3 ] || usage
CONF="$1"; ENV_FILE="${2:-}"; KEY="${3:-}"
[ -f "$CONF" ] || { echo "설정 파일을 찾지 못했습니다 / settings file not found: $CONF" >&2; exit 2; }
# shellcheck source=/dev/null
. "$CONF"
# 메시지 언어. 설정 파일의 MSG_LANG 이 en 이면 영어, 없거나 ko 면 한국어로 보여 준다. t "한국어" "English"
MSG_LANG="${MSG_LANG:-ko}"
t() { if [ "$MSG_LANG" = "en" ]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }
: "${DB_NAME:?$(t "설정 파일에 DB_NAME 이 없습니다" "DB_NAME is missing from the settings file")}"
if [ -n "$RESTORE" ]; then
  LOGIN="${RESTORE_USER:?$(t "설정 파일에 RESTORE_USER 가 없습니다" "RESTORE_USER is missing from the settings file")}"; TEST_DB="postgres"
else
  LOGIN="${DB_USER:?$(t "설정 파일에 DB_USER 가 없습니다" "DB_USER is missing from the settings file")}"; TEST_DB="$DB_NAME"
fi
if [ -n "${PG_BIN:-}" ]; then PATH="$PG_BIN:$PATH"; fi
HOST="${DB_HOST:-localhost}"
PORT="${DB_PORT:-5432}"

if [ -n "$ENV_FILE" ]; then
  [ -f "$ENV_FILE" ] || { echo "$(t ".env 파일을 찾지 못했습니다" ".env file not found"): $ENV_FILE" >&2; exit 2; }
  [[ "$KEY" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || { echo "$(t "변수 이름이 올바르지 않습니다" "the variable name is not valid")" >&2; exit 2; }
  # .env 를 실행하지 않고 글자로만 읽는다. 같은 변수가 여러 번 있으면 마지막 것을 쓴다.
  PASSWORD=""
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    if [[ "$line" =~ ^[[:space:]]*(export[[:space:]]+)?"$KEY"[[:space:]]*=[[:space:]]*(.*)$ ]]; then
      value="${BASH_REMATCH[2]}"
      case "$value" in
        \"*\"*) value="${value#\"}"; PASSWORD="${value%\"*}" ;;
        \'*\'*) value="${value#\'}"; PASSWORD="${value%\'*}" ;;
        *) value="${value%%[[:space:]]#*}"; PASSWORD="${value%"${value##*[![:space:]]}"}" ;;
      esac
    fi
  done < "$ENV_FILE"
  [ -n "$PASSWORD" ] || { echo "FAIL $(t "$ENV_FILE 에 $KEY 가 없거나 비어 있습니다" "$KEY is missing or empty in $ENV_FILE")" >&2; exit 1; }
  # postgresql+asyncpg:// 처럼 드라이버 이름이 붙은 것도 받는다. 값은 화면에 출력하지 않는다.
  if [[ "$PASSWORD" =~ ^(jdbc:)?postgres(ql)?(\+[A-Za-z0-9_]+)?://(.*)$ ]]; then
    url="${BASH_REMATCH[4]}"
    authority="${url%%[/?#]*}"
    account=""; PASSWORD=""
    if [[ "$authority" == *@* ]]; then
      userinfo="${authority%@*}"
      account="$(urldecode "${userinfo%%:*}")"
      if [[ "$userinfo" == *:* ]]; then PASSWORD="$(urldecode "${userinfo#*:}")"; fi
    fi
    [ -n "$PASSWORD" ] || { echo "FAIL $(t "$KEY 주소에서 비밀번호를 찾지 못했습니다. 별도 터미널에서 직접 입력하세요" "no password found in the address in $KEY. Type it yourself in a separate terminal"): bash set-password.sh ${RESTORE:+--restore }$CONF" >&2; exit 1; }
    if [ -n "$account" ] && [ "$account" != "$LOGIN" ]; then
      echo "FAIL $(t "$KEY 주소의 계정은 $account 인데 설정 파일의 계정은 $LOGIN 입니다. 어느 쪽이 맞는지 확인하세요" "the account in the address in $KEY is $account, but the one in the settings file is $LOGIN. Check which is right")" >&2
      exit 1
    fi
  fi
else
  [ -t 0 ] || { echo "$(t "비밀번호를 입력할 수 있는 터미널에서 직접 실행하세요" "run this yourself in a terminal where you can type the password")" >&2; exit 2; }
  read -rsp "$(t "$DB_NAME 데이터베이스의 $LOGIN 계정 비밀번호 (입력해도 보이지 않습니다)" "Password for account $LOGIN on database $DB_NAME (not shown as you type)"): " PASSWORD; echo
  [ -n "$PASSWORD" ] || { echo "FAIL $(t "비밀번호를 입력하지 않았습니다" "no password was entered")" >&2; exit 1; }
fi

# .pgpass 에서는 \ 와 : 앞에 \ 를 붙인다.
esc() { local s="${1//\\/\\\\}"; printf '%s' "${s//:/\\:}"; }
# DB 이름 자리의 * : 복구할 때 새 데이터베이스에도 접속한다.
PREFIX="$(esc "$HOST"):$(esc "$PORT"):*:$(esc "$LOGIN"):"
# DB_BACKUP_PGPASS 는 create-restore-user.sh 가 임시 설정 파일로 부를 때 저장할 곳을 알려 주는 데 쓴다.
PGPASS="${DB_BACKUP_PGPASS:-$(dirname "$(realpath "$CONF")")/.pgpass}"
TMP="$(mktemp "$PGPASS.XXXXXX")"
trap 'rm -f "$TMP"' EXIT

# 새 줄을 맨 위에 둔다(먼저 맞는 줄이 쓰인다). 같은 계정의 이전 줄만 빼고 나머지는 그대로 옮긴다.
printf '%s%s\n' "$PREFIX" "$(esc "$PASSWORD")" > "$TMP"
if [ -f "$PGPASS" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    [[ "$line" == "$PREFIX"* ]] || printf '%s\n' "$line" >> "$TMP"
  done < "$PGPASS"
fi

unset PGPASSWORD
if ! PGPASSFILE="$TMP" psql -w -X -q -At -h "$HOST" -p "$PORT" -U "$LOGIN" -d "$TEST_DB" -c "SELECT 1" > /dev/null; then
  echo "FAIL $(t "접속하지 못해 저장하지 않았습니다" "could not connect, so nothing was saved") ($LOGIN@$HOST:$PORT/$TEST_DB)" >&2
  exit 1
fi
mv "$TMP" "$PGPASS"
echo "OK $(t "접속을 확인하고 비밀번호를 저장했습니다" "connected and saved the password") ($LOGIN@$HOST:$PORT)"
echo "  $(t "저장한 곳 :" "Saved in :") $PGPASS"
