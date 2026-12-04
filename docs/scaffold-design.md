# Scaffold contract (#1)

Status: contract, 2026-12-04, issue #1, branch `feature/scaffold-1`. The one text every agent of the scaffold port builds against.

The owner decided on 2026-12-04 that this project becomes **public** (Apache-2.0) and runs in the **same devops style as the Hue driver** (`corytron/c4-hue-driver`, `~/projects/c4-hue-driver`). Its newest single-driver port is the AWOL projector project (`corytron/c4-awolvision-driver`, `~/projects/c4-awolvision-driver`, read at commit `99368f3`). That port already merged Hue and Modern Forms and recorded every decision in its own `docs/scaffold-design.md`, so **AWOL is the source of this port**. Below, "AWOL" means that checkout at that commit, and "Hue" means `~/projects/c4-hue-driver` at `main`. Read both read-only; never edit them.

**Adapt, never copy blindly.** Every AWOL- or projector-specific name, feature, number, port, history line and placeholder goes. Every rule, check and safeguard stays unless this contract says otherwise. Projector features (the fake projector `tools/fakepj*`, `hwcheck.py`, `e2e_projector.sh`, `tests/e2e/`, `tests/helpers/fake_projector.lua`, `tests/helpers/real_net.lua`, `src/awol_ltv3500/projector/`, `src/common/tcp_tx.lua`, `src/common/md5.lua` unless the dev loop needs it, every projector spec, `tools/probes/`, `tools/icons/render_device.py`) are **not** ported. Each file's header comment or docstring names its upstream (`Ported from corytron/c4-awolvision-driver@99368f3 <path>`) wherever the file format allows comments.

## 1. Names and numbers

| What | Value |
| --- | --- |
| Repository | `corytron/c4-appletv-companion`, public from the end of this port; project board 5 "Apple TV companion" |
| Local checkout | `~/projects/c4-appletv-companion` |
| Driver directory, package | `src/appletv_companion/` → `build/appletv_companion.c4z` (one package; `tools/build.sh` still builds one per `src/*/driver.xml`) |
| Driver name in Composer | "Apple TV Companion"; manufacturer "corytron (community)"; model "Apple TV Companion"; no `<replaces>` |
| Lua module prefixes | `common.` (shared, the owner's own code) and `atv.` (this driver's modules, `src/appletv_companion/atv/`) |
| Dev key | `~/.config/c4-appletv-companion/devkey`; environment override `C4_ATV_DEVKEY_FILE`; HMAC domain `c4-appletv-devloop/1` |
| Dev server (`tools/devserver.py`) | port **8083** |
| Install server (`tools/serve_install.py`) | port **8096** |
| Screenshot receiver (`tools/collect.py`) | port **8097** |
| Windows-session folder | `C:\c4-appletv\` (`Composer.psm1`, `Shots.ps1`, `drivers\<tag>\`, `shots\`) |
| CI artifact | `appletv-drivers-build-<run>` |
| Label replacing AWOL's `projector-api` | `apple-api`: "Apple TV protocols (Companion, mDNS, pairing)" |
| Codenames | `.github/codenames.json` and `.github/codename-notes.json` stay `{}`; the coordinator fills them before the first build of 1.0 or a 1.0 beta |
| Deploy desired state | `deploy/house.yaml` with `release: none` |

Ports in use by the sibling projects, never to be reused: 8080, 8081, 8082, 8090, 8092, 8093, 8094, 8095.

## 2. Placeholders and private data (the repository is public)

| Real thing | Placeholder |
| --- | --- |
| Apple TV address | `10.0.2.180` (a second box `10.0.2.181`) |
| Controller | `10.0.2.10` |
| VM, Windows VM | `192.0.2.7`, `192.0.2.8` |
| Apple TV mDNS identity (`rpMRtID`, AirPlay `psi`) | `00000000-0000-4000-8000-0000000000A1` |
| Apple TV device id (AirPlay `deviceid`, a MAC shape) | `00:00:5E:00:53:A1` |
| Pairing material (ltpk, ltsk, client id) | `TEST-KEY-NOT-REAL` and the RFC 8032 / RFC 7748 test vectors |
| Control4 device ids | stock driver 9001, its media_player proxy 9002, this driver 9010, room 9100 |
| Room names | "Room A", "Room B" |

The private-data rules of AWOL's `.gitleaks.toml`, `deploy.py` and `gh-discussion.py` filters are kept, with these placeholders in their allowlists. Add one rule, `apple-identity`: a UUID in an `rpMRtID`/`psi`/`pi` context, or an AirPlay `deviceid`, that is not a placeholder. `local/` stays gitignored, and the `secrets` check fails if git tracks anything there.

## 3. Checks and CI

`tools/check.sh [--strict] [--only <name>...]` runs AWOL's checks in AWOL's order **without `e2e`**, until the project has an end-to-end harness. The four required CI jobs keep AWOL's names exactly (`.github/workflows/ci.yml`). Python tooling under `tools/proto/` (the pyatv prototype, VM only) is linted by ruff like every other tool. Its imports of `pyatv` are third-party, and the checks must not require pyatv to be installed (CI never imports these scripts).

## 4. The skeleton driver

`src/appletv_companion/driver.xml` and `driver.lua`: a driver with **no proxy yet**. The v1 contract (#2) decides the proxy and bindings. Like AWOL's skeleton, it loads, starts and stops cleanly; shows `Driver Version` (`<build>` or `<build>-dev`) and `Debug Mode`; has the dev-loop hook (`--dev` builds only) and the Lua command window in dev builds; and has a Documentation tab (`www/documentation.html`, generated by `tools/build.sh` from Markdown the way AWOL does it), with the changelog rendered at its bottom. The minimum OS stays 3.3.0 until v1 justifies another.

## 5. Ownership (one writer per file)

| Agent | Owns |
| --- | --- |
| A, repo and GitHub | `LICENSE`, `NOTICE`, `README.md`, `CHANGELOG.md`, `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`, `ruff.toml`, `.gitleaks.toml`, `.gitignore`, `deploy/house.yaml`, everything under `.github/` |
| B, tooling | everything under `tools/` **except** `tools/proto/` (the coordinator's), with `tools/tests/` |
| C, driver and Lua | `.busted`, `.luacheckrc`, `src/`, `tests/` |
| D, documents | `docs/` **except** `design.md`, `scaffold-design.md`, `edge-cases-*.md` and `research/` (the coordinator's); the process documents ported from AWOL (`cicd-gitops-design.md`, `changelog-design.md`, `prerelease-design.md`, `release-checklist.md`, `dev-loop.md`, `composer-remote.md`, `composer-checklist.md`), a new `docs/c4-av-guidelines.md` checklist (AWOL's, adapted to a companion driver that switches rooms and sends volume), `docs/README.md`, `docs/status.md` |
| Coordinator | `CLAUDE.md`, this contract, `docs/design.md`, `tools/proto/`, integration, commits |

No agent runs `git`. Others are editing the rest of the checkout at the same time.

## 6. Done

`tools/setup-checks.sh` (once), then `tools/check.sh --strict` passes, `tools/build.sh` and `tools/build.sh --dev` each produce `build/appletv_companion.c4z`, and `python3 tools/check_links.py --unlinked` lists nothing a visitor needs. Then the coordinator commits, opens the PR, turns on branch protection with the four checks, Discussions, CodeQL default setup and the Scorecard workflow, syncs the labels, and makes the repository public.
