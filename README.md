# Apple TV Power Companion driver for Control4

<img src="docs/images/icon_512.png" alt="The driver's icon: a Siri Remote in pixel art with a lightning bolt" width="128" align="right">

[![CI](https://github.com/corytron/c4-appletv-companion/actions/workflows/ci.yml/badge.svg)](https://github.com/corytron/c4-appletv-companion/actions/workflows/ci.yml)
[![Changelog](https://img.shields.io/badge/changelog-CHANGELOG.md-blue)](CHANGELOG.md)
[![License](https://img.shields.io/github/license/corytron/c4-appletv-companion)](LICENSE)

**Documents:** [Owner's manual](src/appletv_companion/www/documentation.html)
(the driver's Documentation tab) · [Changelog](CHANGELOG.md) ·
[Current state](docs/status.md) · [Design notes](docs/README.md) ·
[Contributing](CONTRIBUTING.md) · [Security policy](SECURITY.md) ·
[Code of conduct](CODE_OF_CONDUCT.md) · [License](LICENSE) and [notice](NOTICE)

> **1.2 "Knox" is the latest release.** Get it from the
> [Releases page](https://github.com/corytron/c4-appletv-companion/releases/latest).
> It runs on the author's controller (OS 3.4.3) with an Apple TV 4K (3rd
> generation) on tvOS 27.2.1; what has and has not been seen on hardware is at
> the end of the [manual](src/appletv_companion/www/documentation.html), and
> [`docs/status.md`](docs/status.md) says where the work stands. OS 4.x has
> not been tried yet. Keep a Composer backup before you install it.

A Control4 DriverWorks driver that runs **beside Control4's stock Apple TV
driver** and adds what the stock driver lacks: the Apple TV's real power
state, read from the box itself over the local network with Apple's
Companion protocol, and room logic built on it. Waking the Apple TV with its
own remote brings its room up on the Apple TV; putting it to sleep turns the
room off; turning the room off in Control4 puts the Apple TV to sleep. One
`.c4z` package, `appletv_companion.c4z`. The stock driver stays installed
and keeps navigation, apps and voice. Everything stays on the local network:
no cloud account and no internet access are involved.

An independent personal project for one Control4 home, offered as is. It is
not affiliated with, endorsed by or supported by Apple or Snap One
(Control4); see
[License, trademarks and provenance](#license-trademarks-and-provenance).

## What it does

### Why a companion

Control4's stock Apple TV driver sends the Apple TV commands but cannot tell
whether the box is awake: the power state it shows is Control4's own idea,
not the box's. So waking the Apple TV with its remote leaves the room off,
and putting it to sleep leaves the room on. The stock driver also wakes the
box by tapping Menu when the room selects it, which can interrupt what is
playing. The Apple TV itself knows its state and pushes every change to a
paired client over the Companion protocol; this driver is that client.
Replacing the stock driver outright would cost its voice control and a
device swap in every project, so the companion runs beside it instead (the
[design notes](docs/design.md), "Later", keep the option).

### The driver

| Driver | Package | What it is in Control4 |
| --- | --- | --- |
| **Apple TV Power Companion** | `appletv_companion.c4z` | A device added beside the stock Apple TV driver's device for the same Apple TV, one per Apple TV and room. It has no controls on Navigators and no connections: it shows the Apple TV's state and what it did in Composer, runs its room, and gives programming its events, variables and conditionals. |

### What it does

- **The real power state.** Asleep or awake (the screensaver counts as
  awake), pushed by the Apple TV itself, not polled, plus one light check
  every 15 seconds that the connection is alive, so a wake is never missed.
- **The room follows the box.** When the Apple TV wakes and its room is
  off, the room comes up with the Apple TV as its video source, right after
  the button: at the first sign of the wake, about 4 seconds before the
  Apple TV reports it. A room on another source is never switched away
  unless the dealer allows it. When the Apple TV falls asleep while it is
  still the room's source, the room turns off after a delay (2 seconds by
  default, a dealer setting).
- **The box follows the room.** Control4's Room Off puts the Apple TV to
  sleep 5 seconds later, and selecting the Apple TV in the room wakes it,
  so the stock driver's Menu taps are no longer needed. Switching the room
  to another source leaves the box alone until the room is turned off.
- **Sleep After AirPlay.** When a cast from a phone or a Mac wakes a
  sleeping Apple TV, the Apple TV goes back to sleep 20 seconds after
  AirPlay ends, and the room turns off with it, unless someone picks up
  the remote or opens an app (a dealer setting; 0 turns it off).
- **Back to a clean start.** An Apple TV found awake with its room off
  (after a restart or a lost connection) goes back to sleep after 2 minutes
  unless it is used, so the next wake brings the room up as usual.
- **Careful automation.** Off until the dealer turns it on, and only for
  the one room the device is set to. A wake that Control4 caused switches
  nothing, a person's Room Off wins for 20 seconds, commands are never
  repeated, and the first reading after a start, an update or a reconnect
  never turns a room on. Every decision, done or not, is one line in the
  device's Last Action with its reason.
- **Programming.** Events (Apple TV Woke, Apple TV Slept, Turned Room On,
  Turned Room Off, Put Apple TV To Sleep, Woke Apple TV, Connection Lost,
  Pairing Needed), variables and conditionals, whether the automation is on
  or off.
- **Found by identity, not by address.** The driver is tied to the Apple
  TV's identity in its network announcements (mDNS) and confirms it
  cryptographically at every connect, so the box may change its address and
  needs no DHCP reservation. A typed address is kept only as a fallback for
  networks that block multicast.
- **Paired once**, with the PIN the Apple TV shows; the pairing keys are
  kept in the driver's encrypted storage on the controller, never in a
  Composer property.
- **Local only.** The driver talks to the Apple TV over your own network,
  never through a cloud service or an Apple account; no IR, and nothing
  relies on HDMI CEC.

Volume stays where it was: the room's volume goes to the receiver or TV it
went to before this driver.

Control4 stays the source of truth: the room's sources, power and volume
are Control4's to orchestrate, and the driver behaves the way Control4's own
AV devices do.

## Status and compatibility

[`docs/status.md`](docs/status.md) is the one-page current state: what the
house runs, what this repository has built, and what is open. Every open
item is an [issue](https://github.com/corytron/c4-appletv-companion/issues);
what each release changed is in the [changelog](CHANGELOG.md).

### What you need

The [manual](src/appletv_companion/www/documentation.html), section 2, has
the details.

- A Control4 controller on **OS 3.4.1 or newer** (the driver's
  cryptography needs the lua-openssl library that controllers carry from
  OS 3.4.1), and Composer Pro. Tested on OS 3.4.3; OS 4.x has not been
  tested yet.
- An Apple TV, on Ethernet or Wi-Fi. Tested: Apple TV 4K (3rd generation)
  with tvOS 27.2.1; other models and tvOS versions have not been tested.
- On the Apple TV, **Allow Access set to Everyone on the Same Network**
  (Settings › AirPlay and HomeKit): with access limited to the people of
  the home, the Apple TV refuses to pair.
- The Apple TV on the same network segment as the controller, with
  multicast (mDNS) between them: pairing needs the Apple TV's answer. After
  pairing, a typed address is the fallback where multicast cannot reach it.
- Control4's stock Apple TV driver for the same Apple TV, kept installed,
  with its **Send Menu Tap on ON** and **Send Menu Tap/Hold on OFF** set to
  False once this driver runs (not before: until then the Menu tap is what
  wakes the box). Menu is the Apple TV's Back button: the stock driver's
  taps back out of what is playing, and a tap at Room Off can wake a box
  this driver just put to sleep, which would turn the room back on. This
  driver wakes the box itself when the room selects it.
- No internet access and no Apple account.

### Limits

- One driver device per Apple TV and room. If the same Apple TV is watched
  in another room too, a Room Off in this device's room still puts it to
  sleep unless Sleep At Room Off is switched off.
- No volume yet, and no navigation, apps, now playing or voice: those stay
  with the stock driver.
- With this driver down and the stock driver's Menu taps switched off,
  selecting the Apple TV no longer wakes it, and Room Off no longer backs
  out of playback.
- Not yet seen on hardware: OS 4.x, other Apple TV models and tvOS
  versions, the Apple TV's deep sleep and Sleep After timer, and the
  address fallback on a network that blocks multicast.
- A personal project, offered as is: there is no support obligation, and
  your Control4 dealer may not support third-party drivers. Try it on a test
  system first and keep a Composer backup.

## Download

The releases are on the
[Releases page](https://github.com/corytron/c4-appletv-companion/releases).
The newest release, marked **Latest**, is the one to install. Prereleases for
testers (below) may come before a later version.

### What a release contains

Releases are numbered `X.Y`, tagged `vX.Y` and named; each release's notes
open with what its name means. Every release is built and attached by the
repository's Release workflow
([`release.yml`](.github/workflows/release.yml)) from `main`, never by hand,
and carries the driver and four more files:

- `appletv_companion.c4z`: the driver.
- `SHA256SUMS.txt`: the package's checksum.
- `manifest.json`: what was built: `tag` and `version`, `build`, `commit`,
  `built_at`, `dev` (`false` in a release), and the package's `sha256` and
  size.
- `attestations.sigstore.json`: the Sigstore bundle of the build provenance
  the Release workflow signed for the package.
- `appletv-drivers.intoto.jsonl`: the same provenance as in-toto JSON lines.

The **build number** is the integer the driver shows as **Driver Version**
in Composer once installed (Control4 needs an integer there); the release
notes and `manifest.json` name it. A version can be published again as a
newer build: the Release workflow then moves the tag `vX.Y` and replaces the
files, and Driver Version tells the builds apart.

### Verify a download

In the folder that holds the downloaded files, with GitHub CLI 2.102.0 or
newer:

```sh
sha256sum -c SHA256SUMS.txt
gh attestation verify appletv_companion.c4z --repo corytron/c4-appletv-companion \
  --signer-workflow corytron/c4-appletv-companion/.github/workflows/release.yml
```

The first command checks the file against its checksum; the second confirms
that the package was built and signed by this repository's Release workflow,
and fails otherwise. Add `--source-digest` with the `commit` from
`manifest.json` to confirm the commit as well, or
`--bundle attestations.sigstore.json` to check against the attached bundle
instead of the copy on GitHub. Older GitHub CLI versions match
`--signer-workflow` only as a prefix (advisory GHSA-wjmr-j3rp-mh2g). A
package that fails either check was not built by the Release workflow: do
not install it, and report it ([SECURITY.md](SECURITY.md)).

### Prereleases

Prereleases for testers (`X.Y-beta.N`) are on the same Releases page,
marked **Pre-release**, and come before the version they test. They are
never **Latest** and their tags never move. Their notes say how to install
one, how to go back (to the latest release; the manual's "Removing the
companion" lists how to remove the driver entirely), and how to report with the
[Beta feedback form](https://github.com/corytron/c4-appletv-companion/issues/new?template=beta-feedback.yml).

## Install in Composer Pro

The driver's **Documentation** tab in Composer
([`src/appletv_companion/www/documentation.html`](src/appletv_companion/www/documentation.html))
is the owner's manual; its section 3 has every step. In short:

1. Install the package through **Driver > Add or Update Driver or Agent...**.
2. Add **Apple TV Power Companion** in the Apple TV's room, beside the stock Apple
   TV driver's device, which stays as it is.
3. Pick the Apple TV in **Apple TV Box**, run the action **Pair With Apple
   TV**, and type the PIN the TV shows into **Pairing PIN**.
4. Check **Room**, and pick the stock driver's device in **Apple TV
   Source**.
5. Set the stock driver's **Send Menu Tap on ON** and **Send Menu Tap/Hold
   on OFF** to False.
6. Set **Room Automation** to On (it is Off until then).

### Updating

An update goes **in place** onto the existing device through the same
**Add or Update Driver or Agent...** menu. **Never delete and re-add the
device:** its pairing with the Apple TV, its settings and every programming
line that names it go with it.

If Composer asks **Restart Director?**, the new build changes the driver's
capabilities. Answer Yes, then **reboot the controller from System Manager**
(Tools > System Manager): the new code loads only with the reboot, and until
then the device keeps the old Driver Version. The release notes say when a
release needs this. Builds that change only Lua or connections take effect
at once.

## Use it

Once Room Automation is on, there is nothing to do: the room follows the
Apple TV and the Apple TV follows the room. The manual says exactly when the
driver acts and when it holds back, and describes every property, action,
event, variable and conditional, every Status text and the common Last
Action texts.

## Documentation

- **In Composer.** The device's Documentation tab is the full owner's
  manual (`src/appletv_companion/www/documentation.html`); it ends with the
  full list of releases.
- **[`CHANGELOG.md`](CHANGELOG.md)**: every release and what it changed.
- **[`docs/status.md`](docs/status.md)**: what runs and what is open.
- **[`docs/`](docs/README.md)**: the design notes behind the driver: the
  contracts ([`docs/design.md`](docs/design.md) and
  [`docs/v1-design.md`](docs/v1-design.md)), the corner cases on the Apple
  TV and the Control4 side, and the research on the Companion protocol, the
  pairing cryptography and the hardware sessions.

## Help and security

### Troubleshooting

The manual's Troubleshooting chapter lists every Status text with what to
do, the reasons a pairing fails, and what the Last Action lines mean.
Questions go to
[Discussions](https://github.com/corytron/c4-appletv-companion/discussions).

### Reporting a problem

Open an issue with the
[bug report form](https://github.com/corytron/c4-appletv-companion/issues/new?template=bug_report.yml),
or the [Beta feedback form](https://github.com/corytron/c4-appletv-companion/issues/new?template=beta-feedback.yml)
for a prerelease. They ask for the **Driver Version**, the Control4 OS
version, the Apple TV's model and tvOS version, how it is set up, the texts
of the driver's status properties, and the relevant lines of the Lua output
(the device's Lua tab in Composer; **Debug Mode** On if asked, and Off
again afterwards). Replace your LAN addresses and the Apple TV's identifiers
(its device id and the UUIDs it announces) with placeholders
([CONTRIBUTING.md](CONTRIBUTING.md) lists them), and never paste pairing
credentials or an Apple ID.

### Security

Report anything security-sensitive privately, never in a public issue:
[`SECURITY.md`](SECURITY.md) says how, what counts and what is checked
automatically.

## Contributing

Bug reports and pull requests are welcome;
[CONTRIBUTING.md](CONTRIBUTING.md) says what a contribution has to respect,
lists the checks, and has the pull request checklist. Everyone taking part
follows the [code of conduct](CODE_OF_CONDUCT.md).

### Build from source

[`tools/build.sh`](tools/build.sh) packages the driver with Snap One's
public driver packager, which you clone yourself (nothing of Snap One's is
vendored here):

```sh
git clone https://github.com/snap-one/drivers-driverpackager ~/c4-tools/drivers-driverpackager
tools/build.sh          # -> build/appletv_companion.c4z and build/manifest.json
tools/build.sh --dev    # development build: dev loop, Lua command window, the dev key; never install or share it as production
```

It needs bash, a full clone of this repository (the build number is the
commit count, so a shallow clone stamps the wrong one), Python 3 and `lxml`,
which the packager imports (`python3-lxml` on Debian and Ubuntu); set
`DP3=/path/to/dp3/driverpackager.py` if the packager lives elsewhere. CI and
the Release workflow fetch the packager at commit
`16eef8beb70303606f066524cda516b2aa7ce38d`. The package carries the
`LICENSE` and `NOTICE` files. A release build leaves out the development
modules and the `DEV-ONLY` parts of `driver.xml`, and `tools/build.sh`
refuses to package one that still has them.

Lint and tests run on Lua 5.1 with `luacheck`, `busted`, `dkjson` and
lua-openssl from luarocks (the versions CI pins are in
[`.github/workflows/ci.yml`](.github/workflows/ci.yml)); the specs run the
driver against a fake DriverWorks runtime (`tests/helpers/fake_c4.lua`), a
fake network and a fake Apple TV.
[`tools/check.sh`](tools/check.sh) runs every check CI runs, on every core;
[CONTRIBUTING.md](CONTRIBUTING.md#checks) lists them and how to install
their tools.

### Repository layout

```
src/common/             the author's shared Lua modules (log, num, dispatch; devloop for development
                        builds only), staged into the package as common/; build.sh adds
                        build_version.lua, and the dev key to a development build
src/appletv_companion/  the driver: driver.lua, driver.xml, atv/ (its modules: the app's glue, the
                        room rules, the pairing store, the Companion session and pairing, mDNS and
                        the network, the codecs and the cryptography), www/ (its Documentation tab)
tests/                  busted specs (spec/), the fake DriverWorks runtime, network and Apple TV
                        (helpers/), and test vectors with invented keys (fixtures/)
tools/                  build.sh; check.sh (every check, as CI runs it) and setup-checks.sh (its
                        tools, the Python ones hash-pinned in requirements-checks.txt); parallel.py
                        (luacheck, busted and the Python tests on every core); lua_limits.py;
                        deploy.py (the house: release download and verification, the deployment
                        record, the brief) and serve_install.py; changelog.py; check_links.py and
                        check_doc_tabs.py; the dev loop (devserver.py, devctl.py); the GitHub
                        tooling (labels_sync.py, code_scanning_issue.py, gh-discussion.py); the unit
                        tests of the Python tools in tests/; the Windows session's Composer
                        automation (composer/); the pyatv prototype (proto/, development machine
                        only, never packaged)
deploy/                 house.yaml: the desired state of the author's house
docs/                   status, the contracts, edge cases, research, process notes (see docs/README.md)
.github/                the workflows (CI, Release, labels, code scanning triage,
                        Dependabot auto-merge), the labels, the release-note templates, the release
                        names and their meanings, Dependabot's settings, the issue and pull request
                        templates, CODEOWNERS
```

At the top level: [`LICENSE`](LICENSE) and [`NOTICE`](NOTICE),
[`CHANGELOG.md`](CHANGELOG.md), [`CONTRIBUTING.md`](CONTRIBUTING.md),
[`SECURITY.md`](SECURITY.md), [`CODE_OF_CONDUCT.md`](CODE_OF_CONDUCT.md),
[`CLAUDE.md`](CLAUDE.md) (the working rules of the AI sessions that
build and test the driver) and the settings of luacheck (`.luacheckrc`),
busted (`.busted`), ruff (`ruff.toml`) and gitleaks (`.gitleaks.toml`).

### How a change reaches the house

The author's house is the one installation, and it is run from the
repository ([`docs/cicd-gitops-design.md`](docs/cicd-gitops-design.md)):

1. A change is a pull request that closes an issue. Four checks must pass
   before it can merge: *Lint and test (Lua 5.1)*, *Build the .c4z
   packages*, *Tooling checks (shell, Python, XML, workflows)* and *Secrets
   and private data*; the branch must be up to date with `main` and every
   review conversation resolved. `main` takes nothing else, and the rule
   binds the maintainer too.
2. A release or prerelease is cut from `main` by the Release workflow
   (Actions ▸ Release ▸ Run workflow ▸ version, or a pushed tag on a commit
   of `main`): it lints, tests, builds, writes the notes from
   `CHANGELOG.md`, and attaches the package, the checksum, the manifest and
   the attestations described above.
3. [`deploy/house.yaml`](deploy/house.yaml) says which release and build the
   house should run (`release: none` until the first install). Changing it
   is a pull request of its own.
4. The `house` environment on the repository's
   [Environments page](https://github.com/corytron/c4-appletv-companion/deployments/house)
   records what was actually installed. A workflow compares the two and keeps
   one issue labelled `deploy` open while they differ.
5. `python3 tools/deploy.py start` downloads the release, verifies the
   checksum, the manifest and the attestations, records the deployment and
   writes a brief; the author's Windows Composer session installs the
   package from the GitHub release URL through *Add or Update Driver or
   Agent...* (the controller has no install API, so this click is never
   automatic); `python3 tools/deploy.py done` records the result, which
   closes the issue.

What the house runs is therefore read off the Environments page, not off
this file.

## License, trademarks and provenance

Licensed under the **Apache License, Version 2.0**; see [`LICENSE`](LICENSE)
and [`NOTICE`](NOTICE). The software is provided "AS IS", without warranties
or conditions of any kind. It turns rooms on and off and wakes an Apple TV
or puts it to sleep through a Control4 controller; try it on a test system
first, keep a Composer backup, and understand that your dealer may not
support third-party drivers.

Apple, Apple TV and tvOS are trademarks of Apple Inc. AirPlay and HomeKit
are trademarks of Apple Inc. as well. Control4, Composer and DriverWorks are
trademarks of Snap One, LLC. This project is not affiliated with, endorsed
by or supported by Apple or Snap One; "for Apple TV" describes
compatibility and nothing more, and no logo of Apple or Snap One is used.

How the driver speaks the Companion protocol was learned by reading
[pyatv](https://github.com/postlund/pyatv) (MIT License, Copyright (c) 2020
Pierre Ståhl), cited file by file in the design notes, and by observing the
author's own Apple TV with a small pyatv prototype on the development
machine (`tools/proto/`, never part of a package). No pyatv code is copied
here: the driver's Lua is this project's own, and [`NOTICE`](NOTICE)
credits pyatv. The pairing and the session use published standards: SRP-6a
(RFC 5054), Ed25519 (RFC 8032), X25519 (RFC 7748), HKDF (RFC 5869) and
ChaCha20-Poly1305 (RFC 8439). Nothing of Apple's (documents or software) is
included. Composer Pro and DriverWorks are licensed by Snap One to Control4
dealers; the driver is written against Snap One's DriverWorks documentation
as published on GitHub, and nothing from Snap One's SDK repositories (code,
libraries or documentation text) is included here. The shared modules in
`src/common/` are the author's own, shared with his other Control4 drivers
under the same license.

Written by Cory Fair with AI pair-programming (Anthropic's Claude, through
Claude Code; see the `Co-Authored-By` trailers in the history). The
copyright is Cory Fair's.
