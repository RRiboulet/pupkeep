#!/bin/sh
# Link one container's private pi agent directory to the shared credential and
# model files. Sessions, settings and trust stay private.
#
# Two very different kinds of "no shared state" exist, and only one of them is
# an error. A machine with none at all — a GitHub-hosted runner building the
# image (`.github/workflows/devcontainer.yml`), which has no household volume,
# or a fresh devcontainer before the host's initialize step — simply keeps its
# private files: linking is announced as a no-op and exits 0, because
# postCreate has to be able to finish where there is nothing to link. Docker
# even creates a compose bind mount's host path when it is missing, so a
# hosted runner sees an *existing but empty* /shared-pi-state — the same
# nothing-to-link case, not a broken volume. A shared directory that is only
# PARTIALLY populated is a real misconfiguration: the host initialize step
# (`setup-shared-pi-state.sh`) always seeds all three files, so some-but-not-
# all means somebody broke the volume, and linking would silently split the
# credential across two sources of truth. That still fails loudly.
set -eu

agent_dir="${PI_CODING_AGENT_DIR:-/home/vscode/.pi/agent}"
shared_dir="${PI_SHARED_STATE_DIR:-/shared-pi-state}"

fail() {
	printf 'shared pi state: %s\n' "$*" >&2
	exit 1
}

notice() {
	printf 'shared pi state: %s\n' "$*"
}

skip() {
	notice "$1"
	exit 0
}

mkdir -p "$agent_dir"

if [ ! -d "$shared_dir" ]; then
	skip "no shared directory $shared_dir — nothing to link; keeping this container's private state"
fi

present=0
for file in auth.json models-store.json models.json; do
	if [ -f "$shared_dir/$file" ]; then
		present=$((present + 1))
	fi
done

if [ "$present" -eq 0 ]; then
	skip "the shared directory $shared_dir is empty — nothing to link; keeping this container's private state"
fi

for file in auth.json models-store.json models.json; do
	target="$shared_dir/$file"
	link="$agent_dir/$file"
	[ -f "$target" ] || fail "missing shared file $target (the shared directory is only partially populated, which the host's setup-shared-pi-state.sh never leaves behind)"

	if [ -L "$link" ]; then
		resolved=$(readlink -f "$link" 2>/dev/null || true)
		[ "$resolved" = "$target" ] || fail "$link points somewhere other than $target"
		continue
	fi
	if [ -e "$link" ]; then
		[ -f "$link" ] || fail "$link is not a regular file"
		backup="$agent_dir/.pre-shared-$file.$(date +%Y%m%d%H%M%S).$$"
		mv "$link" "$backup"
	fi

	tmp="$agent_dir/.$file.link.tmp.$$"
	trap 'rm -f "$tmp"' 0 HUP INT TERM
	ln -s "$target" "$tmp"
	mv -Tf "$tmp" "$link"
	trap - 0 HUP INT TERM
done

printf 'shared pi state: linked auth.json, models-store.json and models.json from %s\n' "$shared_dir"
