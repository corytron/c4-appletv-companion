# Security policy

This is a personal project for one Control4 home, offered as is under the
Apache License 2.0. Security reports are welcome all the same and are
handled in good faith, on a best-effort basis.

## Supported versions

**None yet: there is no release** (2026-12-04). Once there is, only the
**latest release** on the
[Releases page](https://github.com/corytron/c4-appletv-companion/releases)
is supported: the `appletv_companion.c4z` attached to it, identified by the
build number it shows as **Driver Version** in Composer. Older builds get no
fixes; update in place through Composer's *Add or Update Driver or Agent...*
([README, Updating](README.md#updating)). Prereleases for testers
(`X.Y-beta.N`) are not supported versions: what you find in one goes to its
Beta feedback form, or, when it is security-sensitive, privately as below.
Development builds (`tools/build.sh --dev`) are for the developer's own test
system, carry the developer's dev-loop key, and are never supported as a
production driver; their Driver Version reads the build number followed by
`-dev`, so one can be told from the release of the same number.

## Reporting a vulnerability

Please do not open a public issue for anything security-sensitive. Use
GitHub's private vulnerability reporting on this repository (**Security >
Report a vulnerability**, or
<https://github.com/corytron/c4-appletv-companion/security/advisories/new>).
If that is not available to you, contact the author privately through his
GitHub profile, [@corytron](https://github.com/corytron), instead of
posting details anywhere public.

Include the build number (Driver Version), the Control4 OS version, the
Apple TV's model and tvOS version, what you found and how to reproduce it.
Replace your LAN addresses and the Apple TV's identifiers with the
placeholders ([CONTRIBUTING.md](CONTRIBUTING.md) lists them). Never send
pairing credentials (the keys and ids a pairing stores), from this driver,
pyatv or anything else: whoever holds them can control the Apple TV.

## The threat model

The v1 contract ([`docs/design.md`](docs/design.md), a draft until the
hardware tests have run) settles what the driver sends and accepts; this
section is rewritten when it does. What is known already, from the research
that set the project up and from a first session with the author's own
Apple TV, is what the Apple TV itself offers and what the driver is meant
to do with it.

### What the Apple TV offers

Unlike most devices a Control4 driver talks to, the Apple TV protects its
Companion protocol itself:

- **Pairing.** A client pairs once: the Apple TV shows a PIN on the TV, the
  client proves it knows the PIN (SRP-6a), and both sides exchange
  long-term Ed25519 keys. The driver keeps its pairing keys; the Apple TV
  keeps its own. Pairing always needs someone who can read the PIN on the
  screen, and the driver starts it only on a click.
- **Every connection after that** is verified on both sides with those keys
  (an X25519 exchange signed with Ed25519) and then encrypted and
  authenticated (ChaCha20-Poly1305), so someone on the network can neither
  read the session nor inject into it without the keys.
- **Allow Access.** The Apple TV accepts a pairing only when its Allow
  Access setting (Settings › AirPlay and HomeKit) is Everyone on the Same
  Network, which this driver needs. That setting is the Apple TV's own and
  also decides who may AirPlay to it and ask it to pair: with it, anyone on
  the network can put a PIN request on the screen, though no one can pair
  without reading the PIN. Weigh that before you change it.
- **Discovery is not authenticated.** The Apple TV announces itself over
  mDNS, which anyone on the network can imitate. The driver uses those
  announcements only to find an address: the box's identity is proved by
  the verification above, never by what an announcement says.

So whoever holds a pairing's keys can do with the Apple TV whatever the
Companion protocol allows (wake it, put it to sleep, send it remote keys,
change the volume it passes on); without them, someone on your network can
do only what the Apple TV allows anyone on the network, which is the Apple
TV's own threat model, not this driver's.

### What counts already

- **The pairing credentials.** A release build is meant to keep them only
  in the driver's encrypted persistent storage on the controller, never in
  a Composer property, and never to show them back: not in the Lua output
  (Debug Mode On included), not in a status line or an error text. Any way
  to read them out of a release build, or to make it pair, re-pair or
  replace its pairing without a click, is a vulnerability.
- **What the driver talks to.** A release build is meant to talk to the
  paired Apple TV and nowhere else: mDNS queries on the controller's own
  network segment (the multicast group 224.0.0.251, port 5353) and their
  answers, and one Companion connection to the address where the box's
  identity was found, or to the address the dealer typed as a fallback.
  Before the box has proved it holds the key stored at pairing, the driver
  is meant to send nothing but the first message of the verification.
  Nothing goes to Apple, to a cloud service or anywhere on the internet.
  Once the v1 contract names the hosts, ports and messages, a way to make a
  release build talk to anything else, send more before the box is
  verified, or open a port on the controller that the contract does not
  name counts.
- **What the driver does to rooms and to the box.** It turns rooms on and
  off and wakes the Apple TV or puts it to sleep, only in the rooms the
  dealer listed and only by the contract's rules. A way to make it act on a
  room it was not given, switch a room away from another source, act on
  something other than the paired box's own pushed state, or repeat a
  command in a loop (with the stock Apple TV driver or anything else)
  counts.
- **What the driver accepts from the network.** Anything on the local
  network can answer an mDNS query, and anything at the box's address can
  answer a connection. What the driver takes in is to be bounded before it
  is used (lengths, nesting, numbers) and cleaned before it reaches a
  Composer row or the log, so that an answer cannot forge a log line; a
  frame that fails authentication ends the connection. A crafted
  announcement or frame that crashes or hangs the driver, makes it trust an
  unverified box, or that it lets through unbounded, counts.
- **What reaches the driver from inside Control4.** Control4 does not tell
  a driver which driver sent it a command, so any driver in the same
  project, or programming, can send the device commands, and the driver
  cannot authenticate them. The controller, and whoever can change its
  project in Composer, are inside the trust boundary. Composer's actions
  run only when they arrive as Composer sends them (`LUA_ACTION`); a bare
  command of the same name runs nothing. No command may read out the
  pairing credentials or make the driver send a message of the caller's
  choosing to the Apple TV.
- **The development loop.** Development builds (`--dev`) fetch driver code
  from a developer's machine (`tools/devserver.py`, port 8083, plain HTTP on
  the LAN) and run actions queued with `tools/devctl.py`. The controller
  acts only on bundles and command lists signed with HMAC-SHA256 under the
  developer's dev key, which never crosses the wire, and the server's admin
  token is new at every start; but each development package carries the
  key, so a development package is never handed to anyone and never
  installed as the production driver. A development or test package is
  served to the controller only for the one download of its install, from a
  temporary folder under a random path (`tools/serve_install.py`). A
  release build carries none of it: not the dev-loop module, the key, the
  development commands or the development-only parts of `driver.xml`, and
  `tools/build.sh` refuses to package a release build that still has one,
  or a call that opens Composer's Lua command window; a release build
  locks that window when it starts (`C4:AllowExecute(false)`), since
  Director leaves it open otherwise. A released package that carries any
  of it, a release build whose Lua command window runs code, or a way to
  make a release build fetch or run code from the network is a
  vulnerability.
- **Private data leaving the house.** The Apple TV's addresses and
  identifiers and the pairing credentials are the owner's. The project's
  own tooling refuses LAN addresses, MAC addresses, e-mail addresses and
  passwords written beside their name in what it posts to GitHub
  (`tools/gh-discussion.py`, `tools/deploy.py`), the screenshot tooling in
  what it lets out of the Windows machine (`tools/composer/Shots.ps1`), and
  the `secrets` check in the repository. A way past any of them counts.
- **The release packages.** A package attached to a release that was not
  built and attested by the Release workflow from `main`, or a way to make
  that workflow build from anything else, counts.

Not covered here: Control4 OS, Composer Pro, Director and Control4's stock
Apple TV driver belong to Snap One; the Apple TV, tvOS and the Companion
protocol to Apple; pyatv, which the prototype on the development machine
uses, to its own project. Report problems in them there.

## What is checked automatically

Set up with the repository on 2026-12-04; [`docs/status.md`](docs/status.md)
says which of it is switched on today.

- **Secrets and private data.** Every pull request and every push to `main`
  runs `gitleaks` with the repository's rules (`.gitleaks.toml`) over the
  working tree and the git history of the commit under test; locally,
  `tools/check.sh` runs the same rules over the tree and the history of
  every local branch and tag, and fails if git tracks anything under
  `local/`, where the author keeps his private notes, captures and pairing
  credentials. A real key, token, private key, LAN address, MAC address,
  Apple TV identity or device id, pairing key, e-mail address, or password
  or serial number written beside its name fails it. GitHub's secret
  scanning and push protection are on as well.
- **The Documentation tab.** Composer shows the driver's Documentation tab
  in a web view, so the `doc-tabs` check (in `tools/check.sh` and CI's
  tooling job) refuses a script, a frame, an embedded object, an `on…=`
  attribute, or a source or stylesheet that is not a relative path in it.
- **Code scanning.** GitHub's CodeQL default setup scans the Python tooling
  and the workflows on every pull request, every push to `main` and weekly,
  and OpenSSF Scorecard's findings land beside them on the Security tab.
  After each push to `main` the code scanning triage workflow waits for the
  scans of that commit and keeps one issue labelled `security`, *Code
  scanning: N open alert(s) on main*: opened when alerts appear, updated
  when the set changes, closed when none remain. It never dismisses an
  alert: the maintainer fixes each through a pull request or dismisses it
  with its reason, and checks secret scanning alerts separately, since the
  workflow's token cannot read them. CodeQL has no Lua support: the driver
  is covered by luacheck and the busted specs.
- **Pinned dependencies.** Every GitHub Action in the workflows is pinned to
  a full commit SHA. Dependabot proposes updates once a week, grouped, no
  sooner than 7 days after an upstream release (its cooldown; security
  updates are not delayed), and Dependabot security updates are on. Action
  updates merge on their own once the four required checks pass; updates of
  the Python check tools, pinned with the sha256 of every file in
  `tools/requirements-checks.txt`, are reviewed by hand. Snap One's packager
  and the luarocks tools are pinned in the workflows (a commit, exact
  versions) and moved by hand after reading their changes.
- **OpenSSF Scorecard** rates the repository's practices (pinned actions,
  branch protection, token permissions, signed releases) on every push to
  `main`, when branch protection changes, and weekly:
  <https://scorecard.dev/viewer/?uri=github.com/corytron/c4-appletv-companion>.
- **Build provenance.** The Release workflow checks the tag, lints and tests
  in one job, and builds the package from a clean checkout in another,
  which installs none of the lint and test tools; all of them have
  read-only access. A last job, which runs no third-party code, compares
  every packaged file with the commit it was built from, then signs one
  build-provenance attestation for the package; the bundle is also attached
  to the release as `attestations.sigstore.json`, and its in-toto envelope
  as `appletv-drivers.intoto.jsonl`. Verify a download with

  ```sh
  gh attestation verify appletv_companion.c4z --repo corytron/c4-appletv-companion \
    --signer-workflow corytron/c4-appletv-companion/.github/workflows/release.yml \
    --source-digest <commit> --signer-digest <commit> --deny-self-hosted-runners
  ```

  where `<commit>` is the `commit` from the release's `manifest.json`, and
  check the checksum against `SHA256SUMS.txt`. The two digests tie the
  package to the commit it was built from and to that commit's own Release
  workflow. Use GitHub CLI 2.102.0 or newer: `--signer-workflow` is what
  makes the Release workflow the only accepted signer, and older versions
  either lack it or match only the start of the workflow's path
  (GHSA-wjmr-j3rp-mh2g). `tools/deploy.py start` runs the same check before
  an install on the author's house, checks that the tag's commit is on
  `main`, and refuses a package that fails any of it. A package that fails
  either check was not built by this repository's Release workflow: do not
  install it, and report it.

## What to expect

A personal project: no service level, no bounty. The author reads reports
as soon as he can, confirms receipt, and fixes a confirmed problem in a new
build on the Releases page, with a release note saying what changed. You are
credited there if you want to be. Please allow a reasonable time before
publishing details.
