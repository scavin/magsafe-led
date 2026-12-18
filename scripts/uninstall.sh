#!/usr/bin/env bash
set -euo pipefail

if [[ -x "/usr/local/bin/magsafe-led" ]]; then
  sudo /usr/local/bin/magsafe-led uninstall "$@"
else
  ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  if [[ -x "${ROOT_DIR}/dist/magsafe-led" ]]; then
    sudo "${ROOT_DIR}/dist/magsafe-led" uninstall "$@"
  else
    echo "Error: magsafe-led binary not found." >&2
    exit 1
  fi
fi
