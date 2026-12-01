#!/usr/bin/env bash
# Shared guard for the tested fresh-host target. Never silently use another OS.
set -euo pipefail
. /etc/os-release
[[ ${ID:-} == debian && ${VERSION_ID:-} == 13 && ${VERSION_CODENAME:-} == trixie ]] || {
  echo 'Supported target: Debian 13 (Trixie) only' >&2; exit 1;
}
[[ $(dpkg --print-architecture) == amd64 ]] || {
  echo 'Supported architecture: amd64 only' >&2; exit 1;
}
