#!/usr/bin/env bash
# Canonical pi theme install + settings.json theme merge.
#
# Byte-faithful copy of the most-correct current variant (my-agent-setup's,
# which is the only one that guards the staged temp file against being empty
# before renaming it); analytics-agent and lol-dataset carry the same merge
# without that guard. Selects the theme WITHOUT clobbering the rest of the
# user's settings: the pi-config volume persists across rebuilds, and an
# earlier version wrote settings.json wholesale, silently discarding anything
# else configured on the machine.
#
# Usage: merge-theme.sh <theme json src> <agent dir>
set -euo pipefail

THEME_SRC="${1:?usage: merge-theme.sh <theme json src> <agent dir>}"
AGENT_DIR="${2:?usage: merge-theme.sh <theme json src> <agent dir>}"

mkdir -p "$AGENT_DIR/themes"
cp "$THEME_SRC" "$AGENT_DIR/themes/kokomi-theme.json"

# Select the theme WITHOUT clobbering the rest of the user's settings. Same
# temp-file-then-rename as every other seed, for the same reason: an empty
# file must never land here.
SETTINGS="$AGENT_DIR/settings.json"
# Fail safe the way the trust.json merge does: a truncated or otherwise
# invalid settings.json is announced and rewritten from the theme default,
# never silently clobbered — a wholesale overwrite would discard the volume's
# packages and model prefs with no message naming the file.
if [ -f "$SETTINGS" ] && ! jq -e . "$SETTINGS" >/dev/null 2>&1; then
	echo "postCreate: $SETTINGS was not valid JSON; rewriting it" >&2
	rm -f "$SETTINGS"
fi
if [ -f "$SETTINGS" ] && command -v jq >/dev/null 2>&1 \
	&& jq --arg t kokomi-theme '.theme = $t' "$SETTINGS" >"$SETTINGS.tmp" \
	&& [ -s "$SETTINGS.tmp" ]; then
	mv "$SETTINGS.tmp" "$SETTINGS"
else
	rm -f "$SETTINGS.tmp"
	echo '{"theme": "kokomi-theme"}' >"$SETTINGS"
fi
