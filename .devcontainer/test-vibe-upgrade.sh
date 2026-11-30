#!/bin/sh
# The upgrade proof for the baked release's Vibe seeding. Runs INSIDE the
# built container - .github/workflows/devcontainer.yml invokes it after
# postCreate - and proves the one thing the offline suites cannot: the REAL
# baked installer migrating a real stale-layout home.
#
# postCreate seeds the pupkeep-vibe-config volume from the baked release at
# /opt/pi-packages/my-agent-setup, and the named volume survives rebuilds. A
# volume seeded by the retired layout - the /agent-setup-vibe checkout mount -
# carries managed links whose recorded targets name that root, and the
# container create must migrate them onto the baked release instead of
# failing or refusing. seed-vibe.test.sh covers the fresh seeding and the
# idempotency discipline offline, against a stub installer - the stale-link
# migration itself has no offline coverage: this script is its proof. It
# builds a disposable HOME
# holding the stale layout, runs the real baked installer through
# seed-vibe.sh, and asserts what postCreate's volume must end up with:
#
#   - the plugin link targets the stable baked path ($package/vibe-plugin -
#     the path never changes meaning, so the volume never dangles on a
#     release bump),
#   - every source skill in the baked release is linked into
#     ~/.agents/skills,
#   - the managed routing block is in ~/.vibe/AGENTS.md,
#   - config.toml gained the parent default, active_model = "zai-glm-5-3",
#   - trusted_folders.toml trusts /workspace.
#
# Only the temporary HOME is created and only the temporary HOME is removed:
# the container's real /home/vscode and its volumes are never touched, so the
# proof can run after postCreate on a freshly seeded volume.
#
# Usage: test-vibe-upgrade.sh [package]
#   <package>  the my-agent-setup checkout to seed from (default: the baked
#              release /opt/pi-packages/my-agent-setup). The canonical
#              checkout works on a host: the release is that checkout's
#              tagged form, carrying the same installer, skills and plugin.
set -eu

fail() { printf 'test-vibe-upgrade: %s\n' "$*" >&2; exit 1; }

package="${1:-/opt/pi-packages/my-agent-setup}"
# Canonicalize the optional package argument: a relative path - e.g.
# ../my-agent-setup run from the pupkeep checkout against a host copy of the
# kit - must resolve to the same absolute target the migrated links record
# and the assertions below compare against.
package=$(cd "$package" && pwd -P) || fail "no package directory at $package"

[ -f "$package/scripts/install.sh" ] || fail "no installer at $package/scripts/install.sh (bake the image or pass a checkout)"
[ -f "$package/vibe-plugin/plugin.json" ] || fail "no plugin at $package/vibe-plugin/plugin.json"
[ -d "$package/skills" ] || fail "no skills at $package/skills"

home=$(mktemp -d) || fail "could not create a temporary HOME"
# Remove ONLY this run's temporary HOME - never the caller's home, the real
# volume or anything else the run did not create.
trap 'rm -rf "$home"' 0 HUP INT TERM

vibe="$home/.vibe"
skills_dir="$home/.agents/skills"

# The stale layout, exactly as the retired /agent-setup-vibe mount seeded it:
# managed links whose recorded targets name the retired root. The links are
# allowed to dangle (that root is gone); the installer recognises them by
# target string alone and migrates them without --force.
mkdir -p "$vibe/plugins" "$skills_dir"
ln -s /agent-setup-vibe/vibe-plugin "$vibe/plugins/my-agent-vibe"
for src in "$package/skills"/*/; do
	name=$(basename "${src%/}")
	ln -s "/agent-setup-vibe/skills/$name" "$skills_dir/$name"
done

# The Vibe CLI is the container's concern (the image bakes it); a host run
# without it stubs the command the way seed-vibe.test.sh does, so the proof
# stays offline - the CLI install is not what this script proves.
if ! command -v vibe >/dev/null 2>&1; then
	mkdir -p "$home/.local/bin"
	printf '#!/bin/sh\nexit 0\n' > "$home/.local/bin/vibe"
	chmod +x "$home/.local/bin/vibe"
	PATH="$home/.local/bin:$PATH"
fi

# The real seeding, exactly as postCreate runs it - only the HOME differs.
HOME="$home" sh "$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)/seed-vibe.sh" \
	"$package" "$vibe" \
	|| fail "seed-vibe failed on the stale-layout HOME"

# 1. The plugin link migrated onto the stable baked path, and it resolves.
target=$(readlink "$vibe/plugins/my-agent-vibe") ||
	fail "the plugin link is gone after the upgrade"
[ "$target" = "$package/vibe-plugin" ] ||
	fail "the plugin link targets '$target', not the stable baked path $package/vibe-plugin"
[ -f "$vibe/plugins/my-agent-vibe/plugin.json" ] ||
	fail "the migrated plugin link does not resolve to a plugin"

# 2. Every source skill is linked, and every link resolves.
for src in "$package/skills"/*/; do
	name=$(basename "${src%/}")
	[ "$(readlink "$skills_dir/$name")" = "$package/skills/$name" ] ||
		fail "skill $name was not migrated onto the baked release"
	[ -f "$skills_dir/$name/SKILL.md" ] ||
		fail "the migrated skill link $name does not resolve to a skill"
done

# 3. The managed routing block is in the Vibe instructions.
grep -q '<!-- agent-skills:begin -->' "$vibe/AGENTS.md" ||
	fail "no routing block in $vibe/AGENTS.md"

# 4. The parent model default was seeded.
grep -Fq 'active_model = "zai-glm-5-3"' "$vibe/config.toml" ||
	fail "config.toml did not gain active_model = \"zai-glm-5-3\""

# 5. /workspace is trusted.
grep -Fq 'trusted = ["/workspace"]' "$vibe/trusted_folders.toml" ||
	fail "trusted_folders.toml does not trust /workspace"

printf 'test-vibe-upgrade: the stale layout migrated onto the baked release at %s\n' "$package"
