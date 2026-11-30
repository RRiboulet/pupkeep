#!/bin/sh
# Assert a version policy against its resolved record: the third piece of the
# canonical resolve/version kit, alongside resolve-agent-versions.sh.
#
# Usage: assert-agent-version-record.sh <subject> <dir>
#   <subject>  the record's subject, e.g. pi-cli, mistral-vibe, my-agent-setup
#   <dir>      the directory holding <subject>.version and <subject>.resolved
#
# <subject>.version is the policy: "latest" or an exact pin.
# <subject>.resolved is the record: the resolution a build installed from.
#
#   - A "latest" policy may differ from the record: the record froze one
#     resolution at build time and the registry has moved on since.
#   - An exact policy must equal the record: anything else means the pin moved
#     without re-running resolve-agent-versions.sh, and the next build would
#     install something the policy does not name.
#   - A missing, empty, or whitespace-only file fails loudly, naming the file:
#     comparing to nothing is how a drifted container ships silently.
#
# The Dockerfile's install layers run this on each copied version + record
# pair before installing from it, and postCreate.sh runs it on the checkout's
# records before seeding, so a drifted policy fails the build or the container
# start instead of silently producing a mixed-release setup.
#
# Like the resolver, this is POSIX sh with no dependencies beyond tr, and
# whitespace around the token is tolerated (a trailing newline, a CRLF
# checkout) the same way read_version tolerates it.
set -eu

usage() {
	printf 'usage: %s <subject> <dir>\n' "${0##*/}" >&2
	exit 2
}

fail() {
	printf 'assert-agent-version-record: %s\n' "$*" >&2
	exit 1
}

[ "$#" -eq 2 ] && [ -n "$1" ] && [ -n "$2" ] || usage
subject=$1
dir=$2

# read_file <file> <label> - print the file's content with every whitespace
# character removed (one clean token, the resolver's read_version convention).
# A missing, empty, or whitespace-only file is a loud failure, never an empty
# comparison.
read_file() {
	if [ ! -f "$1" ]; then
		fail "$2 is missing: expected $1"
	fi
	value=$(tr -d '[:space:]' <"$1")
	[ -n "$value" ] || fail "$2 is empty or whitespace-only: expected $1 to hold one version token"
	printf '%s\n' "$value"
}

policy=$(read_file "$dir/$subject.version" "$subject.version")
record=$(read_file "$dir/$subject.resolved" "$subject.resolved")

if [ "$policy" = "latest" ]; then
	exit 0
fi
if [ "$policy" != "$record" ]; then
	fail "$subject: policy '$policy' in $subject.version does not match the record '$record' in $subject.resolved; re-run resolve-agent-versions.sh or move the pin back"
fi
