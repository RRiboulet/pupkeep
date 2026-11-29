#!/bin/sh
# Offline tests for assert-agent-version-record.sh, the version-policy gate
# the Dockerfile install layers and postCreate.sh run before anything trusts
# a resolved record. Real files in a temp directory: no registries, no CLIs,
# nothing to install.
#
# The policy the gate pins: a "latest" policy may differ from the record (the
# record froze one resolution at build time and the registry has moved on
# since), an exact policy must equal the record (anything else means a pin
# moved without re-running resolve-agent-versions.sh), and a missing, empty,
# or whitespace-only file fails loudly naming the file - comparing to nothing
# is how a drifted container ships silently.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' 0 HUP INT TERM

helper="$root/.devcontainer/assert-agent-version-record.sh"
dir="$tmp/records"
mkdir -p "$dir"

expect_ok() {
	sh "$helper" "$1" "$dir" >/dev/null 2>"$tmp/err" || {
		echo "the gate refused $1 unexpectedly: $(cat "$tmp/err")" >&2
		exit 1
	}
}

expect_fail() {
	# $1 subject, $2 what the case proves (for the failure message only)
	if sh "$helper" "$1" "$dir" >"$tmp/out" 2>"$tmp/err"; then
		echo "the gate accepted $2 unexpectedly" >&2
		exit 1
	fi
}

# 1. A "latest" policy passes with a record it no longer matches.
printf 'latest\n' >"$dir/pi-cli.version"
printf '1.7.0\n' >"$dir/pi-cli.resolved"
expect_ok pi-cli

# 2. An exact pin equal to the record passes - with the trailing newline (the
# resolver writes one) and the CRLF a checkout or editor can leave behind.
printf '1.7.0\n' >"$dir/pi-cli.version"
expect_ok pi-cli
printf '1.7.0\r\n' >"$dir/pi-cli.version"
expect_ok pi-cli

# 3. An exact pin that no longer matches its record fails, naming the subject
# and both values.
printf '1.7.1\n' >"$dir/pi-cli.version"
expect_fail pi-cli 'a drifted exact pin'
grep -q 'pi-cli' "$tmp/err" || {
	echo 'the drift failure did not name the subject' >&2
	exit 1
}
grep -q '1.7.1' "$tmp/err" || {
	echo 'the drift failure did not name the policy value' >&2
	exit 1
}
grep -q '1.7.0' "$tmp/err" || {
	echo 'the drift failure did not name the record value' >&2
	exit 1
}

# 4. Missing and empty files fail loudly, naming the file.
printf '1.7.0\n' >"$dir/pi-cli.version"
rm -f "$dir/pi-cli.resolved"
expect_fail pi-cli 'a missing record'
grep -q 'pi-cli.resolved' "$tmp/err" || {
	echo 'the missing-record failure did not name the file' >&2
	exit 1
}
: >"$dir/pi-cli.resolved"
expect_fail pi-cli 'an empty record'
grep -q 'pi-cli.resolved' "$tmp/err" || {
	echo 'the empty-record failure did not name the file' >&2
	exit 1
}
rm -f "$dir/pi-cli.version"
printf '1.7.0\n' >"$dir/pi-cli.resolved"
expect_fail pi-cli 'a missing policy'
grep -q 'pi-cli.version' "$tmp/err" || {
	echo 'the missing-policy failure did not name the file' >&2
	exit 1
}
: >"$dir/pi-cli.version"
expect_fail pi-cli 'an empty policy'
grep -q 'pi-cli.version' "$tmp/err" || {
	echo 'the empty-policy failure did not name the file' >&2
	exit 1
}

# 5. Whitespace-only files fail too (the resolver's read_version convention:
# whitespace is tolerated around a token, but a token must be there).
printf ' \n' >"$dir/pi-cli.version"
expect_fail pi-cli 'a whitespace-only policy'

# 6. Wrong argument counts fail with usage.
if sh "$helper" pi-cli >/dev/null 2>&1; then
	echo 'the gate accepted one argument' >&2
	exit 1
fi
if sh "$helper" >/dev/null 2>&1; then
	echo 'the gate accepted no arguments' >&2
	exit 1
fi
if sh "$helper" pi-cli "$dir" extra >/dev/null 2>&1; then
	echo 'the gate accepted three arguments' >&2
	exit 1
fi

# 7. A subject with no files at all fails on its missing policy: the gate is
# generic, not hardcoded to the three canonical subjects.
expect_fail my-agent-setup 'a subject without any records'
grep -q 'my-agent-setup.version' "$tmp/err" || {
	echo 'the no-records failure did not name the missing file' >&2
	exit 1
}

printf 'assert-agent-version-record: latest, exact, drift, missing and empty cases passed\n'
