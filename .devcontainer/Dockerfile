# Pupkeep's development container.
#
# The phone is the runtime; this image is only the coding environment. Nothing
# Android-shaped belongs here — no SDK, no JDK, no Gradle, no rootfs (PLAN §5.1).
# The base tag is the Node 24 line the plan pins; the final RUN proves the tag
# still resolves to Node 24 at build time.

FROM mcr.microsoft.com/devcontainers/javascript-node:24-bookworm

# cloudflared is pinned by version *and* checksum: the quick tunnel is part of
# the access story (PLAN §6.7), and a moving `latest` download would make a
# rebuild a different binary. Cloudflare publishes the `.deb` per architecture
# with no shared manifest, so each one carries its own SHA-256 (PLAN §5.1).
# The phone uses the arm64 release through its Termux wrapper; this is the
# devcontainer's copy and has to build on both a laptop and an arm64 host.
ARG CLOUDFLARED_VERSION=2026.10.5
ARG CLOUDFLARED_SHA256_AMD64=149d1ec4ac8e58bdbf08a41cc42347da9184d9fb4ef0df6528d75c90a85ac0ed
ARG CLOUDFLARED_SHA256_ARM64=361584f9c6a1af6f9c553011291494b72fb6c887841ce6735dc6df8b6e727e72

# Both `.deb`s exist; anything else fails here rather than at dpkg with a
# confusing message (PLAN §5.1). `dpkg --print-architecture` is the fallback so
# a direct `docker build` without BuildKit's TARGETARCH cannot silently pass.
ARG TARGETARCH
RUN arch="${TARGETARCH:-$(dpkg --print-architecture)}"; \
    case "$arch" in \
        amd64|arm64) echo "cloudflared: ${arch}" ;; \
        *) echo "Pupkeep's devcontainer supports amd64 and arm64; found ${arch}" >&2; exit 1 ;; \
    esac

# gh's token lives on the pi-config volume (see docker-compose.yml), not in this
# image and not on the container-local home, which is discarded on rebuild.
ENV GH_CONFIG_DIR=/home/vscode/.pi/gh
ENV GH_PROMPT_DISABLED=1

USER root

# The base image's uid/gid 1000 is `node` — its own metadata says
# `remoteUser: node`. Compose, devcontainer.json and postCreate all name
# `vscode`, so rename the image's user rather than leave that to the
# common-utils feature; PLAN §5.1 records why a second user cannot do this job
# (uid 1000 is taken, so it lands on 1001 and a bind mount owned by the host's
# 1000 stops being writable). The trap that broke this container is the home:
# `useradd -m` does not adopt a directory that already exists, so a root-owned
# /home/vscode stays root-owned, and VS Code creates ~/.vscode-server as
# `vscode` *before* postCreate can chown anything — "Permission denied".
#
# Renaming keeps the uid, gid, home and ownership. This image's
# docker-entrypoint.sh only runs `exec "$@"`, so no `gosu node` path misses the
# old name, and the assertions below fail the build, not the connection.
# common-utils writes the same sudoers rule when the CLI applies features, but
# the image is started on its own too (`docker compose up` runs no features),
# and the base image's entry names `node`, which stops existing here.
RUN test "$(id -u node)" = "1000" \
    && groupmod --new-name vscode node \
    && usermod --login vscode --home /home/vscode --move-home node \
    && echo 'vscode ALL=(root) NOPASSWD:ALL' > /etc/sudoers.d/vscode \
    && chmod 0440 /etc/sudoers.d/vscode \
    && rm -f /etc/sudoers.d/node \
    && visudo -cf /etc/sudoers \
    && test "$(id -u vscode)" = "1000" \
    && test "$(id -g vscode)" = "1000" \
    && test "$(stat -c %u:%g /home/vscode)" = "1000:1000"

# Host tools PLAN §5.1 names, plus age/expect/tar for the P1-07 backup job and
# its real encryption test. `git` is in the base but is listed here so the image
# does not depend on that detail.
RUN apt-get update && export DEBIAN_FRONTEND=noninteractive \
    && apt-get install -y --no-install-recommends \
        age ca-certificates curl expect git jq openssl ripgrep rclone sqlite3 sudo tar tmux unzip \
    && rm -rf /var/lib/apt/lists/*

RUN arch="${TARGETARCH:-$(dpkg --print-architecture)}"; \
    case "$arch" in \
        amd64) sha="${CLOUDFLARED_SHA256_AMD64}" ;; \
        arm64) sha="${CLOUDFLARED_SHA256_ARM64}" ;; \
        *) echo "Pupkeep's devcontainer supports amd64 and arm64; found ${arch}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL -o /tmp/cloudflared.deb \
        "https://github.com/cloudflare/cloudflared/releases/download/${CLOUDFLARED_VERSION}/cloudflared-linux-${arch}.deb" \
    && echo "${sha}  /tmp/cloudflared.deb" | sha256sum -c - \
    && dpkg -i /tmp/cloudflared.deb \
    && rm -f /tmp/cloudflared.deb \
    && cloudflared --version

# The version-policy gate every install layer runs first: it fails the build
# when an exact pin no longer matches the record it is about to install from
# (a pin moved without re-running resolve-agent-versions.sh), while a
# "latest" policy may differ from its record; a missing or empty file fails
# loudly instead of comparing to nothing. Offline coverage:
# .devcontainer/assert-agent-version-record.test.sh (run by
# check-agent-versions.sh and CI).
COPY .devcontainer/assert-agent-version-record.sh /tmp/agent-versions/assert-agent-version-record.sh

# The pi coding agent, from the recorded resolution (spec 2026-11-29, R3).
# .devcontainer/pi-cli.version is either "latest" (npm's dist-tags.latest at
# build time) or an exact pin; devcontainer.json's initializeCommand runs the
# kit's resolve-agent-versions.sh before the build and writes
# .devcontainer/pi-cli.resolved - the record this layer copies and installs.
# Copying the version file next to the record makes a change on either side -
# a moved pin or a moved "latest" - invalidate this cached layer on the next
# rebuild.
COPY .devcontainer/pi-cli.version .devcontainer/pi-cli.resolved /tmp/agent-versions/pi-cli/
RUN version="$(cat /tmp/agent-versions/pi-cli/pi-cli.resolved)" \
    && /tmp/agent-versions/assert-agent-version-record.sh pi-cli /tmp/agent-versions/pi-cli \
    && npm cache clean --force \
    && npm install -g --no-audit --no-fund "@earendil-works/pi-coding-agent@$version" \
    && pi --version \
    && test "$(pi --version)" = "$version"

# The Mistral Vibe CLI, installed the same recorded-resolution way, from the
# same kit run of resolve-agent-versions.sh: .devcontainer/mistral-vibe.version
# ("latest" queries PyPI's package document, an exact pin stays offline) gives
# .devcontainer/mistral-vibe.resolved, copied here next to its version file so
# a change on either side invalidates this cached layer too.
#
# uv (the manager the Vibe CLI ships through) is installed by its official
# installer, with every directory it would otherwise take from $HOME relocated
# into /usr/local and /opt. This build runs as root, so the installer's
# defaults (~/.local/bin, ~/.local/share/uv) would leave uv, the tool
# environment and the managed Python it downloads all under /root - invisible
# to the vscode user the container actually runs as, and `vibe` would be a
# command only root can find. Relocated, the vibe shims in /usr/local/bin sit
# on every user's PATH and everything they symlink into survives the layer as
# world-readable. `--python 3.14` is the Vibe-documented install form (it keeps
# uv off Python versions the dependencies ship no wheels for yet); uv fetches
# that interpreter itself into UV_PYTHON_INSTALL_DIR, so no system Python is
# touched and none is needed.
COPY .devcontainer/mistral-vibe.version .devcontainer/mistral-vibe.resolved /tmp/agent-versions/mistral-vibe/
RUN version="$(cat /tmp/agent-versions/mistral-vibe/mistral-vibe.resolved)" \
    && /tmp/agent-versions/assert-agent-version-record.sh mistral-vibe /tmp/agent-versions/mistral-vibe \
    && curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR=/usr/local/bin UV_NO_MODIFY_PATH=1 sh \
    && UV_TOOL_DIR=/opt/uv/tools UV_TOOL_BIN_DIR=/usr/local/bin UV_PYTHON_INSTALL_DIR=/opt/uv/python \
       uv tool install --python 3.14 "mistral-vibe==$version" \
    && vibe --version \
    && test "$(vibe --version)" = "vibe $version"

# The shared pi package (extensions + skills). my-agent-setup.version is
# either an exact stable tag or "latest"; devcontainer.json's initializeCommand
# resolves it before the build and writes my-agent-setup.resolved. Copying that
# generated file makes a new release invalidate this cached clone layer. The
# record is required, not guessed: a direct `docker build` that skips the
# initialize step has no resolution to install from, and the gate below fails
# it naming the missing file, rather than resolving "latest" by itself (which
# would silently build a different release than every devcontainer run).
# The clone lands on the STABLE real path /opt/pi-packages/
# my-agent-setup - not a versioned directory with a symlink in front of it -
# so $PI_PACKAGE never changes meaning and no stale versioned clone can
# survive in an old layer. The release carries the vibe work (the installer
# and the plugin postCreate seeds Vibe from), which the build asserts rather
# than trusts. The clone lives outside $AGENT_DIR so a named volume cannot
# freeze the package at the first container's copy.
COPY .devcontainer/my-agent-setup.* /tmp/
ARG MY_AGENT_SETUP_TAG=latest
RUN test "${MY_AGENT_SETUP_TAG}" = "$(tr -d '\r\n' < /tmp/my-agent-setup.version)" \
    && /tmp/agent-versions/assert-agent-version-record.sh my-agent-setup /tmp \
    && setup_tag="$(tr -d '\r\n' < /tmp/my-agent-setup.resolved)" \
    && printf '%s\n' "${setup_tag}" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$' \
    && mkdir -p /opt/pi-packages \
    && git clone --depth 1 --branch "${setup_tag}" \
         https://github.com/RRiboulet/my-agent-setup.git \
         "/opt/pi-packages/my-agent-setup" \
    && test -f /opt/pi-packages/my-agent-setup/package.json \
    && test -f /opt/pi-packages/my-agent-setup/scripts/install.sh \
    && test -f /opt/pi-packages/my-agent-setup/vibe-plugin/plugin.json \
    && printf '%s\n' "${setup_tag}" > "/opt/pi-packages/my-agent-setup/.my-agent-setup-tag" \
    && rm -f /tmp/my-agent-setup.version /tmp/my-agent-setup.resolved
ENV MY_AGENT_SETUP_TAG=${MY_AGENT_SETUP_TAG}
LABEL org.rriboulet.pi-package="${MY_AGENT_SETUP_TAG}"

# The github-cli feature installs gh *after* this image. Register gh as git's
# credential helper system-wide now: the GH_TOKEN arrives from the host
# environment, but ~/.gitconfig is container-local and would be discarded on
# rebuild, leaving a valid token that git cannot use. The empty-value line
# shadows the helper vscode-server installs system-wide, exactly as gh writes it.
RUN git config --system credential.https://github.com.helper '' \
    && git config --system credential.https://github.com.helper '!/usr/bin/gh auth git-credential' \
    && git config --system credential.https://gist.github.com.helper '' \
    && git config --system credential.https://gist.github.com.helper '!/usr/bin/gh auth git-credential'

# /home/vscode/.pi and /home/vscode/.vibe are named volumes. Docker copies the
# image's contents into a fresh volume but not the mount point's own
# ownership, so the image creates the directories pi, gh and Vibe expect
# *owned by vscode*: the copy-up then lands writable, and postCreate has only
# the volume root and an older volume's leftovers to repair. The Vibe volume
# holds config, sessions and trust only - never credentials (spec 2026-11-29,
# R5): Vibe reads provider keys from the process environment, so there is no
# auth file for it to keep. /tmp/pupkeep-dev is the disposable development
# database: it must not live on the 9p workspace mount (PLAN §5.2).
RUN mkdir -p /home/vscode/.pi/agent /home/vscode/.pi/gh /home/vscode/.vibe /tmp/pupkeep-dev \
    && chown -R vscode:vscode /home/vscode/.pi /home/vscode/.vibe /tmp/pupkeep-dev \
    && chmod 700 /tmp/pupkeep-dev

# Stay root: every layer above installs into /usr/local or /etc, and postCreate
# edits the *system* git config with `sudo git config --system`. Who connects is
# devcontainer.json's `remoteUser` and Compose's `user: vscode`; that user now
# exists in this image (renamed above), so nothing here waits on a feature.
WORKDIR /workspace

# PLAN §16 P1-02 asks for the base tag to be verified at build time, not trusted
# from a comment.
RUN test "$(node --version | cut -d. -f1)" = "v24" \
    && node --version \
    && sqlite3 --version \
    && tmux -V \
    && rclone version | sed -n '1p'
