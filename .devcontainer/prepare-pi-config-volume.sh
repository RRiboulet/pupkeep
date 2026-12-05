#!/usr/bin/env bash
# Guarded pi-config volume preparation — the canonical, shared version of the
# volume-ownership + dangling-symlink repair that the four consumer repos'
# postCreate.sh scripts currently drift between.
#
# Spec: docs/specs/2026-12-05-devcontainer-rebuild-hardening.md (R3, D3).
# Contract (one idempotent step, run FIRST in every postCreate, before any
# other postCreate write touches the volume):
#
#   1. Ownership and writability are repaired BEFORE any write: a named volume
#      can arrive root-owned (Docker copies the image's content into it,
#      ownership included) and every later write would fail EACCES under
#      `set -e` — aborting postCreate before the chown that would have fixed
#      it. Measured, not reasoned (see my-agent-setup's postCreate history).
#   2. Only symlinks whose readlink target matches a shared-state path
#      EXACTLY are pruned (and only when they dangle): the retired
#      /shared-pi-state/<name> links from the old experiment, and dangling
#      links into the current shared-state directory. A live link someone
#      made on purpose, or a link to anywhere else, is NEVER touched
#      (analytics-agent's exact-match guard semantics, kit issue #241).
#   3. All writes are atomic (staged temp file + rename) under umask 077:
#      directories 700, files the step creates 600, and every seed is
#      create-if-missing — the file belongs to whoever runs the container
#      from the first run on, and a rebuild must not undo their edits.
#
# Usage:
#   prepare-pi-config-volume.sh <pi-config-volume-root> [--seed <name> <src>]...
#
#   <pi-config-volume-root>  the volume root (e.g. /home/vscode/.pi); the
#                            agent dir <root>/agent is scaffolded.
#   --seed <name> <src>      copy <src> to <agent>/<name> only when absent,
#                            atomically, mode 600.
#
# Environment:
#   PI_SHARED_STATE_DIR   the shared-state dir whose dangling links are
#                         pruned (default $HOME/.pi/shared-agent-state; the
#                         retired /shared-pi-state paths are always covered).
#   PI_PREP_USER/PI_PREP_GROUP  the ownership to repair to
#                         (default: the running user).
#   PI_PREP_SUDO          the privilege prefix for foreign-owned entries
#                         (default: `sudo` when the entry is not ours and we
#                         are not root). The most-correct current ordering is
#                         chown-before-any-write in all four repos; this step
#                         only exists to make that ordering uniform.
set -euo pipefail

if [ "$#" -eq 0 ]; then
	echo "usage: $0 <pi-config-volume-root> [--seed <name> <src>]..." >&2
	exit 1
fi

ROOT=${1:?}
shift

umask 077

# --- arguments ---------------------------------------------------------------
seeds=()
while [ "$#" -gt 0 ]; do
	case "$1" in
	--seed)
		[ "$#" -ge 3 ] || { echo "$0: --seed needs a name and a source" >&2; exit 1; }
		seeds+=("$2" "$3")
		shift 3
		;;
	*)
		echo "$0: unknown argument: $1" >&2
		exit 1
		;;
	esac
done

uid="$(id -u)"
owner="${PI_PREP_USER:-$(id -un)}"
group="${PI_PREP_GROUP:-$(id -gn)}"
# Privilege prefix for entries owned by another user. PI_PREP_SUDO, when set
# (even empty, meaning "no sudo"), overrides the default: `sudo`, which the
# containers provide as NOPASSWD, or nothing when already root.
if [ "${PI_PREP_SUDO+x}" = x ]; then
	SUDO_PREFIX=$PI_PREP_SUDO
elif [ "$uid" != 0 ] && command -v sudo >/dev/null 2>&1; then
	SUDO_PREFIX=sudo
else
	SUDO_PREFIX=
fi

# Repair an entry we can reach as its owner with plain chmod; a foreign-owned
# entry needs the privilege prefix. Both run BEFORE any write into the volume.
# Foreign ownership also hides INSIDE our own tree — the ticket-08 sweep
# found a user-owned volume carrying root-owned sub-entries (a file, a
# directory, a 000 lockdir) that the chmod branch silently left unrepaired
# (chmod on a foreign-owned child fails EPERM), so the tree is also scanned
# for entries belonging to another user; those are adopted via the privilege
# prefix, or the step fails loudly when none is available — never a silent
# exit 0 with the poison still in place. Detection is unprivileged and safe:
# chmod has already made every entry we own traversable, so find reaches the
# first foreign entry through our own tree and lstat (symlinks not followed)
# answers who owns it.
repair() {
	local path=$1 foreign
	if [ "$uid" = 0 ]; then
		: # root writes everywhere; no repair needed
	elif [ -O "$path" ]; then
		# Our own tree, possibly with entries whose permissions lock us out:
		# add back only the owner's bits, never stripping anything. Symbolic
		# chmod does not follow symlinks; the 2>/dev/null swallows the error
		# a dangling symlink causes, which repair must survive by design.
		chmod -R u+rwX -- "$path" 2>/dev/null || true
		foreign="$(find "$path" ! -uid "$uid" -print -quit 2>/dev/null || true)"
		if [ -n "$foreign" ]; then
			if [ -n "$SUDO_PREFIX" ]; then
				$SUDO_PREFIX chown -R -- "$owner:$group" "$path"
				# Adoption does not touch modes: the chmod above could not
				# reach the foreign entries, so it runs again now that they
				# are ours.
				chmod -R u+rwX -- "$path" 2>/dev/null || true
			else
				echo "prepare-pi-config-volume: $path contains entries owned by another user, e.g. $foreign, and no sudo is available to repair them (set PI_PREP_SUDO to the privilege prefix)" >&2
				return 1
			fi
		fi
	elif [ -n "$SUDO_PREFIX" ]; then
		$SUDO_PREFIX chown -R -- "$owner:$group" "$path"
	else
		echo "prepare-pi-config-volume: $path is not owned by $owner and no sudo is available to repair it (set PI_PREP_SUDO to the privilege prefix)" >&2
		return 1
	fi
	if [ ! -w "$path" ] || [ ! -r "$path" ]; then
		echo "prepare-pi-config-volume: could not make $path writable" >&2
		return 1
	fi
}

# --- 1. create the volume skeleton, repairing ownership first ----------------
# mkdir runs before the repair so a completely absent volume works; the repair
# covers every entry that already exists but is not ours to write.
if [ ! -e "$ROOT" ]; then
	mkdir -p -- "$ROOT"
fi
repair "$ROOT"
mkdir -p -- "$ROOT/agent"
repair "$ROOT/agent"
chmod 700 -- "$ROOT/agent" 2>/dev/null || true

agent_dir="$ROOT/agent"

# A staged temp file + rename: a half-written file must never land in the
# volume (pi's readers throw on truncated JSON and brick the container).
atomic_seed() {
	local name=$1 src=$2 dest="$agent_dir/$1"
	if [ -e "$dest" ] || [ -L "$dest" ]; then
		return 0 # create-if-missing: never clobber
	fi
	cp -- "$src" "$dest.tmp" 2>/dev/null || {
		rm -f -- "$dest.tmp"
		echo "prepare-pi-config-volume: could not stage the seed $src" >&2
		return 1
	}
	chmod 600 -- "$dest.tmp"
	mv -- "$dest.tmp" "$dest"
}

# --- 2. prune only exact-match dangling shared-state links --------------------
# BEFORE any seed: a seed name overlapping a pruned name (auth.json,
# models-store.json, models.json are exactly the names the pruning exists
# for) would otherwise be skipped because the dangling link counts as
# present, and would only land on a second run — breaking single-run
# convergence for the poisoned inputs this step exists to repair.
# The retired experiment wrote links to /shared-pi-state/<name>; the current
# shared-state dir may also have moved away from links that pointed at it. Both
# are pruned ONLY when the link is dangling AND readlink matches the expected
# path byte-for-byte. Unknown links and live links survive (analytics-agent's
# guard, kit issue #241: a link made on purpose is someone's data).
shared_state_dir="${PI_SHARED_STATE_DIR:-$ROOT/shared-agent-state}"
retired_state_dir=/shared-pi-state
for name in auth.json models-store.json models.json; do
	file="$agent_dir/$name"
	[ -L "$file" ] || continue
	[ ! -e "$file" ] || continue # a live link is never pruned
	target="$(readlink -- "$file" 2>/dev/null || true)"
	case "$target" in
	"$retired_state_dir/$name" | "$shared_state_dir/$name")
		rm -- "$file"
		;;
	esac
done

# --- 3. seed atomically, after the pruning -----------------------------------
i=0
while [ "$i" -lt "${#seeds[@]}" ]; do
	atomic_seed "${seeds[$i]}" "${seeds[$((i + 1))]}"
	i=$((i + 2))
done

# --- 4. done: other postCreate blocks may now write safely -------------------
# Ownership is repaired, exact-match dangling links are gone, the agent dir is
# 700 under umask 077. Every seed this step performs was create-if-missing and
# atomic, so a second run changes nothing.
