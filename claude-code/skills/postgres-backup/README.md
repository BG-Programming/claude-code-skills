# postgres-backup

**English** · [한국어](#한국어)

> 🌐 Made by **[bgprogramming.com](https://bgprogramming.com)**. Lessons and developer resources are on the website.
>
> 📖 Documentation for this skill: **[Commands for Backing Up and Restoring PostgreSQL](https://bgprogramming.com/setup/manual/postgresql-backup-restore)** explains the commands this skill uses, such as `pg_dump`, `pg_restore`, `.pgpass` and cron.

A Claude Code plugin that backs up a PostgreSQL database on a Linux server automatically every day, and restores it into a new database to check that the backup works.

As long as the database server runs Linux, your own computer can be Windows, macOS or Linux. Backups run on the server, and the files are stored there.

Works in English and Korean. You choose the language at the start of setup.

## Install
Paste this into Claude Code:
```
/plugin install bgprogramming --marketplace BG-Programming/claude-code-skills
```

## Usage

### 1. First-time setup
Ask Claude Code as below. To call the skill directly, use `/bgprogramming:postgres-backup`.
```
Set up automatic daily backups for my database.
```
Claude asks for the following along the way. Having the answers ready makes it quicker.

| Claude asks for | Example |
|---|---|
| Language | English or Korean |
| Where the database is | This computer, or another server |
| How to connect to the server (if it is another server) | Address, user name, path to the key file |
| Which database to back up | `shop` (production) |
| How often and when to back up | Every day at 4 a.m., or Sundays and Thursdays at 4 a.m. |
| How long to keep backups | 14 days |
| Whether to copy backup files to your computer regularly (if the database is on another server and your computer runs Linux) | Yes, every day at 10 a.m. |

Do not type passwords or the contents of key files into the chat. The password is either copied from the `.env` file on the server or typed by you in a separate terminal.

Creating the restore account needs sudo, so you run one command that Claude gives you in a separate terminal.

At the end of setup, Claude makes one backup, restores it into a new database, and shows whether the row count of each table matches the original.

### 2. Day to day
| What you want | What to ask |
|---|---|
| Check that backups are working | "Check whether my backups are working." |
| Back up right now | "Back up the database now." |
| Change the schedule | "Back up only on Sundays and Thursdays." |
| Download a file | "Download the latest backup file to my computer." |
| Copy files to your computer regularly (Linux only) | "Copy the backup files to my computer every day." |

### 3. When you need your data back
```
Restore yesterday's backup into a new database.
```
The original is left as it is, and the backup is restored into a new database. After checking the data, change the database name in your service's settings to the new name and restart the server. Your service then uses the restored data.
**Data that arrived after the backup is not in the backup file.** If the backup runs at 4 a.m. and something goes wrong at 6 p.m., the 14 hours of data in between cannot be recovered from it. Before switching, check whether anything needs to be moved over from the original.

## How it works
```
Claude Code on your computer
   │  connects over SSH once, to install
   ▼
Linux server with the database
   ├─ cron runs backup.sh at the scheduled time
   ├─ saves a dated file in ~/db-backup/files
   ├─ deletes files past the retention period
   └─ restore.sh restores into a new database when needed
```
Once installed, the server backs up on its own. Your computer and Claude Code can be turned off.

| Folder on the server | Contents |
|---|---|
| `~/db-backup/bin` | Scripts |
| `~/db-backup/conf` | Settings and the password (`.pgpass`) |
| `~/db-backup/files` | Backup files and logs |

## Keeping backup files
Backup files are kept in `~/db-backup/files` on the server and deleted after 14 days (you can change this). The 3 most recent files are always kept, whatever their age.
**If the server is lost, the backups are lost with it.** Download important files from time to time and keep them somewhere else. The command below is the same on Windows 10 and 11, macOS and Linux.
```
scp -i <key file> <user>@<server>:db-backup/files/<file name> .
```
If your computer runs Linux, it can also copy the files on a schedule. Choose this during setup, or ask for it later. Copying happens only while your computer is on; files it missed are copied the next time, as long as they are still on the server. On Windows and macOS, ask Claude to download a file whenever you need one.

## How the password is stored
The password is stored in plain text in a `.pgpass` file, the standard PostgreSQL method. Its permissions are 600, so other regular accounts on the server cannot read it, but programs running under the same account and server administrators can. Encrypting it would not change this: for backups to run unattended, the decryption key would have to be on the same server.
**Do not share the `~/db-backup/conf` folder or commit it to git.** That would expose the password. Backup files contain your customers' data as is, so treat them the same way.

## What it accesses
- **Your database**: `pg_dump` reads the database being backed up. Restores write only to a new database. If you create the restore account, one account is added to the PostgreSQL server.
- **Your files**: It writes to `~/db-backup` and adds a line to the crontab on the server. If you choose regular copies, it does the same on your computer. With your agreement, it copies the database password from your `.env` into `.pgpass`.
- **The network**: It connects only to your database, to your server over SSH, and to the place you set in `COPY_TO`. Nothing is sent to BG Programming, and there is no usage tracking.
- **Claude**: Claude sees the output of the commands it runs, such as database names, table names and row counts. The skill tells Claude not to print passwords or `.env` values.

## Scripts
Messages are printed in the language you chose. To change it, set `MSG_LANG` in the settings file in `~/db-backup/conf` to `en` or `ko`. Errors from PostgreSQL itself follow the server's language settings.

- `backup.sh`: Saves the database to a dated file and deletes backup files past the retention period.
- `restore.sh`: Restores a backup file into a new database with the same encoding and locale as the original. The service account becomes the owner, so your service can connect and use it right away. It never restores into an existing database. When it finishes, it compares the row count of each table with the original as it is now.
- `pull.sh` (optional, only if your computer runs Linux): Runs on your computer, not on the server. Copies backup files from the server to your computer. It does not overwrite files it already has, and it reports a failure if backups on the server seem to have stopped.
- `set-password.sh`: Saves a password to `~/db-backup/conf/.pgpass` after connecting with it successfully. It takes the password from a password variable or `DATABASE_URL` in `.env`, or you type it in. The password is never shown on screen.
- `create-restore-user.sh`: Creates a database account used only for restoring. The account can create new databases and make the service account the owner of a restored database. You run it once in a terminal (needs sudo).

## Requirements
- Database server: Linux, bash, GNU findutils, `flock`, cron
- Your computer: `ssh` and `scp`, plus a key for the server (Windows 10 and 11 and macOS include both programs)
- PostgreSQL 15 or later and its client tools (`pg_dump`, `pg_restore`, `psql`)
- To copy to another server (`COPY_TO`) or use `pull.sh`: `rsync` and an SSH key

Tested on Ubuntu 24.04 with PostgreSQL 18 and 19. Backing up and pulling files were also tested on AWS EC2 (Ubuntu 22.04, PostgreSQL 16). Other distributions and versions have not been tested yet. Managed databases such as AWS RDS, and installing to a server from Windows or macOS, have not been tested yet either. Alpine is not supported in its default state.

## What it does not do
- It does not adjust the backup time for daylight saving time. If the server's time zone has none (UTC, for example), backups run an hour off for part of the year in regions that use it.
- It cannot restore to an arbitrary point in time, only to the moment a backup was made. If your data is large, or you cannot afford to lose even a few minutes of it, use continuous WAL archiving ([PostgreSQL documentation](https://www.postgresql.org/docs/current/continuous-archiving.html)) or your cloud provider's automatic backups.
- The restore account cannot restore databases containing things only a superuser can create: some extensions such as `pg_stat_statements`, `FOR ALL TABLES` publications, and event triggers. Restore those with a superuser account.
- It backs up the whole database, but not the server's user accounts (roles) or files such as uploaded images.
- It does not restore access granted to other accounts (GRANT) or settings made with `ALTER DATABASE ... SET`, such as the time zone.
- It does not encrypt backup files or the stored password. See "How the password is stored" above.
- It does not send an alert when a backup fails. Failures are only written to the log.
- It does not delete old files copied to another server, and it does not resend files that failed to copy.

---

# 한국어

> 🌐 **[bgprogramming.com](https://bgprogramming.com)** 에서 만들었습니다. 강의와 개발 자료를 홈페이지에서 볼 수 있습니다.
>
> 📖 이 스킬과 관련된 문서 : **[PostgreSQL 백업과 복구에 사용하는 명령](https://bgprogramming.com/setup/manual/postgresql-backup-restore)** — 스킬이 쓰는 `pg_dump` · `pg_restore` · `.pgpass` · cron 을 설명합니다.

Linux 서버의 PostgreSQL 데이터베이스를 매일 자동으로 백업하고, 새 데이터베이스에 복구해 확인하는 Claude Code 플러그인입니다.

데이터베이스가 있는 서버가 Linux 면, 내 컴퓨터는 윈도우 · 맥 · 리눅스 어느 것이든 됩니다. 백업은 서버에서 돌고, 파일도 서버에 쌓입니다.

한국어와 영어를 지원합니다. 처음 설정할 때 언어를 고릅니다.

## 설치
Claude Code 입력창에 붙여 넣습니다.
```
/plugin install bgprogramming --marketplace BG-Programming/claude-code-skills
```

## 사용 방법

### 1. 처음 설정하기
Claude Code 에 이렇게 요청합니다. 직접 부를 때는 `/bgprogramming:postgres-backup` 을 씁니다.
```
데이터베이스를 매일 자동으로 백업하도록 설정해 줘.
```
Claude 가 진행하면서 아래를 물어봅니다. 미리 알아 두면 빨리 끝납니다.

| 물어보는 것 | 예 |
|---|---|
| 언어 | 한국어 또는 영어 |
| 데이터베이스가 있는 곳 | 이 컴퓨터, 또는 다른 서버 |
| 서버에 접속하는 방법(다른 서버일 때) | 주소, 사용자 이름, 키 파일의 위치 |
| 백업할 데이터베이스 | `shop` (운영용) |
| 백업 주기와 시각 | 매일 새벽 4시, 일 · 목 새벽 4시 |
| 보관 기간 | 14일 |
| 백업 파일을 내 컴퓨터에도 주기적으로 복사할지(데이터베이스가 다른 서버에 있고 내 컴퓨터가 Linux 일 때) | 예, 매일 오전 10시 |

비밀번호와 키 파일의 내용은 채팅에 적지 마세요. 비밀번호는 서버의 `.env` 에서 옮기거나, 별도 터미널에서 직접 입력합니다.

복구용 계정을 만들 때는 sudo 권한이 필요해서, Claude 가 알려 주는 명령 한 줄을 별도 터미널에서 직접 실행합니다.

설정이 끝나면 백업을 한 번 만들고, 새 데이터베이스에 복구해 테이블별 데이터 수가 원본과 같은지 보여 줍니다.

### 2. 평소에
| 하고 싶은 일 | 요청 |
|---|---|
| 잘 되고 있는지 보기 | "백업이 잘 되고 있는지 확인해 줘." |
| 지금 한 번 백업하기 | "지금 백업해 줘." |
| 주기 바꾸기 | "백업을 일요일과 목요일에만 해 줘." |
| 파일 내려받기 | "최근 백업 파일을 내 컴퓨터로 내려받아 줘." |
| 내 컴퓨터로 주기적으로 복사하기(Linux 만) | "백업 파일을 매일 내 컴퓨터로 복사해 줘." |

### 3. 데이터를 되살려야 할 때
```
어제 백업을 새 데이터베이스에 복구해 줘.
```
원본은 그대로 두고 새 데이터베이스에 복구합니다. 데이터를 확인한 뒤 서비스 설정의 데이터베이스 이름을 새 이름으로 바꾸고 서버를 다시 시작하면, 서비스가 복구한 데이터를 씁니다.
**백업한 뒤에 들어온 데이터는 백업 파일에 없습니다.** 새벽 4시에 백업하고 저녁 6시에 사고가 나면, 그사이 14시간의 데이터는 되살리지 못합니다. 바꾸기 전에 원본에서 옮길 것이 있는지 확인하세요.

## 동작하는 방식
```
내 컴퓨터의 Claude Code
   │  처음 한 번, SSH 로 접속해 설치
   ▼
데이터베이스가 있는 Linux 서버
   ├─ 정한 시각에 cron 이 backup.sh 를 실행
   ├─ ~/db-backup/files 에 날짜별 파일로 저장
   ├─ 보관 기간이 지난 파일을 삭제
   └─ 필요할 때 restore.sh 로 새 데이터베이스에 복구
```
설치한 뒤에는 서버가 혼자 백업합니다. 내 컴퓨터와 Claude Code 는 꺼져 있어도 됩니다.

| 서버의 폴더 | 들어 있는 것 |
|---|---|
| `~/db-backup/bin` | 스크립트 |
| `~/db-backup/conf` | 설정 파일과 비밀번호(`.pgpass`) |
| `~/db-backup/files` | 백업 파일과 실행 기록 |

## 백업 파일 보관
백업 파일은 서버의 `~/db-backup/files` 에 쌓이고, 14일(바꿀 수 있음)이 지나면 지워집니다. 최근 3개는 날짜와 상관없이 남깁니다.
**서버가 고장 나면 백업도 함께 사라집니다.** 중요한 파일은 가끔 내려받아 따로 보관하세요. 아래 명령은 윈도우 10 · 11, 맥, 리눅스에서 같습니다.
```
scp -i <키 파일> <사용자>@<서버>:db-backup/files/<파일 이름> .
```
내 컴퓨터가 Linux 면 정한 시각마다 자동으로 복사할 수도 있습니다. 처음 설정할 때 고르거나 나중에 요청하면 됩니다. 내 컴퓨터가 켜져 있을 때만 복사하고, 꺼져 있어서 놓친 파일은 서버에 남아 있으면 다음에 가져옵니다. 윈도우와 맥에서는 필요할 때마다 Claude 에게 내려받아 달라고 하세요.

## 비밀번호 보관
비밀번호는 PostgreSQL 의 표준 방식인 `.pgpass` 파일에 평문으로 저장합니다. 권한이 600 이라 서버의 다른 일반 계정은 읽지 못하지만, 같은 계정으로 실행되는 프로그램과 서버 관리자는 읽을 수 있습니다. 새벽에 혼자 실행되려면 푸는 열쇠도 같은 서버에 있어야 해서, 암호화해도 이 점은 달라지지 않습니다.
**`~/db-backup/conf` 폴더를 공유하거나 git 에 올리지 마세요.** 비밀번호가 그대로 새어 나갑니다. 백업 파일에도 고객 정보가 그대로 들어 있으니 똑같이 다뤄 주세요.

## 접근하는 것
- **데이터베이스** : `pg_dump` 로 백업할 데이터베이스를 읽습니다. 복구는 새 데이터베이스에만 씁니다. 복구용 계정을 만들면 PostgreSQL 서버에 계정이 하나 늘어납니다.
- **파일** : 서버의 `~/db-backup` 에 파일을 만들고 crontab 에 한 줄을 더합니다. 주기적인 복사를 고르면 내 컴퓨터에도 똑같이 합니다. 동의하면 `.env` 의 데이터베이스 비밀번호를 `.pgpass` 로 옮겨 적습니다.
- **네트워크** : 내 데이터베이스, SSH 로 접속하는 내 서버, `COPY_TO` 에 적은 곳에만 접속합니다. BG Programming 으로 보내는 것은 없고, 사용 기록도 모으지 않습니다.
- **Claude** : Claude 는 실행한 명령의 결과(데이터베이스 이름, 테이블 이름, 행 수 등)를 봅니다. 비밀번호와 `.env` 의 값은 출력하지 않도록 스킬에 적어 두었습니다.

## 스크립트
메시지는 처음에 고른 언어로 나옵니다. 바꾸려면 `~/db-backup/conf` 에 있는 설정 파일의 `MSG_LANG` 을 `ko` 나 `en` 으로 고치세요. PostgreSQL 이 직접 내는 오류는 서버의 언어 설정을 따릅니다.

- `backup.sh` : 데이터베이스를 읽어 날짜별 파일로 저장하고, 보관 기간이 지난 백업 파일을 지웁니다.
- `restore.sh` : 백업 파일을 원본과 같은 인코딩 · 로캘의 새 데이터베이스에 복구합니다. 소유자는 서비스 계정이 되어 서비스가 그대로 접속해 쓸 수 있습니다. 이미 있는 데이터베이스에는 복구하지 않습니다. 끝나면 테이블별 데이터 수를 지금의 원본과 비교해 보여 줍니다.
- `pull.sh` (선택, 내 컴퓨터가 Linux 일 때만) : 서버가 아니라 내 컴퓨터에서 실행합니다. 서버의 백업 파일을 가져와 따로 보관합니다. 이미 가져온 파일은 덮어쓰지 않고, 서버의 백업이 멈춘 것 같으면 실패로 알립니다.
- `set-password.sh` : 접속에 성공한 비밀번호를 `~/db-backup/conf/.pgpass` 에 저장합니다. `.env` 의 비밀번호 변수나 `DATABASE_URL` 에서 옮기거나 직접 입력합니다. 비밀번호는 화면에 나오지 않습니다.
- `create-restore-user.sh` : 복구할 때만 쓰는 데이터베이스 계정을 만듭니다. 새 데이터베이스를 만들 권한과, 복구한 데이터베이스의 소유자를 서비스 계정으로 만들 권한을 줍니다. 사용자가 터미널에서 한 번 실행합니다(sudo 필요).

## 필요한 것
- 데이터베이스가 있는 서버 : Linux, bash, GNU findutils, `flock`, cron
- 내 컴퓨터 : 서버에 접속할 `ssh` · `scp` 와 접속 키(윈도우 10 · 11 과 맥에는 들어 있습니다)
- PostgreSQL 15 이상과 그 클라이언트(`pg_dump` · `pg_restore` · `psql`)
- 다른 서버로 복사하거나(`COPY_TO`) `pull.sh` 를 쓰려면 `rsync` 와 SSH 키

Ubuntu 24.04 에서 PostgreSQL 18 · 19 로 시험했습니다. 백업과 가져오기는 AWS EC2(Ubuntu 22.04 · PostgreSQL 16)에서도 시험했습니다. 다른 배포판과 버전에서는 아직 시험하지 않았습니다. AWS RDS 같은 관리형 데이터베이스와, 윈도우와 맥에서 서버에 설치하는 것도 아직 시험하지 않았습니다. Alpine 은 기본 상태로는 지원하지 않습니다.

## 하지 않는 일
- 서머타임에 맞춰 백업 시각을 바꾸지 않습니다. 서버의 시간대에 서머타임이 없으면(UTC 등) 서머타임을 쓰는 지역에서는 일 년 중 일부 기간에 한 시간 어긋납니다.
- 원하는 시점으로 되돌리지 못합니다. 되돌릴 수 있는 것은 백업을 만든 시점뿐입니다. 데이터가 크거나 몇 분 치도 잃으면 안 되는 서비스라면, WAL 을 계속 보관하는 방식([PostgreSQL 공식 문서](https://www.postgresql.org/docs/current/continuous-archiving.html))이나 클라우드의 자동 백업을 쓰세요.
- 관리자(superuser)만 만들 수 있는 것이 든 데이터베이스는 복구용 계정으로 복구하지 못합니다. `pg_stat_statements` 같은 일부 확장, `FOR ALL TABLES` publication, 이벤트 트리거입니다. 관리자 계정으로 복구해야 합니다.
- 데이터베이스 전체를 담지만, 서버의 사용자 계정(role)과 업로드한 이미지 같은 파일은 백업하지 않습니다.
- 다른 계정에 따로 준 접근 권한(GRANT)과 `ALTER DATABASE ... SET` 으로 정한 설정(시간대 등)은 복구하지 않습니다.
- 백업 파일과 저장한 비밀번호를 암호화하지 않습니다. 위의 "비밀번호 보관"을 읽어 주세요.
- 백업이 실패해도 알림을 보내지 않습니다. 로그에만 남습니다.
- 다른 서버로 복사한 오래된 파일을 지우지 않고, 복사에 실패한 파일을 다시 보내지 않습니다.
