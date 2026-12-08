# Status of the Apple TV Power Companion driver (2026-12-04)

The single page that says what is built, what runs on the house, and what is
open. Contracts and design notes keep their history; where they and this
page disagree about the present, this page and the code win.

**1.1 "Walker" (build 87) runs on the house since 2026-12-08: Sleep After AirPlay (#68) on top of 1.0 "Juliette", the first release (2026-12-04).**
The v1 driver (#2, pull request #11, contract [`v1-design.md`](v1-design.md))
pairs with the Apple TV over the Companion protocol in its own Lua, finds it by
mDNS, follows its power by push and drives one room. It ran on the house as a
development build (device 9010 in the Apple TV's room, dev builds 11 to 25 on
the dev loop) and every automation was confirmed with the owner at the TV
([`research/controller-probes-2026-12-04.md`](research/controller-probes-2026-12-04.md),
last section). The scaffold (#1) is merged and the repository is public. Volume
through the Apple TV is #13 ([`research/volume-routing.md`](research/volume-routing.md)).

## What runs on the house

- **v1.0-beta.1, build 30** (device 9010, Room Automation on), installed in
  place over the development build on 2026-12-04; settings and pairing
  carried over. `deploy/house.yaml` and the recorded deployment agree
  (`tools/deploy.py status`: in sync). The dev loop has ended.
- **The stock driver's Menu taps** (`Send Menu Tap on ON`, `Send Menu
  Tap/Hold on OFF`) set to False on 2026-12-04, as the owner decided (Q13).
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
