#!/usr/bin/env bash
# SketchyBar plugin script for PULSARBAR
# Add to sketchybarrc:
#   sketchybar --add item pulsarbar right \
#              --set pulsarbar update_freq=60 script="$HOME/.config/sketchybar/plugins/pulsarbar.sh"

set -euo pipefail

OUT="$(pulsarbar --format sketchybar 2>/dev/null || true)"
if [ -z "$OUT" ]; then
  sketchybar --set "${NAME:-pulsarbar}" icon="○" label="—"
  exit 0
fi

ICON="$(printf '%s\n' "$OUT" | sed -n 's/^icon=\([^ ]*\).*/\1/p')"
LABEL="$(printf '%s\n' "$OUT" | sed -n 's/.*label="\([^"]*\)".*/\1/p')"
STATUS="$(printf '%s\n' "$OUT" | sed -n 's/.*status=\([^ ]*\).*/\1/p')"

COLOR="0xff6cb6ff"
case "$STATUS" in
  critical) COLOR="0xfff7768e" ;;
  warn)     COLOR="0xffffb340" ;;
  unused)   COLOR="0xff6cb6ff" ;;
  nominal)  COLOR="0xff34d399" ;;
  *)        COLOR="0xff8a96ad" ;;
esac

sketchybar --set "${NAME:-pulsarbar}" \
  icon="${ICON:-◈}" \
  icon.color="$COLOR" \
  label="${LABEL:-—}"
