# Changelog

## Unreleased

Added:

- **The devcontainer adopts the agent kit and runs Mistral Vibe beside pi
  (spec 2026-11-29, ticket 08).** `.devcontainer/` now vendors the canonical
  resolve/version kit from `my-agent-setup`:
  `resolve-agent-versions.sh` + its offline sh test replace
  `resolve-pi-agent-setup.sh`, and the single `pi-agent-setup.version` policy
  becomes three recorded subjects — `pi-cli` (npm), `mistral-vibe` (PyPI) and
  `my-agent-setup` (the pi package release, taking over the old
  `pi-agent-setup.*` role).
  `initializeCommand` resolves them before every build and writes gitignored
  `.resolved` records; the Dockerfile installs from the records and asserts
  them at build time, so a moved pin or a moved "latest" invalidates the cached
  layer instead of silently drifting.
- **Both agent CLIs track latest through their records (spec R3), replacing
  the hardcoded pi `1.7.0` pin.** The image gains the uv + `mistral-vibe`
  layers: uv's official installer is relocated into `/usr/local/bin` and
  `/opt/uv` so the `vscode` user — not the root build — sees the tools, and
  the build asserts `vibe --version` against the record. `postCreate.sh`
  fails loudly if the running image disagrees with any record.
- **Vibe state is private to the project and never holds credentials (spec
  R4/R5).** A new named `pupkeep-vibe-config` volume mounts at
  `/home/vscode/.vibe` (`VIBE_HOME`), `MISTRAL_API_KEY` arrives through
  `containerEnv` from the devc env file, and nothing is written to the image,
  the repo or the volume. `postCreate.sh` seeds the volume idempotently
  through the vendored `seed-vibe.sh` (+ its offline sh test): the 32 skills,
  the routing snippet in `~/.vibe/AGENTS.md`, the `my-agent-vibe` plugin, the
  R7 parent default `active_model = "zai-glm-5-3"` and trust for `/workspace`.
- **The release baked into the image carries the vibe work: one release feeds
  both pi and Vibe (release-only, three subjects).** The Dockerfile clones the
  resolved `my-agent-setup` release from GitHub straight to the stable real
  path `/opt/pi-packages/my-agent-setup` (no versioned clone, no symlink) and
  asserts the release actually carries `scripts/install.sh` and
  `vibe-plugin/plugin.json` before stamping it. The transitional
  `agent-setup-vibe` subject — the devc host's `vibe`-branch checkout, its tip
  SHA in `agent-setup-vibe.resolved` and its read-only `/agent-setup-vibe`
  mount — is retired, and `postCreate.sh` seeds the Vibe volume from
  `$PI_PACKAGE` right after the tag check proves the baked release is the one
  this checkout resolves. `docker-compose.yml` no longer mounts the host
  checkout, and the hosted CI build no longer needs the devc host.
- `check-pi-agent-setup.sh` becomes `check-agent-versions.sh` (three subjects,
  the same offline posture; it runs all three kit sh suites), the CI pin workflow is
  renamed `agent-versions-pin.yml`, and the devcontainer CI workflow's
  in-container checks are record-based. pi's own flows — the shared-agent-state
  mount, the baked package declaration, the theme, trust and model catalogue —
  are untouched, and `test/devcontainer.test.ts` guards the new wiring the way
  it guarded the old.

## v0.2.1 — 2026-11-29

Fixed:

- **The default restore now finds the archive from any working directory (a
  real v0.2.0 defect, found by the drill).** `scripts/restore.ts` passed
  `newestArchive()`'s bare filename straight to `restoreDataDir`, which
  resolved it against the process cwd — so a restore with no `--archive` failed
  with "no archive found" unless the operator happened to stand in the backup
  directory. `scripts/backup.ts --verify` already joins the name with the
  backup directory; restore now does too, and the regression test (a default
  restore from a cwd ≠ backup dir) was written first and failed pre-fix.
  (#95)
- **A wrong backup passphrase is now refused before anything is written or
  uploaded.** The 2026-11-29 drill finding: on a plain backup run the job
  silently accepted a wrong passphrase — the new archive is self-consistent
  (encrypted and re-verified against the same wrong passphrase), so the run
  exited 0 and uploaded a dead archive while the off-device set quietly became
  unrestorable. The guard opens the previous newest archive with the given
  passphrase before staging, so a mismatch hard-errors before a new archive, a
  `.partial` or an upload can exist, and `status.json.lastError` names it.
  Skipped deliberately for `--rotate` (which intends to change the passphrase)
  and on a first run (no previous archive). Tests were written first and failed
  pre-fix. The box-side systemd-creds failure run remains the authoritative
  unit-level check. (#96)

Added:

- **The DuckDNS updater is now a repository artifact, and the deploy docs say
  what the box actually runs.** `deploy/pupkeep-dns-update.sh` is the box's
  live `/usr/local/bin/pupkeep-dns-update`, adapted (not copied blindly) to the
  same contract its unit documents: the token comes from the systemd
  credential and the token-carrying URL reaches curl on stdin, never argv;
  detect/compare/min-interval/verify semantics unchanged. `deploy/README.md`
  records the backup remote the box actually runs
  (`pupkeep-oci:pupkeep-backups/host` from `/etc/pupkeep/backup.env` — the
  earlier `sftp:` name was the dev-drill default) and the restore drill's seq
  comparison now names the nightly journal's watermark line, because v0.2.0's
  `status.json` no longer carries a seq. (#97)
- **The P6-10 resource sampler is a repository artifact.**
  `deploy/pupkeep-resource-sample.sh` plus its unit and timer vendor the box's
  observation tool for the 7-day resource run: identical sampling semantics,
  with the host-specific paths, container names and certificate SNI
  parameterised as environment variables with the box's values as defaults.
  `deploy/README.md` gains the install commands, the log-field table and the
  honest limits (Oracle's idle-reclamation metric is Oracle-side — box-side
  proxies only; `log_bytes` samples the app container's json-file log). (#98)

## v0.2.0 — 2026-11-29

Fixed:

- **Saving the provider key did not lift the setup gate on the screen that
  saved it.** A key write lands in `secrets.json`, not in a Pi document, so the
  server answers presence booleans and publishes no `profile` frame; the setup
  card re-read the care view into its own state but never told the shell's
  store. With the key as the last step, `gatedRoute` kept the app locked on
  `#/setup` and "Go to Today" bounced back until a reload. The re-read now
  hands the profile to the store under the same revision guard a care write
  uses, so a stale read that raced a newer frame cannot regress it.

Added:

- **A caregiver can now use their own name, and both caregivers see the change
  live.** The first boot seeds the owner as "Owner" and nothing could change it,
  so every care line read "Fed by Owner" in a two-person household. The new write
  is rev-guarded and idempotency-keyed (`PATCH /api/me` on the household
  document), refuses renaming to the other caregiver's name, and boot
  reconciliation reports name drift instead of overwriting a chosen name; the
  household document stays the display authority. The change rides the existing
  SSE profile frame, so the second caregiver's client shows the new name
  everywhere without a reload, and a "My name" card in Settings is the
  affordance. (ticket 05, R12-R13, #85)
- **Dark mode now follows the system scheme.** A phone app used on dark evening
  walks had no dark palette and 56 hardcoded colour literals that made one
  impossible. The stylesheet is now fully tokenised (values byte-identical,
  verified against the previous file) and one `prefers-color-scheme` block swaps
  the palette; all 22 dark text and UI pairs were verified at WCAG AA, the
  document carries a dark-scheme `theme-color`, and the browser suite gained the
  repo's first CSS seam — computed light and dark colours asserted at the four
  phone widths with zero console errors. The light scheme is unchanged.
  (tickets 03-04, R8-R11, #85)

- **A mandatory first-run setup page at `#/setup`.** The whole app is locked
  until the household is configured: the shell forces the setup route, the
  bottom navigation disappears and no other view is reachable until the five
  steps are done — household name confirmed, timezone confirmed, puppy named,
  meal times saved and a provider key present. Setup keeps its derived truth
  (never a stored done flag) and gains the name-confirm and key-presence steps;
  a saved key counts without a probe, and its value never reaches any client.
  Settings trades its embedded wizard for a Household section (name and
  timezone), either caregiver may finish setup except the owner-only key write,
  and a partner invited after completion lands straight in the app, never gated.
  Households complete under the old three-step rule are re-gated once under the
  five-step rule — an honest visit, no grandfather flag.

Fixed:

- **The UI's copy now tells the truth about the household's hosting.** Since
  P6-08 the daily host is the server behind one public HTTPS origin, but Settings
  still recommended the partner's "daily Tailscale path", Web Push hinted at the
  deleted "quick tunnel", Today carried "arrive with their phases" build language
  and Settings promised "Backup is on its way." Every stale sentence now names
  the household origin generically (no hostname baked into the client), the
  P0-10 no-delivery-claim hedges are intact, and the vnode seam pins the new
  sentences. (ticket 01, R1-R5, #85)
- **Two sentences no longer render with their words glued.** htm drops whitespace
  across a newline between a text run and an expression, so the wizard read
  "Boot capturedEurope/Paris" and the Settings lead read "· Europe/Paris ·Owner";
  both — plus a third boundary a review escalation caught ("Our household·") —
  now compose in pure helpers pinned by copy tests, the repo's established fix for
  the same defect in the walk and calendar cards. (ticket 02, R6-R7, #85)
- **Settings no longer embeds the completed first-run wizard.** With setup
  complete, Settings rendered a full second copy of the puppy profile form
  inside the wizard; it now shows one summary line, the Pup profile and Meal
  times cards remain the editing surface (the mandatory `#/setup` gate above is
  what an incomplete household meets instead). (ticket 06, R14, #85)
- **`--rotate` now proves the off-device copy instead of trusting an upload's
  exit code (P6-11 follow-up).** Normal backups already compare the remote
  object's size and sha256 with the verified local archive, but passphrase
  rotation treated `rclone copyto` success as proof. A same-size corrupt object
  could therefore replace the only off-device copy while rotation reported
  success. Every rotated or already-rotated archive uploaded by `--rotate` now
  goes through the same read-back check. A mismatch fails the rotation after the
  local archive has been verified under the new key; re-running finds that local
  archive, uploads it again and verifies the replacement. The regression test
  covers both the corrupt first upload and the successful retry. A real rclone
  remote remains P6-09's host proof.

- **The encrypted archive no longer carries a live credential, and a restore now
  needs a fresh owner mint.** `config.json` inside a bundle is the household's
  identities and nothing that authenticates: `ownerTokenHash` is null, every
  member's `sessions` is empty and `invites` is empty, built field by field rather
  than by deleting keys from a copy so a credential added to `MemberRecord` later
  is not carried into every archive until someone allows it. The reason is that
  the passphrase deliberately leaves the backup host (PLAN §7.5), so whoever can
  open an archive could otherwise sign in as a caregiver — and since a restore
  usually lands on a new origin, an old owner link or cookie would hand out trust
  minted for an address the household no longer uses (R7, P5-02 and P6). `restore`
  refuses a pre-scrub archive before touching the data directory, naming what it
  found; a restored copy prints that nobody can sign in until an owner token is
  minted, which the next launcher start does (`owner-link.txt`, 0600) and
  `--reissue-owner` does explicitly. Cookies and sessions from before the restore
  are dead; push subscriptions still ride in `push.json`, which is the deliberate
  exception that lets them survive. The drills in `docs/backup-drill.md` predate
  the scrub, and that file marks which of their observations no longer reproduce;
  a full drill of a scrubbed archive is still open.
- **The devcontainer pins pi 1.7.0, resolves my-agent-setup at build time, and
  shares the agent's auth/model state with the host (P1-02).** The image
  installs `@earendil-works/pi-coding-agent@1.7.0` and asserts it, and
  `postCreate`, CI and the docs all state the same pin. my-agent-setup is no
  longer pin-bumped with every release: the policy stays `latest`, the host's
  `initializeCommand` resolves the newest stable release before each build and
  writes the ignored `.pi-agent-setup.resolved` stamp, and
  `check-pi-agent-setup.sh` (plus CI) verifies offline that policy, resolution
  and running image agree — pinning an exact release is now a two-file change,
  not a rebuild surprise. The agent's auth and model catalogs (`auth.json`,
  `models-store.json`, `models.json`) live in a `~/.pi/shared-agent-state` mount
  shared with the host and sibling devcontainers, while sessions, settings and
  trust stay in the container's own private volume.

## v0.1.1 — 2026-11-18

Fixed:

- **A backup kill could leave a truncated file wearing the newest name.** The job
  encrypted straight to the final archive name, so a `SIGKILL` during encryption
  left a partial archive that `--verify` (which defaults to the newest) and a
  restore with no `--archive` would both pick, while the older, valid archives sat
  beside it waiting for retention to delete them. P5-02's drill reviewers
  reproduced it with twelve real kills. The cipher now writes `<name>.partial`,
  the archive is decrypted and seq-checked from that name, and only then renamed
  and fsynced; two tests pin it. The same kill also leaves a `.staging-*`
  directory holding the plaintext bundle until the next run sweeps it, which is
  recorded in the runbook as one more reason the job needs a schedule.
- **`restoreDataDir` could name a directory it never created.** Its
  `restore-backup-<stamp>-<pid>` path was assigned before `mkdir`, so a failed
  `mkdir` produced "the previous files are in `<dir>`" about nothing. It is
  assigned only once the directory exists.

## v0.1.0 — 2026-11-17

The first release: one household, two caregivers, one shared agent, running on a
phone. Phase 0's spikes and Phases 1–4 are complete; Phase 5's hardening tasks
are complete except for the device checks listed under **Not proven here**. The
plan ([`docs/PLAN.md`](docs/PLAN.md)) stays the source of truth and every entry
below names its task.

### Added:

- **Setup and the household (P1-08, P1-09, P1-10).** First-run wizard, the
  household document with its timezone confirmed by a real instant, two-member
  invites with one-time codes, session cookies (hashed), and the owner link
  written to `~/.pupkeep/owner-link.txt` at 0600 only when a token is minted.
- **Feeding (P2-01…P2-05).** Meal slots, one-tap logs, "fed by" attribution, the
  other caregiver's live update over SSE, and an append-only history.
- **Walks (P2-06, P2-07).** A server-timestamped walk with exactly one open per
  household, an eight-hour stale rule, one commit per start and per end, and the
  record a caregiver's observations live on.
- **Growth, milestones and showers (P3-01…P3-07).** Weight series with the trend
  copy, the milestone board, and the shower interval pinned across a DST change,
  a month end and a leap day.
- **Calendar and reminders (P4-01…P4-04, P4-11).** Appointments store a wall
  clock plus a zone snapshot and derive the instant on read; reminder tasks are
  armed in the same commit on the hidden system conversation; a daily planner
  plans each household-local day and boot reconciliation repairs a missing or
  terminal planner. The meal schedule is editable from Settings after setup.
- **Notifications (P4-05, P4-06).** A per-intent delivery state, an outbox that
  drains to Web Push with VAPID keys generated once, the category-only titles
  that keep care detail out of a push body, an in-app notification centre with a
  badge, ntfy for the partner's daily path, and the host's Termux:API channel.
- **Approvals and the agent (P4-07).** The agent can propose a schedule change
  and nothing else: a caregiver's confirmation runs the stored action in one
  commit with its own revision check, and a double confirm replays the stored
  result. The Agent screen renders the shared thread, collapsed tool cards and
  the waiting-proposal cards.
- **Models and budget (P4-08).** `secrets.json` is the only credential source, a
  paid model's message is refused verbatim at the monthly cap while a free one
  still runs, and the provider catalog and picker are served by `/api/models/*`.
- **Backup and restore (P1-07).** `npm run backup` bundles SQLite, config and
  push as an encrypted `age` archive with retention; `npm run restore` restores
  one archive with the server stopped. VAPID keys deliberately ride inside the
  archive so push subscriptions survive a restore.
- **The host phone path (P1-13, P5-04).** `scripts/termux-install.sh` installs
  packages (upgrading the index first), pins and checksums cloudflared, verifies
  that the `node` it installed actually runs, and writes the Termux:Boot wrapper
  and the optional supervised operator tunnel; `scripts/termux-boot.sh` writes a
  boot line with the `boot_id`, takes a wake lock and waits for the tailnet;
  `scripts/termux-sshd.sh` binds the tailnet address and loopback only.
- **Access modes (P0-03, P5-01b).** `local`, `lan`, `tailscale` and `cloudflare`,
  each failing closed rather than binding everything, plus the client's polling
  fallback when a quick tunnel cannot carry the SSE stream.

### Fixed:

- **A six-tab bottom nav that no phone could fit (P5-10).** The real-browser
  suite found the row 459 px wide inside every phone viewport, so the sixth tab
  was unreachable. The notification tab now reads "Alerts" with its count in the
  accessible name, and the row shrinks with a scaled font instead of pushing a
  tab off the edge.
- **A reminder that could never fire (P4-10).** The "At the start" offset is the
  appointment's own instant, so a strictly-upcoming rule made the calendar form's
  preset useless; it now fires at the start with a five-minute grace.
- **A stale package index that left `node` unlinkable (P5-04).** On the daily
  phone `pkg install nodejs` fetched 26.13.0 without its `libicu`, and the app
  died on a link error that reads like a broken app. The install script now
  upgrades first and stops on a `node` that cannot run, naming what is left.
- **A tunnel alias that starved the operator tunnel (P5-01b).** ssh applies a
  Host block's `LocalForward` lines to every connection, so one busy port on the
  phone killed the supervised tunnel before it bound; the script now refuses that
  alias and says why.
- **A boot path that ran once (P5-04, P5-01b).** After a reboot, an unready
  Tailscale meant the app never started and nothing retried when the tailnet
  arrived. The boot script now waits for the address (bounded) and starts the app
  the moment it exists.
- **Checkpoints that cost 100× for nothing (P5-07).** A document delta is the
  whole value in this storage, so the old window multiplied disk and cold start
  by 100; `CHECKPOINT_DELTAS` is 1, and feeds and closed walks older than the
  current and previous month move into one committed document per month.
- **Log comments claiming what the code did not (P5-06).** The security review
  turned two prose claims into tests and fixed a docstring that would have made a
  cleanup break the tunnel path silently.

### Maintenance:

- **One process per SQLite file (P1-04, P1-06).** The launcher holds
  `launcher.pid`, the server takes `server.pid` at open, a SIGKILLed launcher's
  detached server keeps serving while a second launcher refuses to become a
  second writer, and both files are cleaned on a clean stop.
- **The devcontainer and CI (P0-05, P1-01, P1-02, P1-12, P5-10).** Node 24, a
  pinned pi package checked by `.devcontainer/check-pi-agent-setup.sh`, and a CI
  workflow that typechecks and runs the whole suite on every pull request.
- **Tests as the contract (P5-01a, P5-06).** A real `SIGKILL` mid-turn and right
  after four write acks, a parked task's `--retry-parked` way out, thirteen
  adversarial security attempts, and a real-browser layout check at four phone
  widths.

### Not proven here, and why:

- **The partner's iPhone (P0-10).** Reach, PWA install, Web Push and ntfy
  receipts on the partner's device were never tested: that is P0-10, carried.
- **A phone reboot recovering by itself (P5-01b).** The wrapper and the tailnet
  wait are verified on the device, but the cell needs one reboot with Android's
  Always-on VPN on to be recorded as a pass.
- **Restore on a clean host (P5-02).** The backup job is measured and the restore
  script is tested, but no clean-host drill has been run, and the Docker fallback
  in this repository is **unbuilt** — there is no Docker daemon in the coding
  container.
- **Two clients at once (P5-03).** The two-caregiver paths are covered by tests
  with two sessions; a real second device was never part of a session.
- **A day-long phone run (P5-05).** Battery, heat and the wake-lock effect are
  unmeasured.
