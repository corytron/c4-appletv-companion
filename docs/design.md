# Design: Apple TV companion driver (draft contract)

Status: draft, 2026-12-04. Decisions marked **open** wait for the owner (issue labelled `question`) or for the research and the 2026-12-05 tests. Device ids here are placeholders: 9001 the stock Apple TV driver, 9002 its media_player proxy.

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

1. **Prototype (VM only).** pyatv on this VM pairs once (owner enters the PIN; pair AirPlay too) and logs every `powerstate_update` with timestamps, to confirm the events and their timing before any Lua. Never a house dependency.
2. **Companion client in Lua.** TCP (`C4:CreateTCPClient`), HAP pair-setup (SRP-6a, 3072-bit, SHA-512) and pair-verify (X25519, Ed25519, HKDF-SHA512), ChaCha20-Poly1305 framing, OPACK, `_systemInfo` with a static non-null `_i`, subscription to `SystemStatus`/`TVSystemStatus`, HID Wake 13 / Sleep 12. Which primitives the controller provides (lua-openssl `pkey`, `evp_cipher`, `C4:HMAC` digests) and which must be pure Lua: `docs/research/crypto-feasibility.md`.
3. **Finding the box.** mDNS `_companion-link._tcp` (its port changes) by a one-shot legacy-unicast query if the controller allows it; an address property as fallback; rediscover the port when a connect fails.
4. **Room logic.** Watches the room's selected device (`C4:RegisterVariableListener`), sends the room select / room off commands. Guards: ignore the first reading after a connect, debounce, act only on a real change, never when the room is already in the target state, never loop with the stock driver's Menu-tap-on-ON. Rules per case: `docs/edge-cases-*.md`.
5. **Credentials** in persisted driver data, never in a property shown in Composer.

## 4. Open decisions (owner)

Q2 pyatv and pairing keys on the VM · Q3 which Apple TVs, Ethernet or Wi-Fi · Q4–Q7 the box's settings (model, tvOS, Allow Access, CEC and volume mode, Sleep After) · Q8 on wake: always switch the room, or only when it is off · Q9 on sleep: room off only if the Apple TV is the source; delay? · Q10 Control4 room off puts the box to sleep? · Q11 screensaver counts as on (proposed yes) · Q12 where the box's audio goes (decides B).

## 5. 2026-12-05 at the TV (one step at a time, owner's room free)

1. Read the settings (Q4–Q7).
2. mDNS look from the VM: records, Companion port.
3. Pair pyatv (PIN), then AirPlay.
4. Time the events: remote wake, remote sleep, Sleep After, screensaver, the stock driver's Menu tap.
5. Restore the state found.

## 6. Control4 guidelines

To be filled from the AV research: how room on/off and source selection by a driver match Control4's own sources; what the dealer can switch off.

## Later

Replacing the stock driver (power, now playing, apps without HomeKit) costs Halo voice and a device swap; decide after the companion runs.
