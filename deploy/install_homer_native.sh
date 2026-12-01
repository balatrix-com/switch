#!/usr/bin/env bash
# Install a pinned Homer 11 Debian release package, not Docker or Homer 7.
set -euo pipefail
[[ $EUID -eq 0 && $# -eq 1 && $1 == --fresh ]] || { echo 'Usage: install_homer_native.sh --fresh' >&2; exit 2; }
bash /opt/switch/deploy/check_platform.sh
# shellcheck source=/dev/null
source /etc/switch/deploy.env
for binary in /usr/local/homer-core/bin/homer /usr/bin/homer-core /usr/local/bin/homer-core /usr/bin/homer; do
  [[ -x $binary ]] || continue
  "$binary" version | grep -Eq '11\.[0-9]+' || { echo 'Existing Homer binary is not version 11' >&2; exit 1; }
  echo 'Existing native Homer 11 binary preserved'
  exit 0
done
arch=$(dpkg --print-architecture)
[[ $arch == amd64 ]] || { echo "Unsupported Homer package architecture: $arch" >&2; exit 1; }
if [[ -n ${HOMER_DEB_URL:-} ]]; then
  package_url=$HOMER_DEB_URL
  digest=${HOMER_DEB_SHA256:-}
else
  [[ ${HOMER_VERSION:-} =~ ^11\.[0-9]+\.[0-9]+$ ]] || { echo 'Set a pinned Homer 11 version' >&2; exit 1; }
  release_json=$(curl -fsSL --retry 3 \
    -H 'Accept: application/vnd.github+json' \
    "https://api.github.com/repos/sipcapture/homer/releases/tags/$HOMER_VERSION")
  asset=$(jq -c --arg arch "$arch" \
    '[.assets[] | select(.name | endswith(".deb")) | select(.name | contains($arch))] | if length == 1 then .[0] else empty end' \
    <<<"$release_json")
  [[ -n $asset ]] || { echo "Expected one $arch Debian package in Homer release $HOMER_VERSION; set HOMER_DEB_URL and HOMER_DEB_SHA256" >&2; exit 1; }
  package_url=$(jq -r '.browser_download_url' <<<"$asset")
  digest=$(jq -r '.digest // empty' <<<"$asset")
  [[ -n $digest ]] || digest=${HOMER_DEB_SHA256:-}
fi
digest=${digest#sha256:}
[[ $digest =~ ^[a-fA-F0-9]{64}$ ]] || { echo 'A verified SHA-256 digest is required for the Homer package' >&2; exit 1; }
[[ $package_url == https://* ]] || { echo 'Homer package URL must use HTTPS' >&2; exit 1; }
package_file=$(mktemp --suffix=.deb)
trap 'rm -f "$package_file"' EXIT
curl -fL --retry 3 -o "$package_file" "$package_url"
printf '%s  %s\n' "$digest" "$package_file" | sha256sum -c -
apt-get install -y "$package_file"
if systemctl list-unit-files homer-core.service --no-legend 2>/dev/null | grep -q homer-core; then
  systemctl disable --now homer-core.service || true
fi
[[ -x /usr/local/homer-core/bin/homer || -x /usr/bin/homer-core || -x /usr/local/bin/homer-core || -x /usr/bin/homer ]] || {
  echo 'Package installed but Homer 11 binary was not found at a supported path' >&2; exit 1;
}
for binary in /usr/local/homer-core/bin/homer /usr/bin/homer-core /usr/local/bin/homer-core /usr/bin/homer; do
  [[ -x $binary ]] || continue
  "$binary" version | grep -Eq '11\.[0-9]+' || { echo 'Installed package is not Homer 11' >&2; exit 1; }
  break
done
echo 'Native Homer package installed. Setup will create its config and systemd unit.'
