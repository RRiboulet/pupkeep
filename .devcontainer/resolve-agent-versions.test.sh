#!/bin/sh
# Offline behaviour tests for resolve-agent-versions.sh. Fake npm, curl and
# git keep the suite independent of the registries' release schedules and of
# network availability: "latest" runs hit the fakes (exercising the recorded
# query plumbing, including the PyPI JSON parse), while the exact-pin run
# leaves every fake failing, so any network call would fail the run and prove
# the pin went online. The resolver parses PyPI JSON with sed, so the suite
# needs no python either.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' 0 HUP INT TERM
mkdir -p "$tmp/repo/.devcontainer" "$tmp/bin"
cp "$root/.devcontainer/resolve-agent-versions.sh" "$tmp/repo/.devcontainer/resolve-agent-versions.sh"

resolver="$tmp/repo/.devcontainer/resolve-agent-versions.sh"

# Fake git: ls-remote tag listings. The fixture flows through the resolver's
# own sort+awk filter, so the newest-stable-tag selection is really exercised
# (prerelease and non-release tags excluded, v9.1.0 wins over v2.10.0).
cat > "$tmp/bin/git" <<'EOF'
#!/bin/sh
case "${FAKE_GIT_MODE:-tags}" in
tags)
	cat <<'TAGS'
1111111111111111111111111111111111111111	refs/tags/v10.0.0-rc1
2222222222222222222222222222222222222222	refs/tags/v9.1.0
3333333333333333333333333333333333333333	refs/tags/v9.0.0
4444444444444444444444444444444444444444	refs/tags/v2.10.0
5555555555555555555555555555555555555555	refs/tags/not-a-release
TAGS
	;;
empty)
	printf '%s\n' '6666666666666666666666666666666666666666	refs/tags/v10.0.0-rc1'
	;;
fail)
	exit 1
	;;
*) exit 2 ;;
esac
EOF

# Fake npm: dist-tags.latest for the pi CLI. "moved" answers 1.7.1 so a case
# can prove a failed run did not commit a fresh-but-partial record set.
cat > "$tmp/bin/npm" <<'EOF'
#!/bin/sh
case "${FAKE_NPM_MODE:-ok}" in
ok) printf '%s\n' 1.7.0 ;;
moved) printf '%s\n' 1.7.1 ;;
junk) printf '%s\n' undefined ;;
fail) exit 1 ;;
*) exit 2 ;;
esac
EOF

# Fake curl: PyPI's package document, minified with the "version" key exactly
# once - the same shape the real API serves, so the sed extraction runs for
# real. The releases section uses 3.1.5 as a key, which a naive parse would
# confuse with the version value.
cat > "$tmp/bin/curl" <<'EOF'
#!/bin/sh
case "${FAKE_CURL_MODE:-ok}" in
ok) printf '%s' '{"info":{"author":"Mistral AI","version":"3.1.5"},"releases":{"3.1.5":[]}}' ;;
fail) exit 1 ;;
*) exit 2 ;;
esac
EOF

chmod +x "$tmp/bin/git" "$tmp/bin/npm" "$tmp/bin/curl"

# Every run goes through run/resolved, so the fakes and the record paths stay
# in one place. Modes default to healthy; a case overrides what it breaks.
git_mode=tags
npm_mode=ok
curl_mode=ok

run() {
	PATH="$tmp/bin:$PATH" FAKE_GIT_MODE="$git_mode" FAKE_NPM_MODE="$npm_mode" \
		FAKE_CURL_MODE="$curl_mode" sh "$resolver"
}

version() { printf '%s\n' "$1" > "$tmp/repo/.devcontainer/$2.version"; }
resolved() { cat "$tmp/repo/.devcontainer/$1.resolved"; }
all_latest() {
	version latest pi-cli
	version latest mistral-vibe
	version latest my-agent-setup
}

expect_fail() {
	if run >"$tmp/out" 2>"$tmp/err"; then
		echo "resolver unexpectedly accepted $1" >&2
		exit 1
	fi
}

# 1. "latest" resolves and records all three, reporting each line.
all_latest
report=$(run)
printf '%s\n' "$report" | grep -q '^pi-cli: latest -> 1.7.0$' || {
	echo 'the pi CLI latest resolution was not reported' >&2
	exit 1
}
printf '%s\n' "$report" | grep -q '^mistral-vibe: latest -> 3.1.5$' || {
	echo 'the mistral-vibe latest resolution was not reported' >&2
	exit 1
}
printf '%s\n' "$report" | grep -q '^my-agent-setup: latest -> v9.1.0$' || {
	echo 'the my-agent-setup latest resolution was not reported' >&2
	exit 1
}
[ "$(resolved pi-cli)" = 1.7.0 ] || {
	echo 'pi-cli.resolved does not record the npm resolution' >&2
	exit 1
}
[ "$(resolved mistral-vibe)" = 3.1.5 ] || {
	echo 'mistral-vibe.resolved does not record the PyPI resolution' >&2
	exit 1
}
[ "$(resolved my-agent-setup)" = v9.1.0 ] || {
	echo 'my-agent-setup.resolved does not record the newest stable tag' >&2
	exit 1
}

# 2. Exact pins stay offline and deterministic: every network tool is present
# but failing, so a single online call would fail the run.
version 1.7.0 pi-cli
version 3.1.5 mistral-vibe
version v1.2.3 my-agent-setup
git_mode=fail npm_mode=fail curl_mode=fail
run >/dev/null
[ "$(resolved pi-cli)" = 1.7.0 ] || {
	echo 'an exact pi CLI pin did not stay offline and deterministic' >&2
	exit 1
}
[ "$(resolved mistral-vibe)" = 3.1.5 ] || {
	echo 'an exact mistral-vibe pin did not stay offline and deterministic' >&2
	exit 1
}
[ "$(resolved my-agent-setup)" = v1.2.3 ] || {
	echo 'an exact my-agent-setup pin did not stay offline and deterministic' >&2
	exit 1
}
git_mode=tags npm_mode=ok curl_mode=ok

# 3. Idempotency: a second identical "latest" run rewrites byte-identical
# records, overwriting rather than appending.
all_latest
run >/dev/null
for subject in pi-cli mistral-vibe my-agent-setup; do
	cp "$tmp/repo/.devcontainer/$subject.resolved" "$tmp/first-$subject"
done
run >/dev/null
for subject in pi-cli mistral-vibe my-agent-setup; do
	cmp -s "$tmp/first-$subject" "$tmp/repo/.devcontainer/$subject.resolved" || {
		echo "a re-run changed the $subject record" >&2
		exit 1
	}
done

# 4. Invalid version-file values fail loudly, naming the offending file.
all_latest
version main pi-cli
expect_fail 'an arbitrary branch name as a pin'
grep -q 'pi-cli.version' "$tmp/err" || {
	echo 'the failure did not name the offending version file' >&2
	exit 1
}

all_latest
version 3.1 mistral-vibe
expect_fail 'a malformed semver pin'

all_latest
version v1.2 my-agent-setup
expect_fail 'a malformed release-tag pin'

all_latest
version 1.2.3 my-agent-setup
expect_fail 'a bare semver where a release tag is required'

all_latest
version v1.2.3 pi-cli
expect_fail 'a v-prefixed tag where a bare version is required'

all_latest
rm -f "$tmp/repo/.devcontainer/pi-cli.version"
expect_fail 'a missing version file'
grep -q 'pi-cli.version' "$tmp/err" || {
	echo 'the missing-file failure did not name the file' >&2
	exit 1
}

# 5. A failing "latest" run fails loudly on every registry failure mode, and
# leaves the previous records untouched. The last sub-case breaks the LAST
# subject's pin while npm answers a different version, so pi-cli would stage
# a fresh value before the failure: only the commit-all-together design keeps
# the previous records intact here.
all_latest
git_mode=empty
expect_fail 'a remote with no stable release tag'
git_mode=tags

all_latest
git_mode=fail
expect_fail 'an unreachable tag remote'
git_mode=tags

all_latest
npm_mode=fail
expect_fail 'a failing npm registry query'
npm_mode=ok

all_latest
npm_mode=junk
expect_fail 'a junk value from the npm registry'
npm_mode=ok

all_latest
curl_mode=fail
expect_fail 'an unreachable PyPI document'
curl_mode=ok

all_latest
version v1.2 my-agent-setup
npm_mode=moved
expect_fail 'a malformed pin after two subjects already staged'
[ "$(resolved pi-cli)" = 1.7.0 ] || {
	echo 'a failed run clobbered the pi-cli record' >&2
	exit 1
}
[ "$(resolved mistral-vibe)" = 3.1.5 ] || {
	echo 'a failed run clobbered the mistral-vibe record' >&2
	exit 1
}
[ "$(resolved my-agent-setup)" = v9.1.0 ] || {
	echo 'a failed run clobbered the my-agent-setup record' >&2
	exit 1
}
npm_mode=ok

# 6. No staging leftovers in any outcome.
if find "$tmp/repo/.devcontainer" -name '.resolve-agent-versions.tmp.*' | grep -q .; then
	echo 'resolver left a staging directory behind' >&2
	exit 1
fi

printf 'resolve-agent-versions: latest, exact, idempotency, invalid and failure cases passed\n'
