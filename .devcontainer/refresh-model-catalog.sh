#!/usr/bin/env bash
# Canonical pi model-catalog refresh block (warn-only).
#
# Byte-faithful copy of the fullest current variant (pupkeep's, identical in
# analytics-agent and lol-dataset). The judge the policy names can be newer
# than the model list pi ships with, so a fresh volume does not have it and
# the judge fails with "not in pi's catalogue" until one refresh has run. A
# container with no network or no provider key must still come up usable:
# hence a warning, not an exit.
#
# Usage: refresh-model-catalog.sh [review-triage.json]
#   [review-triage.json]  optional; when present the judge check runs too
#   AGENT_DIR             the agent dir (default /home/vscode/.pi/agent)
set -euo pipefail

AGENT_DIR="${AGENT_DIR:-/home/vscode/.pi/agent}"
MODELS_STORE="$AGENT_DIR/models-store.json"
REVIEW_TRIAGE="${1:-}"

# A refresh that cannot reach a provider still exits 0 and writes an empty
# catalog, so the exit status alone does not prove the judge is reachable.
# Confirm that the model the policy names is actually in the catalog and say
# so when it is not: the only other symptom is triage quietly falling back to
# its most expensive profile.
JUDGE_PROVIDER=""
JUDGE_ID=""
if [ -n "$REVIEW_TRIAGE" ]; then
	JUDGE_PROVIDER="$(jq -r '.judge.provider // empty' "$REVIEW_TRIAGE" 2>/dev/null || true)"
	JUDGE_ID="$(jq -r '.judge.model // empty' "$REVIEW_TRIAGE" 2>/dev/null || true)"
fi
if ! pi update --models >/dev/null; then
	echo "postCreate: 'pi update --models' failed; review-triage may not find its judge in the catalog (run it again once this container has network and a provider key)" >&2
elif [ -n "$JUDGE_PROVIDER" ] && [ -n "$JUDGE_ID" ] \
	&& ! jq -e --arg p "$JUDGE_PROVIDER" --arg id "$JUDGE_ID" \
		'((.[$p].models) // []) | any(.id == $id)' "$MODELS_STORE" >/dev/null 2>&1; then
	echo "postCreate: the review-triage judge $JUDGE_PROVIDER/$JUDGE_ID is not in the model catalog; supply that provider's key and run 'pi update --models' in this container" >&2
fi
