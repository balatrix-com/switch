#!/usr/bin/env bash
# Fresh Debian 13 host only. Does not configure Kamailio or FreeSWITCH.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo 'Run as root' >&2; exit 1; }
[[ ${1:-} == --fresh && $# -eq 1 ]] || { echo 'Usage: install_dependencies.sh --fresh' >&2; exit 2; }
bash /opt/switch/deploy/check_platform.sh
[[ -r /etc/switch/deploy.env ]] || { echo 'Configure /etc/switch/deploy.env first' >&2; exit 1; }
# shellcheck source=/dev/null
source /etc/switch/deploy.env
temp_files=()
trap 'for temp_file in "${temp_files[@]}"; do rm -f -- "$temp_file"; done' EXIT
[[ -n ${FREESWITCH_PACKAGE_TOKEN:-} && $FREESWITCH_PACKAGE_TOKEN != CHANGE_ME ]] || {
  echo 'Set FREESWITCH_PACKAGE_TOKEN in deploy.env' >&2; exit 1;
}
[[ ${NODE_VERSION:-} =~ ^v22\.[0-9]+\.[0-9]+$ && ${NODE_SHA256:-} =~ ^[a-fA-F0-9]{64}$ ]] || {
  echo 'Set pinned NODE_VERSION and NODE_SHA256 in deploy.env' >&2; exit 1;
}
kam_preexisting=false
fs_preexisting=false
dpkg-query -W -f='${Status}' kamailio 2>/dev/null | grep -qx 'install ok installed' && kam_preexisting=true
dpkg-query -W -f='${Status}' freeswitch 2>/dev/null | grep -qx 'install ok installed' && fs_preexisting=true

export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends ca-certificates curl gnupg git openssh-client \
  build-essential python3.13 python3.13-venv python3.13-dev python3-pip libpq-dev \
  postgresql-17 postgresql-client-17 postgresql-contrib redis-server nginx ffmpeg sox acl jq xz-utils libpcre2-8-0 \
  kamailio kamailio-postgres-modules kamailio-extra-modules
systemctl enable --now postgresql

# Debian 13 ships Node 20; use a pinned official Node 22 amd64 build instead
# of an unverified third-party apt suite. Refuse to replace an existing binary.
node_dir="/opt/node-${NODE_VERSION}-linux-x64"
if [[ ! -x $node_dir/bin/node ]]; then
  [[ ! -e $node_dir ]] || { echo "Incomplete Node install at $node_dir" >&2; exit 1; }
  node_archive=$(mktemp --suffix=.tar.xz)
  temp_files+=("$node_archive")
  curl -fL --retry 3 -o "$node_archive" "https://nodejs.org/dist/${NODE_VERSION}/node-${NODE_VERSION}-linux-x64.tar.xz"
  printf '%s  %s\n' "$NODE_SHA256" "$node_archive" | sha256sum -c -
  tar -xJf "$node_archive" -C /opt
fi
[[ $($node_dir/bin/node --version) == "$NODE_VERSION" ]] || { echo 'Unexpected Node version' >&2; exit 1; }
for name in node npm npx corepack; do
  target="/usr/local/bin/$name"
  if [[ -e $target || -L $target ]]; then
    [[ $(readlink -f "$target") == "$node_dir/bin/$name" ]] || {
      echo "Existing $target is not this pinned Node install; resolve manually" >&2; exit 1;
    }
  else
    ln -s "$node_dir/bin/$name" "$target"
  fi
done
hash -r
[[ $(node --version) == "$NODE_VERSION" ]] || { echo 'Pinned Node is not first in PATH' >&2; exit 1; }
if ! command -v pm2 >/dev/null 2>&1; then
  npm install -g --prefix /usr/local pm2
fi
pm2 --version >/dev/null

[[ $(kamailio -V | sed -n 's/^version: kamailio \([0-9]*\.[0-9]*\).*/\1/p' | head -n 1) == 6.0 ]] || {
  echo 'Expected Kamailio 6.0 from Debian 13 packages' >&2; exit 1;
}
[[ $(/usr/bin/python3.13 -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")') == 3.13 ]] || exit 1
[[ $(runuser -u postgres -- psql -X -Atqc 'SHOW server_version_num') =~ ^17[0-9]{4}$ ]] || {
  echo 'Expected a running PostgreSQL 17 cluster' >&2; exit 1;
}

if ! command -v fs_cli >/dev/null 2>&1; then
  fsget_script=$(mktemp)
  temp_files+=("$fsget_script")
  curl -fsSL https://freeswitch.org/fsget -o "$fsget_script"
  bash "$fsget_script" "$FREESWITCH_PACKAGE_TOKEN" release install
fi
fs_version=$(dpkg-query -W -f='${Version}' freeswitch 2>/dev/null || true)
[[ -n $fs_version ]] && dpkg --compare-versions "$fs_version" ge 1.11 || {
  echo "Expected FreeSWITCH 1.11+ package from fsget (found: ${fs_version:-none})" >&2; exit 1;
}
bash /opt/switch/deploy/install_homer_native.sh --fresh
systemctl enable --now redis-server nginx
if [[ $kam_preexisting == false ]]; then systemctl disable --now kamailio 2>/dev/null || true; fi
if [[ $fs_preexisting == false ]]; then systemctl disable --now freeswitch 2>/dev/null || true; fi
echo 'Dependencies installed. Kamailio and FreeSWITCH SIP configuration remains manual.'
