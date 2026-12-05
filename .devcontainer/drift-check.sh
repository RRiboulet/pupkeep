#!/usr/bin/env bash
# Offline drift checker for the canonical devcontainer library (spec
# 2026-12-05-devcontainer-rebuild-hardening.md, R4/D4).
#
# Compares every canonical script in this directory against each consumer
# repo's vendored copy at <repo>/.devcontainer/<basename> — the consumer-side
# convention, chosen so the copies stay inside `.devcontainer/*.sh`, which the
# devc config stamp hashes. Nothing is executed and nothing is modified.
#
# REPORT-ONLY by design until tickets 04-07 adopt the library: without
# --strict the exit status is always 0, even with drift; --strict exits 1 on
# any mismatch or missing copy (for CI, the day enforcement lands).
#
# Usage:
#   drift-check.sh [--strict] [--canonical <dir>] <consumer-repo>...
#
#   --canonical <dir>  the canonical library (default: the directory this
#                      script itself lives in, i.e. the library).
#
# Output, one line per canonical file per repo:
#   <repo-basename> <canonical-file> ok|DRIFT|missing
set -euo pipefail

strict=0
canon_dir=""
repos=()
while [ "$#" -gt 0 ]; do
	case "$1" in
	--strict) strict=1; shift ;;
	--canonical)
		[ "$#" -ge 2 ] || { echo "drift-check: --canonical needs a directory" >&2; exit 1; }
		canon_dir=$2
		shift 2
		;;
	*) repos+=("$1")
		shift
		;;
	esac
done

if [ -z "$canon_dir" ]; then
	canon_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
fi
canon_dir="$(cd -- "$canon_dir" && pwd)"
shasum() {
	# sha256 of a file's bytes; a stable identity offline.
	sha256sum -- "$1" | cut -d' ' -f1
}

if [ "${#repos[@]}" -eq 0 ]; then
	echo "usage: $0 [--strict] [--canonical <dir>] <consumer-repo>..." >&2
	exit 1
fi
set -- "$canon_dir"/*.sh
[ -e "$1" ] || { echo "drift-check: no canonical .sh files in $canon_dir" >&2; exit 1; }

status=0 # becomes 1 only under --strict
drift_found=0

for repo in "${repos[@]}"; do
	if [ ! -d "$repo" ]; then
		echo "drift-check: no such consumer repo directory: $repo" >&2
		status=1
		continue
	fi
	repo_name="$(basename -- "$repo")"
	for canonical in "$canon_dir"/*.sh; do
		canonical="$(basename -- "$canonical")"
		# The checker's own test files are library metadata, not blocks a
		# consumer vendors.
		# Library metadata is never vendored: test files live only here, and
		# the checker itself is run from the kit — a consumer vendoring a copy
		# of a checker would make the check about the copy, not the code.
		case "$canonical" in *.test.sh | drift-check.sh) continue ;; esac
		vendored="$repo/.devcontainer/$canonical"
		if [ ! -e "$vendored" ]; then
			printf '%s %s missing\n' "$repo_name" "$canonical"
			drift_found=1
		elif [ ! -f "$vendored" ] || [ -L "$vendored" ]; then
			printf '%s %s DRIFT (vendored copy is not a regular file)\n' "$repo_name" "$canonical"
			drift_found=1
		elif [ "$(shasum "$vendored")" = "$(shasum "$canon_dir/$canonical")" ]; then
			printf '%s %s ok\n' "$repo_name" "$canonical"
		else
			printf '%s %s DRIFT (differs from %s/%s)\n' \
				"$repo_name" "$canonical" "$canon_dir" "$canonical"
			drift_found=1
		fi
	done
done

if [ "$strict" -eq 1 ] && [ "$drift_found" -eq 1 ]; then
	status=1
fi
exit "$status"
