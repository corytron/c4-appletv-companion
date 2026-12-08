# Control4 ⇄ Apple TV Power Companion driver
@~/projects/.c4-shared/CLAUDE.md

Control4 DriverWorks driver that runs **alongside Control4's stock Apple TV driver** and adds what it lacks: the Apple TV's real power state (Apple's Companion protocol), room logic on it (a wake brings the room's video up on the Apple TV, a sleep turns the room off) and volume through the Apple TV while it is the room's source. The stock driver keeps navigation and Halo voice. Free, open source (Apache-2.0, public `corytron/c4-appletv-companion`). Process ported from the Hue project (`~/projects/c4-hue-driver`, the reference for what this file leaves open) via the AWOL project; `docs/scaffold-design.md` records how. Replacing the stock driver is a later option, not chosen (`docs/design.md`).

## Rules specific to this repo
- Standing approval: act and report. Ask only for a real design choice or something needing Cory's hands (a PIN on the TV, the Siri Remote, a look at the screen, a controller reboot).
- This driver acts on its own (turns rooms on and off): edge cases first (`docs/edge-cases-*.md`), a loop between the stock driver and ours is a bug.
- **Control4 AV guidelines**: checklist `docs/c4-av-guidelines.md`; each contract has a "Control4 guidelines" section; departures written with reason.
- Companion pushes power changes; the liveness check every 15 s while awake is Cory's choice (Q16). No IR for anything the network can do.
- No long test waits (about a minute at most), no overnight connections to the box. Hands-on tests: one ask, wait for done, next. Tests that change the Apple TV or the room run only when Cory has said the room is free, and restore the state they found.
- Never invent Companion messages: verify against pyatv's source (file and function) or a capture. pyatv (MIT) is read and cited, NOTICE credits it; it runs only on this VM (`.venv/`, `tools/proto/requirements.txt`) as a prototype, never a house dependency.
- Private data (public repo): no LAN addresses, MACs, Apple TV identifiers (`rpMRtID`, AirPlay `deviceid`/`psi`), C4 device ids, room or project names, pairing keys, Apple IDs in any tracked file, issue, PR, commit or Discussion. Placeholders in `docs/scaffold-design.md` §2. Private notes, captures, credentials in `local/` (gitignored; the `secrets` check fails if tracked); the starting brief is `local/handoff-2026-12-04.md`. A leak in a PR stays in history.
- Composer files on the Windows VM live in `C:\c4-appletv\`. Controller OS 3.4.x, must also work on 4.x; lua-openssl (`require 'openssl'`) from OS 3.4.1. House Apple TV facts: `docs/research/hardware-2026-12-04.md`; Cory's decisions `docs/design.md` §4.
- Apple's protocols are unofficial: documents say what was learned and from where.

## Commands
- `tools/setup-checks.sh` once, then `tools/check.sh` before every commit (CI's four jobs; `--strict`, `--only <name>...`). Alone: `luacheck src tests tools`, `busted tests`, `python3 tools/check_links.py`. `JOBS=N` caps parallelism; anything talking to the Apple TV or GitHub stays serial.
- `tools/build.sh` → `build/appletv_companion.c4z`; `--dev` adds the dev loop (never production, never hand out).
- Dev loop: `tools/devserver.py` (8083), `tools/devctl.py status|run|set|reload|wait|log|pin|unpin`, `docs/dev-loop.md`. Key `~/.config/c4-appletv-companion/devkey`: never print or commit.
- Prototype (VM only): `.venv/bin/python -I tools/proto/scan.py|pair.py|monitor.py`; output under `local/`.
- Deploy (`docs/cicd-gitops-design.md`): house runs a GitHub release; PR sets `deploy/house.yaml`; `python3 tools/deploy.py start|done|failed|status|record`; off-tool installs via `python3 -I tools/serve_install.py <packages>` (8096) then `deploy.py record --no-manifest`.
- Board: 5 "Apple TV companion" (`gh project item-add 5 --owner corytron --url <issue>`; add the code-scanning triage issue by hand). Scanning API: `gh api "repos/corytron/c4-appletv-companion/code-scanning/alerts?state=open"`.
- State: `docs/status.md`. Index: `docs/README.md`. Contract `docs/design.md`, scaffold `docs/scaffold-design.md`, `docs/edge-cases-*.md`, `docs/research/`.

Layout: `src/appletv_companion/` (driver.lua, driver.xml, atv/, www/), `src/common/`, `tests/`, `tools/` (incl. proto/), `deploy/`, `docs/`, `local/`.
