# Status of the Apple TV companion driver (2026-12-04)

The single page that says what is built, what runs on the house, and what is
open. Contracts and design notes keep their history; where they and this
page disagree about the present, this page and the code win.

**Researched and being scaffolded on 2026-12-04; nothing to install yet.**
The repository `corytron/c4-appletv-companion` was created on 2026-12-04.
The same day the v1 research landed (#2, pull request #4): the edge cases on
both sides, the Companion protocol at the wire level and the crypto's
feasibility on the controller; the owner answered the contract's questions
(#3, recorded in [`design.md`](design.md), section 4); and the first
hardware session ran with the pyatv prototype on the VM
([`research/hardware-2026-12-04.md`](research/hardware-2026-12-04.md)). The
scaffold port (#1, contract [`scaffold-design.md`](scaffold-design.md)) is
setting the repository up with the process and tooling of the author's Hue
driver, ported through his AWOL projector driver: one check script for this
machine and CI, the four required CI jobs, attested releases from `main`,
the house's desired state in [`deploy/house.yaml`](../deploy/house.yaml),
the changelog, the link check, the dev loop and the Windows session's
Composer automation. At its end the repository becomes public under the
Apache License 2.0. The driver in `src/appletv_companion/` is a skeleton
that proves that pipeline (Driver Version and Debug Mode properties, the
dev-loop hook, a Documentation tab that says the driver is not ready). There
is no release, and no build of this driver has run on a controller.

## What runs on the house

- **Nothing of this project.** `deploy/house.yaml` reads `release: none`
  and `build: none`, and no deployment is recorded.
- **Controller:** OS 3.4.3 (the Hue project's diagnostics of 2026-10-26),
  managed with Composer Pro 3.4.2 on the Windows machine.
- **The Apple TV:** an Apple TV 4K (3rd generation, `AppleTV14,1`) on tvOS
  27.2.1, Companion version 715.2 (read from the box on 2026-12-04). Its
  Allow Access setting was changed that day to "Everyone on the Same
  Network" so that it can be paired at all; CEC's "Control TVs and
  Receivers" is off, yet the Siri Remote changes the receiver's volume. Its
  sound goes to the receiver only.
- **Its Control4 device:** Control4's stock Apple TV driver (placeholder
  device ids 9001, and 9002 for its `media_player` proxy), with its
  navigation, IR fallback and Halo voice, and its Menu tap settings still
  on: they are turned off only when the companion is installed (the
  owner's Q13).
- **The VM's prototype:** pyatv 0.18.0 in the project's `.venv/`, paired
  with the box over Companion only (the owner entered the PIN on
  2026-12-04). Its credentials and captures stay in `local/`, which git
  ignores; it is a development tool, never a house dependency, and nothing
  holds a connection to the box overnight.

## What the repository holds (2026-12-04)

- The draft v1 contract, [`design.md`](design.md), with the owner's
  decisions Q2 to Q20.
- The research: [`edge-cases-appletv.md`](edge-cases-appletv.md),
  [`edge-cases-control4.md`](edge-cases-control4.md),
  [`research/companion-protocol.md`](research/companion-protocol.md),
  [`research/crypto-feasibility.md`](research/crypto-feasibility.md) and the
  hardware session's record.
- The pyatv prototype scripts under `tools/proto/` (scan, pair, monitor).
- The scaffold port, in progress (#1): the tooling and workflows, the
  skeleton driver and its specs, and the process documents listed in
  [`README.md`](README.md), with the Control4 guidelines checklist
  [`c4-av-guidelines.md`](c4-av-guidelines.md) (every row that applies "Not
  started").

## The hardware session of 2026-12-04

What it settled, in short (the record has the times and the consequences):
discovery by mDNS identity works while the box sleeps; pairing with the PIN
works once Allow Access lets it; the box answers a state request at
connect; a Siri Remote sleep gives one clean Asleep push and the connection
survives light sleep; a wake reports about 5 s after the press, our own
Companion sleep in 0.16 s and our own wake in about 5 s; volume steps sent
through the box moved the receiver one step each; the screensaver cannot be
started remotely; a reconnect and a state request while the box slept did
not wake it. Not done: deep sleep and Sleep After (they need long waits),
the stock driver's Menu tap test (moot after Q13), the cable, restart and
removed-pairing tests, the Control4 room probes and the crypto probes on
the controller.

## On GitHub (read 2026-12-04)

- The repository is private until the scaffold's port ends, then public.
  Issues #1 (the scaffold), #2 (v1) and #3 (the owner's decisions) are
  open; pull request #4 (the research) is merged. The project board is
  board 5, "Apple TV companion".
- Still to switch on once the scaffold's pull request has run its checks
  (the coordinator's, [`cicd-gitops-design.md`](cicd-gitops-design.md),
  section 8): branch protection of `main` with the four required checks,
  Discussions, CodeQL's default setup for Python and Actions, the
  Scorecard workflow's first score, the labels of `.github/labels.json`
  (`apple-api` among them) synced, and the repository made public.

## Open

Every open item is an issue (`gh issue list --state open`); this list says
where each stands on 2026-12-04.

- **#1** The scaffold port: its pull request. Done when `tools/check.sh
  --strict` passes, `tools/build.sh` and `tools/build.sh --dev` each build
  `build/appletv_companion.c4z`, and `python3 tools/check_links.py
  --unlinked` lists nothing a visitor needs; then the steps of the section
  above.
- **#2** The v1 driver. Next, in this order:
  - the Control4 probes in a scratch room that need neither the owner nor
    the box (K1 to K5 and K9 of
    [`edge-cases-control4.md`](edge-cases-control4.md), section 7) and the
    crypto probes of
    [`research/crypto-feasibility.md`](research/crypto-feasibility.md),
    section 9, through a dev build ([`dev-loop.md`](dev-loop.md));
  - the Apple TV tests still open (T1, the box's settings, which says how
    its volume reaches the receiver; T5's screensaver push; the optional
    T14 to T16), one step at a time and only when the owner says the room
    is free ([`edge-cases-appletv.md`](edge-cases-appletv.md), section 7);
  - the v1 contract completed from them: the proxy and the volume route
    (the frame a first install freezes), the room logic's settings, its
    "Control4 guidelines" section against
    [`c4-av-guidelines.md`](c4-av-guidelines.md), and the first install
    beside the stock driver with its way back; then the code.
- **#3** The owner's decisions: answered on 2026-12-04 and recorded in
  [`design.md`](design.md), section 4.
- **The 1.0 codename** and its blurb, before the first build of 1.0 or a 1.0
  beta: `.github/codenames.json` and `.github/codename-notes.json` are `{}`
  until then, and the release tooling refuses a release whose X.Y has
  neither.

Decided, not open:

- One driver, `appletv_companion` (package `appletv_companion.c4z`), "Apple
  TV Companion" in Composer, running **beside** Control4's stock Apple TV
  driver and never replacing it (no `<replaces>`); replacing the stock
  driver is a later option, not chosen ([`design.md`](design.md), "Later").
- The box's power from the Companion protocol, pushed, not polled; found
  by its mDNS identity with no address configured.
- Control4 is the source of truth, nothing relies on HDMI-CEC, no IR for
  anything the network can do, and the driver relies on the local network
  only, never the internet (`CLAUDE.md`).
- The scaffold's `driver.xml` declares minimum OS 3.3.0 as a stand-in; the
  v1 contract picks the real value
  ([`scaffold-design.md`](scaffold-design.md), section 4).
