---
name: postgres-backup
description: Sets up automatic daily backups of a PostgreSQL database on a Linux server, checks the state of existing backups, downloads backup files to the user's computer once or on a schedule, and restores a backup file into a new database to verify it. Use when the user says things like "set up a database backup", "are my DB backups working?", "restore from a backup", "download the backups to my computer", "copy the backups to my computer every day", "데이터베이스 백업 설정해 줘", "DB 백업 잘 되고 있어?", "백업으로 복구해 줘", "백업 파일 내 컴퓨터로 가져와 줘" or "백업 파일 매일 내 컴퓨터로 복사해 줘".
---

# PostgreSQL backup and restore

The user may not be a developer. Run the commands for them and explain the results in plain words.
Reply in the user's language, or in the language they chose if they were asked to choose one. The scripts print their messages in Korean or English, depending on `MSG_LANG` in the settings file (`ko` or `en`; Korean if it is missing). If the user writes in a language other than the script's, translate the messages when you report them. Errors that come from PostgreSQL, ssh or rsync themselves follow the server's own language settings, not `MSG_LANG`.

## Rules
- Never delete or overwrite an existing database. Do not use `DROP`, `TRUNCATE`, `dropdb` or `pg_restore --clean`.
- Restore only into a new database, with `restore.sh`. If the data has to go back into the production database, first check the restored data, then explain how it could be moved and what that would affect, and let the user decide.
- Never accept a password in chat, print it on screen, or write it in the settings file, a command or crontab.
- When looking for connection details in a project's `.env` or similar, read only the DB name, address, port and user. For the password, check only the variable name and never print the value. Addresses such as `DATABASE_URL` contain the password, so do not open the file as is; read `.env` as below. Only the address, port, user and DB name are shown, and every other value appears as `***`.
  ```bash
  grep -iE '^[[:space:]]*(export[[:space:]]+)?[A-Z0-9_]*(DB|PG|POSTGRES|DATABASE)[A-Z0-9_]*[[:space:]]*=' <.env file> | sed -E -e 's/[[:space:]]#.*//' \
    -e '/^[^=]*=[[:space:]]*.?(jdbc:)?postgres(ql)?([+][a-z0-9_]+)?:\/\//{' -e 's#(://[^:/@]*:).*@#\1***@#' -e 's#[?].*#?***#' -e b -e '}' \
    -e '/^[^=]*(HOST|PORT|USER|USERNAME|NAME|DATABASE|_DB)[[:space:]]*=[^=]*$/b' -e 's/=.*/=***/'
  ```
- Backup files contain customer data. Do not put them in a git repository or a folder served on the web.

## Setting up backups
**Choose the language first.** Before anything else, ask the user to choose Korean or English, with a question that shows both languages: "한국어 / English?". Ask even if the language seems obvious from the request, and wait for the answer before asking anything else. Use the chosen language for the rest of the setup, and write it as `MSG_LANG` in every settings file you create. If a settings file on this server already has `MSG_LANG`, use that value and do not ask.
To change the language later, change only `MSG_LANG` in the settings file. Existing logs are left as they are.

Everything the user has to do is gathered in stage 1. Once preparation is done, make a backup and verify a restore without a break. Briefly describe the three stages at the start.

Next, ask whether the database to back up is on this computer or on another server (a production server). If it is on another server, also follow "Database on another server" below.
By default, the job ends with backups accumulating on the server that has the database. The scripts run on that server, so if it runs Linux, go ahead even if the user's computer runs Windows or macOS.

### Stage 1: Preparation
1. **Check the environment**: Do this on the server that has the database. Check that `uname -s` says Linux and that `bash`, `pg_dump`, `pg_restore`, `psql`, `flock` and `crontab` exist. Also check that `bash -c 'find --version'` prints `GNU findutils` (in Claude Code's shell, `find` may be replaced by another program, so check through `bash -c`. The scripts do not run with Alpine's default `find`). If the server that has the database is not Linux, say that these scripts do not fit and stop.
   If something is missing, tell the user what needs to be installed and, if they agree, install it the way the distribution does. The cron package and service names are `cron` and `cron` on Debian and Ubuntu, `cronie` and `crond` on RHEL-family distributions, Fedora and Amazon Linux, and `cronie` and `cronie` on Arch.
2. **Confirm the target and the time**: In a single question, have the user confirm the name of the database to back up, whether it is for development or production, how often to run (daily by default), at what time, and how many days to keep backups (14 by default; suggest longer if backups are not daily). To suggest a database name, read the project's `.env` first, as described in "Rules". Do not proceed on guessed values.
   If the database is on another server and the user's computer runs Linux (check `uname -s` on the user's computer), also ask in the same question whether to copy the backup files to this computer regularly. Explain why in one sentence: if the server is lost, the backups on it are lost too. If they say no, tell them they can ask for it later. Do not ask when the database is on this computer, or when the user's computer runs Windows or macOS.
3. **Install the scripts**: The plugin folder may move when the plugin is updated, so copy the scripts and use the copies. If the same file already exists, show the differences and ask.
   ```bash
   mkdir -p ~/db-backup/bin && mkdir -p -m 700 ~/db-backup/conf
   cp "${CLAUDE_SKILL_DIR}/scripts/backup.sh" "${CLAUDE_SKILL_DIR}/scripts/restore.sh" "${CLAUDE_SKILL_DIR}/scripts/set-password.sh" "${CLAUDE_SKILL_DIR}/scripts/create-restore-user.sh" ~/db-backup/bin/
   ```
   The folders are split as follows. Files in `bin` may be overwritten when the plugin changes; `conf` holds the user's settings and must not be overwritten.
   ```
   ~/db-backup/bin/      scripts
   ~/db-backup/conf/     settings files and the password (.pgpass), permissions 700
   ~/db-backup/files/    backup files and logs
   ```
   If the scripts and settings files are directly under `~/db-backup`, that is the old layout. It still works. Ask whether to move it. When moving, put the scripts in `bin`, and all `.conf` files together with `.pgpass` in `conf` (`.pgpass` is looked up in the same folder as the settings file). Update the paths in crontab too, and run one backup to check.
4. **Settings file**: Create `~/db-backup/conf/<DB name>.conf` with permissions 600. Leave out items that would be empty.
   ```bash
   MSG_LANG="en"   # language of the script messages: ko or en
   DB_NAME="shop"
   DB_HOST="localhost"
   DB_PORT="5432"
   DB_USER="shop_user"
   BACKUP_DIR="/home/user/db-backup/files"
   KEEP_DAYS=14    # delete backups older than this many days
   KEEP_MIN=3      # number of recent backups to keep whatever their age
   # PG_BIN="/usr/lib/postgresql/18/bin"
   # RESTORE_USER="restore_user"    # account used only for restoring (when DB_USER lacks CREATEDB)
   # COPY_TO="backup@other-server:/backup/shop"    # also copy to another place (rsync)
   ```
5. **Check the connection**: Run `SHOW server_version` with `PGPASSFILE=~/db-backup/conf/.pgpass psql -w -h <DB_HOST> -p <DB_PORT> -U <DB_USER> -d <DB_NAME>`. If the major version of `pg_dump --version` is lower than the server's, the backup fails, so set `PG_BIN` to the folder of a matching version. This is usually `/usr/lib/postgresql/<version>/bin` on Debian and Ubuntu, and `/usr/pgsql-<version>/bin` on RHEL-family distributions.
   If it says a password is needed, follow "Storing the password" below and check again.
   Once connected, compare `DB_USER` with the table owners to see whether it is the account the service really uses, because `DB_USER` becomes the owner of a restored database. If they differ, ask the user which account is right (some setups use separate accounts for creating tables and for the service's connections).
   ```sql
   SELECT tableowner, count(*) FROM pg_tables WHERE schemaname NOT IN ('pg_catalog', 'information_schema') GROUP BY 1 ORDER BY 2 DESC;
   ```
6. **Prepare restore privileges**: Follow "Restore account" below to see whether restoring is possible, and create the account if it is not. Prepare this now, not after an incident.
   If the account cannot be created (no sudo rights, for example), continue with the backup and skip the restore check.
   Also check, as `DB_USER`, whether the original contains anything only a superuser can create. If there are results, tell the user that a restore with the restore account may fail, and follow the item on extensions in "Restoring" below.
   ```sql
   SELECT 'extension ' || e.extname FROM pg_extension e JOIN pg_available_extension_versions v ON v.name = e.extname AND v.version = e.extversion WHERE v.superuser AND NOT v.trusted
   UNION ALL SELECT 'publication ' || pubname FROM pg_publication WHERE puballtables
   UNION ALL SELECT 'event trigger ' || evtname FROM pg_event_trigger;
   ```

### Stage 2: Back up and try a restore
7. **Back up once**: Run `bash ~/db-backup/bin/backup.sh ~/db-backup/conf/<DB name>.conf` and check for `OK` and the file size.
8. **Verify a restore**: Do this right after the backup. Restore the file just made into a new database, following "Restoring" below. `restore.sh` compares the row count of each table with the original and shows the result. If the data is large enough to put a load on the server, ask first.
   If the restore did not work, leave the backup file in place and tell the user that the restore could not be verified, and why.

### Stage 3: Automatic runs
9. **Scheduled runs**: Add one line to crontab with the frequency and time confirmed in stage 1. cron follows the server's time zone, so check it with `date` and convert the user's local time. For example, if the server is on UTC, 4 a.m. in Korea is `0 19 * * *`. If specific weekdays were chosen, shift them too when the converted time falls on a different day (one day earlier in this example). If the user's region has daylight saving time and the server's time zone does not (UTC, for example), the backup runs an hour off for part of the year. Setting `TZ` or `CRON_TZ` does not fix this on every distribution, so tell the user which months will be off and by how much, and let them decide whether that is acceptable. Look at the existing contents with `crontab -l` first and keep them as they are. If the same line is already there, do not add it. Write full paths.
   ```
   0 4 * * * /bin/bash /home/user/db-backup/bin/backup.sh /home/user/db-backup/conf/shop.conf >>/home/user/db-backup/cron.log 2>&1
   ```
   Output goes to `cron.log`. Failures that happen before the backup folder is used, such as a missing settings file, are recorded only there.
   After adding the line, confirm it with `crontab -l` and check that the cron service is running.
10. **Explain storage**: Tell the user which folder the backup files accumulate in and how long they are kept, and that if the server is lost the backups are lost with it, so they should download files from time to time and keep them elsewhere. If they have another Linux server to copy to, `COPY_TO` can be used.
    If `COPY_TO` is used, tell them two things: old files at the destination are not deleted and keep accumulating, and a file that failed to copy is not sent again the next day.

## Database on another server
The user's computer can be Windows or macOS. Backups and scheduled runs all happen on the server; the user's computer is only used to connect with `ssh` and `scp` during installation. Carry out stages 1 to 3 on the server, with these differences.
1. **Connecting**: Ask for the SSH address, the user and the location of the key file. Do not open the contents of the key. If this is the first connection to the server, have the user connect once in a separate terminal to verify the server. Do not use options that turn off server verification (`StrictHostKeyChecking=no`).
2. **Look without changing anything**: Do the environment check on the server. Also look at free disk space (`df -h`) and the existing crontab. Report the results and get the user's agreement before installing.
3. **Installing**: Create the folders on the server and copy the scripts with `scp`. Create the settings file on the server too, and write `BACKUP_DIR` as a full path on the server. Files sent from Windows may not run on the server because of their line endings (CRLF), so after copying, run this on the server.
   ```bash
   sed -i 's/\r$//' ~/db-backup/bin/*.sh ~/db-backup/conf/*.conf
   ```
4. **Password**: Move it from the server's `.env` within the server only. Do not bring it to the user's computer.
5. **Commands the user runs**: For scripts that need a password or sudo to be typed, have the user run them in a separate terminal like this.
   ```bash
   ssh -t -i <key file> <user>@<server> "bash ~/db-backup/bin/create-restore-user.sh ~/db-backup/conf/shop.conf"
   ```
6. **Backup and restore check**: Look at the database size and do this only when there is enough free disk space. The restore check also goes into a new database on the server.
7. **Explain storage**: When setup is finished, always tell the user the following.
   - Which folder on the server the backup files accumulate in, and that they are deleted after `KEEP_DAYS`.
   - If the server is lost, the backups are lost with it. The user should download important files from time to time and keep them elsewhere. The download command is the same on Windows 10 and 11, macOS and Linux. Tell them that you will do it for them if they ask you to download a backup file.
     ```bash
     scp -i <key file> <user>@<server>:db-backup/files/<file name> .
     ```
   - Downloaded files contain real customer data. They should not be kept in a project folder or a shared folder.
8. **Regular downloads**: If the user said yes to this in stage 1, follow "Regular downloads" below now, after the server's crontab line is confirmed. The setup is finished only when the first download has succeeded. If it does not succeed, the server's backup still works; tell the user that only the copying is not set up, and why.

## Downloading backup files to the user's computer
The user can ask for this at any time after setup. Do not repeat the backup setup. If the SSH address, the key file or the DB name is not known from this conversation or from a settings file in `~/db-backup/conf` on the user's computer, ask. If there are no backups on the server yet, say so and offer to set them up first.
- **Once** ("download the backups to my computer"): If `PULL_FROM` is already set in a settings file on this computer, run `pull.sh` with it. Otherwise find the latest file on the server and copy it with the `scp` command in "Database on another server". Ask where to save it if the user did not say, and report the full path and size.
- **On a schedule** ("copy the backups to my computer every day"): Follow "Regular downloads" below.

### Regular downloads (only when the user's computer runs Linux)
Do this only if the user wants it. `pull.sh` does not run on Windows or macOS. If the user asks for scheduled copies there, say that it is not supported and that you can download files each time they ask.
1. On the user's computer, create `~/db-backup/bin` and `conf` (permissions 700), and copy `pull.sh` from `${CLAUDE_SKILL_DIR}/scripts/` to `bin`. `rsync`, `flock` and `pg_restore` are required on this computer, and `rsync` on the server too. A `pg_restore` older than the server's version may not be able to read the backup files.
2. Create `~/db-backup/conf/prod_<DB name>.conf`.
   ```bash
   MSG_LANG="en"   # same language as chosen for the backup
   DB_NAME="shop"
   PULL_FROM="ubuntu@example.com:db-backup/files"
   PULL_SSH_KEY="/home/user/keys/server.pem"    # if omitted, the default SSH settings are used
   PULL_DIR="/home/user/db-backup/files-prod"    # use a different folder from backups made on this computer
   PULL_KEEP_DAYS=90    # longer than KEEP_DAYS on the server
   PULL_KEEP_MIN=3
   PULL_MAX_AGE=2       # report a failure if the latest backup is older than this many days; match the backup schedule
   ```
3. Run `bash ~/db-backup/bin/pull.sh ~/db-backup/conf/prod_shop.conf`. It keeps only files that can be read to the end and does not overwrite files it already has. Files here remain even after they are deleted on the server.
   Go on only when it ends without `FAIL` and `[Download result]` shows a file under "Latest backup". "New files: 0" is fine if the files were already downloaded.
4. Add a line to the crontab on the user's computer at a time later than the server's backup. Confirm the time with the user, and suggest one when the computer is usually on. Look at the existing contents with `crontab -l` first and keep them as they are. If the same line is already there, do not add it.
   ```
   0 10 * * * /bin/bash /home/user/db-backup/bin/pull.sh /home/user/db-backup/conf/prod_shop.conf >>/home/user/db-backup/pull-cron.log 2>&1
   ```
   After adding the line, confirm it with `crontab -l` and check that the cron service is running on this computer. Match the frequency to the server's backup schedule. Files from days when the computer was off are fetched next time, as long as they are still on the server. The SSH key must not have a passphrase.

## Storing the password
`set-password.sh` tries to connect, and saves only a password that worked, to `~/db-backup/conf/.pgpass` in the same folder as the settings file. The password is never shown on screen.
- Tell the user that this file is not encrypted: its permissions are 600, so other users cannot read it, but programs running under the same account can. Make sure they do not share the `~/db-backup` folder (especially `conf`) or commit it to git.
- When running `psql` directly, put `PGPASSFILE=~/db-backup/conf/.pgpass` in front.
- **If it is in the project's `.env`**: Tell the user which variable in which file you will use, get their agreement, and run this for them.
  ```bash
  bash ~/db-backup/bin/set-password.sh ~/db-backup/conf/shop.conf <.env file> <password variable name>
  ```
  If the value has the form `postgres://user:password@host/DB` (`DATABASE_URL`, for example), only the password inside it is taken out and saved. If the user in the address differs from `DB_USER`, the script stops.
- **If it is somewhere other than `.env`** (`application.yml`, `settings.py`, `docker-compose.yml`, Secrets Manager and so on): Do not parse the value out. Have the user type it in, as in "If it is nowhere" below. The same goes for JDBC addresses that use `?password=`.
- **If it is nowhere**: Have the user run the line below in a separate terminal, not in Claude Code, and type the password. Give them the command with the real paths filled in.
  ```bash
  bash ~/db-backup/bin/set-password.sh ~/db-backup/conf/shop.conf
  ```
- To save the password of the restore account (`RESTORE_USER`), put `--restore` right after `set-password.sh`.
- Tell the user that this has to be run again whenever the database password changes. Otherwise backups fail.

## Restore account
Restoring needs the privilege to create a new database (CREATEDB), which service accounts often lack. Do not extend the service account's privileges.
The restore account is also given the privilege to switch to `DB_USER`. That way `DB_USER` owns the restored database and the service can use it as is.
1. Connect as `DB_USER` (with `PGPASSFILE` in front) and run `SELECT rolcreatedb OR rolsuper FROM pg_roles WHERE rolname = current_user`. If it returns `t`, restoring already works, so skip the rest.
2. **PostgreSQL installed on this server**: Explain that you will create `restore_user`, an account used only for restoring, and get the user's agreement. Also tell them that because it can switch to `DB_USER`, this account is able to modify the original database. The sudo password has to be typed, so have the user run it in a separate terminal, not in Claude Code. Give them the command with the real paths filled in.
   ```bash
   bash ~/db-backup/bin/create-restore-user.sh ~/db-backup/conf/shop.conf
   ```
   It creates the account, grants the privilege to switch, saves the password and writes `RESTORE_USER` in the settings file. When it is done, check that `RESTORE_USER` is in the settings file.
   If `restore_user` already exists and only lacks the privilege to switch, running the same command again grants just that.
3. **Managed databases such as AWS RDS**: Write the administrator account chosen when the database was created in `RESTORE_USER`, and save its password with `set-password.sh --restore`. If the administrator account cannot switch to `DB_USER`, the administrator account becomes the owner, so ask whether to run `GRANT <DB_USER> TO <administrator account>` as the administrator (on PostgreSQL 16 or later, add `WITH INHERIT FALSE, SET TRUE` at the end). This has not been tested on managed databases.

## Checking the state of backups
- Look at the date and size of recent files in `BACKUP_DIR`, and at the end of `<DB name>.log` and `~/db-backup/cron.log`.
- First check the backup schedule with `crontab -l`. If the latest backup is older than that schedule allows (one day for daily, four days for Sundays and Thursdays), the size has dropped suddenly, or the logs contain `FAIL` or other errors, find the cause and tell the user.
- If the database is on another server, connect to that server and look there. If there is a download setup (`PULL_FROM`), also look at recent files in `PULL_DIR` and at `<DB name>.pull.log`.
- If any file failed to copy to another place, ask whether to send it again.
- Do not say that a restore will work just because a file exists. If a restore has never been tried, say so.

## Restoring
```bash
bash ~/db-backup/bin/restore.sh ~/db-backup/conf/shop.conf <backup file> [new database name]
```
- Without a name, it creates `restore_check_<date>_<time>`.
- If it says there is no privilege to create a new database, follow "Restore account" above.
- The new database is created with the same encoding and locale as the original. On another server that lacks the locale, it cannot be created.
- Some extensions (`pg_stat_statements` and others), `FOR ALL TABLES` publications and event triggers can only be created by a superuser. `restore.sh` announces them in advance with `WARN`, and the restore fails if the privilege is missing. CREATEDB alone is not enough. Tell the user what the cause is, and let them decide whether to restore with a superuser account as `RESTORE_USER`. Also tell them that the superuser's password would then be saved in `.pgpass`.
- The owner of the restored database is `DB_USER`. Even if the original had several owners, everything is gathered under `DB_USER`. When restoring as a superuser, the original owners are kept.
- If the owner line in the restore result says "for checking data only" (Korean: "데이터 확인용"), the service account may not be able to read the tables. Tell the user the reason given on the line below it. If the reason is the missing privilege to switch, run `create-restore-user.sh` again and then restore under a new name.
- Access granted separately to other accounts (GRANT) and settings made with `ALTER DATABASE ... SET` (the time zone, for example) are not restored. Check the original as `DB_USER` with the query below (it covers grants on tables). If there are results, tell the user that they must be set up separately before connecting the service.
  ```sql
  SELECT 'grant to ' || grantee || ' on ' || count(DISTINCT table_name) || ' table(s)' FROM information_schema.table_privileges WHERE grantor = current_user AND grantee <> current_user GROUP BY grantee
  UNION ALL SELECT 'setting ' || unnest(setconfig) FROM pg_db_role_setting WHERE setdatabase = (SELECT oid FROM pg_database WHERE datname = current_database());
  ```
- To switch the service to the restored database, change the database name in the service's settings and restart the server. Let the user decide on this.
- Report the `Row counts` line (Korean: `행 수 비교`) at the end as it is. It compares with the original as it is now, so counts can differ by whatever changed after the backup. It means the row counts match, not that the contents were compared. If it says "not done" (Korean: "하지 못함"), do not say that a comparison was made.
- Databases made for checking, and half-made ones left by a failed restore, take up space. Tell the user their names and let them decide whether to delete them.

## What to report at the end
Script output may not be visible to the user. After every backup or restore, copy the contents of the final `[Backup result]`, `[Download result]` or `[Restore result]` block (Korean: `[백업 결과]`, `[가져오기 결과]`, `[복구 결과]`) into a table at the very top of your reply. Write paths in full, without shortening them.
- **Backup**: the database, the full path and size of the saved file, whether it was copied elsewhere
- **Download**: the server it came from, the number of new files, the full path of the folder they are kept in, the latest backup
- **Restore**: the full path of the backup file used, the name and server address of the new database, its owner, that the original was not changed, the command to open it, the result of the row count comparison

When you have set up backups, also report all of the following. If something was not done, say that it was not done.
- The language chosen for the script messages, and that it can be changed with `MSG_LANG` in the settings file
- The schedule and time, whether daylight saving time will shift it, and that the automatic run has not happened even once yet
- The folder where backup files accumulate, how long they are kept, and whether a restore was verified
- That if the server is lost the backups are lost with it, so files should be downloaded from time to time and kept elsewhere; and that the files contain customer data, so they should not be kept in a project folder or a shared folder
- That no alert is sent on failure, so the user should ask you to check whether backups are working from time to time
- That the password is in `.pgpass` unencrypted, so the `conf` folder must not be shared or committed to git; and that it has to be saved again if the database password changes
- If a restore account was created, that it is able to modify the original database
- The name of the database made for checking, and that the user needs to decide whether to delete it
