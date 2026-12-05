#!/usr/bin/env bash
# Container creation for the Pupkeep devcontainer.
#
# This script is deliberately idempotent: it runs on every create, not only the
# first build. It must not clobber `.env`, the repo's `.pi/settings.json`, the
# pi-config volume's settings, or `~/.pupkeep`. It also must not print secrets:
# the owner link, invite codes and provider keys never belong in build output.
#
# The shared setup blocks (volume prep, zsh/Powerlevel10k, theme and trust
# merges, OSC 52 clipboard, gh config, model-catalog refresh) are vendored
# byte-identical from the kit (my-agent-setup's .devcontainer/kit, spec
# 2026-12-05-devcontainer-rebuild-hardening.md, R3/R4/D4) and called from here;
# drift-check.sh hashes the vendored copies in CI. What remains in this file is
# pupkeep-specific: the repo checkout and dev-database repair, git identity,
# the ssh/voice template, the review-triage policy, .env, the app install and
# tests, the tool-version gates and the baked-pi-package declaration.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO"

# --- guarded pi-config volume preparation (canonical; runs FIRST) -----------
# One idempotent step that must precede every write into the volume: repair
# the volume's ownership before anything writes into it (a named volume can
# arrive root-owned and every later write would fail EACCES under `set -e`,
# aborting postCreate before the chown that would have fixed it), prune only
# symlinks that readlink EXACTLY to shared-state paths (a live link or a link
# anywhere else is never touched), then seed atomically. Nothing below may
# write into /home/vscode/.pi before this has run.
bash "$REPO/.devcontainer/prepare-pi-config-volume.sh" /home/vscode/.pi

# /home/vscode itself belongs to vscode from the image on (the Dockerfile
# renames the base image's uid-1000 `node` user), so VS Code can create
# ~/.vscode-server before this script runs at all. The volume above is the
# canonical prep's job; these two repo-specific paths are not:
# /tmp/pupkeep-dev is the disposable development database and the checkout is
# a bind mount that can arrive owned by a host UID that does not match vscode,
# which would make `npm ci` fail on node_modules. `sudo mkdir` also keeps this
# working if the image ever stops pre-creating the directory. Only pay for the
# recursive chown when the checkout is not already writable.
sudo mkdir -p /tmp/pupkeep-dev
sudo chown -R vscode:vscode /tmp/pupkeep-dev
chmod 700 /tmp/pupkeep-dev
if [ ! -w "$REPO" ]; then
  sudo chown -R vscode:vscode "$REPO"
fi

AGENT_DIR="${PI_CODING_AGENT_DIR:-/home/vscode/.pi/agent}"
export AGENT_DIR
SETTINGS="$AGENT_DIR/settings.json"

# Auth and model catalogs are shared with the host and every devcontainer;
# sessions, settings and trust remain in this container's private volume.
sh "$REPO/.devcontainer/link-shared-pi-state.sh"

# --- git identity and gh credential helper --------------------------------
# A fresh container has no git identity, and this repo's workflow is commit ->
# push -> PR. This is the owner's public GitHub noreply address, not a secret;
# `git config --global` overrides it for a different author.
git config --global user.name "RRiboulet"
git config --global user.email "122018936+RRiboulet@users.noreply.github.com"

# The Dockerfile registered /usr/bin/gh, but the github-cli feature installs gh
# later and may choose another path. Fix the system helper to the binary that is
# actually present *before* the long npm ci step: an offline create must not
# leave a token in the volume that git cannot use.
GH_BIN="$(command -v gh)"
sudo git config --system credential.https://github.com.helper ''
sudo git config --system credential.https://github.com.helper "!${GH_BIN} auth git-credential"
sudo git config --system credential.https://gist.github.com.helper ''
sudo git config --system credential.https://gist.github.com.helper "!${GH_BIN} auth git-credential"

# --- zsh, Powerlevel10k and tmux (canonical block) -------------------------
# Appends the three zsh/Powerlevel10k lines to ~/.zshrc exactly once and
# installs this repo's shell/p10k.zsh and shell/tmux.conf (the tmux config is
# used by pi and its tmux-backed subagents; it enables modified Enter keys).
bash "$REPO/.devcontainer/seed-zsh-p10k.sh" "$REPO/.devcontainer"

# --- ssh config for /voice -------------------------------------------------
# ~/.ssh/config is container-local and wiped on rebuild; restore it from the
# persisted template on the pi-config volume so /voice can reach the phone.
# Missing template (fresh volume) is not an error: /voice just stays unusable.
if [ -f /home/vscode/.pi/ssh/config ]; then
  mkdir -p /home/vscode/.ssh
  cp /home/vscode/.pi/ssh/config /home/vscode/.ssh/config
  chmod 600 /home/vscode/.ssh/config
fi

# --- review-triage policy ---
# The policy lives on the private volume, not in the image or the clone, so a
# fresh volume — which is what another host gets — would otherwise start from
# the extension's built-in defaults. Seed this checkout's policy when the volume
# has none, and never overwrite it: from then on the file belongs to whoever runs
# the container, and a rebuild must not undo their edit. Validated with jq first
# and installed through a temp file, so a malformed template fails here instead
# of leaving pi with a policy it cannot parse.
REVIEW_TRIAGE="$AGENT_DIR/review-triage.json"
if [ ! -f "$REVIEW_TRIAGE" ]; then
  if command -v jq >/dev/null 2>&1 \
    && jq -e . "$REPO/.devcontainer/pi/review-triage.json" >/dev/null 2>&1 \
    && jq . "$REPO/.devcontainer/pi/review-triage.json" > "$REVIEW_TRIAGE.tmp" \
    && [ -s "$REVIEW_TRIAGE.tmp" ]; then
    mv "$REVIEW_TRIAGE.tmp" "$REVIEW_TRIAGE"
  else
    rm -f "$REVIEW_TRIAGE.tmp"
    echo "postCreate: could not install $REPO/.devcontainer/pi/review-triage.json into $AGENT_DIR" >&2
    exit 1
  fi
fi

# --- pi theme and project trust (canonical blocks) -------------------------
# The theme is installed and selected WITHOUT clobbering the rest of the
# user's settings (the pi-config volume persists across rebuilds); trust is
# merged, never replaced, so an older volume that trusts a different path
# still gains this repo.
bash "$REPO/.devcontainer/merge-theme.sh" "$REPO/.devcontainer/pi/themes/kokomi-theme.json" "$AGENT_DIR"
bash "$REPO/.devcontainer/merge-trust.sh" "$REPO" "$AGENT_DIR"

# --- OSC 52 clipboard (canonical block) ------------------------------------
# The host injects WAYLAND_DISPLAY and DISPLAY into the container, but neither
# socket exists here. pi's clipboard helper then finds no wl-copy/xclip and
# reports the clipboard as unavailable. The shim is installed under all three
# names so whichever it tries works, and the outer terminal owns the clipboard.
sudo bash "$REPO/.devcontainer/install-osc52-clipboard.sh" "$REPO/.devcontainer/shell/osc52-clipboard"

# --- .env ------------------------------------------------------------------
# Copy only when absent: a developer's local keys and overrides must survive a
# rebuild. `.env` is gitignored; `.env.example` is the committed template.
if [ ! -f .env ]; then
  cp .env.example .env
  # .env can hold provider keys; keep it private from the moment it exists.
  chmod 600 .env
  echo "created .env from .env.example (edit it if you need provider keys)"
fi

# --- dependencies, types, tests -------------------------------------------
# No build step: node strips the TypeScript directly. `npm ci` is the same
# command the README gives a human, so a broken lock file fails at create time.
npm ci

# The render checks (test/browser-render.test.ts) need a real Chromium. It is a
# dev dependency's browser in the container cache, not the image, so a rebuild
# does not carry it; `install` is a no-op once it is there. A create that cannot
# download it must still finish: the suite skips those checks rather than
# failing, so this is a warning, not an exit.
if ! npx playwright install --with-deps chromium; then
  echo "warning: no Playwright Chromium installed; the browser render checks will skip" >&2
fi

npm run typecheck
npm test

# --- tool versions ---------------------------------------------------------
# PLAN §16 P1-02: verify the base tag and the pinned tools at build/create time.
# pi is checked against the record initializeCommand wrote before the build
# (.devcontainer/pi-cli.resolved), not against a hardcoded number: the policy
# is latest-tracking (spec 2026-11-29, R3), so the record is the only
# statement of "the version this container was built for".
for tool in age cloudflared expect gh jq node npm openssl pi rclone rg sqlite3 tar tmux; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "missing required tool: ${tool}" >&2
    exit 1
  fi
done

node_major="$(node --version | cut -d. -f1)"
if [ "$node_major" != "v24" ]; then
  echo "Node 24 is required; found $(node --version)" >&2
  exit 1
fi

# The records must exist: a container built without initializeCommand (a
# direct `docker build` that skipped it) has no resolutions to check against,
# and guessing would hide the drift this block exists to catch.
for record in pi-cli my-agent-setup; do
  if [ ! -f "$REPO/.devcontainer/${record}.resolved" ]; then
    echo "missing $REPO/.devcontainer/${record}.resolved; rebuild through devcontainer so initializeCommand resolves the records" >&2
    exit 1
  fi
done

# The version-policy gate (assert-agent-version-record.sh, covered offline by
# assert-agent-version-record.test.sh): an exact pin must equal its record -
# anything else means the pin moved without re-running
# resolve-agent-versions.sh - while a "latest" policy may differ from the
# record the build froze. A missing or empty file fails above or here naming
# the file: comparing to nothing ships a drifted setup silently.
for subject in pi-cli my-agent-setup; do
  sh "$REPO/.devcontainer/assert-agent-version-record.sh" "$subject" "$REPO/.devcontainer"
done

pi_expected="$(tr -d '[:space:]' < "$REPO/.devcontainer/pi-cli.resolved")"
pi_version="$(pi --version)"
if [ "$pi_version" != "$pi_expected" ]; then
  echo "pi ${pi_expected} (pi-cli.resolved) is required; found ${pi_version}" >&2
  exit 1
fi

gh_version="$(gh --version | sed -n '1p')"
case "$gh_version" in
  *2.103.2*) ;;
  *)
    echo "gh 2.103.2 is required; found ${gh_version}" >&2
    exit 1
    ;;
esac

cloudflared_version="$(cloudflared --version)"
case "$cloudflared_version" in
  *2026.10.5*) ;;
  *)
    echo "cloudflared 2026.10.5 is required; found ${cloudflared_version}" >&2
    exit 1
    ;;
esac


echo "node $(node --version) · pi ${pi_version} · ${gh_version} · ${cloudflared_version}"
echo "sqlite3 $(sqlite3 --version | cut -d' ' -f1) · $(rclone version | sed -n '1p')"

# --- pi package from the image --------------------------------------------
# The image clones the release resolved from my-agent-setup.version. An exact
# tag is deterministic; "latest" is resolved by the host initialize step before
# the build, and the generated stamp must match the image's actual release.
# This container only declares that baked copy; it never fetches the package.
PI_PACKAGE=/opt/pi-packages/my-agent-setup
PI_PACKAGE_TAG_FILE="$PI_PACKAGE/.my-agent-setup-tag"
EXPECTED_TAG="$(tr -d '[:space:]' < "$REPO/.devcontainer/my-agent-setup.version")"
if [ "$EXPECTED_TAG" = latest ]; then
  RESOLVED_FILE="$REPO/.devcontainer/my-agent-setup.resolved"
  if [ ! -f "$RESOLVED_FILE" ]; then
    echo "postCreate: missing $RESOLVED_FILE; rebuild through devcontainer so initializeCommand resolves latest" >&2
    exit 1
  fi
  EXPECTED_TAG="$(tr -d '[:space:]' < "$RESOLVED_FILE")"
fi
if [ ! -d "$PI_PACKAGE" ] || [ ! -f "$PI_PACKAGE_TAG_FILE" ]; then
  echo "postCreate: missing baked pi package at $PI_PACKAGE; rebuild the image" >&2
  exit 1
fi
ACTUAL_TAG="$(tr -d '[:space:]' < "$PI_PACKAGE_TAG_FILE")"
if [ "$ACTUAL_TAG" != "$EXPECTED_TAG" ]; then
  echo "postCreate: image carries $ACTUAL_TAG but this checkout resolves $EXPECTED_TAG; rebuild the image (devc rebuild pupkeep)" >&2
  exit 1
fi

# User-level declaration, absolute so the path does not depend on where the
# agent dir lives. Remove any older git clone entry first: two entries would
# load the same extensions twice, and pi exits on the duplicate tools.
jq --arg pkg "$PI_PACKAGE" '
  .packages = (((.packages // [])
    | map(select((if type == "object" then (.source // "") else . end) | tostring | test("my-agent-setup") | not))) + [$pkg])
' "$SETTINGS" > "$SETTINGS.tmp" && [ -s "$SETTINGS.tmp" ] \
  && mv "$SETTINGS.tmp" "$SETTINGS" \
  || { rm -f "$SETTINGS.tmp"; echo "postCreate: could not record $PI_PACKAGE in $SETTINGS" >&2; exit 1; }

# --- gh config (canonical block) -------------------------------------------
# Creates GH_CONFIG_DIR (with the older-image default) and prints the
# unauthenticated-gh notice. The token arrives as GH_TOKEN from the host
# environment (`~/.config/devc/env`, sourced by devc), so every container can
# share the credential without sharing a volume; git's credential helper is
# configured system-wide above, so plain `git push` works in a fresh container
# without a token in .git/config.
bash "$REPO/.devcontainer/gh-auth-section.sh"

# --- pi model catalogs (canonical block) -----------------------------------
# The judge the policy names can be newer than the model list pi ships with, so a
# fresh volume does not have it and the judge fails with "not in pi's catalogue"
# until one refresh has run. A container with no network or no provider key must
# still come up usable: hence a warning, not an exit. Passing this checkout's
# review-triage policy adds the judge-in-catalog check.
bash "$REPO/.devcontainer/refresh-model-catalog.sh" "$REVIEW_TRIAGE"

cat <<'MSG'
Pupkeep devcontainer ready. The server currently has only a scaffold listener:
/healthz answers and every other route is 503 until P1-09/P1-10.

  npm start -- --access local --data /tmp/pupkeep-dev

The dev database is /tmp/pupkeep-dev (never the workspace mount). The browser
client, shared thread and HTTP routes are still open tasks.

pi state persists in the private pupkeep-pi-config volume.
MSG
