#!/usr/bin/env bash
# Build both repositories and initialize/migrate their databases.
set -euo pipefail
[[ $EUID -eq 0 && $# -eq 1 && ( $1 == --fresh || $1 == --update ) ]] || {
  echo 'Usage: sudo deploy_code.sh --fresh|--update' >&2; exit 2;
}
mode=$1
bash /opt/switch/deploy/check_platform.sh
[[ $(node -p 'process.versions.node.split(".")[0]') == 22 ]] || { echo 'Node 22 is required' >&2; exit 1; }
[[ $(/usr/bin/python3.13 -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")') == 3.13 ]] || {
  echo 'Python 3.13 is required' >&2; exit 1;
}
for folder in freeswitch-curl-service cdr-service billing-engine; do
  if [[ -f /opt/switch/$folder/.venv/pyvenv.cfg ]] \
    && ! grep -Eq '^version = 3\.13\.' "/opt/switch/$folder/.venv/pyvenv.cfg"; then
    echo "Existing $folder venv is not Python 3.13; review it before updating" >&2; exit 1
  fi
done
[[ -d /opt/switch/.git && -d /opt/bswitchsub/.git ]] || { echo 'Expected /opt/switch and /opt/bswitchsub Git checkouts' >&2; exit 1; }
[[ -f /opt/switch/backend/.env && -f /opt/bswitchsub/.env ]] || { echo 'Run setup_host.sh first' >&2; exit 1; }
for root in /opt/switch /opt/bswitchsub; do
  [[ -z $(git -C "$root" status --porcelain) ]] || { echo "$root has local changes; resolve them before deployment" >&2; exit 1; }
done
if [[ $mode == --update ]]; then
  git -C /opt/switch pull --ff-only
  git -C /opt/bswitchsub pull --ff-only
fi

cd /opt/switch/backend
npm ci
export DATABASE_URL
DATABASE_URL=$(sed -n 's/^DATABASE_URL=//p' .env | head -n 1)
[[ -n $DATABASE_URL ]] || { echo 'backend DATABASE_URL missing' >&2; exit 1; }
# shellcheck source=/dev/null
set -a; source /etc/switch/deploy.env; set +a
PGPASSWORD=$SWITCH_DB_PASSWORD
export PGPASSWORD
if [[ $mode == --fresh ]]; then
  # The repository's first migration ALTERs a pre-existing customers table.
  # Its fresh baseline therefore comes from current schema + required SQL extras.
  [[ $(psql -h 127.0.0.1 -U switchuser -d billing_switch -Atqc "SELECT count(*) FROM information_schema.tables WHERE table_schema='public'") == 0 ]] || {
    echo 'Fresh mode requires an empty billing_switch database; no data touched' >&2; exit 1;
  }
  psql -h 127.0.0.1 -U switchuser -d billing_switch -v ON_ERROR_STOP=1 -f /opt/switch/deploy/customer_code.sql
  npx prisma db push
  psql -h 127.0.0.1 -U switchuser -d billing_switch -v ON_ERROR_STOP=1 -f /opt/switch/cdr-service/schema.sql
  psql -h 127.0.0.1 -U switchuser -d billing_switch -v ON_ERROR_STOP=1 -f /opt/switch/deploy/fresh_db_extras.sql
  psql -h 127.0.0.1 -U switchuser -d billing_switch -v ON_ERROR_STOP=1 -f /opt/switch/backend/prisma/migrations/20260902120000_index_sip_trace_on_cdr/migration.sql
  psql -h 127.0.0.1 -U switchuser -d billing_switch -v ON_ERROR_STOP=1 -f /opt/switch/backend/prisma/migrations/20261118121000_recording_purge_index/migration.sql
  psql -h 127.0.0.1 -U switchuser -d billing_switch -v ON_ERROR_STOP=1 -f /opt/switch/backend/prisma/migrations/20261117121000_wallet_activity_nonusage_index/migration.sql
  for migration in prisma/migrations/*/migration.sql; do
    npx prisma migrate resolve --applied "$(basename "$(dirname "$migration")")"
  done
  node /opt/switch/deploy/create_admin.cjs
else
  npx prisma migrate deploy
  psql -h 127.0.0.1 -U switchuser -d billing_switch -v ON_ERROR_STOP=1 -f /opt/switch/cdr-service/schema.sql
fi
npm run build

cd /opt/bswitchsub
npm ci
npm run migrate

cd /opt/switch/frontend
npm ci
npm run build

for folder in freeswitch-curl-service cdr-service billing-engine; do
  cd "/opt/switch/$folder"
  /usr/bin/python3.13 -m venv .venv
  .venv/bin/python -m pip install --upgrade pip
  .venv/bin/python -m pip install -r requirements.txt
done

# Daily retention cleanup is a separate systemd timer, not part of fs-curl.
install -m 0644 /opt/switch/freeswitch-curl-service/systemd/recording-cleanup.service /etc/systemd/system/
install -m 0644 /opt/switch/freeswitch-curl-service/systemd/recording-cleanup.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now recording-cleanup.timer
echo 'Code/database built. Configure Kamailio and FreeSWITCH, then run start_services.sh.'
