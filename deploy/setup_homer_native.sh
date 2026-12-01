#!/usr/bin/env bash
# Initialize a NEW native Homer 11 installation; never replace existing capture data.
set -euo pipefail
[[ $EUID -eq 0 && $# -eq 1 && $1 == --fresh ]] || { echo 'Usage: setup_homer_native.sh --fresh' >&2; exit 2; }
bash /opt/switch/deploy/check_platform.sh
# shellcheck source=/dev/null
set -a; source /etc/switch/deploy.env; set +a
[[ ${PRIVATE_IP:-} =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo 'Set PRIVATE_IP first' >&2; exit 1; }
ip -o -4 addr show | awk '{print $4}' | cut -d/ -f1 | grep -Fxq "$PRIVATE_IP" || {
  echo "PRIVATE_IP $PRIVATE_IP is not assigned to this host" >&2; exit 1;
}
binary=''
for candidate in /usr/local/homer-core/bin/homer /usr/bin/homer-core /usr/local/bin/homer-core /usr/bin/homer; do
  if [[ -x $candidate ]]; then binary=$candidate; break; fi
done
[[ -n $binary ]] || { echo 'Install the native Homer 11 package first' >&2; exit 1; }
if [[ -f /etc/homer/homer.json && -f /etc/systemd/system/switch-homer.service ]] \
  && systemctl is-active --quiet switch-homer.service; then
  echo 'Existing native Homer service preserved'
  exit 0
fi
for port in 9088 50051 9060; do
  if ss -lntup | grep -Eq ":${port}([[:space:]]|$)"; then
    echo "Port $port is already in use; refusing to start another Homer" >&2; exit 1
  fi
done
[[ ! -e /etc/homer/homer.json && ! -e /etc/systemd/system/switch-homer.service ]] || {
  echo 'Homer config or service already exists; refusing to overwrite it' >&2; exit 1;
}
if [[ -d /data/homer && -n $(find /data/homer -mindepth 1 -maxdepth 1 -print -quit) ]]; then
  echo 'Existing Homer capture data found; refusing fresh initialization' >&2; exit 1
fi
static_path=''
for candidate in /usr/local/homer-core/dist /usr/share/homer-core/dist /usr/share/homer/dist; do
  if [[ -f $candidate/index.html ]]; then static_path=$candidate; break; fi
done
[[ -n $static_path ]] || { echo 'Homer web UI assets not found in package' >&2; exit 1; }
export HOMER_STATIC_PATH=$static_path

if ! id -u homer >/dev/null 2>&1; then
  useradd --system --home-dir /data/homer --shell /usr/sbin/nologin homer
fi
install -d -m 0750 -o homer -g homer /data/homer /data/homer/.duckdb_spill /data/homer/parquet /var/lib/homer
install -d -m 0750 -o root -g homer /etc/homer
"$binary" wizard --profile all-in-one --output /etc/homer/homer.json
chown root:homer /etc/homer/homer.json
chmod 0640 /etc/homer/homer.json
/usr/bin/python3.13 /opt/switch/deploy/configure_homer.py
runuser -u homer -- "$binary" config show --config-path /etc/homer/homer.json >/dev/null
runuser -u homer -- "$binary" system --install-extensions --config-path /etc/homer/homer.json
sed "s|__HOMER_BIN__|$binary|g" /opt/switch/deploy/homer.service.template \
  > /etc/systemd/system/switch-homer.service
systemctl daemon-reload
systemd-analyze verify switch-homer.service
systemctl enable --now switch-homer.service
for attempt in {1..20}; do
  if systemctl is-active --quiet switch-homer.service \
    && ss -lnt | grep -Fq "${PRIVATE_IP}:9088" \
    && ss -lnt | grep -Fq '127.0.0.1:50051' \
    && ss -lun | grep -Fq '127.0.0.1:9060'; then
    echo 'Native Homer is active on the private API interface'
    exit 0
  fi
  sleep 1
done
journalctl -u switch-homer.service -n 80 --no-pager >&2
echo 'Homer did not become ready; inspect service and configuration' >&2
exit 1
