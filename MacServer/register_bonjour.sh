#!/bin/zsh
set -euo pipefail

# Diagnostic/manual fallback only. photosink_server.py advertises this service
# automatically when PHOTOSINK_BONJOUR_ENABLED=1 (the default).
PORT="${PHOTOSINK_PORT:-8787}"
NAME="${PHOTOSINK_BONJOUR_NAME:-PhotoSink on Mac mini}"
TLS_VALUE="0"
if [[ -n "${PHOTOSINK_TLS_CERT:-}" && -n "${PHOTOSINK_TLS_KEY:-}" ]]; then
  TLS_VALUE="1"
fi

exec /usr/bin/dns-sd -R \
  "$NAME" \
  _photosink._tcp \
  local \
  "$PORT" \
  "version=1.1.0" \
  "tls=$TLS_VALUE" \
  "api=/v1"
