# Contributing

This is a personal project for one Control4 home, offered as is: there is no
roadmap and no support obligation. Bug reports and pull requests are welcome
all the same. This page says what a contribution has to respect and how it
reaches `main`; the [README](README.md) says what the driver is meant to do
and how it is built.

## License of contributions

Contributions are accepted under the Apache License 2.0 (License §5, inbound
= outbound): by submitting a pull request you agree that your contribution is
licensed under the same terms as the project, without any additional terms or
conditions. No contributor agreement is needed. Signing off your commits
(`git commit -s`, the Developer Certificate of Origin) is welcome but
optional.

## What never goes into the repository

- **Code or text from Snap One.** Nothing from `drivers-common-public`,
  `drivers-template-code-public`, `drivers-driverpackager` or the DriverWorks
  documentation (API, Fundamentals, proxy references): their license keeps them
  confidential and assigns derivative works to Snap One. Cite a documentation
  file by name when you rely on it; do not quote it, and re-implement rather
  than vendor. The packager is cloned separately by whoever builds.
- **pyatv's source.** [pyatv](https://github.com/postlund/pyatv) (MIT) is
  where this project learned how the Companion protocol works. Read it for
  behaviour and cite it (file and function); never copy its code into the
  repository or the driver. The Lua written from that reading is this
  project's own, and [`NOTICE`](NOTICE) credits pyatv. pyatv itself runs
  only in the prototype under `tools/proto/`, on the development machine.
- **Apple's material.** No text, pictures, documentation or software of
  Apple, and nothing extracted from tvOS or from another Apple product.
  Facts about the Apple TV (a message, an answer, a setting, a timing) are
  fine in your own words, with the source they come from: a pyatv file and
  function, a published standard by number and section, or a capture of
  your own Apple TV reduced to placeholders.
- **Private data.** Never a real LAN address (nor the house's public
  address), MAC address (with or without separators), Apple TV identifier
  (its device id, and the UUIDs it announces as `rpMRtID`, `psi` or `pi`),
  pairing credential (the keys and ids a pairing stores: ltpk, ltsk, client
  id, or pyatv's credentials string), Apple ID, e-mail address, serial
  number, room or project name, key, token or certificate, and no screenshot
  of a real project. Captures and logs of a box count too: an mDNS answer
  carries its addresses and identity, and a pairing or session exchange its
  identifiers, so reduce them to placeholders before they go anywhere. Use
  only these placeholders, in code, tests and documents, the manual and the
  README included:

  | What | Placeholder |
  | --- | --- |
  | Apple TV IP address | `10.0.2.180` (a second box `10.0.2.181`) |
  | Controller IP address | `10.0.2.10` |
  | Development machine (the VM) | `192.0.2.7` |
  | Windows machine (Composer) | `192.0.2.8` |
  | Apple TV identity (`rpMRtID`, AirPlay `psi`, `pi`) | `00000000-0000-4000-8000-0000000000A1` |
  | Apple TV device id (AirPlay `deviceid`, shaped like a MAC address) | `00:00:5E:00:53:A1` (the RFC 7042 documentation range) |
  | Pairing material (ltpk, ltsk, client id) | `TEST-KEY-NOT-REAL`, or the published test vectors of RFC 8032 (Ed25519) and RFC 7748 (X25519) |
  | Control4 device ids | the stock Apple TV driver 9001, its media player proxy 9002, this driver 9010, a room 9100 |
  | Room names | "Room A", "Room B", "Room C" |

  Any other example address comes from the RFC 5737 ranges (`192.0.2.0/24`,
  `198.51.100.0/24`, `203.0.113.0/24`), any example e-mail address from the
  documentation domains (`example.com`, `example.net`, `example.org`).
  Screenshots show no house: invented names, or the house's own texts
  painted over (`tools/composer/Shots.ps1`). The owner's own notes, captures
  and pairing credentials live in `local/`, which git ignores; nothing there
  is ever committed. These rules are enforced: the `secrets` check runs
  `gitleaks` with the repository's rules (`.gitleaks.toml`) over the working
  tree and the git history (in CI, the history of the commit under test, on
  every pull request and push to `main`; locally in `tools/check.sh`, the
  history of every branch and tag you have), and fails if git tracks
  anything under `local/`. The rules let the placeholders, the published
  test vectors and a few textbook examples through (`.gitleaks.toml` lists
  them); other addresses, a MAC address outside the documentation range, an
  Apple TV identity or device id that is not a placeholder, a pairing key
  written beside the word that names it or in pyatv's credentials form, a
  password or serial number written beside the word that names it, a real
  e-mail address and anything that looks like a key, a token or a private
  key fail the check. A test that must show what a refused value looks like
  builds it when it runs, so no such value is a literal in the source. The
  tools that post to GitHub (`tools/gh-discussion.py`, `tools/deploy.py`)
  refuse the same kinds of data, and GitHub's secret scanning with push
  protection is on as well.
- **Logos, badges or trade dress** of Apple or Snap One, and any wording
  that suggests affiliation, certification or endorsement. "For Apple TV"
  and "speaks Apple's Companion protocol" describe compatibility and are the
  phrasings to use.

## Conventions

- **Lua 5.1.** The controller runs the driver under LuaJIT with Lua 5.1
  semantics: no 5.2+ features, no C modules, and no `require` of anything
  that is neither packaged in the driver nor part of the controller's
  documented Lua environment (lua-openssl, from OS 3.4.1, only where a
  self-test on the controller has passed). Only documented DriverWorks
  APIs; when a call's behaviour is uncertain, say in the PR what you
  verified on a controller and what you assumed, naming the documentation
  file.
- **The Apple TV's interface.** Only messages and answers with a source:
  pyatv's source (file and function) or a capture from a box (date, model,
  tvOS version). The design notes ([`docs/design.md`](docs/design.md) and
  the research under `docs/research/`) mark each claim verified or
  inferred; never invent a Companion message or an answer. Reaching for a
  sleeping Apple TV can wake it, and with HDMI CEC on the TV and the
  receiver with it, so nothing connects to a box last seen asleep on a
  timer, and pairing, which puts a PIN on the screen, is always a click.
- **Style.** Tabs for indentation, lines of at most 120 characters,
  `luacheck src tests tools` clean (the rules are in `.luacheckrc`, including
  the list of DriverWorks entry points the driver defines).
- **Tests.** `busted` specs in `tests/spec/*_spec.lua`, in the style of the
  existing ones, run the driver against the fake DriverWorks runtime in
  `tests/helpers/fake_c4.lua` (add a method there when the driver starts
  using a new documented API, mirroring the real colon-call signature) and
  against invented Apple TV messages under `tests/fixtures/`, with every
  identifier a placeholder and every key invented or a published test
  vector. Every change of behaviour comes with a spec; `busted tests` stays
  green.
- **One build for every package.** `tools/build.sh` builds one package per
  `src/*/driver.xml` (one today, `appletv_companion.c4z`), stages
  `src/common/` into it as `common/` (release builds without the
  development modules) and stamps every package with the same build number
  (the commit count).
- **A package's identity and frame never change.** Once any device of a
  package exists, its file name, its proxy and its connections, events,
  commands, variables and LIST items stay as they are (additions only). A
  change of proxy needs a new package with its own file name and `<name>`,
  and a device moves to it by a written cutover, never by an update. Never
  declare `<replaces>`.
- **Texts users read.** Property texts and status lines are part of the
  contract: the manual (`src/appletv_companion/www/documentation.html`, the
  driver's Documentation tab) quotes them. A change to one changes the
  manual too, and `docs/status.md` records what now runs.
- **Automation needs a contract first.** Anything that acts on its own over
  the life of the system (turning a room on or off, waking or sleeping the
  Apple TV, finding it on the network, pairing, creating or removing
  devices) starts with the lifecycle corner cases on both sides, written up
  under `docs/` with a decision per case: automatic, offered, or forbidden
  without a click. Automation that makes a later manual fix harder is
  wrong, and a loop between the stock Apple TV driver and this one is a
  bug.
- **Control4 is the source of truth.** Automations live in Control4
  programming. Control4 orchestrates the room's sources, power and volume,
  and nothing relies on HDMI CEC.
- **The driver behaves like Control4's own AV devices.** It follows
  Control4's published guidance for the proxies, rooms and user interface
  it touches (the checklist is `docs/c4-av-guidelines.md`). A departure is
  allowed only where the Apple TV cannot do what Control4 expects, and is
  written down with its reason.
- **Local network only, no IR, little polling.** No cloud endpoint, update
  check or internet lookup, not even as a fallback or behind a switch;
  nothing by IR that the network can do. The Apple TV pushes its changes,
  so the driver polls only where no event exists, at the slowest cadence
  that works, and the contract says why.
- **Tooling.** Python under `tools/` is 3.12 or newer, standard library
  only, `ruff` clean under `ruff.toml` (`ruff check tools` and `ruff format
  --check tools`), with `unittest` tests under `tools/tests/`. The one
  exception is the pyatv prototype in `tools/proto/`: it runs only on the
  development machine, in its own virtual environment
  (`tools/proto/requirements.txt`), is linted like every other tool, and
  nothing in the checks or in CI imports it. A new tool is written to use
  every core from the start, with the same verdict and output as a serial
  run (`JOBS`, under [Checks](#checks)). Shell scripts are bash with
  `set -euo pipefail` and `shellcheck -S style` clean. The Windows
  session's PowerShell under `tools/composer/` passes PSScriptAnalyzer at
  severity Error and stays ASCII only (Windows PowerShell 5.1 reads a file
  without a byte order mark as ANSI). Workflows pass `actionlint` and
  `zizmor`: every action pinned to a full commit SHA with the version in a
  trailing comment, every job with `timeout-minutes` and the least
  `permissions:` it needs.
- **Commits.** Small, working steps with clear messages; one branch and one
  pull request per feature, linked to its issue (`Closes #N` in the pull
  request; the checklist below says when an issue comes first).

## Checks

One script runs every check, the same way on your machine and in CI:

```sh
tools/setup-checks.sh   # once: ruff, zizmor, shellcheck, actionlint and gitleaks into ~/.local/bin, without sudo
tools/check.sh          # before a pull request
```

`tools/setup-checks.sh` takes no options. It needs `python3 -m pip` and
`curl`, installs shellcheck only when none is on `PATH`, and downloads
actionlint and gitleaks for Linux x86_64 only. The other tools come from
elsewhere: `luacheck`, `busted` and `dkjson` from luarocks for Lua 5.1 (the
versions CI pins are in `.github/workflows/ci.yml`), and `pwsh` with
PSScriptAnalyzer for the `powershell` check.

| Check | What it runs | What it covers |
| --- | --- | --- |
| `lua-lint` | `luacheck src tests tools` (through `tools/parallel.py luacheck`) | the driver and the specs |
| `lua-test` | `busted tests` (through `tools/parallel.py busted`) | the specs, against the fake DriverWorks runtime |
| `lua-limits` | `python3 tools/lua_limits.py` (with `luac5.1`) | no function under `src/` above 180 locals or 50 upvalues, well inside Lua 5.1's limits |
| `shell` | `shellcheck -S style tools/*.sh` | the shell scripts |
| `python-lint` | `ruff check tools`, `ruff format --check tools` | the Python tooling, the pyatv prototype included |
| `python-test` | `python3 -B -m unittest discover -s tools/tests` (through `tools/parallel.py unittest`) | the tooling's unit tests |
| `xml` | an `xml.etree` parse | every `src/*/driver.xml` is well-formed |
| `powershell` | `Invoke-ScriptAnalyzer -Path tools/composer -Recurse -Severity Error` in `pwsh` | `tools/composer/`; skipped without `pwsh` |
| `workflows` | `actionlint`, `zizmor --min-severity medium .github/workflows` | `.github/workflows/` |
| `secrets` | `gitleaks dir`, `gitleaks git` with `.gitleaks.toml`, and a look at what git tracks under `local/` | the working tree, then the history: of every local branch and tag on your machine, of the commit under test in CI; fails if git tracks anything under `local/` |
| `house` | `python3 tools/deploy.py validate` | `deploy/house.yaml`, the house's desired state |
| `changelog` | `python3 tools/changelog.py check` | `CHANGELOG.md`'s format, and a name and its meaning for every version (`.github/codenames.json`, `.github/codename-notes.json`) |
| `links` | `python3 tools/check_links.py` | every link in every Markdown file and in the Documentation tab resolves |
| `doc-tabs` | `python3 tools/check_doc_tabs.py` | nothing in the Documentation tab runs or fetches anything from outside the package |

The checks run at the same time and report in the order of the table;
`tools/parallel.py` runs luacheck, busted and the Python tests as one
process per file (luacheck in shards of files) on every core and prints what
a serial run prints. `JOBS=N` caps how many processes run at once (default:
the number of cores); `JOBS=1` runs everything one at a time.
`tools/check.sh --only <name>...` runs a selection, `--help` lists the
names. A check whose tool is not installed is reported as `skip` and does
not fail the run; CI runs the same script with `--strict`, where a skip is a
failure, in four jobs whose names are the required checks on `main`: *Lint
and test (Lua 5.1)* (`lua-lint`, `lua-test`, `lua-limits`), *Build the .c4z
packages* (beside the Lua job: `tools/build.sh`, then a check that every
package carries `LICENSE` and `NOTICE` and that `build/manifest.json`
describes them), *Tooling checks (shell, Python, XML, workflows)* (`shell`,
`python-lint`, `python-test`, `xml`, `powershell`, `workflows`, `house`,
`changelog`, `links`, `doc-tabs`) and *Secrets and private data*
(`secrets`). The project has no end-to-end harness yet, so there is no
`e2e` check. Without `pwsh`, run `--strict` with `--only` and every other
name. The tool versions are pinned with their sha256: actionlint and
gitleaks in `tools/setup-checks.sh`, which verifies what it downloads, and
ruff, zizmor and shellcheck-py in `tools/requirements-checks.txt`, which pip
enforces (`--require-hashes`).

## Pull request checklist

- For anything bigger than a typo, an issue comes first; the pull request
  says `Closes #N`.
- `tools/check.sh` passes (CI runs the same checks with `--strict`) and
  `tools/build.sh` builds `appletv_companion.c4z`.
- The manual (`src/appletv_companion/www/documentation.html`) and
  `docs/status.md` are updated if behaviour or a text changed.
- A change to what the driver does, or to what its documentation says, adds
  a line under `## Unreleased` in `CHANGELOG.md`, written for owners and
  dealers, with the issue number
  ([`docs/changelog-design.md`](docs/changelog-design.md)); the Release
  workflow writes the release notes from it.
- A new document: if visitors of the project page would find it useful, the
  README links it; a design note, contract or research note goes in
  [`docs/README.md`](docs/README.md).
- A change to the `driver.xml` `<capabilities>` block is called out in the
  PR description: installing it makes Composer ask "Restart Director?", and
  users must reboot their controller from System Manager before it loads.
- No private data: the `secrets` check runs gitleaks, but grep for your own
  addresses, MAC addresses, Apple TV identifiers and pairing credentials
  before pushing all the same; the rules are above.
- Say whether you ran it on a controller, and with which Control4 OS and
  which Apple TV model and tvOS version; an untested change is fine if it
  says so.

## Labels and merging

Issues and pull requests carry the labels in `.github/labels.json`, which a
workflow keeps in sync (it creates and updates labels and never deletes
one): among them `apple-api` for the Apple TV's protocols (Companion, mDNS,
pairing), `composer` for what Composer and Director do, `hardware` for what
needs the controller, the Apple TV, the TV or receiver, or a phone to close,
`research` for read-only research that ends in a note under `docs/`, and
`question` for a decision the maintainer has to make. The issue forms set
`bug`, `enhancement` or `beta-feedback`; the maintainer adds the rest.
Three labels belong to automation: `deploy` marks the one issue the drift
workflow keeps open while `deploy/house.yaml` and the recorded deployment
differ, `security` also marks the one code scanning issue the triage
workflow keeps ([SECURITY.md](SECURITY.md)), and `dependencies` marks
Dependabot's pull requests. Labels sort issues and pull requests only: the
release notes are written from `CHANGELOG.md`.

A pull request is merged by the maintainer once the four checks are green,
the branch is up to date with `main`, every review conversation is resolved
and the review is done; branch protection holds the maintainer to the same
rules. The one exception is Dependabot's weekly update of the pinned
actions, proposed no sooner than seven days after an upstream release
(security updates come at once), which merges on its own when the checks
pass. Its weekly update of the Python check tools in
`tools/requirements-checks.txt` is reviewed like any other pull request, and
nothing else is auto-merged.

## Reporting a problem

Open a GitHub issue with the bug report form, or the Beta feedback form for
a prerelease; each asks for what is needed (Driver Version, Control4 OS
version, the Apple TV's model and tvOS version, how it is set up, the
property texts, the Lua output), with your addresses and the Apple TV's
identifiers replaced by the placeholders above and no pairing credentials.
Questions go to
[Discussions](https://github.com/corytron/c4-appletv-companion/discussions).
For something security-sensitive, use GitHub's private vulnerability
reporting on this repository ([SECURITY.md](SECURITY.md)) instead of opening
a public issue. Everyone taking part follows the
[code of conduct](CODE_OF_CONDUCT.md).
