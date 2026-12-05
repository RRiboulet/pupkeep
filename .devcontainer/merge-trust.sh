#!/usr/bin/env bash
# Canonical project-trust merge block.
#
# Byte-faithful copy of the most-correct current variant (my-agent-setup's,
# which says so before rewriting an invalid trust.json; analytics-agent and
# lol-dataset carry the same merge without that message). Project trust is
# what makes pi read /workspace/.pi/{settings.json, extensions, skills} at
# all; merge rather than replace, so an older volume that trusts a different
# path still gains this repo.
#
# Usage: merge-trust.sh <repo path> <agent dir>
set -euo pipefail

REPO="${1:?usage: merge-trust.sh <repo path> <agent dir>}"
AGENT_DIR="${2:?usage: merge-trust.sh <repo path> <agent dir>}"

TRUST="$AGENT_DIR/trust.json"
if [ -f "$TRUST" ] && ! jq -e . "$TRUST" >/dev/null 2>&1; then
	echo "postCreate: $TRUST was not valid JSON; rewriting it" >&2
	rm -f "$TRUST"
fi
if [ -f "$TRUST" ]; then
	jq --arg repo "$REPO" '. + {($repo): true}' "$TRUST" >"$TRUST.tmp" \
		&& mv "$TRUST.tmp" "$TRUST"
else
	jq -n --arg repo "$REPO" '{($repo): true}' >"$TRUST.tmp" \
		&& mv "$TRUST.tmp" "$TRUST"
fi
