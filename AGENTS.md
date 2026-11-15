# Agent notes

## First

Read [`docs/PLAN.md`](docs/PLAN.md) and [`docs/TODO-GUIDE.md`](docs/TODO-GUIDE.md).
The plan is the source of truth for product and architecture; the guide explains
how to pick a task, branch, verify and report. Do not build app code beyond the
current approved phase.

**Current phase: Phase 5** (host-side hardening, then release; Phase 4 is
complete through P4-11). Phase 3 is
complete on `main` through P3-08; Gate G3 is covered by
`test/dual-path.test.ts`. Phase 1 is complete through P1-14 and Phase 2 through
P2-09. **P4-01** (`app.calendar` and its service), **P4-02** (appointment HTTP,
the calendar read tool and the Calendar UI), **P4-03** (appointment reminder
tasks on the hidden system conversation), **P4-04** (the daily feed planner and
boot reconciliation), **P4-05** (the notification outbox, Web Push and VAPID),
**P4-06** (the notification centre, prefs, the badge, ntfy and the host's
Termux:API), **P4-07** (`app.approvals`, the propose-only tools, the confirm and
cancel routes), **P4-08** (`app.usage`, the monthly cap, the provider catalog
from `secrets.json`, the allowlist probe, the picker and the Settings card) and
**P4-09** (the caregivers' access and notification guide, plus the Settings
invite card), **P4-10** (the Gate G4 test slice: a reminder across a real
close/reopen, a cancelled one never firing, the dedupe key as the push tag) and
**P4-11** (the Settings "Meal times" card, so the schedule can be edited after
setup without reopening the wizard) are complete, so **Phase 4 is done and
Gate G4's automated half is covered**; the
next task is **P5-01**, split into **P5-01a** (host: the kill matrix as
`test/kill-matrix.test.ts` plus the `--retry-parked` operator path, complete) and
**P5-01b** (the phone walk and its recorded observations — `ssh phone` reaches the
host phone from the devcontainer; the walk is recorded but its reboot and tunnel
cells still need a re-run on the device, and its host-side follow-up — the tunnel
URL parser, the tunnel restart line, minting the owner on the tunnel origin — is
done). **P5-06** (the security review) is done too: `docs/security-review.md` and
`test/security.test.ts`, including the agent-escape allowlist. The next host-side
task is **P5-07**, whose host half is done: [`docs/data-growth.md`](docs/data-growth.md)
records the measurements and chose the checkpoint policy (`CHECKPOINT_DELTAS`
is 1: a document delta is the whole value here, so the old window of 100 cost
100x the disk and cold start for nothing). The follow-up landed with it: feed
events and closed walks older than the current and previous household month move
on boot into one committed document per month (`app.feeding.archive`,
`app.walks.archive`), so a care commit is flat in the household's age (11 ms at
1 500 days against 159 unbounded). Growth stays whole. Its phone half stays open. What remains for Phase 5 otherwise needs the phone (P5-07's
commit/WAL numbers, P5-01b's re-walk, P5-02, P5-05) or the release and docs
passes (**P5-08**, **P5-09**), which are the next host-side tasks.

**P5-10** (real-browser render checks) landed beside them and needs no device:
`test/browser-render.test.ts` lays the real app out in a pinned Chromium at
320/360/390/430 px. Its first run found the bottom nav 459 px wide inside every
phone viewport, so the sixth tab could never be reached; the notification tab now
shows as "Alerts" (accessible name "Alerts, notifications, N unread", so WCAG
Label-in-Name still holds) and the row shrinks with a scaled font instead of
pushing a tab off the edge. `playwright` is a devDependency only, never part of
the phone runtime; the suite skips where no browser is installed and fails
instead on CI, which plus `postCreate.sh` installs one (PLAN §15.5).

The agent can only *propose* an appointment or meal-schedule change; a
caregiver's confirmation route executes the stored action in one commit. The
**Agent** screen is now the shared thread: it renders the transcript, collapsed
tool cards, the **Waiting for your confirmation** proposal cards (Confirm /
Decline with the revision they read), the busy state both caregivers share, and
the model/monthly-spend card. `harness.usage()`
is the spend ledger: a paid model's message is refused at the monthly cap while a
free one still runs.
The partner-delivery claim is gated on P0-10 and is unproven. G1's host-side criteria are covered by
`test/e2e.test.ts` and `test/setup.test.ts`.
The devcontainer is `.devcontainer/` (Node 24, pi `1.5.0`,
sqlite3/cloudflared/rclone/tmux/gh, plus the host tools); `postCreate.sh` runs
`npm ci`, typecheck and the tests. The image bakes `my-agent-setup` at the tag
in `.devcontainer/pi-agent-setup.version`, and `postCreate.sh` declares that
baked path in the container's personal settings — never in this repo's
`.pi/settings.json`.
Phase 0 is closed by the go/no-go in PLAN §2.3, except three device-gated checks
on the partner's iPhone — P0-03's access ones, P0-08's notification ones — which
are carried by **P0-10** and do not block Phase 2. App code goes under `src/`,
`web/`, `bin/` and `scripts/` exactly as PLAN §4 lays out; directories that no
task has filled yet hold a `.gitkeep` and nothing else.

No pi package is declared in this repo. The devcontainer gets it from the image
and records it in the container's own agent settings; declaring it here as well
would load every extension twice — the first attempt did exactly that and
subagents launched in this directory died with a duplicate-flag error at startup.

The pin tracks the latest `my-agent-setup` release (currently `v1.13.0`); a
new tag there is followed by a bump here, not by letting the image fall behind.
To bump the package: change `.devcontainer/pi-agent-setup.version`, change the
`ARG PI_AGENT_SETUP_TAG=` line in the Dockerfile, run
`sh .devcontainer/check-pi-agent-setup.sh`, then `devc rebuild pupkeep`. The
build and `postCreate` fail if the two disagree, and `postCreate` also fails if
the running image carries a different tag than the checkout pins.

## Shape

- **Host:** Android phone → Termux → Node 24 → Pupkeep server → browser/PWA.
  No APK, no Android SDK, no pidabl, no embedded rootfs.
- **Access:** Tailscale is the daily path (HTTP, no PWA/Web Push); a Cloudflare
  quick tunnel is for HTTPS/PWA/Web Push testing only; a named tunnel waits for
  a domain. Daily notifications: in-app, host Termux:API, and a recommended
  per-user ntfy topic for the partner.
- **Runtime:** Pi Durable `1.4.0` for conversations, tasks, tools, documents and
  SQLite storage. Pin exact versions.
- **Client:** no build step; plain ES modules + Preact/htm, served by the same
  Node server.
- **Agent:** one shared household conversation. The agent has app tools only —
  no shell, file, web or SQL tools. Low-risk writes are direct; destructive or
  schedule-changing writes require a human confirmation.
- **Durability:** every acknowledged **care action** is one Pi Durable commit.
  Auth/push config writes use serialized atomic JSON. One process owns one
  SQLite file: the launcher holds `launcher.pid` and the server takes
  `server.pid` itself at open, because a SIGKILLed launcher can leave its
  detached server alive. Run `harness.resume()` on every start.
- **Multiplayer:** one household, two caregivers, live state over SSE, and an
  explicit conflict instead of a silent overwrite.

## Safety

- Never put provider keys, owner tokens, owner links, invite codes or VAPID
  private keys in git or in `server.log`. The launcher writes the owner link to
  `~/.pupkeep/owner-link.txt` (0600) only when a token is minted or reissued;
  ordinary boots log only its path.
- The data directory is `~/.pupkeep` (mode 0700); secrets are mode 0600 and are
  excluded from off-device database backups. **VAPID private keys are the
  deliberate exception:** they live in `push.json` and ride inside the encrypted
  backup so push subscriptions survive a restore. The backup passphrase stays
  off the backup host; provider keys stay in `secrets.json` and are excluded.
- The agent must not receive shell, filesystem, browser or network tools.
- Do not add native modules to the phone runtime. `node:sqlite` only.
- Do not run SQLite on the Windows/9p workspace mount. Use `/tmp` or a volume in
  development, and the phone's internal storage in production.
- Keep Pi Pocket, Pi Durable and other upstream notices in `NOTICE.md` and
  beside copied files.

## Branches

`main` is the integration branch. Work on a short-lived feature branch and merge
back through a pull request. Tag releases; the phone deploys a tag or a commit
from `main`.

## Commands

```bash
npm ci
npm run typecheck      # tsc --noEmit; only erasable syntax, so node strips it
npm test               # node --test runs the TypeScript directly
npx playwright install --with-deps chromium
                       # once per container: the browser-render checks skip
                       # without it (CI and postCreate install it themselves)
npm start              # launcher -> server; the HTTP routes arrive with P1-09/P1-10
npm run backup -- ...  # encrypted SQLite + config + push archive (P1-07)
npm run restore -- ... # restore one archive; the server must be stopped
```

`npm start` starts the launcher and the server. The server's listener is a
scaffold until P1-09/P1-10: `/healthz` answers and every other route is 503. The
client needs no build step: `web/vendor/` holds pinned Preact/htm ES modules that
`test/vendor.test.ts` verifies against `NOTICE.md`.

The development pi agent (the one reading this file) has shell and file tools.
The **product** agent must never: it gets app tools only — no shell, filesystem,
browser, network or SQL. Adding a general-purpose tool to it is a security defect.

On the phone:

```bash
pkg install nodejs git cloudflared termux-api
termux-wake-lock
npm start -- --access cloudflare --data ~/.pupkeep
```

## When in doubt

Prefer the plan’s task IDs (`P0-01`, `P1-03`, …) in commit messages and PR
descriptions. If a change alters a decision in the plan, update the plan in the
same change.
