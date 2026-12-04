#!/usr/bin/env bash
# Run on a NEW Debian 13 host after install_dependencies.sh.
set -euo pipefail
[[ $EUID -eq 0 && ${1:-} == --fresh && $# -eq 1 ]] || { echo 'Usage: sudo setup_host.sh --fresh' >&2; exit 2; }
bash /opt/switch/deploy/check_platform.sh
[[ -f /etc/switch/deploy.env ]] || { echo 'Missing /etc/switch/deploy.env' >&2; exit 1; }
[[ -d /opt/switch/.git && -d /opt/bswitchsub/.git ]] || { echo 'Clone switch and bswitchsub into /opt first' >&2; exit 1; }
# shellcheck source=/dev/null
set -a; source /etc/switch/deploy.env; set +a
for key in DOMAIN PRIVATE_IP SIP_REALM SWITCH_DB_PASSWORD SUB_DB_PASSWORD REDIS_PASSWORD KAMAILIO_DB_PASSWORD ESL_PASSWORD CDR_PASSWORD JWT_SECRET INTERNAL_TOKEN SUPERADMIN_EMAIL SUPERADMIN_PASSWORD; do
  value=${!key:-}
  [[ -n $value && $value != CHANGE_ME && $value != *$'\n'* ]] || { echo "Set $key to a new value" >&2; exit 1; }
done
[[ $PRIVATE_IP =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo 'PRIVATE_IP must be IPv4' >&2; exit 1; }
[[ $DOMAIN =~ ^[a-zA-Z0-9.-]+$ ]] || { echo 'Invalid DOMAIN' >&2; exit 1; }
[[ $(runuser -u postgres -- psql -X -Atqc 'SHOW server_version_num') =~ ^17[0-9]{4}$ ]] || {
  echo 'Expected PostgreSQL 17 before creating switch databases' >&2; exit 1;
}

# Idempotent role/database creation. No DROP, restore, or blanket overwrite.
runuser -u postgres -- psql -X -v ON_ERROR_STOP=1 \
  -v switch_pw="$SWITCH_DB_PASSWORD" -v sub_pw="$SUB_DB_PASSWORD" <<'SQL'
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', 'switchuser', :'switch_pw')
 WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='switchuser') \gexec
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', 'bswitchsub', :'sub_pw')
 WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='bswitchsub') \gexec
SELECT format('CREATE DATABASE %I OWNER %I', 'billing_switch', 'switchuser')
 WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname='billing_switch') \gexec
SELECT format('CREATE DATABASE %I OWNER %I', 'bswitchsub', 'bswitchsub')
 WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname='bswitchsub') \gexec
SQL
runuser -u postgres -- psql -X -d bswitchsub -v ON_ERROR_STOP=1 -c 'CREATE EXTENSION IF NOT EXISTS "uuid-ossp"'
bash /opt/switch/deploy/setup_kamailio_db.sh --fresh

# Redis is loopback-only. Do not change an already-configured Redis instance.
if ! grep -q '^include /etc/redis/switch.conf$' /etc/redis/redis.conf; then
  if grep -Eq '^\s*requirepass\s+|^\s*masterauth\s+' /etc/redis/redis.conf; then
    echo 'Redis already has credentials; configure REDIS_URL and Redis manually' >&2; exit 1
  fi
  install -m 0640 -o root -g redis /dev/null /etc/redis/switch.conf
  printf 'bind 127.0.0.1\nprotected-mode yes\nrequirepass %s\n' "$REDIS_PASSWORD" > /etc/redis/switch.conf
  printf '\ninclude /etc/redis/switch.conf\n' >> /etc/redis/redis.conf
  systemctl restart redis-server
fi
REDISCLI_AUTH="$REDIS_PASSWORD" redis-cli -h 127.0.0.1 ping | grep -qx PONG

install -d -m 0750 -o freeswitch -g freeswitch /var/lib/freeswitch/recordings
install -d -m 0755 /opt/switch/freeswitch-curl-service/xml
/usr/bin/python3.13 /opt/switch/deploy/render_env.py
chown root:freeswitch /opt/switch/freeswitch-curl-service/.env
chmod 0640 /opt/switch/freeswitch-curl-service/.env

bash /opt/switch/deploy/setup_homer_native.sh --fresh

echo 'Host ready. Homer listens on PRIVATE_IP:9088; HEP ingest is loopback:9060.'
echo 'Kamailio database is ready; Kamailio SIP config and FreeSWITCH config remain manual.'
