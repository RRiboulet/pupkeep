#!/usr/bin/env bash
# Canonical gh (GitHub CLI) config block.
#
# Edited copy of the gh config block lol-dataset and my-agent-setup carry
# identically: identical commands, but the heredoc wording is cleaned up
# (the consumers' dangling "Then run" fragment is dropped and the
# one-time-code line added), so this is NOT byte-identical to any consumer.
# The token is not in the image and never in git: it arrives as
# GH_TOKEN from the host environment, so every container gets the same
# credential without sharing a volume. GH_CONFIG_DIR only holds gh's
# non-secret config on this container's private volume. Creating the
# directory here is all this needs to do; an unauthenticated gh is still
# useful (it reads public repos fine). The volume must already be repaired by
# prepare-pi-config-volume.sh, before the first write into it.
#
# Usage: gh-auth-section.sh   (no arguments; honours GH_CONFIG_DIR)
set -euo pipefail

# A container built from an older image does not get GH_CONFIG_DIR from the
# Dockerfile ENV; default it here so the mkdir below cannot expand to
# `mkdir -p ""` and abort postCreate under `set -e`.
export GH_CONFIG_DIR="${GH_CONFIG_DIR:-/home/vscode/.pi/gh}"
mkdir -p "$GH_CONFIG_DIR"

if ! gh auth status >/dev/null 2>&1; then
	cat <<'MSG'

gh is installed but not authenticated. One-time setup, in this terminal:

  gh auth login --hostname github.com --git-protocol https --web

It prints a one-time code and a URL: open the URL, paste the code, approve. The
token is stored by gh in GH_CONFIG_DIR on this container's private volume, so it
survives a rebuild, but the supported path here is GH_TOKEN from the host
environment (`~/.config/devc/env`, sourced by devc).

Nothing else is needed: git's credential helper is configured system-wide in
the Dockerfile, so plain `git push` works in a fresh container without this.
MSG
fi
