#!/bin/sh
# Resolve the agent versions this devcontainer build installs, and record them.
#
# Vendored from the canonical kit in my-agent-setup (spec 2026-11-29, R3/R4,
# tickets 05 and 07), replacing this repo's resolve-pi-agent-setup.sh: three of
# the four subjects are the canonical kit's, one is pupkeep's transitional
# addition. Each subject has one version file in this directory, following the
# same convention: a single line, either "latest" or an exact pin.
#
#   pi-cli.version            the pi coding agent CLI  - npm dist-tags.latest
#                              (@earendil-works/pi-coding-agent)
#   mistral-vibe.version      the Mistral Vibe CLI     - PyPI info.version
#                              (pypi.org/pypi/mistral-vibe/json)
#   my-agent-setup.version    the shared skill package - newest stable vX.Y.Z
#                              git tag of RRiboulet/my-agent-setup
#   agent-setup-vibe.version  the vibe-side source     - the tip SHA of the
#                              (transitional): the       named branch in the
#                              kit-checkout branch       local kit checkout
#                              carrying vibe-plugin/      (an exact pin is a
#                              and install.sh --vibe     full commit SHA)
#
# The fourth subject is transitional (ticket 08): the my-agent-setup RELEASE
# does not yet contain the vibe work, so postCreate seeds Vibe from the vibe
# branch of the local my-agent-setup checkout (the sibling of this repo on the
# devc host; docker-compose.yml mounts it read-only into the container). Once
# the vibe work is released, this pin upgrades to a release tag and the
# subject resolves exactly like my-agent-setup - same query, same exact-pin
# form - and the branch form and the compose mount are retired in the same
# change.
#
# "latest" (and, for agent-setup-vibe, the branch name) queries the recorded
# source at build time; an exact pin stays offline and deterministic. Every
# resolution lands in a <subject>.resolved file next to its version file, where
# the Dockerfile copies it from, so a changed resolution invalidates the
# cached install layer on the next rebuild. devcontainer.json's
# initializeCommand runs this script before the build (the wiring is ticket
# 07's change); a direct `docker build` that skips this step owns its own
# fallback (this repo's Dockerfile re-resolves the my-agent-setup layer
# inline).
#
# The records commit together or not at all: resolutions stage in a temporary
# directory and move into place only after every subject succeeds, so a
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

subjects="pi-cli mistral-vibe my-agent-setup agent-setup-vibe"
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
	agent-setup-vibe) printf 'a full commit SHA' ;;
	*) printf 'an X.Y.Z version' ;;
	esac
}

# valid_exact <subject> <value> - exit 0 iff value is a well-formed exact pin
# for the subject: bare semver for the two CLIs (what their registries print),
# a v-prefixed release tag for my-agent-setup, and a full commit SHA for the
# vibe-side source (the checkout postCreate seeds from must be exactly that
# commit; a shortened hash would not prove it).
valid_exact() {
	case $1 in
	my-agent-setup) printf '%s\n' "$2" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$' ;;
	agent-setup-vibe) printf '%s\n' "$2" | grep -Eq '^[0-9a-f]{40}$' ;;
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

# resolve_branch_tip <branch> - the tip SHA of <branch> in the local kit
# checkout, printed on stdout. agent-setup-vibe's moving pin while the vibe
# work is unreleased: the branch is not published to the remote, so the tip
# is read from the checkout docker-compose.yml mounts into the container -
# the my-agent-setup checkout next to this repo on the devc host, which is
# the kit's source of truth for the vibe work. AGENT_SETUP_VIBE_CHECKOUT
# overrides that path for hosts with a different layout. The recorded SHA is
# what postCreate compares the mounted checkout's HEAD against, so the
# seeding can never silently ride a different commit.
resolve_branch_tip() {
	checkout="${AGENT_SETUP_VIBE_CHECKOUT:-$root/../my-agent-setup}"
	[ -e "$checkout" ] ||
		fail "the kit checkout $checkout does not exist; the vibe-side source resolves from the local my-agent-setup checkout while the vibe work is unreleased (override with AGENT_SETUP_VIBE_CHECKOUT)"
	value=$(git ls-remote "$checkout" "refs/heads/$1" | awk '{ print $1; exit }')
	[ -n "$value" ] ||
		fail "no branch '$1' found in the kit checkout $checkout"
	printf '%s\n' "$value" | tr -d '[:space:]'
}

stage="$devc/.resolve-agent-versions.tmp.$$"
trap 'rm -rf "$stage"' 0 HUP INT TERM
mkdir -p "$stage"

for subject in $subjects; do
	version_file="$devc/$subject.version"
	want=$(read_version "$version_file")
	# agent-setup-vibe is the one subject without a "latest" token: while the
	# vibe work is unreleased its version file names the branch, and the
	# resolution is that branch's tip SHA (an exact pin is a full commit SHA,
	# and stays offline). Every other subject follows the kit's "latest or an
	# exact pin" rule unchanged.
	if [ "$subject" = agent-setup-vibe ]; then
		if valid_exact agent-setup-vibe "$want"; then
			resolved=$want
		else
			resolved=$(resolve_branch_tip "$want")
		fi
	else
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
	fi
	# Validate the resolution too, not just the pin: a registry hiccup or a
	# parse drift must fail loudly here, never record junk.
	valid_exact "$subject" "$resolved" ||
		fail "$subject: '$want' resolved to invalid version '$resolved'"
	printf '%s\n' "$resolved" > "$stage/$subject.resolved"
	printf '%s: %s -> %s\n' "$subject" "$want" "$resolved"
done

# Commit all the records together. mv -f overwrites, so a re-run with
# unchanged inputs rewrites byte-identical records.
for subject in $subjects; do
	mv -f "$stage/$subject.resolved" "$devc/$subject.resolved"
done
