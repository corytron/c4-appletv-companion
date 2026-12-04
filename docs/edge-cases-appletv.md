# Apple TV-side edge cases: the companion driver

> **Research for the contract (#2), 2026-12-04. Read-only desk research:**
> nothing on the Apple TV, the controller or the LAN was touched, and pyatv's
> source was read, not run. This note covers what the Apple TV does over the
> life of the system and what a driver holding one long-lived Companion
> connection can see of it: power pushes, the connection itself, pairing,
> addresses, updates. Its sibling, [`edge-cases-control4.md`](edge-cases-control4.md),
> covers rooms, Director and the stock driver; where a rule here depends on
> it, the case names the sibling's row (R1, S1, C3, L4 and so on). Every rule
> is a proposal; the contract ([`design.md`](design.md)) decides.

Labels as in the sibling: **A** = automatic (the driver does it by itself).
**O** = offered (the driver exposes it: an action, a property, a programming
event; a person or programming decides). **F** = forbidden without a click
(some rows: never). Automation that makes a later manual fix harder is wrong,
and a loop between the box, the stock driver and ours is a bug.

## Sources and markers

- **[V]** verified at the cited source. **[I]** inferred, undocumented, or
  only a search summary. For community reports, [V] means "this report says
  so", not "this is how every box behaves"; the source kind says which.
  Nothing in this note has been measured on this house's box.
- Source kinds:
  - `PYATV file:function`: pyatv's source as cloned on 2026-12-04 (its
    `CHANGES.md` tops at 0.18.0, 2026-06-19), paths relative to the pyatv
    repository. MIT; read for behaviour, paraphrased, never copied.
  - `PYATV-DOC page`: pyatv's documentation in the same clone (`docs/`).
  - `PYATV#n`: github.com/postlund/pyatv issue or pull request *n*, read
    2026-12-04. Mostly user reports; a maintainer comment is named as one.
  - `HA#n`, `HA-CODE`: home-assistant/core issue *n*; the Apple TV
    integration's `__init__.py` on the `dev` branch.
  - `FORUM`: Home Assistant and openHAB community threads. Weak evidence;
    never the only basis for an automatic action.
  - `APPLE`: Apple's support pages (the Apple TV 4K User Guide for tvOS 27
    unless a version is named).
  - `DTI`: the DriverCentral page of DTI Automation's commercial Apple TV
    driver (release notes). A competitor's statements: [V] that they say so.
  - `API x/_y`: Snap One's DriverWorks API reference,
    `~/c4-tools/reference/docs-driverworks-api/source/includes/`, paraphrased.
  - `WIKI`: Wikipedia, "Bonjour Sleep Proxy".
- Placeholders as everywhere in this repository: **10.0.2.180** the Apple TV,
  **10.0.2.10** the controller, **192.0.2.7** the VM, **9001** the stock Apple
  TV driver, **9002** its `media_player` proxy (the sibling adds 9100 for the
  room and 9401 for our device).

## Short answers

1. **The signal is good, the channel is not guaranteed.** The box pushes
   `SystemStatus`/`TVSystemStatus` with a bare `state` (1 Asleep,
   2 Screensaver, 3 Awake, 4 Idle) and nothing else: no cause, no timestamp.
   It pushes only to a client that opened a TV Remote session and sent a
   non-null `_i`. Whether one connection **survives sleep** differs between
   boxes in the reports (Wi-Fi units kept it, some wired units drop off the
   network); this box must be measured (T6, T18).
2. **Reaching for a sleeping box can wake it**, and with CEC on, the TV and
   receiver with it. Reports have reconnects waking boxes about once a minute;
   pyatv's unicast scan knocks ports on purpose to wake them; a sleep proxy
   wakes its host when a packet arrives. Until T8 proves a Companion-only
   connect harmless, **no timer may connect to a box last seen asleep**.
3. **First readings are fragile and never trigger anything.**
   `FetchAttentionState` may answer, may answer "No request handler", or may
   be dropped and followed by a closed connection, depending on model and
   tvOS. The driver sends it at most once per connection and otherwise waits
   for the first push.
4. **Across a gap, only a sleep is believed.** A box found asleep after a
   reconnect, having been awake before, went to sleep: the room-off rule may
   run (with its delay). A box found awake after a gap may have rebooted,
   updated or had its power restored, all of which come back awake: no room
   is switched on from it.
5. **Identity is cryptographic, addresses are not.** Pair-verify proves which
   box answers (its identifier and signature). The address, the Companion
   port, the mDNS name and several TXT fields change; `rpMRtID` and the
   pairing do not. A sleep proxy answers for a sleeping box with port 0.
6. **Pairing is always a click.** Pair-setup puts a PIN on the TV, which wakes
   the box. A rejected pairing, a replaced box and a box that refuses the
   session stop automation and say so; nothing re-pairs or adopts a box by
   itself.

## 1. What the box gives, and what the driver can see

### 1.1 The power signal

| `state` | Name | pyatv's power | Notes |
| --- | --- | --- | --- |
| 1 | Asleep | Off | [V: `PYATV-DOC documentation/protocols.md` "System Status"] |
| 2 | Screensaver | On | [V: same; `PYATV protocols/companion/__init__.py:CompanionPower._system_status_to_power_state`] |
| 3 | Awake | On | [V: same] |
| 4 | Idle | On | "Not seen" by pyatv's author [V: `PYATV-DOC` same table; `PYATV protocols/companion/api.py:SystemStatus` marks it unverified] |
| other | — | Unknown | pyatv maps any other value to Unknown and dispatches that as a change [V: `CompanionPower._update_power_state`] |

- **Prerequisites.** After `_sessionStart`, a `TVRCSessionStart` with
  `ProtocolVersionKey` "1.2"; without it the box ignored `FetchAttentionState`
  after the first call and pushed nothing [V: `PYATV#2855`;
  `PYATV protocols/companion/api.py:CompanionAPI._tv_rc_session_start`;
  `PYATV-DOC` "Sessions"]. A null `_i` in `_systemInfo` stops the pushes
  [V: `PYATV-DOC` "Events"; `CompanionAPI.system_info`].
- **Subscription.** `_interest` with `_regEvents` gets no reply
  [V: `PYATV-DOC` "Events"]; pyatv registers both `SystemStatus` and
  `TVSystemStatus` [V: `CompanionPower.initialize`]. Whether the box pushes
  the current state right after registering is [I] (pyatv's fake device does
  not, `PYATV tests/fake_device/companion.py`); T4 measures it.
- **Payload.** `_i` (event name), `_x`, `_t` = 1, `_c` = `{state = n}`; no
  cause, no time [V: `PYATV-DOC` "Events", "System Status"]. A wake by the
  Siri Remote, by AirPlay, by the stock driver or by CEC looks the same.
- **Duplicates.** pyatv dispatches only when the mapped power changes
  [V: `CompanionPower._update_power_state`]; whether one transition arrives as
  both events is [I] (T4, T6).
- **No keep-alive.** pyatv's Companion connection sets neither TCP
  keep-alive nor a heartbeat; its MRP connection does (1 s idle, 5 s interval,
  4 probes) [V: `PYATV protocols/companion/connection.py:CompanionConnection`
  against `protocols/mrp/connection.py` and `support/net.py:tcp_keepalive`].
- **Errors.** A reply with `_em` is a failure, for example "No request
  handler" (code 58822) [V: `PYATV protocols/companion/protocol.py:
  CompanionProtocol._exchange_generic_opack`; `PYATV-DOC` error tags;
  `tests/fake_device/companion.py:send_handler_not_supported`]. pyatv waits
  5 s for any reply [V: `protocol.py` `DEFAULT_TIMEOUT`].

### 1.2 What the driver can observe

| # | Channel | What it gives |
| --- | --- | --- |
| O1 | Pushes on the connection | the four states (1.1) |
| O2 | Replies | `_systemInfo` reply carries the box's `_osV` (tvOS version) and `model` [V: `PYATV#2845` log]; `FetchAttentionState` gives a state, an `_em`, or nothing |
| O3 | The TCP client | connect refused (the box is up, the port is not), timeout, graceful close (error code 0) or error close [V: `API 14_lua_tcp_client/_7-OnDisconnect.md`, `_8-OnError.md`]; a boolean `keepalive` option with no timing control [V: `API 14_lua_tcp_client/_11-Option.md`] |
| O4 | Pair-verify | the box's identifier and Ed25519 signature: "incorrect device response" when another box answers, "signature error" when the key differs [V: `PYATV auth/hap_srp.py:SRPAuthHandler.verify1`]; a TLV error in M2 [V: `PYATV protocols/companion/auth.py:_get_pairing_data`]; M4's status is not checked by pyatv [V: `auth.py:CompanionPairVerifyProcedure.verify_credentials`, "TODO: check status code"] |
| O5 | mDNS `_companion-link._tcp` | port; TXT `rpMd` (model), `rpVr` (protocol version), `rpFl` (flags), `rpMRtID` (static on tvOS 16+), and rotating `rpHA`, `rpHN`, `rpAD`, `rpHI`, `rpBA` [V: `PYATV-DOC` "Companion Link / Service Discovery"; `PYATV helpers.py:get_unique_id`]; a sleep proxy's answers have port 0 [V: `PYATV core/mdns.py` (`is_sleep_proxy`), `core/scan.py` (`deep_sleep`)] |
| O6 | ARP | `C4:GetDeviceMAC` reads the controller's ARP table; a sleeping box is likely absent [V: `API 32_serial_network_device/_7-GetDeviceMAC.md`] |

What it cannot see: **why** the box changed state, whether a box that still
holds the connection is in light or deep sleep, the box's CEC and Sleep After
settings, its uptime, and whether a person is in front of it.

## 2. Guards (Apple side)

The sibling's constants stand (`WAKE_HOLD` 1 s, `C4_WAKE_WINDOW` 20 s,
`ROOM_OFF_QUIET` 20 s, `Room Off Delay` 10 s, its flap cap, reconnect gap
`G`). This side adds, every number for the 2026-12-05 timings to correct:

- **G1 Baseline.** The first state on a connection (a reply or the first push)
  sets `Apple TV Power` and acts on nothing, except the asymmetric case N10.
- **G2 Class change only.** Only Off ↔ On (Asleep against Screensaver, Awake,
  Idle) counts; repeats and Screensaver ↔ Awake are shown, never acted on.
- **G3 Unknown values ignored** (P8): logged, shown in `Attention`, state kept.
- **G4 `CONNECT_QUIET` 20 s.** A wake within 20 s after our own connect
  completes is never acted on (a reconnect that woke the box, N4).
- **G5 Our own HID.** A transition within `C4_WAKE_WINDOW` of our own Wake or
  Sleep is ours (sibling C1 to C3).
- **G6 Reconnect.** Backoff 5, 15, 30, 60 s, then every 5 min ±20 %; never on
  a timer while the last state is Asleep unless T8 clears it (N4).
- **G7 Resume flap cap.** A connection that ends within 30 s of connecting
  counts; 3 in 10 min stop reconnecting while asleep until a passive signal
  or a click (N4).
- **G8 Liveness.** TCP keep-alive on; while On, one request every
  `PROBE_EVERY` 60 s with a 10 s timeout, two misses close and reconnect;
  while Off, no request (N3). Owner Q16.
- **G9 Hands off.** No pair-setup, no port knocking, no Wake-on-LAN, no HID
  except as the sibling's C1 and C2 allow, no app or list requests.

## 3. Corner cases

### 3.1 Power transitions

| # | Case | What the box does | What the driver sees | Rule; what Composer shows | Test |
| --- | --- | --- | --- | --- | --- |
| P1 | **Woken with the Siri Remote** | Wakes on the TV button, Back (Menu) or, on the silver remote, Power [V: APPLE "Turn on or off"]. Other buttons (clickpad, Siri, volume) [I]. With CEC on, the TV or receiver turn on too [V: APPLE "Home Theater Control"] | Awake (3) push(es); timing and count [I] | **A** (sibling R1, R2, R5) once G1 to G5 and `WAKE_HOLD` pass. `Apple TV Power` = Awake; `Last Event` "Awake hh:mm:ss (pushed)" | T6, T12 |
| P2 | **Put to sleep with the Siri Remote** (Control Center ▸ Power Off, hold Power on the silver remote, Settings ▸ Power Off) | Sleeps [V: APPLE]; with CEC on the TV or receiver go off too [V: APPLE] | Asleep (1) push | **A** (sibling S1 to S3, with its delay). **F**: sending the box anything in reply. `Apple TV Power` = Asleep | T6 |
| P3 | **Short press of Power** (silver remote) | Apple documents only the hold [V: APPLE]; a short press switches the TV or receiver (CEC or IR) and the box may stay awake [I; a 2025 report of the box staying "idle" after a remote power press, FORUM HA 966096, MRP-era state] | Possibly nothing | **A**: nothing (there is no signal). The manual says "hold to sleep". `Apple TV Power` stays Awake | T11 |
| P4 | **Sleep After** timer | General ▸ Sleep After [V: APPLE]; options [I: Never to 10 h]; the box goes Asleep with no cause field [V: 1.1]. Control4's own guide says Never (sibling S4) | Asleep push, indistinguishable from P2 | **A** as P2 (sibling S4). Whether our open session holds the timer off is [I] (T18) | parked, T18 |
| P5 | **One-time Sleep Timer** (Control Center, 15 min to 2 h) | As P4 [V: APPLE "Control Center"] | as P4 | **A** as P4 | parked |
| P6 | **Screensaver** starts or ends | Screensaver (2) after Start After; Show During Music and Podcasts can keep it off [V: APPLE "Screen saver"]; pushed since pyatv 0.13.0 [V: `PYATV CHANGES.md` 0.13.0] | 2 then 3 | **A**: nothing (G2; owner Q11 proposes screensaver = on). **F**: treating it as sleep. `Apple TV Power` = Screensaver | T5 |
| P7 | **Idle (4)** | Never seen [V: 1.1] | 4 | **A**: counts as On; logged as rare so we learn when it occurs | — |
| P8 | **A value pyatv does not know** (0, 5+, missing, not a number), e.g. after a tvOS update | [I] | odd push | **A**: ignored for rooms, last good state kept, `Attention` "Unknown power value n at hh:mm (tvOS x)". **F**: acting on it (pyatv would dispatch a change to Unknown; we deliberately do not) | — |
| P9 | **Both events for one transition** | [I] | two identical pushes | **A**: collapsed (G2) | T4, T6 |
| P10 | **Bursts and flapping** | MRP-derived power flipped five times in about 9 s on one remote wake (2022) [V: FORUM HA 407081]; no such report for Companion pushes [I] | alternating pushes | **A**: `WAKE_HOLD`, the room-off delay and the sibling's flap cap fold them; `Last Event` shows "n changes in 10 s" | T6, T7 |
| P11 | **The stock driver's Menu tap on ON** wakes the box | Back (Menu) wakes it [V: APPLE]; the stock route runs through HomeKit [I] | An Awake push with no cause | **A** guard of sibling C3 | T9 (sibling K6a) |
| P12 | **The stock driver's Menu Tap/Hold on OFF** reaches a box just put to sleep | A Menu press wakes it [V: APPLE] | Asleep, then Awake within seconds | **A** guards of sibling C4 (`ROOM_OFF_QUIET`, the cap); the loop is the sibling's to close | sibling K6b |
| P13 | **CEC: Control4 powers the TV or receiver** (for any source, or off) | With CEC on, the box turns on when the TV or receiver turns on or selects its input, and off when they turn off [V: APPLE "Turn on or off"] | An Awake push shortly after Control4 switched the room's AV on: looks like a person's wake | **O** (sibling R2): never switch away from another source by default. **A**: a wake within `C4_WAKE_WINDOW` of any selection in a room the box serves is marked "possible CEC wake" and switches nothing; `Attention` says "CEC looks on". **F**: relying on CEC (owner's rule; the manual says turn Control TVs and Receivers off) | T1, T13 |
| P14 | **Other wakers**: AirPlay from a phone, the iPhone remote, Siri through Halo, a Home scene, an update's restart | The box turns on when a request reaches it, AirPlay included [V: `PYATV-DOC support/faq.md`]; the iPhone remote speaks Companion [V: `PYATV-DOC` "Companion Link"]; the rest [I] | An Awake push, cause unknown | **A** as P1 (a wake is a wake), within the sibling's limits; a restart is B1. **F**: guessing a cause. `Last Event` "Awake (cause unknown)" | — |
| P15 | **Our own HID Sleep (12) or Wake (13)** | Same as a remote press [V: `PYATV api.py:HidCommand`, `CompanionPower.turn_on`, `turn_off`] | Our echo | **A** only where the sibling's C1 and C2 allow; echoes are ours (G5). **F** otherwise | T7 (sibling K8) |

### 3.2 The connection

| # | Case | What the box does | What the driver sees | Rule; what Composer shows | Test |
| --- | --- | --- | --- | --- | --- |
| N1 | **First reading after connect** | `FetchAttentionState` answers [V: `PYATV#2855`], or answers "No request handler" on newer tvOS [V: `PYATV#2823`, tvOS 26.x], or is dropped and the connection closes a few seconds later (Apple TV 4K gen 3 on tvOS 26.4 and 26.5) [V: `PYATV#2845`]. Since pyatv 0.18.0 the subscription survives a failed fetch [V: `PYATV#2870`; `CompanionPower.initialize`] | A state, an `_em`, a 5 s silence, or a close | **A**: `TVRCSessionStart`, subscribe, then one `FetchAttentionState` with a 5 s timeout; on `_em` or silence, never again on that connection, remembered per tvOS version (from `_osV`); the state stays Unknown until the first push. G1: a baseline. **F**: acting on it; waking the box to learn its state. `Apple TV Power` "Unknown (waiting for the Apple TV)"; `Status` "Connected, no power push yet" | T4 |
| N2 | **Pushes during screensaver and sleep** | Screensaver is pushed (P6). On kept-open connections, power changes kept arriving across sleep and wake, Companion included (tvOS 26.6 and 27.2 reports) [V: `HA#184074`] | pushes | **A**: no request needed while connected | T6, T18 |
| N3 | **Does the connection survive sleep?** | Reports disagree: a Wi-Fi unit held one session through every sleep while a wired one looped [V: `HA#184074`]; wired boxes stopped answering ping some time after standby, connects to 7000 and 49153 timed out, Wake-on-LAN did not wake them (tvOS 17.3) [V: `PYATV#2369`]; "a while after turning it off it also went offline" versus "it answers ping, it is not really sleeping" [V: FORUM openHAB p. 20, 22]; a home hub stays connected in sleep [V: Tailscale's Apple TV page; I for Apple, whose hub page only says a hub must be on the network and turned on, APPLE 102557]; "some Apple TVs on tvOS 26.6 stop responding while still on the network" [V: DTI] | Silence, a graceful close, or an error close (O3) | **A**: G8 (keep-alive on; one request a minute while On, none while Off, because a request may wake a sleeping box [I: `PYATV-DOC support/faq.md` says any request turns it on, written for the older protocols; `PYATV#2960` proposes probing only while on for the same reason]); the request is the cheapest one T4 finds answered (`FetchAttentionState` if answered, which also catches a missed push: then adopt the reply without acting). **O**: owner Q16 on the cadence (DTI notices a stall in about 16 s). `Status` "Connected; held through n sleeps, closed asleep m times" | T6, T8, T18 |
| N4 | **A reconnect to a sleeping box wakes it** (a loop) | Reconnects woke sleeping boxes about once a minute, about 390 times in 10 h on two units (AirPlay and MRP connections) [V: `HA#184074`, `PYATV#2960`]; an openHAB user found restarts turned the box on "as it did with pyatv" [V: FORUM openHAB p. 20]; yet one capture shows a session opened while asleep without waking it [V: `HA#184074`, 2026-10-25]. pyatv's unicast scan knocks ports 3689, 7000, 49152 and 32498 to wake a box [V: `PYATV core/scan.py:KNOCK_PORTS`, `UnicastMdnsScanner._get_services`; `support/knock.py`]. With CEC on the TV and receiver follow [V: APPLE] | connect, an Awake push within seconds, later a close | **F**: any timer-driven connect, port knock or Wake-on-LAN (`C4:SendWOL`, `API 32_serial_network_device/_22-SendWOL.md`) toward a box last seen Asleep, until T8 shows a Companion-only connect does not wake it; then **A** with G4 and G7. Passive signals that may restart it: an mDNS announcement, if the controller can listen (`C4:NetConnect` lists a MULTICAST type, `API 32_serial_network_device/_23-NetConnect.md`; [I] that it receives 224.0.0.251:5353), Control4 selecting the Apple TV, or a click (**O**: action "Reconnect now"). `Status` "Paused while the Apple TV sleeps (it closed the connection at hh:mm)" | T8 |
| N5 | **Deep sleep behind a Bonjour Sleep Proxy** | A sleeping host registers with a proxy (any Apple TV, HomePod, HomePod mini, AirPort base station), which keeps announcing its services, answers ARP for it and wakes it with a magic packet when a packet arrives for a proxied service [V: WIKI]. pyatv calls a box whose answers all have port 0 "deep sleep", experimental, and notes a box can be asleep without it [V: `PYATV-DOC documentation/concepts.md`, `support/faq.md`]. Wake-on-LAN works only on Ethernet and many deep-sleeping boxes ignore it; an IR emitter wakes them [V: DTI] | The connection is gone; mDNS still answers, port 0, from the proxy's address | **F**: presence as "awake"; an address or port from a port-0 answer; any connect, knock or Wake-on-LAN on a timer (it is a wake, N4). **A**: wait for N4's passive signals. `Status` "Apple TV in deep sleep (a sleep proxy answers for it)" | T2, T18 |
| N6 | **Network loss** (switch, access point, cable) | Keeps its state; the TCP connection dies silently [I] | Probe misses (On) or nothing until keep-alive gives up (Off, the controller's default timing [I]) | **A**: G6 reconnect (Home Assistant waits 15 to 300 s at random [V: HA-CODE `_connect_loop`]; DTI retries every 30 s [V: DTI]); the reading after it follows N10. `Status` "No answer since hh:mm; retrying" | T14 |
| N7 | **Wi-Fi versus Ethernet**, or a switch between them | Two interfaces, two hardware addresses, so a switch brings another lease and address [I]; whether tvOS uses a private Wi-Fi address [I]; sleep differs by interface in reports (N3); Wake-on-LAN is Ethernet only [V: `API .../_22-SendWOL.md` usage note] | An address change (N8) | **A**: follow the box by identity (N8). The manual recommends Ethernet and a DHCP reservation (owner Q18). `Address` shows the current one | T1 |
| N8 | **DHCP gives the box a new address** | A reporter saw his box renew its lease very often [V: `PYATV#2369`, 2026-05-28] | Timeouts or refusals at the old address; or another device answers there (B6, B9) | **A**: rediscover by identity: an mDNS query for `_companion-link._tcp`, match `rpMRtID`, skip port-0 answers, then pair-verify proves it (O4); store the new address. **F**: adopting an address from mDNS alone; unicast scans that knock (N4). Where the controller cannot query mDNS (design §3.3), **O**: the dealer types the address. `Address` "10.0.2.180:49153 (found by discovery hh:mm, was …)" | parked |
| N9 | **The Companion port changes** | Ports sit in the dynamic range: Companion on 49153 and MRP on 49152, 49153 or 49154 in pyatv's examples [V: `PYATV-DOC documentation/getting_started.md`, `atvremote.md`]; a Homey app's developer says the box changes its port by itself [I: FORUM Homey, search summary only]; when (restart, daemon restart) [I] | Connect refused at the old port while the address answers | **A**: rediscover the port (N8's query) on a refusal; **F** on a timeout while asleep (N4). `Address` shows the port | T15 |
| N10 | **Order across a reconnect** | Pushes carry no time [V: 1.1]; within a connection they are handled in arrival order [V: `PYATV connection.py:CompanionConnection.data_received`]; nothing replays what was missed [I] | The last state before the gap and the first after it | **A** (refines sibling L4): **Off after On** (the box went to sleep during the gap) runs the room-off rule with its full delay, which also lets a Control4 select in flight wake the box and cancel it. **F**: **On after Off** switches no room on: a restart, a tvOS update and a power return all come back awake [I: B1 to B3]. **O**: event "Awake at reconnect" for programming. **F**: anything at driver start (no last state). Exception for the contract after T18: if this box always drops Companion in sleep and reconnects only on a passive wake signal, Asleep → signal → Awake inside a short gap may count as a wake (sibling L4's `G`). `Last Event` "Awake (at reconnect, not acted on)" | T15, T18 |
| N11 | **Other clients**: the iPhone remote, the Remote app, Home, the VM prototype, a Home Assistant somewhere | The iPhone remote uses Companion [V: `PYATV-DOC` "Companion Link"]; the stock driver's HomeKit route is separate [I]; with patched pyatv on tvOS 26.1 and 26.5, the first client dropped at random when a second connected, once right after an app list [V: `PYATV#2845`, 2026-06-04] | A close we did not cause | **A**: reconnect (G6), then N10. **F**: the VM prototype sharing the driver's pairing or `_i` (each client pairs on its own; pyatv draws its `rp_id` at random, `PYATV settings.py:InfoSettings`); app or list requests (the driver needs none). `Status` "Closed by the Apple TV n times today" | T10 |
| N12 | **The box closes a fresh session** | With `_i` = a value shared by every pyatv install, tvOS 18.4 closed the connection about 100 ms after connecting; other values worked; the maintainer calls `_i` an IDS device identifier [V: `PYATV#2656`] | A close within a second of `_systemInfo` | **A**: `_i` = 12 hex digits drawn once per installation and persisted with the keys; `_pubID` our own too, not pyatv's shared default [V: `PYATV settings.py` `DEFAULT_DEVICE_ID`]; three such closes slow reconnects to the 5 min cap and say "The Apple TV refuses the session (tvOS x)". **F**: rotating `_i` to try again | T4 |
| N13 | **A silent stall while awake** | "Stop responding while still on the network" (tvOS 26.6) [V: DTI]; silent MRP sessions after sleep and wake [V: `PYATV#2960`, `HA#184074`] | Probe misses | **A**: G8 closes and reconnects; N10. `Status` "Stopped answering at hh:mm; reconnected" | parked |

### 3.3 The box's life

| # | Case | What the box does | What the driver sees | Rule; what Composer shows | Test |
| --- | --- | --- | --- | --- | --- |
| B1 | **Restart** (Settings ▸ System ▸ Restart; a daemon crash) | Closes connections [I: graceful or not]; back in tens of seconds [I]; the port may move (N9); commands that need a session need a new one after a restart [V: `PYATV-DOC` "Sessions"]; comes back awake, turning the TV on with CEC [I: forum reports seen only as search summaries] | Close, refusals or timeouts, then a first reading Awake | **A**: G6, N9. **F**: a room on from the boot reading (N10). `Status` "Apple TV restarted? (gone hh:mm:ss to hh:mm:ss)" | T15 |
| B2 | **tvOS update**, including protocol changes | Restarts after the download and again after installing; when automatic updates run is not stated [V: APPLE 108414]; a night update turning the TV on (2018) [I: forum report, search summary only]. History: Control4's IP control of Apple TVs broke with tvOS 18 (2024-09-19) until Apple's fix in 18.2 (2024-12-12), Halo voice until 18.4 [V: Snap One status page fm3v9hwhp32j]; 18.4 closed shared-`_i` sessions (N12); newer tvOS answers `FetchAttentionState` with "No request handler" or drops it (N1); `TVRCSessionStart` became required [V: `PYATV#2855`]; 26.6 stalls (N13) | B1 twice, then a new `_osV` (O2) and `rpVr` (O5) | **A**: as B1; record "tvOS x → y"; forget per-version memory (N1). If after an update pushes never arrive while probes show changes, or P8 values appear: automation held, `Attention` "Power pushes not working since tvOS x → y". **F**: anything at the update's boot. `Apple TV` "model, tvOS y (since hh:mm)" | parked |
| B3 | **Power loss** | Vanishes silently; on power's return it boots and comes up awake [I; FORUM reports of boxes powering up by themselves], with CEC possibly the TV too | Probe or keep-alive timeout, then a first reading Awake | **A**: as B1 | parked |
| B4 | **Pairing removed on the box** (Settings ▸ Remotes and Devices ▸ Remote App and Devices [I: path from forums]) | Rejects pair-verify: an error TLV in M2 or M4, or a close [I: shape unmeasured]; pyatv would miss an M4 error (O4) | Verify fails without an identity mismatch | **A**: after 3 rejections spaced by G6, stop and keep the keys; `Status` "Pairing rejected by the Apple TV: pair again"; `Attention`. **O**: action "Pair" (a person reads the PIN on the TV); action "Forget Pairing". **F**: automatic pair-setup: it shows a PIN on the TV, which wakes the box and, with CEC, the TV [I]. Our pairing name is generic ("Control4 Companion"; it shows in the box's list [I], sent as the Name TLV, `PYATV auth/hap_srp.py:SRPAuthHandler.step3`); the manual says to remove the old entry before re-pairing | T16 |
| B5 | **"Allow Access" changed** (AirPlay and Apple Home) | Restrictive settings hide the PIN prompt [V: `PYATV-DOC support/troubleshooting.md`; Home Assistant's Apple TV page]; TXT `rpFl` bit 0x04 means pairing disabled, by pyatv's reading of observed values [V: `PYATV protocols/companion/__init__.py` `PAIRING_DISABLED_MASK` and its comment]; effect on existing pairings [I] | `rpFl` at pairing; B4 if a running pairing is refused | **A**: the "Pair" action reads `rpFl` first and says "Allow Access blocks pairing". A refused running pairing is B4 | parked |
| B6 | **Box replaced or factory reset** | A new identity: pair-verify reports another identifier or a bad signature [V: O4]; a new `rpMRtID` [I] | Verify fails with an identity mismatch | **A**: automation stops; N8 looks for the paired box elsewhere (it may have moved); `Status` "A different Apple TV answers at 10.0.2.180". **O**: "Pair" with the new box. **F**: pairing or adopting it by itself | parked |
| B7 | **Restored from a backup, or set up from an iPhone** | tvOS keeps no local backup a box can be restored from; a new or reset box is a new identity [I] → B6. A Control4 project restored with older keys works if the box still lists that pairing, else B4 [I] | as B6 or B4 | as B6 or B4 | parked |
| B8 | **Renamed** | The mDNS instance name changes; `rpMRtID` stays [V: `PYATV helpers.py:get_unique_id`]; the pairing stays [I] | A new name in mDNS (and in the `_systemInfo` reply [I]) | **A**: the shown name follows. **F**: renaming any Control4 device by itself | parked |
| B9 | **A second Apple TV on the LAN** | Its own identity; it may be the sleep proxy for ours, answering with port 0 from its own address [V: WIKI; O5]; DHCP may give it our box's old address [I] | Two boxes in mDNS; an identity mismatch at the old address | **A**: match by `rpMRtID` and pair-verify only (N8). **O**: at pairing, every box found is listed with name, model and address for the dealer to pick. **F**: taking "the only Apple TV found" when another was paired. One companion device per box (sibling L13) | parked |
| B10 | **The house's Apple ecosystem changes** (a HomePod added, the home hub moved) | Which device proxies or hubs changes, and with it how the box sleeps (N3, N5) [I] | Different connection-survival numbers | **A**: the counters in `Status` (N3) make it visible; nothing else | parked |
| B11 | **Repeated pairing attempts** | HAP defines back-off and max-tries errors [V: `PYATV auth/hap_tlv8.py` `TlvValue.BackOff`, `ErrorCode`]; the box's limits [I] | errors at pair-setup | **F**: automatic pair-setup or retry; **O**: one click, one attempt | — |

## 4. Rules that follow

1. **Pushes are the only trigger.** A room changes only on a pushed Off ↔ On
   on a connection that already has its baseline, after the holds and
   windows of section 2 and the sibling's room rules.
2. **First readings and reconnect readings never switch a room on.** Only
   "asleep after awake" across a gap runs the room-off rule, with its delay.
3. **Nothing touches a box last seen asleep on a timer**: no connect, no
   request, no knock, no Wake-on-LAN, until T8 shows a Companion-only connect
   leaves it asleep, and then only within the resume flap cap.
4. **Liveness costs one request a minute while awake and nothing while
   asleep** (TCP keep-alive aside); the cadence is the owner's (Q16).
5. **Identity before address.** Pair-verify decides which box this is;
   `rpMRtID` finds it; a port-0 answer is a proxy, not the box.
6. **The driver sends the fewest messages:** `_systemInfo` (own persisted
   `_i`), `_sessionStart`, `TVRCSessionStart`, `_interest`, one
   `FetchAttentionState`, the probe, and HID Sleep or Wake only where the
   sibling allows. No touch, text-input, app or account requests.
7. **Pairing is a click, every time.** Rejections, a different box and a
   refused session stop automation, keep the keys and say what to do.
8. **Unknown is not a state.** Unknown values, an unanswered first reading
   and a dropped connection leave `Apple TV Power` Unknown or unchanged, and
   no room is touched (sibling F3).
9. **Everything the box does is visible**: the counters, the tvOS version and
   the last event make a changed box (update, new hub, new interface) show
   itself before it causes a wrong action.

## 5. What Composer shows (Apple side)

These feed the sibling's read-only properties (its 4.2) rather than adding a
second set:

- `Apple TV Power`: Awake / Screensaver / Asleep / Unknown, with the time of
  the last change.
- `Status` (connection): "Connected; held through n sleeps", "Connected, no
  power push yet", "Retrying (no answer since hh:mm)", "Paused while the Apple
  TV sleeps", "Apple TV in deep sleep", "Pairing rejected: pair again", "A
  different Apple TV answers at 10.0.2.180", "Not paired".
- `Last Event`, folded into the sibling's `Last Action` line or beside it:
  "Asleep 21:04:07 (pushed)", "Awake 07:12:30 (at reconnect, not acted on)",
  "Awake 18:00:02 (possible CEC wake)".
- `Attention`: unknown power values, power pushes not working since a tvOS
  change, "CEC looks on", Allow Access blocking pairing.
- `Apple TV`: name, model and tvOS version (O2, O5).
- `Address`: address and port, and how they were found.
- Actions (**O**): Pair, Forget Pairing, Reconnect Now. Programming events
  (**O**): the sibling's, plus "Awake at reconnect".

## 6. Decisions for the owner

Numbering continues after the sibling's Q15; each becomes an issue labelled
`question`.

- **Q16 (N3, G8).** While the box is awake, one liveness request a minute
  (recommended; a stall is noticed within about 2 min), or faster (DTI's
  driver notices in about 16 s)? Nothing while it sleeps.
- **Q17 (N3, N5).** Is this Apple TV the home's active home hub, and is there
  a HomePod or another Apple TV in the house (sleep proxies)? Facts, not
  choices; they predict whether the connection survives sleep.
- **Q18 (N7, N8).** Ethernet with a DHCP reservation for the box
  (recommended), or as it is?
- **Q19 (T18).** May the VM prototype hold one connection to the box
  overnight after the 2026-12-05 session, sending nothing while the box
  sleeps and never reconnecting while it sleeps?
- **Q20 (N10).** After T18: if the box drops Companion whenever it sleeps,
  should a wake seen right after the box reappears count (the sibling's L4
  exception), knowing a restart looks the same?

## 7. Tests for 2026-12-05

Only when the owner says the room is free; one ask at a time, wait for done,
next. Each test restores the state it found; none waits more than about a
minute. The prototype on the VM (192.0.2.7) connects **Companion only** (no
AirPlay credentials loaded: an AirPlay or MRP connection may be what wakes a
box, N4), uses its own pairing and its own random `_i`, and logs every frame
with milliseconds. Scans are multicast only, never pyatv's `--scan-hosts`,
which knocks ports (N4).

| # | Found | The one step (who) | What it measures | Restores | Cases |
| --- | --- | --- | --- | --- | --- |
| T1 | as found | Read settings, one screen per ask (owner): About (model, tvOS), Sleep After, Screen Saver ▸ Start After, AirPlay and Apple Home ▸ Allow Access and Room, Remotes and Devices ▸ Home Theater Control (CEC, Volume Control) and Remote App and Devices (entries), Network (Ethernet or Wi-Fi), Software Updates ▸ Automatically Update, the remote (silver with Power?); Home on the phone: Home Hubs | Q4 to Q7, Q17, Q18; inputs to P3, P4, P13, B2 | nothing changed | P3, P4, P13, N7, B2 |
| T2 | asleep since the night (as found) | mDNS look, multicast only (VM) | port, `rpFl`, `rpMRtID`, `rpVr`, `rpMd`; any port-0 answers (deep sleep, a proxy) | nothing sent to the box | N5, N8, N9, B5 |
| T3 | asleep | Pair Companion only (owner wakes the box with the TV button, reads the PIN) | the PIN flow; the name as listed on the box | box left awake: the session's working state | B4 |
| T4 | awake | Connect: `_systemInfo`, `_sessionStart`, `TVRCSessionStart`, `_interest` (both events), one `FetchAttentionState`, then a second one and a NoOp frame (VM) | replies and their `_em`; `_osV`, `model`; whether a push follows `_interest` unasked; which event names arrive; which cheap request is answered (the probe, N3) | stays connected, awake | N1, N3, N12, P9 |
| T5 | awake | HID Screensaver (11) from the prototype (VM); then one clickpad press (owner) | pushes 2 then 3, delays | awake | P6 |
| T6 | awake | Sleep with the remote: hold TV ▸ Power Off (owner); watch 60 s; restore: TV button (owner) | Asleep and Awake pushes, counts, delays, flaps; connection still open at +60 s; whether the TV or receiver followed | awake | P1, P2, P10, N2, N3 |
| T7 | awake | HID Sleep (12), and after the Asleep push HID Wake (13) (VM) | echo delays and flaps; side effects on the TV or receiver (sibling K8) | awake | P15, G5 |
| T8 | awake | **Connect while asleep**: HID Sleep; after the push, the prototype disconnects; 20 s; reconnect without `FetchAttentionState`; watch 30 s; then one `FetchAttentionState`; watch 20 s (VM; owner says if anything lit up) | does a Companion-only connect, or one request, wake a sleeping box | HID Wake if still asleep | N3, N4, rule 3 |
| T9 | awake | HID Sleep (VM); then the stock driver's Menu command on 9001 (Windows session) | does the stock Menu wake it, and the push's delay (sibling K6a from the box's side) | awake | P11 |
| T10 | awake | Open the iPhone Control Center remote for this Apple TV, wait 10 s, close it (owner) | does our connection close | nothing | N11 |
| T11 | awake | *Optional, silver remote only*: one short press of Power (owner); restore: one more press | any push; TV or receiver state | as found | P3 |
| T12 | awake | *Optional*: HID Sleep (VM); one clickpad press (owner) | does the clickpad wake it | awake | P1 |
| T13 | awake, room off | *Optional, only if T1 shows CEC on*: HID Sleep (VM); the Windows session selects another source in the room; then Room Off | does a Control4 power-on wake the box | room off, then HID Wake | P13 |
| T14 | awake | *Optional, Ethernet only*: cable out 20 s, back in (owner) | close kind and detection time; reconnect; the first reading | cable in | N6 |
| T15 | awake | *Optional*: Settings ▸ System ▸ Restart (owner) | close kind, downtime, port before and after, the first reading after boot, whether the TV turned on | awake | B1, N9, N10 |
| T16 | awake | *Optional*: pair a throwaway identity (owner reads a PIN), remove it in Remote App and Devices (owner), reconnect it (VM) | how a removed pairing is refused (M2 or M4 error, or a close); the main pairing still connects | the throwaway is gone | B4 |
| T17 | — | Put the box back as found at T2 (VM or owner) | — | as found | — |
| T18 | — | *Overnight, if the owner agrees (Q19)*: one passive connection; the probe only while awake; nothing and no reconnect while asleep (VM) | survival through real sleep, Sleep After and deep sleep; whether our session holds the screensaver or Sleep After off; how the box ends the connection | blocks nothing | P4, N2, N3, N5, N10 |

Parked, because no one-minute test exists: Sleep After and the Sleep Timer
(T18 catches a natural one), DHCP changes, tvOS updates, power loss, a replaced
or reset box, Allow Access changes, renames. The driver's own counters and
log measure them in production.

## 8. Biggest unknowns

1. Whether this box keeps the Companion connection through sleep (light
   sleep as a home hub, or off the network on Ethernet): T6, T18.
2. Whether a Companion-only connect or one request wakes a sleeping box: T8.
   It decides rule 3 and whether the driver can ever see a remote wake after
   the box drops the connection.
3. The push pattern on this tvOS: which event names, duplicates, flaps,
   delays, an unasked first push: T4 to T7.
4. Whether the stock driver's Menu commands wake the box (sibling C3, C4):
   T9 and the sibling's K6.
5. CEC on or off, and Sleep After: T1. With CEC on, Control4's own AV power
   wakes the box and looks like a person's wake.
6. Other clients knocking ours off (T10), and tvOS changes to come (B2):
   watched in production.

## Sources

- pyatv, cloned 2026-12-04: `pyatv/protocols/companion/__init__.py`,
  `api.py`, `connection.py`, `protocol.py`, `auth.py`; `pyatv/auth/hap_srp.py`,
  `hap_tlv8.py`; `pyatv/core/scan.py`, `mdns.py`; `pyatv/support/knock.py`,
  `net.py`; `pyatv/helpers.py`; `pyatv/settings.py`;
  `tests/fake_device/companion.py`; `docs/documentation/protocols.md`,
  `concepts.md`, `getting_started.md`, `atvremote.md`;
  `docs/support/faq.md`, `troubleshooting.md`; `CHANGES.md`.
- pyatv issues and pull requests: #2369 https://github.com/postlund/pyatv/issues/2369 ·
  #2598 https://github.com/postlund/pyatv/pull/2598 ·
  #2656 https://github.com/postlund/pyatv/issues/2656 ·
  #2823 https://github.com/postlund/pyatv/issues/2823 ·
  #2845 https://github.com/postlund/pyatv/issues/2845 ·
  #2855 https://github.com/postlund/pyatv/pull/2855 ·
  #2870 https://github.com/postlund/pyatv/pull/2870 ·
  #2960 https://github.com/postlund/pyatv/issues/2960
- Home Assistant: issue #184074 https://github.com/home-assistant/core/issues/184074 ·
  integration code https://github.com/home-assistant/core/blob/dev/homeassistant/components/apple_tv/__init__.py ·
  integration page https://www.home-assistant.io/integrations/apple_tv/
- Forums: https://community.home-assistant.io/t/apple-tv-ha-powerstate-toggles-3-times-when-turning-the-device-on-with-a-remote/407081 ·
  https://community.home-assistant.io/t/apple-tv-conecction-comes-and-goes-when-is-off/698766 ·
  https://community.home-assistant.io/t/need-some-apple-tv-magic/966096 ·
  https://community.openhab.org/t/binding-for-apple-tv/65397?page=19 (also
  pages 20 and 22) · https://community.homey.app/t/app-pro-apple-tv-homepod/147663?page=21
- Apple: turn on or off https://support.apple.com/guide/tv/atvb7a7550e3/tvos ·
  screen saver https://support.apple.com/guide/tv/atvbfa999b99/tvos ·
  Home Theater Control https://support.apple.com/guide/tv/atvbbe2477c9/tvos ·
  Control Center https://support.apple.com/guide/tv/atvb18c04fc0/tvos ·
  update https://support.apple.com/108414 · home hub https://support.apple.com/102557
- DTI Automation's driver: https://drivercentral.io/platforms/control4-drivers/audio-video/apple-tv/
- Snap One status: https://status.snapone.com/incidents/fm3v9hwhp32j
- Bonjour Sleep Proxy: https://en.wikipedia.org/wiki/Bonjour_Sleep_Proxy ·
  Tailscale's Apple TV page https://tailscale.com/docs/reference/troubleshooting/apple/cant-access-appletv
- DriverWorks API (local): `14_lua_tcp_client/_7-OnDisconnect.md`, `_8-OnError.md`,
  `_11-Option.md`; `32_serial_network_device/_7-GetDeviceMAC.md`,
  `_22-SendWOL.md`, `_23-NetConnect.md`.
