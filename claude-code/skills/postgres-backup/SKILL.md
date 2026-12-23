---
name: postgres-backup
description: Linux 서버의 PostgreSQL 데이터베이스를 매일 자동으로 백업하도록 설정하고, 백업 상태를 점검하고, 백업 파일을 새 데이터베이스에 복구해 확인한다. 사용자가 "데이터베이스 백업 설정해 줘", "DB 백업 잘 되고 있어?", "백업으로 복구해 줘", "set up a database backup" 처럼 말할 때 쓴다.
---

# PostgreSQL 백업과 복구

사용자가 개발자가 아닐 수 있다. 명령을 대신 실행하고, 결과는 쉬운 말로 알려 준다.

## 지킬 것
- 이미 있는 데이터베이스를 지우거나 덮어쓰지 않는다. `DROP`, `TRUNCATE`, `dropdb`, `pg_restore --clean` 을 쓰지 않는다.
- 복구는 `restore.sh` 로 새 데이터베이스에만 한다. 운영 데이터베이스로 되돌려야 하면, 복구한 데이터를 확인한 뒤 옮길 방법과 영향을 설명하고 사용자가 정하게 한다.
- 비밀번호를 채팅으로 받지 않고, 화면에 출력하지 않고, 설정 파일 · 명령어 · crontab 에 적지 않는다.
- 프로젝트의 `.env` 등에서 접속 정보를 찾을 때는 DB 이름 · 주소 · 포트 · 사용자만 읽는다. 비밀번호는 변수 이름만 확인하고 값은 출력하지 않는다. `DATABASE_URL` 같은 주소에는 비밀번호가 들어 있으므로 파일을 그대로 열지 않고, `.env` 는 아래처럼 읽는다. 주소 · 포트 · 사용자 · DB 이름만 보이고 나머지 값은 모두 `***` 로 나온다.
  ```bash
  grep -iE '^[[:space:]]*(export[[:space:]]+)?[A-Z0-9_]*(DB|PG|POSTGRES|DATABASE)[A-Z0-9_]*[[:space:]]*=' <.env 파일> | sed -E -e 's/[[:space:]]#.*//' \
    -e '/^[^=]*=[[:space:]]*.?(jdbc:)?postgres(ql)?([+][a-z0-9_]+)?:\/\//{' -e 's#(://[^:/@]*:).*@#\1***@#' -e 's#[?].*#?***#' -e b -e '}' \
    -e '/^[^=]*(HOST|PORT|USER|USERNAME|NAME|DATABASE|_DB)[[:space:]]*=[^=]*$/b' -e 's/=.*/=***/'
  ```
- 백업 파일에는 고객 정보가 들어 있다. git 저장소나 웹에 공개되는 폴더에 두지 않는다.

## 백업 설정
사용자가 할 일은 1단계에 모으고, 준비가 끝나면 백업과 복구 확인을 이어서 한다. 시작할 때 세 단계를 짧게 알려 준다.

먼저 백업할 데이터베이스가 이 컴퓨터에 있는지, 다른 서버(운영 서버)에 있는지 묻는다. 다른 서버에 있으면 아래 "다른 서버의 데이터베이스"를 함께 따른다.
기본은 데이터베이스가 있는 서버에 백업을 쌓는 것까지다. 스크립트는 그 서버에서 돌기 때문에, 서버가 Linux 면 사용자 컴퓨터가 윈도우나 맥이어도 진행한다.

### 1단계 : 준비
1. **환경 확인** : 데이터베이스가 있는 서버에서 한다. `uname -s` 가 Linux 인지, `bash` · `pg_dump` · `pg_restore` · `psql` · `flock` · `crontab` 이 있는지 본다. `bash -c 'find --version'` 에 `GNU findutils` 가 나오는지도 본다(Claude Code 의 셸에서는 `find` 가 다른 프로그램으로 바뀌어 있을 수 있어 `bash -c` 로 확인한다. Alpine 의 기본 `find` 로는 스크립트가 돌지 않는다). 데이터베이스가 있는 서버가 Linux 가 아니면 이 스크립트는 맞지 않는다고 알리고 멈춘다.
   없는 것이 있으면 무엇을 설치해야 하는지 알리고, 사용자가 동의하면 배포판에 맞게 설치한다. cron 패키지와 서비스 이름은 Debian · Ubuntu 가 `cron` · `cron`, RHEL 계열 · Fedora · Amazon Linux 가 `cronie` · `crond`, Arch 가 `cronie` · `cronie` 다.
2. **대상과 시각 확인** : 백업할 데이터베이스 이름, 그것이 개발용인지 운영용인지, 실행 주기(기본은 매일)와 시각을 사용자에게 한 번에 확인받는다. 추측한 값으로 진행하지 않는다.
3. **스크립트 설치** : 플러그인 폴더는 업데이트하면 위치가 바뀔 수 있으므로 복사해서 쓴다. 같은 파일이 이미 있으면 차이를 보이고 물어본다.
   ```bash
   mkdir -p ~/db-backup/bin && mkdir -p -m 700 ~/db-backup/conf
   cp "${CLAUDE_SKILL_DIR}/scripts/backup.sh" "${CLAUDE_SKILL_DIR}/scripts/restore.sh" "${CLAUDE_SKILL_DIR}/scripts/set-password.sh" "${CLAUDE_SKILL_DIR}/scripts/create-restore-user.sh" ~/db-backup/bin/
   ```
   폴더는 이렇게 나눈다. `bin` 은 플러그인이 바뀌면 덮어써도 되는 파일이고, `conf` 는 덮어쓰면 안 되는 사용자의 설정이다.
   ```
   ~/db-backup/bin/      스크립트
   ~/db-backup/conf/     설정 파일과 비밀번호(.pgpass). 권한 700
   ~/db-backup/files/    백업 파일과 실행 기록
   ```
   스크립트와 설정 파일이 `~/db-backup` 바로 아래에 있으면 예전 구조다. 그대로도 동작한다. 옮길지 묻고, 옮길 때는 스크립트를 `bin` 으로, 모든 `.conf` 와 `.pgpass` 를 함께 `conf` 로 옮긴다(`.pgpass` 는 설정 파일과 같은 폴더에서 찾는다). crontab 의 경로도 함께 고치고, 한 번 백업해 확인한다.
4. **설정 파일** : `~/db-backup/conf/<DB이름>.conf` 를 만들고 권한을 600 으로 한다. 비워 둘 항목은 적지 않는다.
   ```bash
   DB_NAME="shop"
   DB_HOST="localhost"
   DB_PORT="5432"
   DB_USER="shop_user"
   BACKUP_DIR="/home/user/db-backup/files"
   KEEP_DAYS=14    # 이 날짜보다 오래된 백업은 지운다
   KEEP_MIN=3      # 날짜와 상관없이 남길 최근 백업 수
   # PG_BIN="/usr/lib/postgresql/18/bin"
   # RESTORE_USER="restore_user"    # 복구할 때만 쓰는 계정(DB_USER 에 CREATEDB 권한이 없을 때)
   # COPY_TO="backup@other-server:/backup/shop"    # 다른 곳에도 복사(rsync)
   ```
5. **접속 확인** : `PGPASSFILE=~/db-backup/conf/.pgpass psql -w` 로 `SHOW server_version` 을 실행한다. `pg_dump --version` 의 주 버전이 서버보다 낮으면 백업이 실패하므로, 맞는 버전의 폴더를 `PG_BIN` 에 적는다. 보통 Debian · Ubuntu 는 `/usr/lib/postgresql/<버전>/bin`, RHEL 계열은 `/usr/pgsql-<버전>/bin` 이다.
   비밀번호가 필요하다고 나오면 아래 "비밀번호 저장"을 한 뒤 다시 확인한다.
   접속되면 `DB_USER` 가 서비스가 실제로 쓰는 계정인지 테이블 소유자와 비교한다. 복구한 데이터베이스의 소유자가 `DB_USER` 가 되기 때문이다. 다르면 어느 계정이 맞는지 사용자에게 묻는다(테이블을 만드는 계정과 서비스가 접속하는 계정을 나눠 쓰는 곳도 있다).
   ```sql
   SELECT tableowner, count(*) FROM pg_tables WHERE schemaname NOT IN ('pg_catalog', 'information_schema') GROUP BY 1 ORDER BY 2 DESC;
   ```
6. **복구 권한 준비** : 아래 "복구용 계정"으로 복구할 권한이 있는지 보고, 없으면 계정을 만든다. 사고가 난 뒤가 아니라 지금 준비해 둔다.
   계정을 만들 수 없으면(sudo 권한이 없는 경우 등) 백업은 계속하고, 복구 확인은 건너뛴다.
   관리자(superuser)만 만들 수 있는 것이 원본에 있는지도 `DB_USER` 로 본다. 결과가 있으면 복구용 계정으로는 복구가 실패할 수 있다고 알리고, 아래 "복구"의 확장 항목을 따른다.
   ```sql
   SELECT 'extension ' || e.extname FROM pg_extension e JOIN pg_available_extension_versions v ON v.name = e.extname AND v.version = e.extversion WHERE v.superuser AND NOT v.trusted
   UNION ALL SELECT 'publication ' || pubname FROM pg_publication WHERE puballtables
   UNION ALL SELECT 'event trigger ' || evtname FROM pg_event_trigger;
   ```

### 2단계 : 백업하고 복구해 보기
7. **한 번 백업** : `bash ~/db-backup/bin/backup.sh ~/db-backup/conf/<DB이름>.conf` 를 실행하고 `OK` 와 파일 크기를 확인한다.
8. **복구 확인** : 백업에 이어서 바로 한다. 방금 만든 파일을 아래 "복구"로 새 데이터베이스에 복구한다. `restore.sh` 가 테이블별 데이터 수를 원본과 비교해 보여 준다. 데이터가 커서 서버에 부담이 될 수 있으면 먼저 묻는다.
   복구하지 못했으면 백업 파일은 그대로 두고, "복구는 확인하지 못했습니다"라고 이유와 함께 알린다.

### 3단계 : 자동 실행
9. **정기 실행** : 1단계에서 확인받은 주기와 시각으로 crontab 에 한 줄을 더한다. cron 은 서버의 시간대를 따르므로 `date` 로 확인한다. 서버가 UTC 면 한국 시각 새벽 4시는 `0 19 * * *` 이다. 요일을 정했으면 요일도 하루 앞당겨 적는다. 기존 내용은 `crontab -l` 로 먼저 보고 그대로 남긴다. 같은 줄이 있으면 더하지 않는다. 경로는 전체 경로로 적는다.
   ```
   0 4 * * * /bin/bash /home/user/db-backup/bin/backup.sh /home/user/db-backup/conf/shop.conf >>/home/user/db-backup/cron.log 2>&1
   ```
   출력은 `cron.log` 에 남긴다. 설정 파일이 없는 것처럼 백업 폴더를 쓰기 전에 생긴 실패는 여기에만 남는다.
   더한 뒤 `crontab -l` 로 확인하고, cron 서비스가 켜져 있는지도 본다.
10. **보관 안내** : 백업 파일이 쌓이는 폴더와 보관 기간을 알리고, 서버가 고장 나면 백업도 함께 사라지므로 가끔 내려받아 따로 보관해야 한다고 알린다. 복사해 둘 다른 Linux 서버가 있으면 `COPY_TO` 를 쓸 수 있다.
    `COPY_TO` 를 쓰면 두 가지를 알린다. 복사한 곳의 오래된 파일은 지우지 않아 계속 쌓이고, 복사에 실패한 파일은 다음 날 다시 보내지 않는다.

## 다른 서버의 데이터베이스
사용자 컴퓨터가 윈도우나 맥이어도 된다. 백업과 자동 실행은 모두 서버에서 하고, 사용자 컴퓨터는 처음 설치할 때 `ssh` · `scp` 로 접속하는 데만 쓴다. 1~3단계를 서버에서 하되 아래가 다르다.
1. **접속** : SSH 주소 · 사용자 · 키 파일의 위치를 묻는다. 키의 내용은 열지 않는다. 처음 접속하는 서버면 사용자가 별도 터미널에서 한 번 접속해 서버를 확인하게 한다. 서버 확인을 끄는 옵션(`StrictHostKeyChecking=no`)은 쓰지 않는다.
2. **읽기만 하며 확인** : 환경 확인을 서버에서 한다. 디스크 여유(`df -h`)와 기존 crontab 도 본다. 결과를 알리고 설치해도 되는지 동의를 받는다.
3. **설치** : 서버에 폴더를 만들고 스크립트를 `scp` 로 복사한다. 설정 파일도 서버에 만들고, `BACKUP_DIR` 은 서버의 전체 경로로 적는다. 윈도우에서 보낸 파일은 줄 끝 문자(CRLF) 때문에 서버에서 실행되지 않을 수 있으므로, 복사한 뒤 서버에서 아래를 실행한다.
   ```bash
   sed -i 's/\r$//' ~/db-backup/bin/*.sh ~/db-backup/conf/*.conf
   ```
4. **비밀번호** : 서버의 `.env` 에서 서버 안에서만 옮기고, 사용자 컴퓨터로 가져오지 않는다.
5. **사용자가 직접 실행할 명령** : 비밀번호나 sudo 를 입력해야 하는 스크립트는 사용자가 별도 터미널에서 아래처럼 실행하게 한다.
   ```bash
   ssh -t -i <키 파일> <사용자>@<서버> "bash ~/db-backup/bin/create-restore-user.sh ~/db-backup/conf/shop.conf"
   ```
6. **백업과 복구 확인** : 데이터베이스 크기를 보고 디스크 여유가 충분할 때만 한다. 복구 확인도 서버의 새 데이터베이스에 한다.
7. **보관 안내** : 설정을 마치면 아래를 꼭 알린다.
   - 백업 파일은 서버의 어느 폴더에 쌓이고, `KEEP_DAYS` 가 지나면 지워진다.
   - 서버가 고장 나면 백업도 함께 사라진다. 중요한 파일은 사용자가 가끔 내려받아 따로 보관해야 한다. 내려받는 명령은 윈도우 10 · 11, 맥, 리눅스에서 같다. "백업 파일 내려받아 줘"라고 하면 대신 해 준다고 알린다.
     ```bash
     scp -i <키 파일> <사용자>@<서버>:db-backup/files/<파일 이름> .
     ```
   - 내려받은 파일에는 실제 고객 정보가 들어 있다. 프로젝트 폴더나 공유 폴더에 두지 않게 한다.

### 정기적으로 내려받기 (선택, 사용자 컴퓨터가 Linux 일 때만)
사용자가 원할 때만 한다. 윈도우 · 맥에서는 `pull.sh` 가 돌지 않으므로 권하지 않고, 위의 `scp` 로 내려받게 한다.
1. 사용자 컴퓨터에 `~/db-backup/bin` · `conf`(권한 700)를 만들고 `${CLAUDE_SKILL_DIR}/scripts/` 의 `pull.sh` 를 `bin` 에 복사한다. `rsync` · `flock` · `pg_restore` 가 있어야 한다. 서버보다 낮은 버전의 `pg_restore` 로는 백업 파일을 읽지 못할 수 있다.
2. `~/db-backup/conf/prod_<DB이름>.conf` 를 만든다.
   ```bash
   DB_NAME="shop"
   PULL_FROM="ubuntu@example.com:db-backup/files"
   PULL_SSH_KEY="/home/user/keys/server.pem"    # 없으면 SSH 의 기본 설정을 쓴다
   PULL_DIR="/home/user/db-backup/files-prod"    # 이 컴퓨터에서 만든 백업과 다른 폴더로 한다
   PULL_KEEP_DAYS=90    # 서버의 KEEP_DAYS 보다 길게 한다
   PULL_KEEP_MIN=3
   PULL_MAX_AGE=2       # 최근 백업이 이 날수보다 오래됐으면 실패로 알린다. 백업 주기에 맞춘다
   ```
3. `bash ~/db-backup/bin/pull.sh ~/db-backup/conf/prod_shop.conf` 를 실행한다. 끝까지 읽히는 파일만 보관하고, 이미 가져온 파일은 덮어쓰지 않는다. 서버에서 파일이 지워져도 여기 있는 파일은 남는다.
4. 자동으로 하려면 사용자 컴퓨터의 crontab 에 서버의 백업보다 늦은 시각으로 더한다. 주기는 서버의 백업 주기에 맞춘다. 컴퓨터가 꺼져 있던 날의 파일도 서버에 남아 있으면 다음에 가져온다. SSH 키에 암호가 없어야 한다.

## 비밀번호 저장
`set-password.sh` 가 접속해 보고 성공한 비밀번호만 설정 파일과 같은 폴더의 `~/db-backup/conf/.pgpass` 에 저장한다. 비밀번호는 화면에 나오지 않는다.
- 이 파일은 암호화되지 않는다. 권한이 600 이라 다른 사용자는 못 읽지만, 같은 계정으로 실행되는 프로그램은 읽을 수 있다고 알린다. `~/db-backup` 폴더(특히 `conf`)를 공유하거나 git 에 올리지 않게 한다.
- `psql` 을 직접 실행할 때는 앞에 `PGPASSFILE=~/db-backup/conf/.pgpass` 를 붙인다.
- **프로젝트의 `.env` 에 있을 때** : 어느 파일의 어떤 변수를 쓸지 알리고 사용자의 동의를 받은 뒤 대신 실행한다.
  ```bash
  bash ~/db-backup/bin/set-password.sh ~/db-backup/conf/shop.conf <.env 파일> <비밀번호 변수 이름>
  ```
  변수 값이 `postgres://계정:비밀번호@주소/DB` 형식(`DATABASE_URL` 등)이면 그 안의 비밀번호만 꺼내 저장한다. 주소의 계정이 `DB_USER` 와 다르면 멈춘다.
- **`.env` 가 아닐 때**(`application.yml` · `settings.py` · `docker-compose.yml` · Secrets Manager 등) : 값을 해석해 꺼내지 않는다. 아래 "없을 때"처럼 사용자가 직접 입력하게 한다. `?password=` 로 적는 JDBC 주소도 같다.
- **없을 때** : 사용자가 Claude Code 가 아닌 별도 터미널에서 아래 한 줄을 실행하고 비밀번호를 입력하게 한다. 실제 경로를 넣은 명령을 준다.
  ```bash
  bash ~/db-backup/bin/set-password.sh ~/db-backup/conf/shop.conf
  ```
- 복구용 계정(`RESTORE_USER`)의 비밀번호는 `set-password.sh` 바로 뒤에 `--restore` 를 붙여 저장한다.
- 데이터베이스 비밀번호를 바꾸면 다시 실행해야 한다고 알린다. 그러지 않으면 백업이 실패한다.

## 복구용 계정
복구하려면 새 데이터베이스를 만들 권한(CREATEDB)이 필요한데, 서비스 계정에는 없는 경우가 많다. 서비스 계정의 권한은 늘리지 않는다.
복구용 계정에는 `DB_USER` 로 전환할 권한도 준다. 그래야 복구한 데이터베이스의 소유자가 `DB_USER` 가 되어 서비스가 그대로 쓸 수 있다.
1. `DB_USER` 로 접속해(`PGPASSFILE` 을 붙인다) `SELECT rolcreatedb OR rolsuper FROM pg_roles WHERE rolname = current_user` 를 실행한다. `t` 면 그대로 복구할 수 있으므로 아래는 하지 않는다.
2. **이 서버에 설치된 PostgreSQL 일 때** : 복구할 때만 쓰는 계정 `restore_user` 를 만든다고 설명하고 동의를 받는다. `DB_USER` 로 전환할 권한이 있어 원본 데이터베이스도 고칠 수 있는 계정이라는 것도 알린다. sudo 비밀번호를 입력해야 하므로 사용자가 Claude Code 가 아닌 별도 터미널에서 실행하게 한다. 실제 경로를 넣은 명령을 준다.
   ```bash
   bash ~/db-backup/bin/create-restore-user.sh ~/db-backup/conf/shop.conf
   ```
   계정 만들기, 전환 권한 주기, 비밀번호 저장, 설정 파일에 `RESTORE_USER` 적기를 모두 한다. 끝나면 설정 파일에 `RESTORE_USER` 가 있는지 확인한다.
   이미 만든 `restore_user` 에 전환 권한만 없을 때도 같은 명령을 다시 실행하면 그 권한만 준다.
3. **AWS RDS 같은 관리형 데이터베이스일 때** : 데이터베이스를 만들 때 정한 관리자 계정을 `RESTORE_USER` 에 적고, `set-password.sh --restore` 로 비밀번호를 저장한다. 관리자 계정이 `DB_USER` 로 전환할 수 없으면 소유자가 관리자 계정이 되므로, 관리자 계정으로 `GRANT <DB_USER> TO <관리자 계정>` 을 실행할지 묻는다(PostgreSQL 16 이상은 뒤에 `WITH INHERIT FALSE, SET TRUE` 를 붙인다). 관리형 데이터베이스에서는 시험하지 않았다.

## 백업 상태 점검
- `BACKUP_DIR` 의 최근 파일 날짜 · 크기, `<DB이름>.log` 와 `~/db-backup/cron.log` 의 끝부분을 본다.
- 먼저 `crontab -l` 로 백업 주기를 본다. 최근 백업이 그 주기보다 오래됐거나(매일이면 하루, 일 · 목이면 나흘), 크기가 갑자기 줄었거나, 로그에 `FAIL` 이나 다른 오류가 있으면 원인을 찾아 알린다.
- 다른 서버의 데이터베이스면 서버에 접속해서 본다. 내려받는 설정(`PULL_FROM`)이 있으면 `PULL_DIR` 의 최근 파일과 `<DB이름>.pull.log` 도 본다.
- 다른 곳으로 복사하지 못한 파일이 있으면 다시 보낼지 묻는다.
- 파일이 있다는 것만으로 복구가 된다고 말하지 않는다. 복구해 본 적이 없으면 그렇게 알린다.

## 복구
```bash
bash ~/db-backup/bin/restore.sh ~/db-backup/conf/shop.conf <백업 파일> [새 데이터베이스 이름]
```
- 이름을 주지 않으면 `restore_check_날짜_시각` 으로 만든다.
- 새 데이터베이스를 만들 권한이 없다고 나오면 위의 "복구용 계정"을 따른다.
- 새 데이터베이스는 원본과 같은 인코딩 · 로캘로 만든다. 다른 서버에 그 로캘이 없으면 만들지 못한다.
- 확장(extension) 중 일부(`pg_stat_statements` 등), `FOR ALL TABLES` publication, 이벤트 트리거는 superuser 만 만들 수 있다. `restore.sh` 가 `WARN` 으로 미리 알리고, 권한이 없으면 복구가 실패한다. CREATEDB 권한만으로는 안 된다. 무엇 때문인지 알리고, superuser 계정을 `RESTORE_USER` 로 써서 복구할지 사용자가 정하게 한다. 이때 superuser 의 비밀번호가 `.pgpass` 에 저장된다는 것도 알린다.
- 복구한 데이터베이스의 소유자는 `DB_USER` 가 된다. 원본의 소유자가 여럿이었어도 모두 `DB_USER` 로 모은다. superuser 로 복구하면 원본의 소유자를 그대로 살린다.
- `[복구 결과]` 의 소유자 줄에 "데이터 확인용"이라고 나오면 서비스 계정으로는 테이블을 읽지 못한다. 아래 줄의 이유를 알리고, 전환 권한이 없어서라면 `create-restore-user.sh` 를 다시 실행한 뒤 새 이름으로 복구한다.
- 다른 계정에 따로 준 접근 권한(GRANT)과 `ALTER DATABASE ... SET` 으로 정한 설정(시간대 등)은 복구하지 않는다. 원본에 있으면 서비스에 연결하기 전에 따로 설정해야 한다고 알린다.
- 서비스를 복구한 데이터베이스로 바꾸려면 서비스 설정의 데이터베이스 이름을 바꾸고 서버를 다시 시작한다. 이 일은 사용자가 정하게 한다.
- 끝에 나오는 `행 수 비교` 를 그대로 알린다. 지금의 원본과 비교하므로 백업 뒤에 바뀐 만큼은 차이가 날 수 있다. 행 수가 같다는 것이지 내용까지 비교한 것은 아니다. "하지 못함"이면 비교했다고 말하지 않는다.
- 확인용 데이터베이스와 복구에 실패해 만들다 만 데이터베이스는 자리를 차지한다. 이름을 알려 주고, 지우는 일은 사용자가 정하게 한다.

## 마칠 때 알릴 것
스크립트 출력은 사용자에게 보이지 않을 수 있다. 백업이나 복구를 할 때마다 끝에 나오는 `[백업 결과]` · `[가져오기 결과]` · `[복구 결과]` 의 내용을 답변 맨 앞에 표로 옮겨 적는다. 경로는 줄이지 않고 전체를 적는다.
- **백업** : 데이터베이스, 저장한 파일의 전체 경로와 크기, 다른 곳에 복사했는지
- **가져오기** : 가져온 서버, 새로 받은 수, 보관하는 폴더의 전체 경로, 최근 백업
- **복구** : 사용한 백업 파일의 전체 경로, 복구한 새 데이터베이스의 이름과 서버 주소, 소유자, 원본은 바뀌지 않았다는 것, 열어 보는 명령, `행 수 비교` 의 결과

백업을 설정했을 때는 아래도 빠짐없이 알린다. 하지 않은 것은 하지 않았다고 적는다.
- 실행 주기와 시각, 자동 실행은 아직 한 번도 돌지 않았다는 것
- 백업 파일이 쌓이는 폴더와 보관 기간, 복구를 확인했는지
- 서버가 고장 나면 백업도 함께 사라지므로 가끔 내려받아 따로 보관해야 한다는 것. 파일에는 고객 정보가 들어 있어 프로젝트 폴더나 공유 폴더에 두지 않는다는 것
- 실패해도 알림이 오지 않으므로 가끔 "백업이 잘 되고 있는지 확인해 줘"라고 요청해야 한다는 것
- 비밀번호가 `.pgpass` 에 암호화되지 않은 채 있어 `conf` 폴더를 공유하거나 git 에 올리면 안 된다는 것. 데이터베이스 비밀번호를 바꾸면 다시 저장해야 한다는 것
- 복구용 계정을 만들었으면 원본 데이터베이스도 고칠 수 있는 계정이라는 것
- 확인용 데이터베이스의 이름과, 지울지 정해야 한다는 것
