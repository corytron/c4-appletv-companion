# Design: Apple TV companion driver (draft contract)

Status: draft, 2026-12-04, updated from the research the same day ([edge-cases-appletv.md](edge-cases-appletv.md), [edge-cases-control4.md](edge-cases-control4.md), [research/companion-protocol.md](research/companion-protocol.md), [research/crypto-feasibility.md](research/crypto-feasibility.md)); those notes carry the per-case rules and are part of this contract. Decisions marked **open** wait for the owner (issue labelled `question`) or for the research and the 2026-12-05 tests. Device ids here are placeholders: 9001 the stock Apple TV driver, 9002 its media_player proxy.

## 1. Goal

- **A. Follow the box.** Know the Apple TV's real power state (asleep / awake, screensaver counted as awake) from the box itself, pushed, not polled, and act on the room: the box wakes → the room's video comes up on the Apple TV; the box sleeps → the room turns off if the Apple TV is still its source.
- **B. Volume through the Apple TV** while it is the room's source (owner, Q12): in scope. The box passes network volume to the AVR in this house (Q6), so the driver, bound as the room's video-volume device, sends Companion HID volume while the Apple TV is selected and passes volume to the AVR otherwise. Confirmed by a hardware test before it is built.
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
3. **Finding the box: by mDNS identity, no IP configured** (owner, 2026-12-04). The driver is tied to the box's mDNS identity (`rpMRtID` in the `_companion-link._tcp` TXT record, confirmed by pair-verify), not to an address. Before each connect it sends a legacy mDNS query to the multicast group 224.0.0.251:5353 from an ephemeral port (a dynamic UDP binding: `C4:CreateNetworkConnection` + `NetPortOptions` + `NetConnect`/`SendToNetwork`, which works on OS 3.x and 4.x; the same pattern Snap One's SSDP helper uses), takes the A and SRV records of the answer that matches the identity, and connects there. Address and port are only a cache of the last answer. Port-0 answers come from a sleep proxy and are ignored. A MAC or OUI scan is not used: the driver has no documented way to read the controller's ARP table, and the Apple TV's TXT records carry no stable MAC (`rpMac`, `rpBA` rotate or are unused). An address property stays only as a dealer fallback for networks that block multicast (VLANs, subnets); the house does not need it. To prove on the controller: that the multicast-addressed binding receives the unicast answers (research/companion-protocol.md §6, probe 1).
4. **Room logic.** Watches each listed room's variable 1000 (selected device; 0 = off). Acting on a room uses `SELECT_VIDEO_DEVICE` and `ROOM_OFF`, which are in Snap One's samples and helper library but not the API reference: tested in a scratch room before the house (K2, K3). Proposed rules (owner decides Q8–Q20):
   - Nothing acts unless the dealer lists the room; default off.
   - Only a pushed Asleep→Awake, or its early sign (#19: `SupportedActions` about 4 s before it), on a connection that already has its first reading can turn a room on, and only a room that is off (switching away from another source is a separate setting, default No).
   - Awake→Asleep turns a room off only while the Apple TV is still its source, after 2 s (owner, 2026-12-04, #19; 5 s before).
   - A wake Control4 caused (stock Menu tap, our own wake) or one right after a Room Off switches nothing; a person's Room Off wins; commands never repeat; the first reading after start, update or reconnect never turns a room on.
   - Optional: sleep the box at Room Off when no room uses it (otherwise, with Sleep After = Never, the next wake is never seen); wake it when a room selects it, so the stock driver's Menu taps can be turned off (Q13), removing the loop and the playback interruptions they cause.
   - Nothing contacts a box last seen asleep on a timer (reconnects are reported to wake boxes); one liveness request a minute while awake. *(Superseded by #76: one liveness request every 15 s in every state; a sleeping box answers it without waking.)*
5. **Credentials** in persisted driver data, never in a property shown in Composer.

## 4. Owner's decisions (2026-12-04, issue #3)

- **Q2** pyatv prototype runs on the VM; its pairing keys stay in `local/`. Development only.
- **Q3** One driver instance per box and per room. Must work on Ethernet and Wi-Fi. The house has one such room today.
- **Q4** Apple TV 4K (3rd gen). **Q5** Allow Access = Everyone on the Same Network.
- **Q6** "Control TVs and Receivers" (CEC) off, yet the Siri Remote and the iPhone remote app both change the AVR's volume: network volume reaches the AVR, probably through CEC volume (Volume Control Auto/HDMI). T1 reads the exact mode; a Companion volume test is added.
- **Q7** Sleep After: allowed (not Never); the room turns off when the box falls asleep.
- **Q8** A wake turns the room on only when the room is off; never switches away from another source.
- **Q9** Sleep → room off only while the Apple TV is still the source, after 2 s (dealer setting 0–300 s; owner, 2026-12-04: 10 s, then 5 s, then 2 s, #19).
- **Q10** Control4 Room Off → our driver puts the box to sleep 5 s later (owner, 2026-12-04), if no room uses it by then. **Q10b** Switching the room to another source does not sleep the box; a later Room Off from that source does, the same way (owner, 2026-12-14: an Apple TV left awake by the switch away otherwise stayed awake with the room off).
- **Q11** Screensaver counts as on.
- **Q12** Audio goes to the AVR only. **B is in scope:** while the Apple TV is the room's source, Control4's volume goes through the Apple TV (Companion HID volume), if tomorrow's test shows it reaches the AVR.
- **Q13** The stock driver's `Send Menu Tap on ON` and `Send Menu Tap/Hold on OFF` **must be off** (documented as an installation requirement); our driver wakes the box when the room selects the Apple TV. They are turned off when our driver is installed, not before (until then the Menu tap is what wakes the box). Cost, accepted: with our driver down, selecting the Apple TV no longer wakes it, and Room Off no longer backs out of playback.
- **Q14** Not applicable (one room per driver).
- **Q15** Linked rooms: act anyway.
- **Q16** Liveness check every 15 s while awake; nothing while asleep. **Changed 2026-12-11 (#76):** every 15 s in every state, asleep included ("I'm ok with it being chatty if it means it will perceptually work better"); a bedroom session went half-dead while asleep and a wake was missed. Also #76: an Apple TV a reconnect finds awake with the room off is put to sleep after 2 min unused (stage reset).
- **Q17** The box is the active home hub and the only Apple TV for now; more will come (so: several instances, and other boxes as sleep proxies later).
- **Q18** Folded into Q3 and discovery by identity: no DHCP reservation needed.
- **Q19** No overnight test: too disruptive in a lived-in house. Connection-in-sleep is judged from T6/T8.
- **Q20** Answered by the 2026-12-04 hardware session: the connection survives sleep (more than 80 s), so a wake arrives as an ordinary push. Deep sleep is not yet observed.
- **#19** (2026-12-04) The room comes on too late after a Siri Remote wake: the room turns on at the wake's early sign (`SupportedActions` while asleep, at least 2 s into the sleep), at once, under the same guards; the variables and `Apple TV Woke` wait for the real push; no Awake within 10 s turns the room off again unless a person changed it ([v1-design.md §3.5](v1-design.md#early-wake-19-owner-2026-12-04)).

## 5. 2026-12-05 at the TV (one step at a time, owner's room free)

The ordered list T1–T18 is in [edge-cases-appletv.md §7](edge-cases-appletv.md#7-tests-for-2026-12-05); the Control4-side tests K1–K11 in [edge-cases-control4.md §7](edge-cases-control4.md#7-what-must-be-tested-live) (K1–K5, K9 in a scratch room, needing neither the owner nor the box).

## 6. Control4 guidelines

To be filled from the AV research: how room on/off and source selection by a driver match Control4's own sources; what the dealer can switch off.

## Later

Replacing the stock driver (power, now playing, apps without HomeKit) costs Halo voice and a device swap; decide after the companion runs.
