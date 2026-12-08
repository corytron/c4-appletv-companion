# The docs folder

What each file here is for, and whether it describes the driver as it is now
or is a dated record. Every Markdown file of this folder and of
`research/` is listed once.

One rule runs through all of them: [`status.md`](status.md) is the single
page of the present. Every other note keeps its history as written, with
dated "Superseded" or "Current" lines where behaviour changed later. Where a
note and `status.md` disagree about the present, `status.md` and the code
win.

The owner's manual is not here but in the driver, as its Documentation tab
in Composer:
[`src/appletv_companion/www/documentation.html`](../src/appletv_companion/www/documentation.html)
(until the v1 contract it says that the driver is not ready). What each
release changed is in [`CHANGELOG.md`](../CHANGELOG.md); the working rules
of the AI sessions that build the driver are in [`CLAUDE.md`](../CLAUDE.md).

Labels used below: **current** = kept true for the driver and the tools as
they are; **contract** = the specification a piece was built against, with
dated notes where it changed later; **research** = a dated note of what was
found, with its sources; **record** = a dated note that stays as written.

On 2026-12-04 the folder holds the research and edge-case notes of the v1
work (#2), the draft v1 contract with the owner's decisions of the same day
(#3), the record of the first hardware session, and the scaffold's
documents (#1): the process of the author's Hue driver
([corytron/c4-hue-driver](https://github.com/corytron/c4-hue-driver)),
ported through his AWOL projector driver
([corytron/c4-awolvision-driver](https://github.com/corytron/c4-awolvision-driver)),
which had adapted it first. Contracts, research and reviews are listed
here and not on the front page of `README.md`.

## Start here

- [`status.md`](status.md) (current): what runs on the author's house
  (Control4's stock Apple TV driver, nothing of this project), what this
  repository has built, what is open (with the GitHub issues) and what is
  decided.
- [`design.md`](design.md) (contract, draft): the v1 contract as it
  stands: the goal (follow the box's real power and act on the room;
  volume through the Apple TV while it is the source), why the Companion
  protocol, the pieces (the VM prototype, the Lua Companion client,
  finding the box by its mDNS identity, the room logic, the credentials),
  the owner's decisions of 2026-12-04 (Q2 to Q20), and the tests at the TV.

## Feature contracts

[`design.md`](design.md) (above) and the features added since. Every
feature contract has a "Control4 guidelines" section that answers the
checklist below (`CLAUDE.md`).

- [`cast-end-design.md`](cast-end-design.md) (current, #68): Sleep After
  AirPlay. When an AirPlay session (a video cast, an extended Mac desktop)
  woke the Apple TV, its end puts the box back to sleep after 20 s and the
  room follows; what the box reports (three captures of 2026-12-08), the
  rule, its edge cases and the property.

- [`c4-av-guidelines.md`](c4-av-guidelines.md) (current): the checklist.
  What Control4 expects of a driver that selects a room's source, turns
  rooms off and sends volume, in function and in UI, item by item (71
  rows), each with its source in Snap One's DriverWorks references and
  Control4's dealer pages, how it applies to the companion, and its status
  (every row that applies "Not started" on 2026-12-04); what the
  documentation leaves silent or contradicts; the probes the rows wait on;
  the departures to decide. Ported from the AWOL project's display
  checklist, with the rows only a display needs left out and listed.

## Research

The v1 research of 2026-12-04 (#2): read-only desk research and one
hardware session, every claim marked verified or inferred with its source.

Edge cases, per the rule that they are written down before anything is
automated: for each case what happens, how the driver can tell, and whether
the driver acts by itself, offers a click, or does nothing without one.

- [`edge-cases-appletv.md`](edge-cases-appletv.md) (research, current):
  the Apple TV side: what the box gives and what the driver can observe,
  power transitions, the connection, the box's life (restart, tvOS update,
  pairing removed, a new address, replaced), the rules that follow, what
  Composer shows, the owner's questions, and the tests T1 to T18 at the
  box.
- [`edge-cases-control4.md`](edge-cases-control4.md) (research, current):
  the Control4 side: reading a room, acting on a room and Control4's own
  guidance about it, the corner cases (the room's state at a wake or a
  sleep, Control4's own starts, the stock driver's Menu taps, the
  lifecycle, the dealer), what the driver exposes, the rules that follow,
  and the live checks K1 to K11.

The protocol and the platform:

- [`research/companion-protocol.md`](research/companion-protocol.md)
  (research): the Companion protocol at the wire level, for the Lua client:
  mDNS discovery and whether a Control4 driver can send and receive it,
  framing and encryption, OPACK, TLV8, pair-setup and pair-verify with test
  vectors, the session after verify (power events, HID wake and sleep,
  liveness), what errors look like, why no AirPlay pairing is needed, and
  what must be captured from the real box. Verified against pyatv's source.
- [`research/crypto-feasibility.md`](research/crypto-feasibility.md)
  (research): whether the controller can do HAP pairing and the session's
  crypto: what the protocol needs and how often, the `C4:` encryption
  calls, lua-openssl from OS 3.4.1, pure-Lua costs measured on the VM,
  licences, a recommendation per primitive, and the probe list to run once
  on the controller.
- [`research/hardware-2026-12-04.md`](research/hardware-2026-12-04.md)
  (record): the first hardware session with the pyatv prototype on the VM
  (Companion only): discovery while asleep, Allow Access, pairing with the
  PIN, the state at connect, sleep and wake pushes and their timing, HID
  wake and sleep, volume through the Apple TV reaching the receiver, the
  refused screensaver command, a reconnect while asleep that did not wake
  the box; and what was not done.
- [`research/srp-padding.md`](research/srp-padding.md)
  (research): how Apple's SRP pads or strips a value with a leading zero byte,
  from interoperating implementations; the basis of #24's fix.
- [`research/controller-probes-2026-12-04.md`](research/controller-probes-2026-12-04.md)
  (record): the crypto and room probes on the house controller (OS 3.4.3,
  LuaJIT): which primitives are native, which stay in our Lua, the room
  variables and the room's source lists.

## Runbooks

How the work is done; each is kept in step with the tools. Ported with the
scaffold (#1) from the AWOL project; the hardware passes are skeletons until
the v1 contract.

- [`release-checklist.md`](release-checklist.md) (current): what a build
  must pass on the development machine, on the dev loop, in Composer and
  with the owner at the TV before it is called good, after a tvOS update
  and after a controller OS upgrade (the hardware passes name what to check
  and wait for the v1 contract's texts); the frame a first install
  freezes; how a release is named, cut (the Release workflow) and brought
  to the house (`tools/deploy.py`); prereleases.
- [`dev-loop.md`](dev-loop.md) (current): the development loop. A `--dev`
  build of the driver fetches its Lua from `tools/devserver.py` (port
  8083), reloads itself, runs actions queued with `tools/devctl.py` and
  ships its log back, every bundle and command signed with the developer's
  dev key; dev packages reach the Windows session through
  `tools/serve_install.py` (port 8096). Planned first for the controller
  probes of the research.
- [`composer-remote.md`](composer-remote.md) (current): driving Composer
  Pro from the development machine through a Claude Code session on the
  Windows machine (UI Automation from PowerShell,
  `tools/composer/Composer.psm1` and `Shots.ps1`, files under
  `C:\c4-appletv\`), the rules every brief carries (the session's own
  rules included: no ListView reads, no project saves), and what was
  learned about Connections and Programming by synthetic drag.
- [`composer-checklist.md`](composer-checklist.md) (current steps, dated
  results): the steps only Composer, a Navigator, a remote, the Siri Remote
  or the Apple TV can show, with a "Done" line per step; the install steps
  are written, the companion's are a skeleton until the v1 contract; no
  step has run.

## Process and tooling

The contracts the scaffold was built against; the tools and workflows
follow them, and each says where its numbers are cited.

- [`scaffold-design.md`](scaffold-design.md) (contract, record of the port,
  2026-12-04, #1): the port from the AWOL project (read at its commit
  `99368f3`): names and numbers (the package, the dev key, the ports 8083,
  8096 and 8097, the Windows folder, the label `apple-api`), the
  placeholders and private-data rules of a public repository, the checks
  and CI, the skeleton driver, and which agent wrote which files.
- [`cicd-gitops-design.md`](cicd-gitops-design.md) (contract, current
  runbook): one check script for the development machine and CI
  (`tools/check.sh`), the four required jobs, the code scanning issue,
  attested releases from `main` (four jobs, every packaged file compared
  with the commit), `deploy/house.yaml` as the desired state of the house
  (`release: none` until the first install), the GitHub Deployment as the
  observed state, the drift issue, `tools/deploy.py`, what is automatic,
  offered or never without a click, and the first install beside the stock
  driver.
- [`changelog-design.md`](changelog-design.md) (contract, current runbook):
  `CHANGELOG.md`'s format, `tools/changelog.py` (the check, the release
  notes, the Documentation tab's changelog, the stamp), the codename files
  and their blurbs, the notes templates and their blocks for a prerelease
  before the first release.
- [`prerelease-design.md`](prerelease-design.md) (contract, current
  runbook): prereleases for testers: versions `X.Y-beta.N` with tags that
  never move, built from `main` like every release, their notes, the house
  on a prerelease, the Beta feedback form, and a 1.0 beta before 1.0,
  installed beside the stock Apple TV driver with a way back to it alone.
- [`gpu-checks.md`](gpu-checks.md) (current): the maintainer's optional
  GPU checks (`gpu-roomsim`, `gpu-oracle`, `gpu-fuzz`, `gpu-icons`), which
  skip and pass without his GPU toolkit, CI included; the ChaCha20-Poly1305
  oracle whose committed vectors `lua-test` runs on the CPU.

## Reviews

None yet.

## History

None yet.

## Archive

History moved out of the contracts above (answered decisions, source lists, past test rounds; none is a current rule): [`archive/edge-cases-appletv-history.md`](archive/edge-cases-appletv-history.md), [`archive/edge-cases-control4-history.md`](archive/edge-cases-control4-history.md), [`archive/c4-av-guidelines-history.md`](archive/c4-av-guidelines-history.md).
