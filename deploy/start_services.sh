#!/usr/bin/env bash
# Run only after manual Kamailio and FreeSWITCH SIP/HEP/ESL configuration.
set -euo pipefail
[[ $EUID -eq 0 && $# -eq 1 && ( $1 == --fresh || $1 == --update ) ]] || {
  echo 'Usage: sudo start_services.sh --fresh|--update' >&2; exit 2;
}
bash /opt/switch/deploy/check_platform.sh
# shellcheck source=/dev/null
source /etc/switch/deploy.env
[[ -f /opt/switch/frontend/dist/index.html ]] || { echo 'Build frontend first' >&2; exit 1; }
kamailio -c >/dev/null
fs_cli -x status >/dev/null
[[ -n ${DOMAIN:-} && $DOMAIN =~ ^[a-zA-Z0-9.-]+$ ]] || { echo 'Invalid DOMAIN' >&2; exit 1; }

if [[ $1 == --fresh ]]; then
  [[ ! -e /etc/nginx/sites-available/switch.conf ]] || {
    echo 'Nginx site already exists; use --update after reviewing it' >&2; exit 1;
  }
  sed "s/__DOMAIN__/$DOMAIN/g" /opt/switch/deploy/nginx.conf.template \
    > /etc/nginx/sites-available/switch.conf
  ln -s /etc/nginx/sites-available/switch.conf /etc/nginx/sites-enabled/switch.conf
fi
nginx -t
systemctl reload nginx

for name in switch-backend bswitchsub fs-curl esl-poller billing-cdr livecall-to-cdr billing-cache-api billing-rating-worker bal-watch; do
  if [[ $1 == --fresh ]] && pm2 describe "$name" >/dev/null 2>&1; then
    echo "PM2 process $name already exists; refusing to replace it" >&2; exit 1
  fi
done
if [[ $1 == --fresh ]]; then
  pm2 start /opt/switch/deploy/ecosystem.config.cjs
  pm2 startup systemd -u root --hp /root
else
  pm2 startOrReload /opt/switch/deploy/ecosystem.config.cjs --update-env
fi
pm2 save
echo 'Services started. Review pm2 ls, journalctl -u kamailio, and Homer logs.'
