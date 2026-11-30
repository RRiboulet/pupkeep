#!/bin/sh
# Resolve the agent versions this devcontainer build installs, and record them.
#
# The canonical resolve/version kit (spec R3/R4, ticket 05), extended from the
# resolve-pi-agent-setup.sh pattern pupkeep and analytics-agent already vendor.
# Three subjects, one version file each in this directory, following the
# pi-agent-setup.version convention: a single line, either "latest" or an
# exact pin.
#
#   pi-cli.version          the pi coding agent CLI   - npm dist-tags.latest
#                            (@earendil-works/pi-coding-agent)
#   mistral-vibe.version    the Mistral Vibe CLI      - PyPI info.version
#                            (pypi.org/pypi/mistral-vibe/json)
#   my-agent-setup.version  the shared skill package - newest stable vX.Y.Z
#                            git tag of RRiboulet/my-agent-setup
#
# "latest" queries the recorded registry at build time; an exact pin stays
# offline and deterministic. Every resolution lands in a <subject>.resolved
# file next to its version file, where the Dockerfile copies it from, so a
# changed resolution invalidates the cached install layer on the next rebuild.
# devcontainer.json's initializeCommand runs this script before the build. The
# records it writes are generated, gitignored build state - never committed -
# and authoritative for the build that follows: no install layer re-resolves
# inline, so a direct `docker build` that skips initializeCommand has no
# <subject>.resolved to install from and fails until this step creates it.
# Once the records exist, assert-agent-version-record.sh fails that build when
# an exact pin no longer matches its record.
#
# The three records land together or not at all: resolutions stage in a
# temporary directory and move into place only after all three succeed, so a
# failing run never mixes fresh and stale records, and a successful re-run
# overwrites the records in place (idempotent).
#
# PyPI is parsed with sed, not python: warehouse serialises the package
# document with a "version" key exactly once (info's), and the strict X.Y.Z
# check below turns any parse drift or registry hiccup into a loud failure
# rather than a wrong record. A python parser here would add a host
# dependency that does not survive every initializeCommand host - on Windows
# Git Bash, `python3` is a Microsoft Store stub, not an interpreter.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
devc="$root/.devcontainer"

subjects="pi-cli mistral-vibe my-agent-setup"
pi_package=@earendil-works/pi-coding-agent
vibe_package=mistral-vibe
setup_url=https://github.com/RRiboulet/my-agent-setup.git

fail() {
	printf 'resolve-agent-versions: %s\n' "$*" >&2
	exit 1
}

# read_version <file> - version files hold one line. Whitespace (a CRLF
# checkout, a trailing blank line) is tolerated; anything else fails here,
# naming the file, rather than surfacing as a confusing registry error.
read_version() {
	[ -f "$1" ] || fail "missing $1"
	tr -d '[:space:]' < "$1"
}

# exact_help <subject> - what an exact pin looks like, for error messages.
exact_help() {
	case $1 in
	my-agent-setup) printf 'a stable vX.Y.Z release tag' ;;
	*) printf 'an X.Y.Z version' ;;
	esac
}

# valid_exact <subject> <value> - exit 0 iff value is a well-formed exact pin
# for the subject: bare semver for the two CLIs (what their registries print),
# a v-prefixed release tag for my-agent-setup.
valid_exact() {
	case $1 in
	my-agent-setup) printf '%s\n' "$2" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$' ;;
	*) printf '%s\n' "$2" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' ;;
	esac
}

# resolve_latest <subject> - the recorded "latest" query for the subject
# (ticket 01 probes), printed on stdout as a single clean token.
resolve_latest() {
	case $1 in
	pi-cli)
		value=$(npm view "$pi_package" version) ||
			fail "npm view $pi_package version failed"
		;;
	mistral-vibe)
		value=$(curl -fsSL "https://pypi.org/pypi/$vibe_package/json" |
			sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' | head -n 1)
		[ -n "$value" ] || fail "PyPI query for $vibe_package returned no version"
		;;
	my-agent-setup)
		value=$(git ls-remote --tags --refs --sort=-v:refname "$setup_url" |
			awk -F 'refs/tags/' '$2 ~ /^v[0-9]+\.[0-9]+\.[0-9]+$/ { print $2; exit }')
		[ -n "$value" ] || fail "no stable vX.Y.Z release tag found at $setup_url"
		;;
	*) fail "unknown subject '$1'" ;;
	esac
	printf '%s\n' "$value" | tr -d '[:space:]'
}

stage="$devc/.resolve-agent-versions.tmp.$$"
trap 'rm -rf "$stage"' 0 HUP INT TERM
mkdir -p "$stage"

for subject in $subjects; do
	version_file="$devc/$subject.version"
	want=$(read_version "$version_file")
	case "$want" in
	latest)
		resolved=$(resolve_latest "$subject")
		;;
	*)
		valid_exact "$subject" "$want" ||
			fail "expected 'latest' or $(exact_help "$subject") in $version_file, got '$want'"
		resolved=$want
		;;
	esac
	# Validate the resolution too, not just the pin: a registry hiccup or a
	# parse drift must fail loudly here, never record junk.
	valid_exact "$subject" "$resolved" ||
		fail "$subject: '$want' resolved to invalid version '$resolved'"
	printf '%s\n' "$resolved" > "$stage/$subject.resolved"
	printf '%s: %s -> %s\n' "$subject" "$want" "$resolved"
done

# Move all three records into place together. mv -f overwrites, so a re-run
# with unchanged inputs rewrites byte-identical records.
for subject in $subjects; do
	mv -f "$stage/$subject.resolved" "$devc/$subject.resolved"
done
