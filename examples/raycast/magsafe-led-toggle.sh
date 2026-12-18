#!/usr/bin/env bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title MagSafe LED Control
# @raycast.mode compact

# Optional parameters:
# @raycast.icon 💡
# @raycast.argument1 { "type": "dropdown", "placeholder": "Mode", "data": [{"title": "Green (5s)", "value": "green"}, {"title": "Amber (5s)", "value": "amber"}, {"title": "Off (5s)", "value": "off"}, {"title": "Blink Alternate (5s)", "value": "alternate"}, {"title": "Reset System Control", "value": "reset"}] }
# @raycast.packageName MagSafe LED API

# Documentation:
# @raycast.description Control MacBook MagSafe 3 LED indicator via magsafe-led CLI

set -euo pipefail
CLI="/usr/local/bin/magsafe-led"

case "${1:-reset}" in
  green)     "${CLI}" green --duration 5s --policy replace ;;
  amber)     "${CLI}" amber --duration 5s --policy replace ;;
  off)       "${CLI}" off --duration 5s --policy replace ;;
  alternate) "${CLI}" blink alternate --interval 500ms --duration 5s --policy replace ;;
  reset)     "${CLI}" reset ;;
  *)         echo "Unknown mode: $1"; exit 1 ;;
esac
