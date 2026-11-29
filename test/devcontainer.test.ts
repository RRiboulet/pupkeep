// Static guards for the devcontainer. Building a container in CI is a separate
// concern; these tests catch the mistakes that are cheap to make and expensive
// to notice later — a base tag that moved off Node 24, a CLI that drifted from
// its recorded resolution, a tool missing from the apt layer, a postCreate
// that re-declares the shared package in the repo, or a dev database pointed
// at the 9p mount.

import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { join } from "node:path";
import { test } from "node:test";

const ROOT = join(import.meta.dirname, "..");
const read = (path: string): Promise<string> => readFile(join(ROOT, path), "utf8");

interface Devcontainer {
  dockerComposeFile?: unknown;
  service?: unknown;
  workspaceFolder?: unknown;
  postCreateCommand?: unknown;
  initializeCommand?: unknown;
  forwardPorts?: unknown;
  containerEnv?: Record<string, unknown>;
  features?: Record<string, unknown>;
  remoteUser?: unknown;
}

test("devcontainer.json targets the repo mount, forwards 8787 and runs postCreate", async () => {
  const config = JSON.parse(await read(".devcontainer/devcontainer.json")) as Devcontainer;
  assert.equal(config.dockerComposeFile, "docker-compose.yml");
  assert.equal(config.service, "devcontainer");
  assert.equal(config.workspaceFolder, "/workspace");
  assert.equal(config.remoteUser, "vscode");
  assert.equal(config.postCreateCommand, "bash .devcontainer/postCreate.sh");
  assert.equal(
    config.initializeCommand,
    "sh .devcontainer/setup-shared-pi-state.sh && sh .devcontainer/resolve-agent-versions.sh",
  );
  assert.deepEqual(config.forwardPorts, [8787]);
  assert.equal(config.containerEnv?.PUPKEEP_DATA_DIR, "/tmp/pupkeep-dev");
  assert.equal(config.containerEnv?.PUPKEEP_PORT, "8787");
  // Docker publishes to the container's own interface, never its loopback, so
  // the in-container server has to bind every interface for the published port
  // to work. The publish itself is host-loopback only (tested below), which is
  // what keeps the wider bind inside the container's private namespace.
  assert.equal(config.containerEnv?.PUPKEEP_ACCESS, "lan");
  // Vibe's state lives on this container's second private volume (tested
  // below) and never holds credentials: Vibe reads provider keys from the
  // process environment, so MISTRAL_API_KEY - not any file - is the only auth
  // there is in here.
  assert.equal(config.containerEnv?.VIBE_HOME, "/home/vscode/.vibe");
  assert.equal(config.containerEnv?.MISTRAL_API_KEY, "${localEnv:MISTRAL_API_KEY}");

  const features = Object.entries(config.features ?? {});
  assert.ok(features.some(([feature]) => feature.includes("common-utils")));
  const githubCli = features.find(([feature]) => feature.includes("github-cli"))?.[1] as
    | { version?: unknown }
    | undefined;
  assert.equal(githubCli?.version, "2.103.2", "gh is pinned, not left to the feature's latest");
  const commonUtils = features.find(([feature]) => feature.includes("common-utils"))?.[1] as
    | { username?: unknown }
    | undefined;
  assert.equal(
    commonUtils?.username,
    "vscode",
    "the feature must name the user the image renames, or it creates a second one on 1001",
  );
});

test("compose mounts the repo and persistent, explicitly named agent volumes", async () => {
  const compose = await read(".devcontainer/docker-compose.yml");
  assert.match(compose, /context: \.\./);
  assert.match(compose, /dockerfile: \.devcontainer\/Dockerfile/);
  assert.match(compose, /\.\.:\/workspace:cached/);
  assert.match(compose, /pupkeep-pi-config:\/home\/vscode\/\.pi/);
  assert.match(compose, /\$\{HOME\}\/\.pi\/shared-agent-state:\/shared-pi-state:rw/);
  assert.match(compose, /name: pupkeep-pi-config/);
  assert.match(compose, /user: vscode/);

  // Vibe state is private to this container like pi state, with one
  // deliberate difference: the volume never holds credentials (Vibe reads
  // provider keys from the environment), so it carries config, sessions and
  // trust only. The explicit name keeps a repo rename from pointing it at an
  // empty volume.
  assert.match(compose, /pupkeep-vibe-config:\/home\/vscode\/\.vibe/);
  assert.match(compose, /name: pupkeep-vibe-config/);

  // The transitional vibe-side source: the my-agent-setup release baked for
  // pi does not carry the vibe work yet, so the seeding reads the devc host's
  // my-agent-setup checkout, read-only, pinned to the tip recorded in
  // agent-setup-vibe.resolved (postCreate refuses anything else). Retired in
  // the same change that upgrades that pin to a release tag.
  assert.match(compose, /\$\{HOME\}\/my-agent-setup:\/agent-setup-vibe:ro/);

  // Headless clients (the Dev Containers CLI, `docker compose`) never apply
  // devcontainer.json's `forwardPorts` — that is a VS Code client feature. The
  // port has to be published by Compose, and only on the host's loopback.
  assert.match(compose, /- "127\.0\.0\.1:8787:8787"/);
  assert.doesNotMatch(compose, /"0\.0\.0\.0:8787:8787"/, "8787 must never be published on every host interface");
});

test("the image is the Node 24 base with the recorded agent CLIs and host tools", async () => {
  const dockerfile = await read(".devcontainer/Dockerfile");
  assert.match(dockerfile, /^FROM mcr\.microsoft\.com\/devcontainers\/javascript-node:24-bookworm$/m);
  assert.match(dockerfile, /test "\$\(node --version \| cut -d\. -f1\)" = "v24"/);

  // Both CLIs install from their recorded resolutions (spec 2026-11-29, R3:
  // latest-tracking, resolved at build time and recorded). initializeCommand
  // resolves .devcontainer/<subject>.version -> .resolved before the build;
  // copying each pair invalidates the cached layer when either side moves.
  assert.match(dockerfile, /COPY \.devcontainer\/pi-cli\.version \.devcontainer\/pi-cli\.resolved \/tmp\/agent-versions\/pi-cli\//);
  assert.match(dockerfile, /npm install -g --no-audit --no-fund "@earendil-works\/pi-coding-agent@\$version"/);
  assert.match(dockerfile, /test "\$\(pi --version\)" = "\$version"/);
  assert.match(dockerfile, /COPY \.devcontainer\/mistral-vibe\.version \.devcontainer\/mistral-vibe\.resolved \/tmp\/agent-versions\/mistral-vibe\//);
  // uv is relocated into /usr/local and /opt: this build runs as root, and the
  // installer's $HOME defaults would leave the tools invisible to the vscode
  // user the container actually runs as.
  assert.match(dockerfile, /curl -LsSf https:\/\/astral\.sh\/uv\/install\.sh \| env UV_INSTALL_DIR=\/usr\/local\/bin UV_NO_MODIFY_PATH=1 sh/);
  assert.match(dockerfile, /UV_TOOL_DIR=\/opt\/uv\/tools UV_TOOL_BIN_DIR=\/usr\/local\/bin UV_PYTHON_INSTALL_DIR=\/opt\/uv\/python/);
  assert.match(dockerfile, /uv tool install --python 3\.14 "mistral-vibe==\$version"/);
  assert.match(dockerfile, /test "\$\(vibe --version\)" = "vibe \$version"/);

  // The pi package layer keeps its recorded-release shape. The policy is read
  // from the version file instead of being repeated here. The host initialize
  // step resolves it to an exact release before the build; the generated
  // stamp invalidates Docker's cached clone layer when a new release appears.
  // The ARG, resolver wiring and postCreate comparison are guarded by
  // check-agent-versions.sh (also run by CI).
  assert.match(dockerfile, /COPY \.devcontainer\/my-agent-setup\.\* \/tmp\//);
  const pinnedTag = (await read(".devcontainer/my-agent-setup.version")).trim();
  assert.match(
    dockerfile,
    new RegExp(`^ARG MY_AGENT_SETUP_TAG=${pinnedTag.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}$`, "m"),
  );
  assert.match(dockerfile, /git clone --depth 1 --branch "\$\{setup_tag\}"/);
  assert.match(dockerfile, /^ENV MY_AGENT_SETUP_TAG=\$\{MY_AGENT_SETUP_TAG\}$/m);
  assert.match(dockerfile, /^LABEL org\.rriboulet\.pi-package="\$\{MY_AGENT_SETUP_TAG\}"$/m);
  // The vibe volume's mount point exists in the image owned by vscode, so a
  // first-run volume copies up writable - the same discipline .pi follows.
  assert.match(dockerfile, /mkdir -p \/home\/vscode\/\.pi\/agent \/home\/vscode\/\.pi\/gh \/home\/vscode\/\.vibe \/tmp\/pupkeep-dev/);

  assert.match(dockerfile, /CLOUDFLARED_VERSION=2026\.10\.5/);
  // Cloudflare publishes a `.deb` per architecture and no shared manifest, so
  // each one carries its own SHA-256. A single checksum cannot describe both.
  assert.match(dockerfile, /CLOUDFLARED_SHA256_AMD64=149d1ec4ac8e58bdbf08a41cc42347da9184d9fb4ef0df6528d75c90a85ac0ed/);
  assert.match(dockerfile, /CLOUDFLARED_SHA256_ARM64=361584f9c6a1af6f9c553011291494b72fb6c887841ce6735dc6df8b6e727e72/);
  // The download must be architecture-selected, not hardcoded to one build.
  assert.match(dockerfile, /cloudflared-linux-\$\{arch\}\.deb/);
  assert.doesNotMatch(dockerfile, /cloudflared-linux-amd64\.deb/);
  assert.match(dockerfile, /sha256sum -c -/);
  assert.match(dockerfile, /dpkg --print-architecture/, "the arch guard must not no-op without TARGETARCH");
  // Each allowed architecture must map to its own checksum, and an unknown one
  // must fail before dpkg sees a package for the wrong platform.
  assert.match(dockerfile, /amd64\) sha="\$\{CLOUDFLARED_SHA256_AMD64\}"/);
  assert.match(dockerfile, /arm64\) sha="\$\{CLOUDFLARED_SHA256_ARM64\}"/);
  assert.match(dockerfile, /amd64\|arm64\)/, "the guard must accept both supported architectures");

  const apt = /apt-get install -y --no-install-recommends([\s\S]*?)&& rm -rf \/var\/lib\/apt\/lists/.exec(
    dockerfile,
  );
  assert.ok(apt, "the apt install block must be present");
  for (const tool of [
    "age",
    "curl",
    "expect",
    "git",
    "jq",
    "openssl",
    "rclone",
    "ripgrep",
    "sqlite3",
    "sudo",
    "tar",
    "tmux",
    "unzip",
  ]) {
    assert.match(apt[1]!, new RegExp(`\\b${tool}\\b`), `${tool} is missing from the image`);
  }
  assert.doesNotMatch(apt[1]!, /android|openjdk|gradle|sdkmanager/i, "no Android/JDK/Gradle belongs in this image");

  assert.match(dockerfile, /git config --system credential\.https:\/\/github\.com\.helper/);
  assert.match(dockerfile, /WORKDIR \/workspace/);
});

test("the image renames the base uid-1000 user to vscode, so its home is writable before postCreate", async () => {
  const dockerfile = await read(".devcontainer/Dockerfile");

  // The base image ships uid/gid 1000 as `node`. common-utils cannot put a
  // second user on that uid, and `useradd -m` leaves a home directory that
  // already exists alone — so a /home/vscode created here as root stays
  // root-owned, and VS Code installs ~/.vscode-server as `vscode` *before*
  // postCreate runs. Repairing the home there is always too late.
  assert.match(dockerfile, /groupmod --new-name vscode node/);
  assert.match(dockerfile, /usermod --login vscode --home \/home\/vscode --move-home node/);

  // The invariant, enforced by the image rather than assumed: uid 1000 and a
  // home that user owns. The order of the rename and the `mkdir` further down
  // is not pinned here because the build enforces it — `usermod --move-home`
  // exits 12 when the new home already exists.
  assert.match(dockerfile, /test "\$\(id -u vscode\)" = "1000"/);
  assert.match(dockerfile, /test "\$\(stat -c %u:%g \/home\/vscode\)" = "1000:1000"/);

  // The base image's sudoers entry names `node`; write one that survives the
  // rename so a `sudo` run does not depend on the feature re-writing it. A
  // drop-in that is not 0440 is ignored by sudo, so the mode is pinned too.
  assert.match(dockerfile, /NOPASSWD:ALL' > \/etc\/sudoers\.d\/vscode/);
  assert.match(dockerfile, /chmod 0440 \/etc\/sudoers\.d\/vscode/);
  assert.match(dockerfile, /rm -f \/etc\/sudoers\.d\/node/);

  // Whatever the image creates in the home belongs to vscode, so a fresh volume
  // copies up writable.
  assert.match(dockerfile, /chown -R vscode:vscode \/home\/vscode\/\.pi/);

  // Still root: the layers install system-wide and postCreate runs `sudo git
  // config --system`. `remoteUser` and Compose's `user:` decide who connects.
  assert.doesNotMatch(dockerfile, /^USER vscode$/m);
});

test("postCreate seeds .env, runs the suite, checks versions and declares the baked pi package", async () => {
  const script = await read(".devcontainer/postCreate.sh");

  assert.match(script, /if \[ ! -f \.env \]; then/);
  assert.match(script, /cp \.env\.example \.env/);
  assert.match(script, /chmod 600 \.env/);
  assert.match(script, /npm ci/);
  assert.match(script, /npm run typecheck/);
  assert.match(script, /npm test/);
  // tmux config for pi and its tmux-backed subagents ships with the repo (tracked,
  // not generated) and postCreate installs it into the remote user home.
  assert.match(script, /cp .*\.devcontainer\/shell\/tmux\.conf" \/home\/vscode\/\.tmux\.conf/);
  assert.match(script, /chmod 700 \/tmp\/pupkeep-dev/);
  // The home belongs to vscode from the image on; only the named volume can
  // still arrive root-owned, and that is what postCreate repairs. It must not
  // go back to repairing the home wholesale: postCreate runs after VS Code
  // needs ~/.vscode-server, which is how this create failed.
  assert.match(script, /sudo chown -R vscode:vscode \/home\/vscode\/\.pi/);
  assert.doesNotMatch(script, /chown -R vscode:vscode \/home\/vscode[ \t]+\/tmp/);

  assert.match(script, /node_major/);
  assert.match(script, /v24/);
  // pi and vibe are checked against their recorded resolutions, not hardcoded
  // numbers: the policy is latest-tracking, so the record is the only
  // statement of what this container was built for.
  assert.match(script, /pi-cli\.resolved/);
  assert.match(script, /pi_expected/);
  assert.match(script, /mistral-vibe\.resolved/);
  assert.match(script, /vibe_version/);
  assert.match(script, /gh 2\.103\.2 is required/);
  assert.match(script, /cloudflared 2026\.10\.5/);
  assert.match(script, /git config --global user\.email/);
  for (const tool of ["age", "expect", "gh", "jq", "openssl", "rclone", "rg", "sqlite3", "tar", "tmux", "uv", "vibe"]) {
    assert.match(script, new RegExp(`\\b${tool}\\b`), `postCreate does not check ${tool}`);
  }

  // The package comes from the image, not from a network install and never
  // from the repo's .pi/settings.json — a project declaration would load the
  // same extensions twice (the P1-05 guard pins that from the other side).
  assert.match(script, /PI_PACKAGE=\/opt\/pi-packages\/my-agent-setup/);
  assert.match(script, /my-agent-setup\.version/);
  assert.match(script, /my-agent-setup\.resolved/);
  assert.match(script, /link-shared-pi-state\.sh/);
  assert.match(script, /EXPECTED_TAG=/);
  assert.match(script, /ACTUAL_TAG=/);
  assert.match(script, /jq --arg pkg "\$PI_PACKAGE"/);
  assert.doesNotMatch(script, /pi install[^\n]*git:github\.com\/RRiboulet\/my-agent-setup/);
  assert.doesNotMatch(script, /SHARED_PACKAGE_REF/);
  assert.doesNotMatch(script, />>?\s*\.pi\/settings\.json/);
});

test("postCreate seeds the vibe volume from the recorded vibe-side checkout", async () => {
  const script = await read(".devcontainer/postCreate.sh");

  // The vibe block mirrors the pi package block's discipline: the ownership
  // repair before the first write, the recorded pin compared against the
  // mounted checkout, and the seeding through the vendored kit script.
  // Anything less would silently seed from whatever the host happens to have
  // checked out.
  assert.match(script, /VIBE_DIR="\$\{VIBE_HOME:-\/home\/vscode\/\.vibe\}"/);
  assert.match(script, /sudo chown -R vscode:vscode "\$VIBE_DIR"/);
  assert.match(script, /VIBE_SETUP=\/agent-setup-vibe/);
  assert.match(script, /agent-setup-vibe\.resolved/);
  assert.match(script, /VIBE_SETUP_EXPECTED=/);
  assert.match(script, /VIBE_SETUP_ACTUAL=/);
  assert.match(script, /git -C "\$VIBE_SETUP" rev-parse HEAD/);
  // The checkout must carry the vibe work: the release baked for pi does not.
  assert.match(script, /vibe-plugin/);
  assert.match(script, /install\.sh/);
  assert.match(script, /seed-vibe\.sh" "\$VIBE_SETUP" "\$VIBE_DIR"/);
});

test("link-shared-pi-state.sh skips absent or empty shared state but still fails a partial one", async () => {
  const script = await read(".devcontainer/link-shared-pi-state.sh");

  // A hosted runner (and any fresh machine) has no shared pi state, and Docker
  // creates a compose bind mount's host path when it is missing — so a
  // hosted-runner build sees an existing but EMPTY /shared-pi-state. Both are
  // nothing-to-link: announced and skipped with exit 0, because postCreate
  // must be able to finish where there is nothing to link. This is what lets
  // devcontainer.yml's hosted build pass again (red since P6-09).
  assert.match(script, /if \[ ! -d "\$shared_dir" \]; then/);
  assert.match(script, /"\$present" -eq 0 \]; then/);
  assert.match(script, /nothing to link/);
  assert.match(script, /skip\(\) \{\n\tnotice "\$1"\n\texit 0\n\}/);

  // A PARTIALLY populated shared directory is a real misconfiguration — the
  // host's setup-shared-pi-state.sh always seeds all three files — and must
  // keep failing loudly instead of silently splitting the credential across
  // two sources of truth.
  assert.match(script, /missing shared file \$target/);

  // The behavioral pin over both skip branches, the partial failure and the
  // happy path lives in .devcontainer/shared-pi-state.test.sh, which the
  // agent-versions-pin workflow runs.
});

test("the dev environment keeps its database off the workspace mount and reads .env", async () => {
  const env = await read(".env.example");
  assert.match(env, /^PUPKEEP_DATA_DIR=\/tmp\/pupkeep-dev$/m);
  assert.match(env, /^PUPKEEP_PORT=8787$/m);
  assert.match(env, /^PUPKEEP_ACCESS=local$/m);

  const pkg = JSON.parse(await read("package.json")) as { scripts?: Record<string, string> };
  assert.match(pkg.scripts?.start ?? "", /--env-file-if-exists=\.env/);
});

test("the build context excludes secrets, dependencies and local data", async () => {
  const dockerignore = await read(".dockerignore");
  for (const entry of [".env", ".git", "node_modules", "data", "*.sqlite", ".pi/todos"]) {
    assert.match(dockerignore, new RegExp(`^${entry.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}$`, "m"));
  }
});
