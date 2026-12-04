#!/usr/bin/env bash
# Bootstrap Kamailio's PostgreSQL schema on a fresh Debian 13 switch host.
set -euo pipefail
[[ $EUID -eq 0 && ${1:-} == --fresh && $# -eq 1 ]] || {
  echo 'Usage: setup_kamailio_db.sh --fresh (as root)' >&2; exit 2;
}
[[ -r /etc/switch/deploy.env ]] || { echo 'Missing /etc/switch/deploy.env' >&2; exit 1; }
# shellcheck source=/dev/null
source /etc/switch/deploy.env
[[ -n ${KAMAILIO_DB_PASSWORD:-} && $KAMAILIO_DB_PASSWORD != CHANGE_ME ]] || {
  echo 'Set KAMAILIO_DB_PASSWORD in /etc/switch/deploy.env' >&2; exit 1;
}
command -v kamdbctl >/dev/null || { echo 'Install Kamailio before database setup' >&2; exit 1; }
[[ -d /etc/kamailio ]] || { echo 'Missing /etc/kamailio' >&2; exit 1; }

role_exists=$(runuser -u postgres -- psql -X -Atqc "SELECT count(*) FROM pg_roles WHERE rolname='kamailio'")
db_exists=$(runuser -u postgres -- psql -X -Atqc "SELECT count(*) FROM pg_database WHERE datname='kamailio'")
if [[ $role_exists == 1 && $db_exists == 1 ]]; then
  tables=$(runuser -u postgres -- psql -X -d kamailio -Atqc \
    "SELECT count(*) FROM (VALUES ('version'), ('address'), ('subscriber'), ('location')) AS t(name) WHERE to_regclass('public.' || t.name) IS NOT NULL")
  [[ $tables == 4 ]] || {
    echo 'Kamailio database exists but required tables are missing; inspect it manually. No changes made.' >&2; exit 1;
  }
  echo 'Kamailio role, database, and core tables already exist; preserving them.'
  exit 0
fi
[[ $role_exists == 0 && $db_exists == 0 ]] || {
  echo 'Partial Kamailio database setup detected (role or database exists). Inspect manually; no changes made.' >&2; exit 1;
}

# kamdbctl.pgsql embeds DBRWPW in SQL string literals. Avoid unsafe input.
[[ $KAMAILIO_DB_PASSWORD =~ ^[[:graph:]]+$ && $KAMAILIO_DB_PASSWORD != *\'* && $KAMAILIO_DB_PASSWORD != *\\* ]] || {
  echo "KAMAILIO_DB_PASSWORD must be printable, non-whitespace, and contain no apostrophe or backslash for kamdbctl." >&2; exit 1;
}
rc=/etc/kamailio/kamctlrc
if [[ -f $rc ]] && grep -Eq '^[[:space:]]*(export[[:space:]]+)?(DBENGINE|DBHOST|DBNAME|DBRWUSER|DBRWPW|DBROUSER|DBROPW|DBROOTUSER|DBROOTHOST|INSTALL_PRESENCE_TABLES|INSTALL_EXTRA_TABLES)=' "$rc"; then
  echo "$rc already has active database settings; inspect it before fresh bootstrap. No changes made." >&2
  exit 1
fi
readonly_pw=$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n')
if [[ -f $rc ]]; then
  cp -a -- "$rc" "${rc}.switch-backup.$(date +%Y%m%d-%H%M%S)"
else
  install -m 0640 -o root -g postgres /dev/null "$rc"
fi
{
  printf '\n# switch fresh Kamailio PostgreSQL bootstrap\n'
  printf 'DBENGINE=PGSQL\nDBHOST=127.0.0.1\nDBNAME=kamailio\n'
  printf 'DBRWUSER=kamailio\nDBRWPW=%q\n' "$KAMAILIO_DB_PASSWORD"
  printf 'DBROUSER=kamailioro\nDBROPW=%q\n' "$readonly_pw"
  printf 'DBROOTUSER=postgres\nDBROOTHOST=/var/run/postgresql\n'
  printf 'INSTALL_PRESENCE_TABLES=no\nINSTALL_EXTRA_TABLES=no\nINSTALL_DBUID_TABLES=no\n'
} >> "$rc"
chown root:postgres "$rc"
chmod 0640 "$rc"

# The packaged tool creates the database, PostgreSQL roles, and standard SIP
# tables (including permissions.address). Never run it against an existing DB.
runuser -u postgres -- kamdbctl create

tables=$(runuser -u postgres -- psql -X -d kamailio -Atqc \
  "SELECT count(*) FROM (VALUES ('version'), ('address'), ('subscriber'), ('location')) AS t(name) WHERE to_regclass('public.' || t.name) IS NOT NULL")
[[ $tables == 4 ]] || { echo 'Kamailio schema bootstrap incomplete; inspect before rerunning.' >&2; exit 1; }
PGPASSWORD="$KAMAILIO_DB_PASSWORD" psql -X -w -h 127.0.0.1 -U kamailio -d kamailio -Atqc 'SELECT 1' | grep -qx 1 || {
  echo 'Kamailio role cannot authenticate on 127.0.0.1; inspect pg_hba.conf and kamctlrc.' >&2; exit 1;
}
echo 'Kamailio PostgreSQL role, database, and core schema created.'
echo 'Set the same KAMAILIO_DB_PASSWORD in KAM_DBURL when configuring kamailio.cfg.'
