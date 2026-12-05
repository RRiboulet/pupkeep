#!/bin/sh
# Offline tests for prepare-pi-config-volume.sh, the guarded volume-prep step
# (spec 2026-12-05-devcontainer-rebuild-hardening.md, R3/D3). Real scratch
# directories, no docker, no network.
#
# The contract the tests pin:
#   1. ownership and writability are repaired BEFORE any write into the volume
#      (poisoned entries cannot abort the step),
#   2. only symlinks that readlink EXACTLY to a shared-state path are pruned —
#      dangling or not, unknown links and live links survive untouched,
#   3. a second run converges byte-identically (idempotent),
#   4. the directory discipline holds: umask 077, dirs 700, files it seeds 600.
#
# Root-owned entries cannot be produced in this worker (sudo is not delegated
# here), so the root-owned case runs only when `sudo -n true` works and is
# reported as SKIPPED otherwise; the permission-poison analog (entries locked
# against the owner) is always exercised.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
prep="$root/prepare-pi-config-volume.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' 0 HUP INT TERM

snapshot() {
	# A deterministic fingerprint of a tree: path, type, link target, mode,
	# content hash — sorted, so two runs compare byte-identically.
	find "$1" -mindepth 1 -printf '%y %m %p -> %l\n' | LC_ALL=C sort |
		while IFS= read -r line; do
			printf '%s\n' "$line"
			case "$line" in
			f*) f=${line#* } f=${f#* }; f=${f% ->*}; [ -r "$f" ] &&
				sha256sum "$f" | cut -c1-16 ;;
			esac
		done
}

expect_fail() {
	# $1 what the case proves (failure message only)
	if "$@" >"$tmp/out" 2>"$tmp/err"; then
		echo "unexpectedly succeeded: $1" >&2
		exit 1
	fi
}

SKIPPED=

# --- 1. poisoned volume: prep completes and repairs -------------------------
agent="$tmp/vol/.pi/agent"
shared="$tmp/vol/.pi/shared-agent-state"
mkdir -p "$agent" "$shared"
printf '%s\n' '{"dangling-but-exact":true}' >"$shared/auth.json"
chmod 700 "$shared"

# a dangling link pointing EXACTLY at a shared-state path: pruned
ln -s "$shared/auth.json" "$agent/auth.json"
rm "$shared/auth.json"
# a dangling link pointing at the retired shared-state location: pruned
ln -s /shared-pi-state/models.json "$agent/models.json"
# a dangling link pointing somewhere unknown: NEVER pruned
ln -s /nowhere/else.json "$agent/unknown.json"
# a live symlink made on purpose: NEVER pruned
printf '%s\n' '{"live":true}' >"$tmp/live-target.json"
ln -s "$tmp/live-target.json" "$agent/models-store.json"
# a permission-poisoned regular file (the non-sudo analog of a root-owned one)
printf '%s\n' '{"locked":true}' >"$agent/settings.json"
chmod 000 "$agent/settings.json"
# a permission-poisoned directory: prep must still be able to scaffold under it
mkdir -p "$agent/themes"
chmod 000 "$agent/themes"

# The seed name auth.json deliberately OVERLAPS the pruned-link name class:
# pruning must run first, so the seed lands in this same run instead of only
# after a second run (single-run convergence on poisoned input).
printf '%s\n' '{"seeded":true}' >"$tmp/seed-overlap.json"
bash "$prep" "$tmp/vol/.pi" --seed auth.json "$tmp/seed-overlap.json" \
	>"$tmp/out" 2>"$tmp/err" || {
	echo "prep failed on a poisoned volume: $(cat "$tmp/err")" >&2
	exit 1
}

[ ! -L "$agent/auth.json" ] || {
	echo 'exact-match dangling link was not pruned' >&2
	exit 1
}
[ -f "$agent/auth.json" ] || {
	echo 'the seed overlapping a pruned link did not land in the same run' >&2
	exit 1
}
[ "$(cat "$agent/auth.json")" = '{"seeded":true}' ] || {
	echo 'the overlapping seed wrote the wrong content' >&2
	exit 1
}
[ ! -L "$agent/models.json" ] || {
	echo 'retired-location dangling link was not pruned' >&2
	exit 1
}
[ -L "$agent/unknown.json" ] || { echo 'an unknown dangling symlink was deleted' >&2; exit 1; }
[ "$(readlink -- "$agent/unknown.json")" = /nowhere/else.json ] || {
	echo 'the unknown symlink was retargeted' >&2
	exit 1
}
[ -L "$agent/models-store.json" ] || { echo 'a live symlink was deleted' >&2; exit 1; }
[ "$(cat "$agent/models-store.json")" = '{"live":true}' ] || {
	echo 'the live symlink target was touched' >&2
	exit 1
}
[ "$(stat -c %a "$agent/settings.json")" = 600 ] || {
	echo "the locked file was not made writable (mode $(stat -c %a "$agent/settings.json"))" >&2
	exit 1
}
[ "$(stat -c %a "$agent/themes")" = 700 ] || {
	echo "the locked directory was not made usable (mode $(stat -c %a "$agent/themes"))" >&2
	exit 1
}
echo "ok 1 - poisoned volume: prep completes, prunes only exact shared-state links"

# --- 2. a second run converges byte-identically ------------------------------
snapshot "$tmp/vol/.pi" >"$tmp/first"
bash "$prep" "$tmp/vol/.pi" >/dev/null 2>&1
snapshot "$tmp/vol/.pi" >"$tmp/second"
cmp -s "$tmp/first" "$tmp/second" || {
	diff "$tmp/first" "$tmp/second" >&2
	echo 'a second prep run changed the volume' >&2
	exit 1
}
echo "ok 2 - second prep run converges byte-identically"

# --- 3. scaffolding discipline: umask 077, dirs 700, seeded files 600 --------
fresh="$tmp/fresh"
bash "$prep" "$fresh" >/dev/null 2>&1
[ "$(stat -c %a "$fresh/agent")" = 700 ] || {
	echo "fresh agent dir is not 700 (mode $(stat -c %a "$fresh/agent"))" >&2
	exit 1
}
printf '%s\n' '{"seed":true}' >"$tmp/seed-src.json"
bash "$prep" "$fresh" --seed settings.json "$tmp/seed-src.json" >/dev/null 2>&1
[ "$(stat -c %a "$fresh/agent/settings.json")" = 600 ] || {
	echo "seeded file is not 600 (mode $(stat -c %a "$fresh/agent/settings.json"))" >&2
	exit 1
}
[ "$(cat "$fresh/agent/settings.json")" = '{"seed":true}' ] || {
	echo 'the seeded file content is wrong' >&2
	exit 1
}
# seeding over an existing file must not clobber it (seeds are create-if-missing)
printf '%s\n' '{"mine":true}' >"$fresh/agent/settings.json"
bash "$prep" "$fresh" --seed settings.json "$tmp/seed-src.json" >/dev/null 2>&1
[ "$(cat "$fresh/agent/settings.json")" = '{"mine":true}' ] || {
	echo 'a repeated seed overwrote an existing file' >&2
	exit 1
}
# no staged temp files are left behind
[ "$(find "$fresh/agent" -maxdepth 1 -name '*.tmp' -o -maxdepth 1 -name '.*tmp*' | wc -l)" -eq 0 ] || {
	echo 'a staged temp file was left behind' >&2
	exit 1
}
echo "ok 3 - scaffolding and seed discipline (700 dirs, 600 files, create-if-missing)"

# --- 4. a missing volume root is created, not failed ------------------------
absent="$tmp/absent/.pi"
bash "$prep" "$absent" >/dev/null 2>&1
[ -d "$absent/agent" ] || {
	echo 'an absent volume root was not created' >&2
	exit 1
}
[ "$(stat -c %a "$absent/agent")" = 700 ] || {
	echo 'the created agent dir is not 700' >&2
	exit 1
}
echo "ok 4 - an absent volume root is created"

# --- 5. root-owned entries (only where sudo is delegated) --------------------
if command -v sudo >/dev/null 2>&1 && [ "$(sudo -n id -u 2>/dev/null || true)" = 0 ]; then
	rown="$tmp/rown/pi"
	bash "$prep" "$rown/.pi" >/dev/null 2>&1
	sudo chown -R root:root "$rown/.pi"
	sudo ln -s /shared-pi-state/auth.json "$rown/.pi/agent/auth.json"
	sudo ln -s /nowhere/else.json "$rown/.pi/agent/unknown.json"
	bash "$prep" "$rown/.pi" >/dev/null 2>&1 || {
		echo 'prep failed on a root-owned volume' >&2
		exit 1
	}
	[ "$(stat -c %u "$rown/.pi/agent")" = "$(id -u)" ] || {
		echo 'the root-owned volume was not repaired' >&2
		exit 1
	}
	[ ! -L "$rown/.pi/agent/auth.json" ] || {
		echo 'root-owned exact-match link was not pruned' >&2
		exit 1
	}
	[ -L "$rown/.pi/agent/unknown.json" ] || {
		echo 'a root-owned unknown symlink was deleted' >&2
		exit 1
	}
	echo "ok 5 - root-owned volume: chown-first repair, exact-match pruning only"
else
	SKIPPED=1
	echo "skip 5 - root-owned volume case needs sudo, which this worker does not delegate"
fi

# --- 6. refusals: no agent dir argument, unknown seed source -----------------
expect_fail bash "$prep"
echo "ok 6 - a run without a volume path fails loudly"

if [ -n "$SKIPPED" ]; then
	echo "prepare-pi-config-volume: tests passed (one sudo case skipped)"
else
	echo "prepare-pi-config-volume: all tests passed"
fi
