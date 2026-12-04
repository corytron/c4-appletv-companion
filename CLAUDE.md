# Control4 ⇄ Apple TV companion driver

A Control4 DriverWorks driver that runs **alongside Control4's stock Apple TV driver** and adds what the stock one lacks: the Apple TV's real power state, read from the box itself over Apple's Companion protocol, and room logic built on it (wake brings the room's video up on the Apple TV, sleep turns the room off). The stock driver keeps navigation and Halo voice. Personal project for one home, in the **private** GitHub repository `corytron/c4-appletv-companion` (owner, 2026-12-04). Its process is copied from the owner's Hue project (`~/projects/c4-hue-driver`, `corytron/c4-hue-driver`) and the AWOL projector project (`~/projects/c4-awolvision-driver`); they are the reference for anything this file does not settle. Replacing the stock driver entirely is a later option, not chosen (`docs/design.md`, "Later").

The starting brief is `local/handoff-2026-12-04.md` (private: house device ids). Read it first.

## How I want you to work

- **Plan first, then build.** Explore, state the approach and the files you'll touch. **Standing approval (carried over from the Hue project): I approve everything, every time** — plans, installs, Director restarts, Composer changes, deletes, merges. Don't ask me to confirm; do it and report. Ask only when a real design choice needs my answer or something needs my hands (the PIN on the TV, the Siri Remote, a look at the screen, a controller reboot from System Manager).
- **Edge cases before automation.** This driver acts on its own (it turns rooms on and off), so before designing it, research agents enumerate the lifecycle corner cases on both sides (Apple TV: woken, slept, screensaver, deep sleep, rebooted, tvOS updated, re-paired or pairing removed, new address, replaced, Wi-Fi vs Ethernet; Control4: room already on another source, room off, Director restart, driver update, the stock driver's own Menu tap waking the box, programming that also switches the room) and decide per case what is automatic, what is only offered, and what is forbidden. Findings go into `docs/edge-cases-*.md` and the contract under `docs/` before any code. Automation that makes a later manual fix harder is wrong; a loop between the stock driver and ours is a bug.
- **Control4 is the source of truth** for automations: nothing relies on HDMI CEC. The driver behaves the way Control4's own AV devices do and follows Control4's published proxy and room guidance; departures are written down with their reason.
- **No internet reliance.** Local network only; no cloud, not even as a fallback.
- **No IR** for anything the network can do.
- **Minimize polling:** the Companion protocol pushes power changes; poll only where no event exists, at the slowest cadence that works, and say why in the contract.
- **No long test waits, no overnight tests** (owner, 2026-12-04): nothing more than about a minute of waiting on the house blocks a build, and nothing holds a connection to the box overnight.
- **No manual steps for me:** never hand me clicks or commands. Composer work goes to the Windows session; tests at the TV are one step at a time, one ask, wait for done, next.
- **Hardware tests:** nothing that needs me, turns the Apple TV on or starts a video scene before 2026-12-05. After that, only when I've said the room is free, and every test restores the state it found.
- When something about the Control4 or Apple protocols is uncertain, check the sources and say what is verified and what is assumed. Do not invent DriverWorks API calls or Companion messages: a message is verified against pyatv's source (cite file and function) or a capture from the box.
- **GitHub:** issue first (`gh issue create`, added to the project board "Apple TV companion"), branch from `main` with the issue number, PR early with "Closes #N", merge when done. Decisions for me go into an issue labelled `question`; hardware findings go into the issue as comments. `docs/status.md` is the summary. CI, releases, codenames and the changelog come with the scaffold port (#1 tracks it); until then `main` is not protected and the coordinator commits on branches and merges through PRs.
- **Private data:** the repository is private, but it may go public later, so house data never enters a tracked file: no LAN addresses, MACs, device ids, room or project names, pairing keys (ltpk/ltsk), Apple IDs. Placeholders: 10.0.2.180 Apple TV, 10.0.2.10 controller, 192.0.2.7 VM, device ids 9001/9002 (driver/proxy). Private notes, captures and pairing credentials live in `local/`, which git ignores.
- **Licensing:** never copy Snap One docs or code, or pyatv source, into the repository. pyatv is MIT: read it for behaviour and cite it; any Lua written from it is our own and credits pyatv in NOTICE.

## Working with agents

**Parallel by default**, the Hue project's rules: coordinator writes the shared contract into `docs/` first; one writer per file; briefs self-contained (doc paths, Lua 5.1, tabs, busted, what "done" is); research agents are read-only and write one new file under `docs/`, citing the SDK doc file for every API claim and pyatv's source or Apple's docs for every Apple TV claim; no agent runs `git`; the coordinator integrates and commits. Agents run as Opus 5.5 at `effort: "xhigh"` unless I name another model. Don't spawn for quick things.

## Environment

- Ubuntu VM on the home LAN; everything runs here. All work for this project stays in `~/projects/c4-appletv-companion/`; never change the Hue, AWOL, Modern Forms or Xbox projects from a session of this one, and never message their sessions.
- Composer Pro runs on a separate Windows VM; its Claude session (`C:\c4-hue`, a peer in `ListAgents`) is the hands (`~/projects/c4-hue-driver/docs/composer-remote.md`). Under its rules: no ListView reads, no project saves, controller reboots are mine, and every brief says my standing approval covers what it asks. Update drivers in place, never delete and re-add.
- Controller OS 3.4.x (3.4.3 per the Hue project's diagnostics); must also work on OS 4.x. Lua 5.1 sandbox; no C modules; lua-openssl (`require 'openssl'`) from OS 3.4.1.
- Tools: `lua5.1`, `luacheck`, `busted`, `~/c4-tools/drivers-driverpackager/`, `~/c4-tools/reference/` (DriverWorks API, Fundamentals, proxy protocols; read only), `~/c4-tools/drivers-common-public/` (read only; never vendor). pyatv runs only on this VM, as a development prototype, never as a house dependency.

## Layout

```
src/            the driver (driver.lua, driver.xml, its modules)
tests/          busted specs, fake C4 runtime, invented fixtures
tools/          build, checks, the pyatv prototype scripts
docs/           contract (design.md), research (docs/research/), edge cases, status
local/          private notes, captures, pairing credentials (gitignored)
```
