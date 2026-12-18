#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="${ROOT_DIR}/dist"

if [[ ! -x "${DIST_DIR}/magsafe-led" || ! -x "${DIST_DIR}/magsafe-led-helper" ]]; then
  "${ROOT_DIR}/scripts/build.sh"
fi

echo "Installing magsafe-led CLI and privileged helper (requires sudo)..."
sudo "${DIST_DIR}/magsafe-led" install \
  --helper-bin "${DIST_DIR}/magsafe-led-helper" \
  --cli-bin "${DIST_DIR}/magsafe-led" \
  "$@"
