#!/bin/sh
# Seed a Vibe home (VIBE_HOME) from an agent-setup checkout, idempotently.
#
# Vendored from the canonical kit in my-agent-setup (spec 2026-11-29, R4/R5,
# ticket 07), byte-for-byte in its behaviour. The one pupkeep difference is
# where <repo> points: in the canonical container the checkout IS the
# workspace, while here it is the vibe-side agent-setup checkout
# docker-compose.yml mounts read-only at /agent-setup-vibe - the my-agent-setup
# RELEASE this image bakes for pi does not carry the vibe work yet, so the
# skills, the routing snippet and the plugin come from that checkout's vibe
# branch instead, pinned to the tip SHA recorded in agent-setup-vibe.resolved
# (postCreate refuses anything else before calling this script). Once the vibe
# work is released, that pin upgrades to a release tag and the checkout is
# baked into the image like the pi package, at which point <repo> and the
# canonical workspace checkout converge again.
#
# postCreate.sh runs this on every container create, and the named volume it
# seeds survives rebuilds, so every step below must be a no-op on a volume that
# is already seeded - never clobber a choice made inside the container:
#
#   - scripts/install.sh --vibe links the skills into ~/.agents/skills, writes
#     the managed routing block into ~/.vibe/AGENTS.md and links the plugin
#     (vibe-plugin/ -> ~/.vibe/plugins/my-agent-vibe). Re-running refreshes
#     the block in place and leaves correct links alone (scripts/test.sh
#     covers its own behaviour).
#   - config.toml gains the R7 parent default, active_model = "zai-glm-5-3",
#     only when the key is absent: model selection stays with whoever uses this
#     container, the same rule pi's settings template has ("a rebuild never
#     overwrites a setting made in here").
#   - trusted_folders.toml gains /workspace in `trusted`, preserving every
#     other entry, so Vibe does not ask to trust the one folder this container
#     exists to work on.
#
# Credentials are deliberately absent from all of it (spec
# 2026-11-29, R5): Vibe reads provider keys from the process environment -
# MISTRAL_API_KEY arrives through devcontainer.json - so this script never
# seeds, reads or touches $VIBE_HOME/.env.
#
# Usage: seed-vibe.sh <repo> <vibe-dir>
#   <repo>      the agent-setup checkout (skills, snippet and plugin source):
#               in this container, the vibe-side checkout mounted at
#               /agent-setup-vibe (see the header note above)
#   <vibe-dir>  the Vibe home to seed ($VIBE_HOME in this container)
set -eu

if [ "$#" -ne 2 ] || [ -z "$1" ] || [ -z "$2" ]; then
	echo "usage: $0 <repo> <vibe-dir>" >&2
	exit 2
fi
repo=$1
vibe_dir=$2

fail() { printf 'seed-vibe: %s\n' "$*" >&2; exit 1; }
warn() { printf 'seed-vibe: %s\n' "$*" >&2; }

# install.sh --vibe writes its own side to $HOME/.vibe (its convention, shared
# with host installs), while this script seeds the vibe dir postCreate passes
# it. In this container they are the same directory; if they ever diverge, the
# seeding would silently split across two homes - half the state on the
# volume, half lost with the container - so refuse loudly instead.
if [ "$vibe_dir" != "$HOME/.vibe" ]; then
	fail "$vibe_dir is not \$HOME/.vibe, which is where install.sh --vibe seeds; refusing to split the setup"
fi

bash "$repo/scripts/install.sh" --vibe

# --- config.toml: the parent default, without clobbering ----------------------
config="$vibe_dir/config.toml"
if ! grep -qE '^[[:space:]]*active_model[[:space:]]*=' "$config" 2>/dev/null; then
	# Prepend, never append: a bare key is a root-level key only before the
	# first table header, and a line appended after e.g. [session_logging]
	# would land inside that table instead. Written through a temp file and
	# renamed, like postCreate's other config writes, so a 0-byte file can
	# never land here.
	if [ -f "$config" ]; then
		{ printf 'active_model = "zai-glm-5-3"\n\n'; cat "$config"; } > "$config.tmp"
	else
		printf 'active_model = "zai-glm-5-3"\n' > "$config.tmp"
	fi
	mv -f "$config.tmp" "$config"
fi

# --- trusted_folders.toml: trust /workspace, keep every other entry -----------
# The file holds two top-level arrays, `trusted` and `untrusted`, in the
# single-line form Vibe itself writes (read from a host's
# ~/.vibe/trusted_folders.toml). Anything hand-edited away from that form is
# left untouched with a warning: a sed that guessed wrong would corrupt a
# trust decision, which is worse than asking whoever runs this to add one
# line by hand. A missing file is created in Vibe's own empty-file shape.
trust="$vibe_dir/trusted_folders.toml"
if [ ! -f "$trust" ]; then
	printf 'trusted = ["/workspace"]\nuntrusted = []\n' > "$trust.tmp"
	mv -f "$trust.tmp" "$trust"
elif grep -qE '^[[:space:]]*trusted[[:space:]]*=.*"/workspace"' "$trust"; then
	: # already trusted; a re-run must not touch the file
elif grep -qE '^[[:space:]]*trusted[[:space:]]*=[[:space:]]*\[\][[:space:]]*$' "$trust"; then
	sed 's|^\([[:space:]]*trusted[[:space:]]*=[[:space:]]*\)\[\]$|\1["/workspace"]|' "$trust" > "$trust.tmp"
	mv -f "$trust.tmp" "$trust"
elif grep -qE '^[[:space:]]*trusted[[:space:]]*=[[:space:]]*\[.+\][[:space:]]*$' "$trust"; then
	sed 's|^\([[:space:]]*trusted[[:space:]]*=[[:space:]]*\[\)\(.*\)\]\([[:space:]]*\)$|\1"/workspace", \2]|' "$trust" > "$trust.tmp"
	mv -f "$trust.tmp" "$trust"
else
	warn "$trust is not in the single-line trusted-array form Vibe writes; trust /workspace by hand (or with /trusted-folders)"
fi

printf 'seed-vibe: %s seeded\n' "$vibe_dir"
