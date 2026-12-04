# Design: Apple TV companion driver (draft contract)

Status: draft, 2026-12-04, updated from the research the same day ([edge-cases-appletv.md](edge-cases-appletv.md), [edge-cases-control4.md](edge-cases-control4.md), [research/companion-protocol.md](research/companion-protocol.md), [research/crypto-feasibility.md](research/crypto-feasibility.md)); those notes carry the per-case rules and are part of this contract. Decisions marked **open** wait for the owner (issue labelled `question`) or for the research and the 2026-12-05 tests. Device ids here are placeholders: 9001 the stock Apple TV driver, 9002 its media_player proxy.

## 1. Goal

- **A. Follow the box.** Know the Apple TV's real power state (asleep / awake, screensaver counted as awake) from the box itself, pushed, not polled, and act on the room: the box wakes → the room's video comes up on the Apple TV; the box sleeps → the room turns off if the Apple TV is still its source.
- **B. Volume to the Apple TV** for the Apple TV source only: **open**. Research says the box cannot forward network volume to an AVR when its volume mode is IR (the IR transmitter is in the Siri Remote), so B only makes sense if the box's audio goes to HomePods / AirPlay speakers or over CEC. Out of v1 unless the owner's answer shows such a path.
- The stock driver stays installed and keeps navigation, IR fallback and Halo voice. This driver does not send navigation.

## 2. Why the Companion protocol

| Source | Real power? | Push? | Verdict |
|---|---|---|---|
| Companion `SystemStatus` / `TVSystemStatus` | yes (Asleep vs Screensaver/Awake/Idle) | yes | **primary** |
| MRP (inside AirPlay 2) | derived from output devices; flaps | partly | rejected |
| mDNS presence | no (Bonjour Sleep Proxy keeps announcing) | — | rejected (discovery only) |
| Sync box / AVR signal sense | sees the AVR's output, not the box | — | cross-check at most |
| Stock driver's POWER_STATE | Control4's own idea | — | rejected |

Sources and the verified/inferred marks are in the research notes (`docs/research/`).

## 3. Pieces

1. **Prototype (VM only).** pyatv on this VM pairs once, **Companion only** (owner enters the PIN). pyatv 0.18 takes power from Companion alone; an AirPlay/MRP connection is not needed and may be what wakes a sleeping box and logs every `powerstate_update` with timestamps, to confirm the events and their timing before any Lua. Never a house dependency.
2. **Companion client in Lua.** TCP (`C4:CreateTCPClient`), HAP pair-setup (SRP-6a, 3072-bit, SHA-512) and pair-verify (X25519, Ed25519, HKDF-SHA512), ChaCha20-Poly1305 framing (session nonce: 12-byte little-endian counter, unlike HAP's pairing nonces), OPACK, `_systemInfo` with a static non-null `_i`, subscription to `SystemStatus`/`TVSystemStatus`, HID Wake 13 / Sleep 12 each sent as one release-only `_hidC`. Wire spec: `research/companion-protocol.md`. Crypto: native where a self-test on the controller passes (SHA-512/HMAC via `C4:Hash`/`C4:HMAC`, Ed25519 and `bn.powmod` via lua-openssl), our own Lua otherwise; X25519 and the session AEAD are our Lua (lua-openssl on 3.4.x likely lacks X25519 derive and AAD); SRP-3072 modexp ≈2.3 s in plain Lua on the VM, run in timer slices if `bn` is missing (`research/crypto-feasibility.md`, 15 probes to run through a dev build).
3. **Finding the box.** By identity (pair-verify, `rpMRtID`), never by address alone. mDNS `_companion-link._tcp` (its port changes) by a one-shot query; on OS 3.x only the network-binding API with an ephemeral source port can send it (the UDP-server-with-destination route exists from OS 4.0). Port-0 answers are a sleep proxy, ignored. Address property as fallback.
4. **Room logic.** Watches each listed room's variable 1000 (selected device; 0 = off). Acting on a room uses `SELECT_VIDEO_DEVICE` and `ROOM_OFF`, which are in Snap One's samples and helper library but not the API reference: tested in a scratch room before the house (K2, K3). Proposed rules (owner decides Q8–Q20):
   - Nothing acts unless the dealer lists the room; default off.
   - Only a pushed Asleep→Awake on a connection that already has its first reading can turn a room on, and only a room that is off (switching away from another source is a separate setting, default No).
   - Awake→Asleep turns a room off only while the Apple TV is still its source, after 10 s.
   - A wake Control4 caused (stock Menu tap, our own wake) or one right after a Room Off switches nothing; a person's Room Off wins; commands never repeat; the first reading after start, update or reconnect never turns a room on.
   - Optional: sleep the box at Room Off when no room uses it (otherwise, with Sleep After = Never, the next wake is never seen); wake it when a room selects it, so the stock driver's Menu taps can be turned off (Q13), removing the loop and the playback interruptions they cause.
   - Nothing contacts a box last seen asleep on a timer (reconnects are reported to wake boxes); one liveness request a minute while awake.
5. **Credentials** in persisted driver data, never in a property shown in Composer.

## 4. Open decisions (owner)

All in issue #3: Q2–Q12 from the handoff, Q10b and Q13–Q15 from the Control4 notes, Q16–Q20 from the Apple TV notes.

## 5. 2026-12-05 at the TV (one step at a time, owner's room free)

The ordered list T1–T18 is in [edge-cases-appletv.md §7](edge-cases-appletv.md#7-tests-for-2026-12-05); the Control4-side tests K1–K11 in [edge-cases-control4.md §7](edge-cases-control4.md#7-what-must-be-tested-live) (K1–K5, K9 in a scratch room, needing neither the owner nor the box).

## 6. Control4 guidelines

To be filled from the AV research: how room on/off and source selection by a driver match Control4's own sources; what the dealer can switch off.

## Later

Replacing the stock driver (power, now playing, apps without HomeKit) costs Halo voice and a device swap; decide after the companion runs.
