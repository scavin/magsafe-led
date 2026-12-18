#!/usr/bin/env bash
# Alfred Workflow Script Filter (`magsafe`) -> connect output `{query}` to a Run Script action:
#   /usr/local/bin/magsafe-led $1
set -euo pipefail

cat <<'EOF'
{
  "items": [
    {
      "uid": "magsafe-green",
      "title": "MagSafe LED: Green (5s)",
      "subtitle": "magsafe-led green --duration 5s --policy replace",
      "arg": "green --duration 5s --policy replace"
    },
    {
      "uid": "magsafe-amber",
      "title": "MagSafe LED: Amber (5s)",
      "subtitle": "magsafe-led amber --duration 5s --policy replace",
      "arg": "amber --duration 5s --policy replace"
    },
    {
      "uid": "magsafe-alternate",
      "title": "MagSafe LED: Blink Green/Amber (5s)",
      "subtitle": "magsafe-led blink alternate --interval 500ms --duration 5s",
      "arg": "blink alternate --interval 500ms --duration 5s --policy replace"
    },
    {
      "uid": "magsafe-off",
      "title": "MagSafe LED: Off (5s)",
      "subtitle": "magsafe-led off --duration 5s --policy replace",
      "arg": "off --duration 5s --policy replace"
    },
    {
      "uid": "magsafe-reset",
      "title": "MagSafe LED: Reset to macOS Control",
      "subtitle": "magsafe-led reset",
      "arg": "reset"
    }
  ]
}
EOF
